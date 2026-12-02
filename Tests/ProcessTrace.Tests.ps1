#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\ProcessTrace.ps1')
. (Join-Path $PSScriptRoot '..\Modules\PowerTrial.ps1')

function Assert-TraceTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$raw = @(
    [pscustomobject]@{ ElapsedMilliseconds=0; CpuMilliseconds=100; IoTimestampMilliseconds=20; ReadBytes=[decimal]9007199254740995; WriteBytes=[decimal]10 }
    [pscustomobject]@{ ElapsedMilliseconds=1000; CpuMilliseconds=1600; IoTimestampMilliseconds=1270; ReadBytes=[decimal]9007199254741120; WriteBytes=[decimal]9 }
    [pscustomobject]@{ ElapsedMilliseconds=2000; CpuMilliseconds=2600; IoTimestampMilliseconds=$null; ReadBytes=$null; WriteBytes=$null }
)
$intervals = @(Get-PCFixerProcessIntervals -Samples $raw)
Assert-TraceTest ($intervals.Count -eq 2 -and $intervals[0].CpuCoreEquivalents -eq 1.5) 'CPU work should use real elapsed span.'
Assert-TraceTest ($intervals[0].ReadBytes -eq 125 -and $intervals[0].ReadBytesPerSecond -eq 100) 'I/O should use the I/O timestamp and preserve wide differences.'
Assert-TraceTest ($null -eq $intervals[0].WriteBytes -and $null -eq $intervals[1].ReadBytes) 'Missing/reset counters must not look like zero.'

$trace = Get-PCFixerProcessTrace -ProcessId $PID -DurationSeconds 5 -SampleMilliseconds 1000
Assert-TraceTest ($trace.Status -eq 'Complete' -and $trace.CollectedSamples -ge 2 -and $trace.ElapsedSeconds -ge 5) 'Real PowerShell process was not sampled over time.'
Assert-TraceTest ($trace.ProcessId -eq $PID -and $trace.Summary.PeakObservedPrivateBytes -gt 0 -and $trace.ReadIoStatus -eq 'NotRequested') 'Live process counters are invalid.'

$script:gpuFixture = 'Mixed'
function Get-CimInstance {
    [CmdletBinding()]
    param([string]$ClassName, [string]$Filter, [string[]]$Property, [int]$OperationTimeoutSec)
    if ($script:gpuFixture -eq 'Unavailable') { throw 'Provider inaccessible.' }
    if ($script:gpuFixture -eq 'Empty') { return }
    if ($ClassName -like '*GPUEngine') {
        [pscustomobject]@{ Name = 'pid_42_luid_0x0_0x2_phys_0_eng_1_engtype_3D'; UtilizationPercentage = 43 }
        [pscustomobject]@{ Name = 'pid_42_luid_0x0_0x3_phys_1_eng_2_engtype_Copy'; UtilizationPercentage = 61 }
        [pscustomobject]@{ Name = 'pid_42_luid_0x0_0x3_phys_1_eng_3_engtype_Compute'; UtilizationPercentage = 101 }
        [pscustomobject]@{ Name = 'pid_420_luid_0x0_0x3_phys_1_eng_0_engtype_3D'; UtilizationPercentage = 99 }
        return
    }
    [pscustomobject]@{ Name = 'pid_42_luid_0x0_0x2_phys_0'; DedicatedUsage = 100; SharedUsage = 0 }
    [pscustomobject]@{ Name = 'pid_42_luid_0x0_0x3_phys_1'; DedicatedUsage = 75; SharedUsage = $null }
    [pscustomobject]@{ Name = 'pid_420_luid_0x0_0x3_phys_1'; DedicatedUsage = 700; SharedUsage = 1 }
}
$gpu = Get-PCFixerProcessGpu 42
Assert-TraceTest ($gpu.EngineState -eq 'Partial' -and $gpu.BusiestEnginePercent -eq 61 -and $gpu.BusiestEngineType -eq 'Copy') 'Per-process GPU engines must remain isolated and must not be summed.'
Assert-TraceTest ($gpu.MemoryState -eq 'Partial' -and $gpu.LargestAdapterDedicatedBytes -eq 100 -and $gpu.LargestAdapterSharedBytes -eq 0) 'GPU memory must preserve a real zero without summing adapters.'
$script:gpuFixture = 'Empty'
$gpu = Get-PCFixerProcessGpu 42
Assert-TraceTest ($gpu.EngineState -eq 'NoInstance' -and $null -eq $gpu.BusiestEnginePercent) 'No GPU instance must not be reported as zero.'
$script:gpuFixture = 'Unavailable'
$gpu = Get-PCFixerProcessGpu 42
Assert-TraceTest ($gpu.EngineState -eq 'Unavailable' -and $gpu.MemoryState -eq 'Unavailable') 'An inaccessible provider must be identified.'

$start = [datetime]::UtcNow.AddMinutes(-3)
$captures = @(0..2 | ForEach-Object {
    [pscustomobject]@{ CreatedUtc = $start.AddSeconds(1 + 31 * $_); LastWriteUtc = $start.AddSeconds(31 + 31 * $_); DurationSeconds = 30 }
})
Assert-TraceTest (Test-PCFixerPowerTrialTimeline $captures $start $start.AddSeconds(96) 96) 'Three consecutive completed captures must be eligible.'
Assert-TraceTest (-not (Test-PCFixerPowerTrialTimeline $captures $start $start.AddSeconds(96) 60)) 'Parsing later must not extend pre-acceptance observation time.'
$captures[2].LastWriteUtc = $captures[1].LastWriteUtc.AddSeconds(5)
Assert-TraceTest (-not (Test-PCFixerPowerTrialTimeline $captures $start $start.AddSeconds(96) 96)) 'Overlapping capture endings must not pass.'

$windows = @(2,0,1 | ForEach-Object {
    [pscustomobject]@{ TimestampColumn = 'TimeInQPC'; FirstPresentQpc = 100 + 40 * $_; LastPresentQpc = 130 + 40 * $_ }
})
Assert-TraceTest (Test-PCFixerPowerTrialQpcWindow $windows 100 210) 'Manifest order may differ from chronological order.'
Assert-TraceTest (-not (Test-PCFixerPowerTrialQpcWindow $windows 101 210)) 'Frames recorded before the change must be refused.'
Assert-TraceTest (-not (Test-PCFixerPowerTrialQpcWindow $windows 100 209)) 'Frames recorded after acceptance must be refused.'
$windows[2].FirstPresentQpc = 129
Assert-TraceTest (-not (Test-PCFixerPowerTrialQpcWindow $windows 100 210)) 'Different files cannot count twice when their present windows overlap.'

Write-Host 'Process and power evidence timing tests passed.'
