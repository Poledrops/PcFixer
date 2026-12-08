#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
foreach ($module in @('Assessment','Performance','StutterCounters','Interface','Gaming','PowerTrial')) {
    . (Join-Path $PSScriptRoot ("..\Modules\{0}.ps1" -f $module))
}

function Assert-GamingTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$parsed = ConvertFrom-PCFixerDirectXSettings 'SwapEffectUpgradeEnable=1;VRROptimizeEnable=0;AutoHDREnable=7;Other=1;'
Assert-GamingTest ($parsed.SwapEffectUpgradeEnable -eq $true -and $parsed.VRROptimizeEnable -eq $false -and $null -eq $parsed.AutoHDREnable) 'Only known 0/1 graphics switches may be parsed.'
Assert-GamingTest ($null -eq (ConvertFrom-PCFixerDirectXSettings $null).SwapEffectUpgradeEnable) 'A missing graphics value must stay unknown.'

$on = [pscustomobject]@{ State = 'ObservedValue'; RegistryValue = 1 }
$off = [pscustomobject]@{ State = 'ObservedValue'; RegistryValue = 0 }
$absent = [pscustomobject]@{ State = 'NoExplicitValue'; RegistryValue = $null }
$findings = @(Get-PCFixerGamingFindings -WindowsBuild 26100 -GameMode $off -BackgroundRecording $on -DirectX ([pscustomobject]@{ WindowedGameOptimizations = $false }) -PowerMode 'BestEfficiency')
Assert-GamingTest ($findings.Count -eq 4) 'Each observed setting must produce one finding.'
$findings = @(Get-PCFixerGamingFindings -WindowsBuild 19045 -GameMode $absent -BackgroundRecording $off -DirectX ([pscustomobject]@{ WindowedGameOptimizations = $false }) -PowerMode 'Unavailable')
Assert-GamingTest ($findings.Count -eq 0) 'Defaults, unknown values and Windows 11 settings on Windows 10 must stay silent.'
Assert-GamingTest ((Get-PCFixerPowerMode -WindowsBuild 19045 -PowerLineStatus 'Online') -eq 'Unavailable') 'Power mode is read only on Windows 11.'

$blt = [pscustomobject]@{ PresentModes = @([pscustomobject]@{ Mode = 'Composed: Copy with GPU GDI'; Count = 90 }, [pscustomobject]@{ Mode = 'Composed: Flip'; Count = 10 }) }
$flip = [pscustomobject]@{ PresentModes = @([pscustomobject]@{ Mode = 'Hardware: Independent Flip'; Count = 100 }) }
Assert-GamingTest (@(Get-PCFixerPresentModeFindings $blt 26100).Count -eq 1 -and @(Get-PCFixerPresentModeFindings $flip 26100).Count -eq 0) 'Only a mostly copied presentation path may be flagged.'
Assert-GamingTest (@(Get-PCFixerPresentModeFindings $blt 26100 $true)[0].Review -match 'zaten') 'An enabled switch must not be suggested again.'
Assert-GamingTest (@(Get-PCFixerPresentModeFindings ([pscustomobject]@{ PresentModes = @() }) 26100).Count -eq 0) 'Captures without presentation data must stay silent.'

$directory = Join-Path $PSScriptRoot ('gaming-fixture-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($directory)
$csv = Join-Path $directory 'frames.csv'
$reportPath = Join-Path $directory 'telemetry.json'
$wpaPath = Join-Path $directory 'wpa.csv'
$measurementsPath = Join-Path $directory 'external.json'
$manifestPath = Join-Path $directory 'comparison.json'
$afterPaths = @(1..2 | ForEach-Object { Join-Path $directory "after-$_.csv" })
$afterTelemetryPaths = @(1..2 | ForEach-Object { Join-Path $directory "after-$_.json" })
try {
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $ticks = [Diagnostics.Stopwatch]::Frequency
    $clock = [long](10 * $ticks)
    $lines = @('Application,ProcessID,SwapChainAddress,TimeInQPC,MsBetweenPresents,PresentMode,MsPCLatency', ('game.exe,64,0xab,' + $clock + ',0,Composed: Flip,10'))
    $lines += @(for ($i = 0; $i -lt 1000; $i++) {
        $duration = if ($i -eq 679) { 40 } else { 10 }
        $clock += [long]($duration * $ticks / 1000.0)
        'game.exe,64,0xab,{0},{1},Composed: Flip,10' -f $clock.ToString($culture), $duration
    })
    $lines += 'game.exe,64,0xf0,500000000,0,Composed: Flip,0'
    [IO.File]::WriteAllLines($csv, [string[]]$lines)
    $frame = Measure-PCFixerFrameCsv -Path $csv -Format PresentMon -SwapChain '0xab'
    Assert-GamingTest ($frame.FrameIntervals -eq 1000 -and $frame.TimestampValidated -and $frame.TimestampColumn -eq 'TimeInQPC') 'PresentMon QPC timeline must validate.'
    Assert-GamingTest ($frame.PointOnePercentLowFps -eq 25 -and $frame.P999FrameTimeMs -eq 10 -and $frame.LongFrames[0].FrameTimeMs -eq 40) 'Tail metrics must use distinct definitions.'
    Assert-GamingTest ($frame.PresentModes[0].Count -eq 1001 -and $frame.InputLatency.PcInputToDisplaySubmission.MedianMs -eq 10) 'Presentation mode and instrumented latency must retain their source.'
    $sample = [pscustomobject]@{ StartQpc = $frame.FirstPresentQpc; EndQpc = $frame.LongFrames[0].Qpc }
    $linked = @(Get-PCFixerLongFrameContext $frame @($sample))
    Assert-GamingTest ($linked[0].NearbySample -eq $sample -and $linked[0].SampleRelation -eq 'OverlapsFrame' -and
        $linked[0].OffsetSeconds -gt 6) 'Slow frame must join the corresponding QPC sample.'
    $priorSample = [pscustomobject]@{ StartQpc = $sample.StartQpc; EndQpc = $sample.EndQpc - [long]($ticks / 10) }
    $linked = @(Get-PCFixerLongFrameContext $frame @($priorSample))
    Assert-GamingTest ($linked[0].SampleRelation -eq 'PrecedesFrame') 'Nearby prior counters must not be labeled as overlapping a frame.'

    $before = [pscustomobject]@{ StartQpc = $sample.StartQpc; EndQpc = $priorSample.EndQpc
        Gaming = [pscustomobject]@{ BusiestLogicalProcessorPercent = 45; GameGpu = $null }; AvailableRamMiB = 4000; DiskQueueLength = 0; DiskBytesPerSecond = 0 }
    $during = [pscustomobject]@{ StartQpc = $before.EndQpc; EndQpc = $sample.EndQpc
        Gaming = [pscustomobject]@{ BusiestLogicalProcessorPercent = 97; GameGpu = $null }; AvailableRamMiB = 4000; DiskQueueLength = 0; DiskBytesPerSecond = $null }
    $matchingFrames = @(Get-PCFixerLongFrameContext $frame @($before,$during))
    $stutter = Get-PCFixerGameStutterDiagnosis -Frame $frame -Samples @($before,$during) -LongFrameContext $matchingFrames
    Assert-GamingTest ($stutter.HitchCount -eq 1 -and $stutter.LongFrames.Count -eq 1 -and $stutter.LinkedSamples -eq 1) 'Only threshold-crossing frames and actual overlaps should enter the diagnosis.'
    Assert-GamingTest ($stutter.Resources[0].DuringHitch -eq 97 -and $stutter.Resources[0].OtherSamples -eq 45 -and $stutter.Resources[0].NextStep) 'An overlapping CPU load increase must provide evidence and a repeat test.'
    $gpuFinding = $stutter.Resources[1]
    Assert-GamingTest ($null -eq $gpuFinding.DuringHitch -and $null -eq $gpuFinding.OtherSamples -and $gpuFinding.HitchSampleCount -eq 0 -and $gpuFinding.OtherSampleCount -eq 0) 'Unavailable GPU data must not be reported as zero.'
    Assert-GamingTest ($stutter.Timeline[0].DiskMiBPerSecond -eq 0 -and $null -eq $stutter.Timeline[1].DiskMiBPerSecond) 'The timeline must distinguish zero throughput from a missing counter.'
    $clockedFrame = Measure-PCFixerFrameCsv -Path $csv -Format PresentMon -SwapChain '0xab' -IncludeFrameClock
    $hitchEnd = $clockedFrame.LongFrames[0].Qpc
    $clockedSamples = @(foreach ($offset in @(25, -10, -10, 150)) {
        $readingTime = $hitchEnd - [long]($offset * $ticks / 1000.0)
        $value = if ($offset -lt 40) { 98 } else { 15 }
        [pscustomobject]@{
            StartQpc = $hitchEnd - $ticks; EndQpc = $hitchEnd + $ticks
            Gaming = [pscustomobject]@{ BusiestLogicalProcessorPercent = 10; GameGpu = $null }
            AvailableRamMiB = 5000; DiskQueueLength = 0; DiskBytesPerSecond = $null
            StutterCounters = [pscustomobject]@{
                CpuPeakPercent = [pscustomobject]@{ StartQpc = $readingTime - [long]($ticks / 50); EndQpc = $readingTime; Value = $value }
                GameGpuPercent = $null
                AvailableRamMiB = $null
                DiskQueueLength = [pscustomobject]@{ StartQpc = $readingTime; EndQpc = $readingTime; Value = 0 }
                DiskMiBPerSecond = $null
            }
        }
    })
    $links = @(Get-PCFixerLongFrameContext $clockedFrame $clockedSamples)
    $diagnosis = Get-PCFixerGameStutterDiagnosis -Frame $clockedFrame -Samples $clockedSamples -LongFrameContext $links
    Assert-GamingTest (($diagnosis.LongFrames[0].SampleIndices -join ',') -eq '0,1,2' -and $diagnosis.Resources[0].HitchSampleCount -eq 2 -and
        $diagnosis.Resources[0].DuringHitch -eq 98 -and $diagnosis.Resources[0].OtherSamples -eq 15 -and
        $diagnosis.Resources[2].UnmatchedTimestampCount -eq 4) 'Overlapping windows ending after a hitch must match, with duplicates and untimed counters excluded.'

    $hitchStart = $hitchEnd - [long]($ticks * 0.04)
    $step = [long]($ticks / 100)
    $boundarySamples = @(foreach ($case in @(
        @{ Metric = 'CpuPeakPercent'; Start = $hitchStart - $step; End = $hitchStart; Value = 10 }
        @{ Metric = 'CpuPeakPercent'; Start = $hitchStart; End = $hitchEnd; Value = 20 }
        @{ Metric = 'CpuPeakPercent'; Start = $hitchEnd; End = $hitchEnd + $step; Value = 100 }
        @{ Metric = 'AvailableRamMiB'; Start = $hitchStart; End = $hitchStart; Value = 4000 }
        @{ Metric = 'AvailableRamMiB'; Start = $hitchEnd; End = $hitchEnd; Value = 5000 }
    )) {
        $sample = $clockedSamples[0].PSObject.Copy()
        $counters = $sample.StutterCounters.PSObject.Copy()
        $counters.CpuPeakPercent = $null
        $counters.AvailableRamMiB = $null
        $counters.DiskQueueLength = $null
        $counters.($case.Metric) = [pscustomobject]@{ StartQpc = $case.Start; EndQpc = $case.End; Value = $case.Value }
        $sample.StutterCounters = $counters
        $sample
    })
    $links = @(Get-PCFixerLongFrameContext $clockedFrame $boundarySamples)
    $boundary = Get-PCFixerGameStutterDiagnosis -Frame $clockedFrame -Samples $boundarySamples -LongFrameContext $links
    Assert-GamingTest (($boundary.LongFrames[0].SampleIndices -join ',') -eq '1,4' -and
        $boundary.Resources[0].DuringHitch -eq 20 -and $boundary.Resources[0].OtherSamples -eq 55 -and
        $boundary.Resources[2].DuringHitch -eq 5000 -and $boundary.Resources[2].OtherSamples -eq 4000) 'Touching rate intervals must remain outside the hitch. Instant readings belong to the frame ending at their timestamp.'

    $previousRaw = [pscustomobject]@{ Qpc = 10 * $ticks; SystemTime = 134407951991731768L; Raw = 2500000L }
    $currentRaw = [pscustomobject]@{ Qpc = 11 * $ticks; SystemTime = 134407952001731768L; Raw = 5000000L }
    $busy = Measure-PCFixerRawUsageWindow $currentRaw $previousRaw -IdleCounter
    $active = Measure-PCFixerRawUsageWindow $currentRaw $previousRaw
    Assert-GamingTest ($busy.Value -eq 75 -and $active.Value -eq 25 -and $active.StartQpc -eq $previousRaw.Qpc) 'CPU and GPU counters must apply their respective idle and active time formulas.'
    $currentRaw.SystemTime += 5000000L
    Assert-GamingTest ($null -eq (Measure-PCFixerRawUsageWindow $currentRaw $previousRaw)) 'A change in the system clock must invalidate the usage window.'

    & {
        $target = Get-Process -Id $PID
        $fakeExecutable = Join-Path $directory 'PresentMon-Test.exe'
        $automaticCsv = Join-Path $directory 'automatic.csv'
        $state = @{ First = 0L; Temporary = ''; Fail = $false }
        function Get-PCFixerCompatibility { [pscustomobject]@{ IsAdministrator = $false; BuildNumber = 26300 } }
        function Get-PCFixerGamingThermal { [pscustomobject]@{ NvidiaGpu = @() } }
        function Get-PCFixerPowerAssessment { [pscustomobject]@{ PowerLineStatus = 'Online' } }
        function Get-PCFixerGamingEvents { param($Since,$Until) }
        function Get-PCFixerGamingSummary { param($Samples) }
        function Get-PCFixerGameResourceSignals { param($Samples) }
        function Start-PCFixerFrameCapture {
            param($Executable,$Path,$TargetId,$Seconds,$DelaySeconds)
            $state.Temporary = $Path
            $state.First = [Diagnostics.Stopwatch]::GetTimestamp()
            $step = [long]($ticks / 1000)
            $rows = @('Application,ProcessID,SwapChainAddress,TimeInQPC,MsBetweenPresents') + @(0..2 | ForEach-Object {
                '{0}.exe,{1},0x1,{2},{3}' -f $target.ProcessName,$TargetId,($state.First + $_ * $step),$(if ($_ -eq 0) { 0 } else { 1 })
            })
            [IO.File]::WriteAllLines($Path, [string[]]$rows)
            $child = [pscustomobject]@{ HasExited = $true; ExitCode = [int]$state.Fail }
            $child | Add-Member ScriptMethod WaitForExit { $true }
            $child | Add-Member ScriptMethod Dispose { }
            $task = [Threading.Tasks.TaskCompletionSource[string]]::new()
            $task.SetResult('')
            [pscustomobject]@{ Process = $child; Output = $task.Task; Errors = $task.Task }
        }
        function Get-PCFixerSystemPerformance {
            param([switch]$Gaming,$TargetProcessId,$DurationSeconds,$Progress,$StopRequested,[switch]$StutterCounters)
            Assert-GamingTest ($null -ne $StopRequested -and (& $StopRequested)) 'Sampling must stop when the recording child finishes.'
            $now = [datetime]::UtcNow
            $sample = [pscustomobject]@{ StartQpc = $state.First; EndQpc = $state.First
                Gaming = [pscustomobject]@{ BusiestLogicalProcessorPercent = 10; GameGpu = $null }
                AvailableRamMiB = $null; DiskQueueLength = $null; DiskBytesPerSecond = $null }
            Start-Sleep -Milliseconds 10
            [pscustomobject]@{ StartedUtc = $now; FinishedUtc = [datetime]::UtcNow; Samples = @($sample,$sample); UnavailableCounters = @() }
        }
        try {
            [IO.File]::WriteAllText($fakeExecutable, '')
            $result = Invoke-PCFixerGamingBenchmark -TargetId $PID -FramePath $automaticCsv -PresentMonPath $fakeExecutable -Seconds 5
            Assert-GamingTest ($result.CaptureMode -eq 'PCFixerPresentMon' -and $result.Frame.FrameIntervals -eq 2 -and
                [IO.File]::Exists($automaticCsv) -and -not [IO.File]::Exists($state.Temporary)) 'Successful automatic recording must publish only the completed CSV.'
            [IO.File]::Delete($automaticCsv)
            $diagnosis = Invoke-PCFixerGamingBenchmark -TargetId $PID -FramePath $automaticCsv -PresentMonPath $fakeExecutable -Seconds 5 -DiagnoseStutter
            Assert-GamingTest ($diagnosis.Stutter.HitchCount -eq 0 -and $diagnosis.Stutter.Timeline.Count -eq 2 -and $diagnosis.Stutter.NextStep) 'The capture entry point must produce a diagnosis even when no hitch occurred.'
            [IO.File]::Delete($automaticCsv)
            $state.Fail = $true
            $failed = $false
            try { $null = Invoke-PCFixerGamingBenchmark -TargetId $PID -FramePath $automaticCsv -PresentMonPath $fakeExecutable -Seconds 5 }
            catch { $failed = $_.Exception.Message -match 'PresentMon CSV' }
            Assert-GamingTest ($failed -and -not [IO.File]::Exists($automaticCsv) -and -not [IO.File]::Exists($state.Temporary)) 'Failed recording must clean up its temporary file.'
        }
        finally {
            $target.Dispose()
            [IO.File]::Delete($fakeExecutable)
            [IO.File]::Delete($automaticCsv)
        }
    }

    $metrics = @('CpuPercent','GpuBusiestEnginePercent','AvailableRamMiB','DiskBytesPerSecond')
    $balanced = '381b4222-f694-41f0-9685-ff5bb260df2e'
    $power = [pscustomobject]@{ ActiveSchemeId = [guid]$balanced; PowerLineStatus = 'Online' }
    $report = [pscustomobject]@{
        Schema = 'PCFixer.GameBenchmark.1'; WindowsBuild = 26300; Frame = $frame; SampleCount = 2
        StartPower = $power; EndPower = $power
        Summary = @(foreach ($metric in $metrics) { [pscustomobject]@{ Metric = $metric; Samples = 2; Average = 10 } })
        ThermalDuring = @([pscustomobject]@{ Gpu = @([pscustomobject]@{ SoftwareThermalLimit = $false; HardwareThermalLimit = $false }) })
    }
    Export-PCFixerGamingJson $report $reportPath
    $selector = @{ Format = 'PresentMon'; Metric = 'Presented'; Application = 'game.exe' }
    $fixture = @{ Path = $csv; Selector = $selector; TelemetryPath = $reportPath }
    $matchedRun = Measure-PCFixerComparisonRun @fixture -WindowsBuild '26300' -RequiredPowerPlan $balanced
    $matching = @($matchedRun.Telemetry)
    Assert-GamingTest ($matching.Count -eq 1 -and $matching[0].Frame.FileSha256 -eq $frame.FileSha256) 'Matching telemetry must load.'
    Assert-GamingTest ($matchedRun.Frame.ProcessId -eq 64 -and $matchedRun.Frame.SwapChain -eq '0xab' -and -not $selector.ContainsKey('ProcessId')) 'Telemetry must select the exact target without mutating the group selector.'
    $previous = [IO.File]::ReadAllText($reportPath)
    $refused = $false
    try { Export-PCFixerGamingJson $report $reportPath } catch { $refused = $true }
    Assert-GamingTest ($refused -and [IO.File]::ReadAllText($reportPath) -ceq $previous) 'Telemetry export must never overwrite a report.'
    $refused = $false
    try { $null = Measure-PCFixerComparisonRun @fixture -WindowsBuild '19045' } catch { $refused = $true }
    Assert-GamingTest $refused 'Mismatched Windows build must be refused.'
    $refused = $false
    try { $null = Measure-PCFixerComparisonRun @fixture -WindowsBuild '26300' -RequiredPowerPlan 'a1841308-3541-4fab-bc81-f71556f20b4a' } catch { $refused = $true }
    Assert-GamingTest $refused 'Mismatched active power plan must be refused.'
    $selector.SwapChain = '0xf0'
    $refused = $false
    try { $null = Measure-PCFixerComparisonRun @fixture -WindowsBuild '26300' } catch { $refused = $_.Exception.Message -match 'GameBenchmark raporuyla' }
    Assert-GamingTest $refused 'Explicit options must not silently override the telemetry target.'
    $selector.Remove('SwapChain')
    $refused = $false
    try { $null = Measure-PCFixerComparisonRun @fixture -WindowsBuild '26300' -NotAfter ([datetime]::UtcNow.AddMinutes(-1)) } catch { $refused = $true }
    Assert-GamingTest $refused 'Telemetry written after acceptance must be refused.'
    [IO.File]::AppendAllText($csv, [Environment]::NewLine)
    $refused = $false
    try { $null = Measure-PCFixerComparisonRun @fixture -WindowsBuild '26300' } catch { $refused = $_.Exception.Message -match 'GameBenchmark raporu' }
    Assert-GamingTest $refused 'Mismatched frame file must be refused.'
    [IO.File]::WriteAllLines($csv, [string[]]$lines)
    for ($index = 0; $index -lt $afterPaths.Count; $index++) {
        $targetId = 80 + $index
        $targetSwapChain = '0x' + (48 + $index).ToString('x')
        $interval = 8 + $index
        $baseQpc = [long]((40 + 10 * $index) * $ticks)
        $candidateLines = @($lines[0], ('game.exe,{0},{1},{2},0,Composed: Flip,0' -f $targetId,$targetSwapChain,$baseQpc))
        $candidateLines += @(1..2 | ForEach-Object {
            $timestamp = $baseQpc + [long]($_ * $interval * $ticks / 1000.0)
            'game.exe,{0},{1},{2},{3},Composed: Flip,0' -f $targetId,$targetSwapChain,$timestamp,$interval
        })
        $candidateLines += ('game.exe,{0},0xf0,{1},0,Composed: Flip,0' -f $targetId,$baseQpc)
        [IO.File]::WriteAllLines($afterPaths[$index], [string[]]$candidateLines)
        $candidateReport = $report.PSObject.Copy()
        $candidateReport.Frame = Measure-PCFixerFrameCsv -Path $afterPaths[$index] -Format PresentMon -SwapChain $targetSwapChain
        Export-PCFixerGamingJson $candidateReport $afterTelemetryPaths[$index]
    }
    $context = @{
        Scenario = 'Test'; GraphicsSettings = 'Test'; Hardware = 'Test'; Driver = 'Test'
        WindowsBuild = '26300'; GameVersion = 'Test'; CaptureTool = 'Test'; BenchmarkDurationSeconds = 30
    }
    $document = @{
        Application = 'game.exe'; Format = 'PresentMon'
        BeforePath = @($csv); AfterPath = $afterPaths; BeforeTelemetryPath = @($reportPath); AfterTelemetryPath = $afterTelemetryPaths
        BeforeContext = $context; AfterContext = $context
    }
    [IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $document -Depth 4))
    $launcher = Join-Path $PSScriptRoot '..\pcfixer.cmd'
    $json = @(& $launcher -Action Compare -Manifest $manifestPath -Json)
    if ($LASTEXITCODE -ne 0) { throw 'Compare through pcfixer.cmd failed.' }
    $group = ($json -join [Environment]::NewLine) | ConvertFrom-Json
    Assert-GamingTest ($group.BeforeRuns[0].ProcessId -eq 64 -and $group.AfterRuns[0].ProcessId -eq 80 -and
        $group.AfterRuns[1].ProcessId -eq 81 -and $group.AfterRuns[1].SwapChain -eq '0x31' -and
        $group.Telemetry.Metrics.Count -eq 4 -and -not $group.EvidencePassed) 'Compare must pair each file with its own PID, swap chain and measurements.'
    $trial = @{
        Paths = @($csv) + $afterPaths; TelemetryPaths = @($reportPath) + $afterTelemetryPaths
        Selector = $selector; WindowsBuild = '26300'; RequiredPowerPlan = $balanced
        StartedAt = [datetime]::UtcNow.AddMinutes(-2); AcceptedAt = [datetime]::UtcNow
        AcceptedSeconds = 120; StartedQpc = [long](10 * $ticks); AcceptedQpc = [long](60 * $ticks)
    }
    $verifiedRuns = @(Read-PCFixerVerifiedTrialCaptures @trial)
    Assert-GamingTest (($verifiedRuns.Frame.ProcessId -join ',') -eq '64,80,81') 'The locked power-trial reader must preserve manifest pairing.'
    $document.AfterTelemetryPath = @($afterTelemetryPaths[0])
    [IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $document -Depth 4))
    $options = Get-PCFixerComparisonOptions -Manifest $manifestPath
    $refused = $false
    try { $null = Compare-PCFixerFrameCsv @options } catch { $refused = $_.Exception.Message -match 'GameBenchmark JSON' }
    Assert-GamingTest $refused 'Compare must reject an incomplete set of telemetry reports.'

    $comparison = [pscustomobject]@{ EvidencePassed = $true; EvidenceReason = '' }
    Add-PCFixerGamingTelemetryComparison $comparison $matching $matching
    Assert-GamingTest ($comparison.EvidencePassed -and $comparison.Telemetry.Metrics.Count -eq 4) 'Measurements must preserve evidence when all requested counters match.'
    $report.ThermalDuring[0].Gpu[0].HardwareThermalLimit = $true
    $comparison = [pscustomobject]@{ EvidencePassed = $true; EvidenceReason = '' }
    Add-PCFixerGamingTelemetryComparison $comparison $matching @($report)
    Assert-GamingTest (-not $comparison.EvidencePassed -and $comparison.Telemetry.ThermalAfter -eq 'LimitObserved') 'Reported thermal throttling must reject the candidate.'
    $report.ThermalDuring[0].Gpu[0].HardwareThermalLimit = $false
    $report | Add-Member -NotePropertyName StabilityEvents -NotePropertyValue @([pscustomobject]@{ Signal = 'DisplayDriverReset'; Count = 1 })
    $comparison = [pscustomobject]@{ EvidencePassed = $true; EvidenceReason = '' }
    Add-PCFixerGamingTelemetryComparison $comparison $matching @($report)
    Assert-GamingTest (-not $comparison.EvidencePassed -and $comparison.Telemetry.DisplayDriverResetObserved) 'An in-window display driver reset must reject the candidate.'
    $comparison = [pscustomobject]@{ EvidencePassed = $true; EvidenceReason = '' }
    $report.Summary[0].Samples = 1
    Add-PCFixerGamingTelemetryComparison $comparison $matching @($report)
    Assert-GamingTest ($comparison.Telemetry.MissingRequiredMetrics -contains 'CpuPercent') 'Insufficient sampling must be explicit.'
    [IO.File]::WriteAllLines($wpaPath, @('Type,Module,DurationMs','DPC,driver.sys,0.1','DPC,driver.sys,1.25','Interrupt,device.sys,0.5'))
    $routines = @(Measure-PCFixerDpcExport $wpaPath)
    Assert-GamingTest ($routines.Count -eq 2 -and $routines[0].MaximumMs -eq 1.25 -and $routines[1].Type -eq 'ISR') 'WPA durations must be grouped by routine type and module.'
    [IO.File]::WriteAllText($measurementsPath, '{"Measurements":[{"Kind":"LevelLoad","Method":"Game markers","SamplesMs":[900,1000]}]}')
    $baselineExternal = @(Read-PCFixerGameMeasurements $measurementsPath)
    [IO.File]::WriteAllText($measurementsPath, '{"Measurements":[{"Kind":"LevelLoad","Method":"Game markers","SamplesMs":[1200,1300]}]}')
    $candidateExternal = @(Read-PCFixerGameMeasurements $measurementsPath)
    $external = @(Compare-PCFixerGameExternalMeasurements @([pscustomobject]@{ExternalMeasurements = $baselineExternal}) @([pscustomobject]@{ExternalMeasurements = $candidateExternal}))
    Assert-GamingTest ($external[0].BeforeMedianMs -eq 950 -and $external[0].Regression) 'Level load regressions must be measured from matching source samples.'
    function Read-Host { '0' }
    $stop = @{ Requested = $false }
    $approval = Read-PCFixerConfirmation -Prompt 'Start trial?' -OnStop { $stop.Requested = $true }
    Assert-GamingTest (-not $approval -and $stop.Requested) 'Zero at the power confirmation prompt must request a safe stop.'
}
finally {
    [IO.File]::Delete($csv)
    [IO.File]::Delete($reportPath)
    [IO.File]::Delete($wpaPath)
    [IO.File]::Delete($measurementsPath)
    [IO.File]::Delete($manifestPath)
    foreach ($artifact in $afterPaths + $afterTelemetryPaths) { [IO.File]::Delete($artifact) }
    [IO.Directory]::Delete($directory, $false)
}

Write-Host 'Gaming tests passed (PresentMon QPC alignment, tail metrics, report identity and thermal rejection).'
