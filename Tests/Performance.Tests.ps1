#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\Modules\Performance.ps1')

function Assert-FrameTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-FrameTestThrows {
    param([scriptblock]$Action, [string]$ExpectedMessage)
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -match $ExpectedMessage) { return }
        throw "Unexpected failure: $($_.Exception.Message)"
    }
    throw "Expected failure: $ExpectedMessage"
}

function New-FrameRunFixture {
    param([string]$Name, [double]$FrameMs, [double]$SpikeMs = 0.0, [int]$SpikeCount = 0)
    $runPath = Join-Path $fixtureRoot "$Name.csv"
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $rows = [string[]]::new(3001)
    $rows[0] = 'Application,ProcessID,SwapChainAddress,PresentedFrameTimeMs'
    for ($index = 1; $index -lt $rows.Length; $index++) {
        $value = $FrameMs
        if ($index -le $SpikeCount) { $value = $SpikeMs }
        $rows[$index] = 'Game.exe,100,0x1000,' + $value.ToString('R', $culture)
    }
    [IO.File]::WriteAllLines($runPath, $rows)
    $runPath
}

$fixtureRoot = Join-Path $PSScriptRoot ('pcfixer-performance-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixtureRoot | Out-Null
try {
    $mixedPath = Join-Path $fixtureRoot 'mixed.csv'
    [IO.File]::WriteAllLines($mixedPath, [string[]]@(
        'Application,ProcessID,SwapChainAddress,TimeInSeconds,msBetweenPresents,msBetweenDisplayChange',
        '"Game, Test.exe",100,0x0001,0.000,0,0',
        '"Game, Test.exe",200,0x0002,0.010,0,0',
        '"Game, Test.exe",100,0x0001,0.020,20,NA',
        '"Game, Test.exe",100,0x0001,0.040,20,20',
        '"Game, Test.exe",100,0x0001,0.080,40,40',
        '"Game, Test.exe",100,0x0001,0.100,20,20'
    ))
    $targets = @(Get-PCFixerFrameCsvTargets -Path $mixedPath)
    Assert-FrameTest ($targets.Count -eq 2 -and $targets[0].Rows -eq 5) 'Ambiguous targets must be listed with row counts.'
    Assert-FrameTestThrows { Measure-PCFixerFrameCsv -Path $mixedPath } 'Birden'
    $measured = Measure-PCFixerFrameCsv -Path $mixedPath -Application 'game, test.exe' -ProcessId 100 -SwapChain '0x0000001'
    Assert-FrameTest ($measured.TimestampValidated -and $measured.FrameIntervals -eq 4) 'Presented intervals and timestamps must match one selected target.'
    Assert-FrameTest ([math]::Abs($measured.AverageFps - 40.0) -lt 0.001) 'Average FPS must use total elapsed frame time.'
    Assert-FrameTest ($measured.OnePercentLowFps -eq 25.0 -and $measured.P95FrameTimeMs -eq 40.0 -and $measured.P99FrameTimeMs -eq 40.0) 'Low FPS and tail frame time formulas are incorrect.'
    Assert-FrameTest ($measured.Pacing.MedianFrameTimeMs -eq 20.0 -and $measured.Pacing.P95AdjacentFrameChangeMs -eq 20.0 -and
        $measured.Pacing.RelativeHitchCount -eq 1 -and $null -eq $measured.Pacing.DroppedPercent) 'Adjacent changes and relative hitches must use the original frame sequence.'
    $display = Measure-PCFixerFrameCsv -Path $mixedPath -Metric Displayed -ProcessId 100
    Assert-FrameTest ($display.FrameIntervals -eq 2 -and $display.MissingDisplayIntervals -eq 2 -and $display.MeanFrameTimeMs -eq 30.0) 'Displayed samples must ignore unavailable intervals and skip the first boundary interval.'

    $cpuPath = Join-Path $fixtureRoot 'cpu.csv'
    [IO.File]::WriteAllLines($cpuPath, [string[]]@('Application,ProcessID,SwapChainAddress,FrameTime,DisplayedTime', 'Game.exe,1,0x1,10,16', 'Game.exe,1,0x1,20,NA', 'Game.exe,1,0x1,30,24'))
    $cpu = Measure-PCFixerFrameCsv -Path $cpuPath -Metric CpuFrame
    $cpuDisplayed = Measure-PCFixerFrameCsv -Path $cpuPath -Metric Displayed
    Assert-FrameTest ($cpu.MeanFrameTimeMs -eq 20.0 -and $cpu.FrameIntervals -eq 3 -and $cpu.MetricColumn -eq 'FrameTime') 'CPU frame times must retain an independent metric identity.'
    Assert-FrameTest ($cpuDisplayed.MeanFrameTimeMs -eq 20.0 -and $cpuDisplayed.FrameIntervals -eq 2) 'DisplayedTime per-frame duration must retain the first valid sample.'

    $oldInputPath = Join-Path $fixtureRoot 'old-input.csv'
    $newInputPath = Join-Path $fixtureRoot 'new-input.csv'
    $inputHeader = 'Application,ProcessID,SwapChainAddress,TimeInMs,MsBetweenPresents,MsClickToPhotonLatency,MsPCLatency,MsUntilRenderComplete,Dropped'
    $oldInputRows = @($inputHeader) + @(0..25 | ForEach-Object { 'Game.exe,1,0x1,{0},10,20,4,4,0' -f ($_ * 10) })
    $newInputRows = @($inputHeader) + @(0..25 | ForEach-Object { 'Game.exe,2,0x2,{0},9,18,2,7,{1}' -f ($_ * 9), ($_ % 2) })
    [IO.File]::WriteAllLines($oldInputPath, [string[]]$oldInputRows)
    [IO.File]::WriteAllLines($newInputPath, [string[]]$newInputRows)
    $oldInput = Measure-PCFixerFrameCsv -Path $oldInputPath
    $newInput = Measure-PCFixerFrameCsv -Path $newInputPath
    Assert-FrameTest ($oldInput.InputLatency.ClickToPhoton.SampleCount -eq 26 -and $oldInput.InputLatency.ClickToPhoton.P95Ms -eq 20 -and $null -eq $oldInput.InputLatency.AllInputToPhoton) 'Only a directly captured compatible input-to-photon column may produce a latency summary.'

    $brokenPath = Join-Path $fixtureRoot 'discontinuous.csv'
    [IO.File]::WriteAllLines($brokenPath, [string[]]@('Application,ProcessID,SwapChainAddress,TimeInMs,MsBetweenPresents', 'Game.exe,1,0x1,200,0', 'Game.exe,1,0x1,250,10', 'Game.exe,1,0x1,260,10'))
    Assert-FrameTestThrows { Measure-PCFixerFrameCsv -Path $brokenPath } 'damgalar'
    [IO.File]::WriteAllLines($brokenPath, [string[]]@('Application,ProcessID,SwapChainAddress,PresentedFrameTimeMs,presentedframetimems', 'Game.exe,1,0x1,20,30'))
    Assert-FrameTestThrows { Measure-PCFixerFrameCsv -Path $brokenPath } 'yinelen'
    [IO.File]::WriteAllLines($brokenPath, [string[]]@('Application,ProcessID,SwapChainAddress,PresentedFrameTimeMs', 'Game.exe,1,0x1,20', 'Game.exe,1,0x1,Infinity'))
    Assert-FrameTestThrows { Measure-PCFixerFrameCsv -Path $brokenPath } 'geçersiz'
    [IO.File]::WriteAllLines($brokenPath, [string[]]@('Application,ProcessID,SwapChainAddress,PresentedFrameTimeMs', 'Game.exe,1,0x1,20', 'Game.exe,1,0x1,-10'))
    Assert-FrameTestThrows { Measure-PCFixerFrameCsv -Path $brokenPath } 'geçersiz'
    [IO.File]::WriteAllLines($brokenPath, [string[]]@('Application,ProcessID,SwapChainAddress,PresentedFrameTimeMs', 'Game.exe,1,,20', 'Game.exe,1,0x1,-10'))
    Assert-FrameTestThrows { Measure-PCFixerFrameCsv -Path $brokenPath } 'SwapChainAddress'

    $beforePaths = @(New-FrameRunFixture before1 10.20; New-FrameRunFixture before2 10.24; New-FrameRunFixture before3 10.22)
    $afterPaths = @(New-FrameRunFixture after1 9.72; New-FrameRunFixture after2 9.74; New-FrameRunFixture after3 9.76)
    $context = @{ Scenario = 'Replay'; GraphicsSettings = '1080p High'; Hardware = 'Test PC'; Driver = 'Test Driver'; WindowsBuild = '22631'; GameVersion = '1.0'; CaptureTool = 'Test fixture 1.0'; BenchmarkDurationSeconds = 30 }
    $inputComparison = Compare-PCFixerFrameMeasurements -Before @($oldInput) -After @($newInput) -BeforeContext $context -AfterContext $context
    Assert-FrameTest ($inputComparison.InputLatency.ClickToPhoton.DeltaP95Ms -eq -2 -and $null -eq $inputComparison.InputLatency.AllInputToPhoton) 'Matched direct input-to-photon samples should compare independently from frame rates.'
    Assert-FrameTest ($inputComparison.RenderLatency.PresentToRenderComplete.DeltaP95Ms -eq 3 -and $newInput.Pacing.DroppedPercent -eq 50) 'Render completion latency and dropped presentations must retain their native units.'
    $compared = Compare-PCFixerFrameCsv -BeforePath $beforePaths -AfterPath $afterPaths -BeforeContext $context -AfterContext $context
    Assert-FrameTest ($compared.EvidencePassed -and $compared.Before.RunCount -eq 3 -and $compared.After.RunCount -eq 3) 'Consistent repeated improvement should pass the evidence gate.'
    foreach ($run in $compared.BeforeRuns) { $run.InputLatency.ClickToPhoton = $oldInput.InputLatency.ClickToPhoton }
    foreach ($run in $compared.AfterRuns) {
        $run.InputLatency.ClickToPhoton = [pscustomobject]@{ SourceColumn=$oldInput.InputLatency.ClickToPhoton.SourceColumn; SampleCount=25; MedianMs=40; P95Ms=45 }
    }
    $latencyRegression = Compare-PCFixerFrameMeasurements -Before $compared.BeforeRuns -After $compared.AfterRuns -BeforeContext $context -AfterContext $context
    Assert-FrameTest (-not $latencyRegression.EvidencePassed -and $latencyRegression.MeasuredLatencyRegressions -contains 'ClickToPhoton') 'Reliable latency regression must block statistical FPS approval.'
    foreach ($run in (@($compared.BeforeRuns) + @($compared.AfterRuns))) { $run.InputLatency.ClickToPhoton = $null }
    foreach ($run in $compared.BeforeRuns) { $run.RenderLatency = $oldInput.RenderLatency }
    foreach ($run in $compared.AfterRuns) { $run.RenderLatency = $newInput.RenderLatency }
    $renderRegression = Compare-PCFixerFrameMeasurements -Before $compared.BeforeRuns -After $compared.AfterRuns -BeforeContext $context -AfterContext $context
    Assert-FrameTest (-not $renderRegression.EvidencePassed -and $renderRegression.MeasuredLatencyRegressions -contains 'PresentToRenderComplete') 'Render latency regression must block an FPS gain.'
    foreach ($run in (@($compared.BeforeRuns) + @($compared.AfterRuns))) { $run.RenderLatency.PresentToRenderComplete = $null }
    foreach ($run in $compared.BeforeRuns) { $run.Pacing.DroppedPercent = 0 }
    foreach ($run in $compared.AfterRuns) { $run.Pacing.DroppedPercent = 2 }
    $pacingRegression = Compare-PCFixerFrameMeasurements -Before $compared.BeforeRuns -After $compared.AfterRuns -BeforeContext $context -AfterContext $context
    Assert-FrameTest (-not $pacingRegression.EvidencePassed -and ($pacingRegression.Pacing | Where-Object Metric -eq 'DroppedPercent').Regression) 'Dropped presentations must block an FPS gain independently of duration percentiles.'
    foreach ($run in (@($compared.BeforeRuns) + @($compared.AfterRuns))) { $run.Pacing.DroppedPercent = $null }
    Assert-FrameTest ([math]::Abs($compared.Before.MeanFrameTimeMs - 10.22) -lt 0.00001 -and $compared.Deltas.AverageFps -gt 0) 'Group metrics must report medians and signed deltas.'
    $single = Compare-PCFixerFrameMeasurements -Before @($compared.BeforeRuns[0]) -After @($compared.AfterRuns[0]) -BeforeContext $context -AfterContext $context
    Assert-FrameTest (-not $single.EvidencePassed -and $single.Deltas.AverageFps -gt 0) 'A single comparison can report observed change but must not pass the gate.'
    $shortContext = $context.Clone()
    $shortContext.BenchmarkDurationSeconds = 60
    $tooShort = Compare-PCFixerFrameMeasurements -Before $compared.BeforeRuns -After $compared.AfterRuns -BeforeContext $shortContext -AfterContext $shortContext
    Assert-FrameTest (-not $tooShort.EvidencePassed -and $tooShort.EvidenceReason -match '1000') 'Out-of-range capture durations must fail the gate.'
    $changed = $context.Clone()
    $changed.GraphicsSettings = '1080p Ultra'
    Assert-FrameTestThrows { Compare-PCFixerFrameMeasurements -Before $compared.BeforeRuns -After $compared.AfterRuns -BeforeContext $context -AfterContext $changed } 'GraphicsSettings'
    Assert-FrameTestThrows { Compare-PCFixerFrameMeasurements -Before $compared.BeforeRuns -After $compared.BeforeRuns -BeforeContext $context -AfterContext $context } 'tekrar'

    $lowerTail = Measure-PCFixerFrameCsv -Path (New-FrameRunFixture spikes 9.7 20 45)
    $tailRegression = Compare-PCFixerFrameMeasurements -Before $compared.BeforeRuns -After @($compared.AfterRuns[0], $compared.AfterRuns[1], $lowerTail) -BeforeContext $context -AfterContext $context
    Assert-FrameTest (-not $tailRegression.EvidencePassed -and $tailRegression.EvidenceReason -match 'tolerans') 'A faster average must not offset degraded tail latency.'

    & {
        function Get-CimInstance {
            [CmdletBinding()]
            param($ClassName, $Property, $Filter, $OperationTimeoutSec)
            switch ($ClassName) {
                Win32_PerfFormattedData_PerfOS_Processor { [pscustomobject]@{ PercentProcessorTime = 18 } }
                Win32_PerfFormattedData_PerfOS_Memory { [pscustomobject]@{ AvailableMBytes = 4096; CommittedBytes = 100MB; CommitLimit = 1GB; PagesInputPersec = 7 } }
                Win32_PerfFormattedData_PerfDisk_PhysicalDisk { throw 'Tested counter failure.' }
                Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine {
                    [pscustomobject]@{ Name = 'pid_100_luid_0x00000000_0x0000FFFF_phys_0_eng_0_engtype_3D'; UtilizationPercentage = 18 }
                    [pscustomobject]@{ Name = 'pid_200_luid_0x00000000_0x0000FFFF_phys_0_eng_0_engtype_3D'; UtilizationPercentage = 32 }
                    [pscustomobject]@{ Name = 'pid_100_luid_0x00000000_0x0000FFFF_phys_0_eng_1_engtype_Copy'; UtilizationPercentage = 40 }
                }
            }
        }
        $snapshot = Get-PCFixerSystemPerformance -Samples 2 -IntervalSeconds 1
        Assert-FrameTest ($snapshot.Samples.Count -eq 2 -and $snapshot.ObservationSeconds -ge 1.0) 'System snapshots must contain distinct timed observations.'
        Assert-FrameTest ($snapshot.Samples[0].CpuPercent -eq 18 -and $snapshot.Samples[0].AvailableRamMiB -eq 4096) 'Available counter data should survive unrelated counter failures.'
        Assert-FrameTest ($snapshot.Samples[0].PagesReadFromDiskPerSecond -eq 7 -and $snapshot.Samples[0].BusiestGpuEnginePercent -eq 50) 'Memory and GPU counters should reflect documented measurement meanings.'
        Assert-FrameTest ($null -eq $snapshot.Samples[0].DiskBytesPerSecond -and $snapshot.UnavailableCounters -contains 'Win32_PerfFormattedData_PerfDisk_PhysicalDisk') 'Unavailable counters must remain null and be listed.'
    }
    'Performance tests passed (CSV dialects, target isolation, metrics, continuity, matched context, repeated evidence and counter degradation).'
} finally {
    # The unique test directory is flat. Remove only files created by this fixture and then the empty directory.
    Get-ChildItem -LiteralPath $fixtureRoot -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }
    [IO.Directory]::Delete($fixtureRoot)
}
