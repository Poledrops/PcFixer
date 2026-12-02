#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
foreach ($module in @('Performance','Interface','Gaming')) {
    . (Join-Path $PSScriptRoot ("..\Modules\{0}.ps1" -f $module))
}

function Assert-GamingTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$directory = Join-Path $PSScriptRoot ('gaming-fixture-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($directory)
$csv = Join-Path $directory 'frames.csv'
$reportPath = Join-Path $directory 'telemetry.json'
$wpaPath = Join-Path $directory 'wpa.csv'
$measurementsPath = Join-Path $directory 'external.json'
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
    [IO.File]::WriteAllLines($csv, [string[]]$lines)
    $frame = Measure-PCFixerFrameCsv -Path $csv -Format PresentMon
    Assert-GamingTest ($frame.FrameIntervals -eq 1000 -and $frame.TimestampValidated -and $frame.TimestampColumn -eq 'TimeInQPC') 'PresentMon QPC timeline must validate.'
    Assert-GamingTest ($frame.PointOnePercentLowFps -eq 25 -and $frame.P999FrameTimeMs -eq 10 -and $frame.LongFrames[0].FrameTimeMs -eq 40) 'Tail metrics must use distinct definitions.'
    Assert-GamingTest ($frame.PresentModes[0].Count -eq 1001 -and $frame.InputLatency.PcInputToDisplaySubmission.MedianMs -eq 10) 'Presentation mode and instrumented latency must retain their source.'
    $sample = [pscustomobject]@{ StartQpc = $frame.FirstPresentQpc; EndQpc = $frame.LongFrames[0].Qpc }
    $linked = @(Get-PCFixerLongFrameContext $frame @($sample))
    Assert-GamingTest ($linked[0].NearbySample -eq $sample -and $linked[0].OffsetSeconds -gt 6) 'Slow frame must join the corresponding QPC sample.'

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
    $matching = @(Read-PCFixerGamingTelemetry @($reportPath) @($frame) '26300' -RequiredPowerPlan $balanced)
    Assert-GamingTest ($matching.Count -eq 1 -and $matching[0].Frame.FileSha256 -eq $frame.FileSha256) 'Matching telemetry must load.'
    $previous = [IO.File]::ReadAllText($reportPath)
    $refused = $false
    try { Export-PCFixerGamingJson $report $reportPath } catch { $refused = $true }
    Assert-GamingTest ($refused -and [IO.File]::ReadAllText($reportPath) -ceq $previous) 'Telemetry export must never overwrite a report.'
    $refused = $false
    try { Read-PCFixerGamingTelemetry @($reportPath) @($frame) '19045' } catch { $refused = $true }
    Assert-GamingTest $refused 'Mismatched Windows build must be refused.'
    $refused = $false
    try { Read-PCFixerGamingTelemetry @($reportPath) @($frame) '26300' -RequiredPowerPlan 'a1841308-3541-4fab-bc81-f71556f20b4a' } catch { $refused = $true }
    Assert-GamingTest $refused 'Mismatched active power plan must be refused.'
    $refused = $false
    $frame.FileSha256 = 'mismatch'
    try { Read-PCFixerGamingTelemetry @($reportPath) @($frame) '26300' } catch { $refused = $true }
    Assert-GamingTest $refused 'Mismatched frame file must be refused.'

    $comparison = [pscustomobject]@{ EvidencePassed = $true; EvidenceReason = '' }
    Add-PCFixerGamingTelemetryComparison $comparison $matching $matching
    Assert-GamingTest ($comparison.EvidencePassed -and $comparison.Telemetry.Metrics.Count -eq 4) 'Measurements must preserve evidence when all requested counters match.'
    $report.ThermalDuring[0].Gpu[0].HardwareThermalLimit = $true
    $comparison = [pscustomobject]@{ EvidencePassed = $true; EvidenceReason = '' }
    Add-PCFixerGamingTelemetryComparison $comparison $matching @($report)
    Assert-GamingTest (-not $comparison.EvidencePassed -and $comparison.Telemetry.ThermalAfter -eq 'LimitObserved') 'Reported thermal throttling must reject the candidate.'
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
}
finally {
    [IO.File]::Delete($csv)
    [IO.File]::Delete($reportPath)
    [IO.File]::Delete($wpaPath)
    [IO.File]::Delete($measurementsPath)
    [IO.Directory]::Delete($directory, $false)
}

Write-Host 'Gaming tests passed (PresentMon QPC alignment, tail metrics, report identity and thermal rejection).'
