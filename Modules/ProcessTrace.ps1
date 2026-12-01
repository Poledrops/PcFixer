function Get-PCFixerProcessIo {
    param([int]$ProcessId, [datetime]$StartUtc)

    try {
        $row = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ProcessId" -Property CreationDate,ReadTransferCount,WriteTransferCount -OperationTimeoutSec 3 -ErrorAction Stop
        if ($null -eq $row -or $row.CreationDate -isnot [datetime] -or
            [Math]::Abs(($row.CreationDate.ToUniversalTime() - $StartUtc).TotalMilliseconds) -gt 1) {
            return
        }
        [pscustomobject]@{
            ReadBytes = $(if ($null -ne $row.ReadTransferCount) { [decimal]$row.ReadTransferCount })
            WriteBytes = $(if ($null -ne $row.WriteTransferCount) { [decimal]$row.WriteTransferCount })
        }
    }
    catch { return }
}

function Get-PCFixerProcessGpu {
    param([int]$ProcessId)

    $result = [ordered]@{
        EngineState = 'Unavailable'
        BusiestEnginePercent = $null
        BusiestEngineType = $null
        MemoryState = 'Unavailable'
        LargestAdapterDedicatedBytes = $null
        LargestAdapterSharedBytes = $null
    }
    # LIKE narrows the provider query. The instance pattern then checks the exact process ID.
    $filter = "Name LIKE 'pid_${ProcessId}_%'"
    $adapter = "pid_${ProcessId}_luid_0x[0-9a-f]+_0x[0-9a-f]+_phys_[0-9]+"
    try {
        $rows = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -Filter $filter -Property Name,UtilizationPercentage -OperationTimeoutSec 3 -ErrorAction Stop)
        $matching = 0
        $valid = 0
        foreach ($row in $rows) {
            if ($row.Name -notmatch "\A${adapter}_eng_[0-9]+_engtype_([a-z0-9 _-]{1,40})\z") { continue }
            $kind = $Matches[1]
            $matching++
            if ($null -eq $row.UtilizationPercentage -or $row.UtilizationPercentage -lt 0 -or $row.UtilizationPercentage -gt 100) { continue }
            $valid++
            $usage = [double]($row.UtilizationPercentage)
            if ($null -eq $result.BusiestEnginePercent -or $usage -gt $result.BusiestEnginePercent) {
                $result.BusiestEnginePercent = $usage
                $result.BusiestEngineType = $kind
            }
        }
        $result.EngineState = if ($matching -eq 0) { 'NoInstance' }
            elseif ($valid -eq 0) { 'Unavailable' }
            elseif ($valid -lt $matching) { 'Partial' }
            else { 'Observed' }
    }
    catch { }

    try {
        $rows = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -Filter $filter -Property Name,DedicatedUsage,SharedUsage -OperationTimeoutSec 3 -ErrorAction Stop)
        $matching = 0
        $valid = 0
        foreach ($row in $rows) {
            if ($row.Name -notmatch "\A${adapter}\z") { continue }
            $matching++
            foreach ($pair in @(@('DedicatedUsage','LargestAdapterDedicatedBytes'), @('SharedUsage','LargestAdapterSharedBytes'))) {
                $raw = $row.($pair[0])
                if ($null -eq $raw -or $raw -lt 0) { continue }
                $valid++
                $value = [decimal]$raw
                if ($null -eq $result[$pair[1]] -or $value -gt $result[$pair[1]]) { $result[$pair[1]] = $value }
            }
        }
        $result.MemoryState = if ($matching -eq 0) { 'NoInstance' }
            elseif ($valid -eq 0) { 'Unavailable' }
            elseif ($valid -lt (2 * $matching)) { 'Partial' }
            else { 'Observed' }
    }
    catch { }
    [pscustomobject]$result
}

function Read-PCFixerProcessSample {
    param([Diagnostics.Process]$Process, [datetime]$StartUtc, [Diagnostics.Stopwatch]$Watch, [switch]$IncludeIo, [switch]$IncludeGpu)

    $Process.Refresh()
    if ($Process.HasExited -or $Process.StartTime.ToUniversalTime() -ne $StartUtc) { return }
    $cpuTimestamp = $Watch.Elapsed.TotalMilliseconds
    $cpu = $Process.TotalProcessorTime.TotalMilliseconds
    $workingSet = $Process.WorkingSet64
    $privateBytes = $Process.PrivateMemorySize64
    $handles = $null
    try { $handles = $Process.HandleCount } catch { }

    $io = $null
    $ioTimestamp = $null
    if ($IncludeIo) {
        $queryStart = $Watch.Elapsed.TotalMilliseconds
        $io = Get-PCFixerProcessIo -ProcessId $Process.Id -StartUtc $StartUtc
        if ($null -ne $io) { $ioTimestamp = ($queryStart + $Watch.Elapsed.TotalMilliseconds) / 2.0 }
    }
    $gpu = $null
    $gpuTimestamp = $null
    if ($IncludeGpu) {
        $gpu = Get-PCFixerProcessGpu -ProcessId $Process.Id
        $gpuTimestamp = $Watch.Elapsed.TotalMilliseconds
    }
    $Process.Refresh()
    if ($Process.HasExited -or $Process.StartTime.ToUniversalTime() -ne $StartUtc) { return }

    [pscustomobject]@{
        ElapsedMilliseconds = $cpuTimestamp
        CpuMilliseconds = $cpu
        WorkingSetBytes = $workingSet
        PrivateBytes = $privateBytes
        Handles = $handles
        IoTimestampMilliseconds = $ioTimestamp
        ReadBytes = $(if ($null -ne $io) { $io.ReadBytes })
        WriteBytes = $(if ($null -ne $io) { $io.WriteBytes })
        GpuReadCompletedMilliseconds = $gpuTimestamp
        Gpu = $gpu
    }
}

function Get-PCFixerProcessIntervals {
    param([AllowEmptyCollection()][object[]]$Samples)

    for ($index = 1; $index -lt $Samples.Count; $index++) {
        $before = $Samples[$index - 1]
        $after = $Samples[$index]
        $length = $after.ElapsedMilliseconds - $before.ElapsedMilliseconds
        if ($length -le 0) { continue }
        $cpu = $after.CpuMilliseconds - $before.CpuMilliseconds
        $ioLength = $null
        $read = $null
        $write = $null
        if ($null -ne $before.IoTimestampMilliseconds -and $null -ne $after.IoTimestampMilliseconds -and
            $after.IoTimestampMilliseconds -gt $before.IoTimestampMilliseconds) {
            $ioLength = $after.IoTimestampMilliseconds - $before.IoTimestampMilliseconds
            if ($null -ne $before.ReadBytes -and $null -ne $after.ReadBytes -and $after.ReadBytes -ge $before.ReadBytes) {
                $read = $after.ReadBytes - $before.ReadBytes
            }
            if ($null -ne $before.WriteBytes -and $null -ne $after.WriteBytes -and $after.WriteBytes -ge $before.WriteBytes) {
                $write = $after.WriteBytes - $before.WriteBytes
            }
        }
        [pscustomobject]@{
            FromMilliseconds = $before.ElapsedMilliseconds
            ToMilliseconds = $after.ElapsedMilliseconds
            IntervalMilliseconds = $length
            CpuMilliseconds = $(if ($cpu -ge 0) { $cpu })
            CpuCoreEquivalents = $(if ($cpu -ge 0) { $cpu / $length })
            IoIntervalMilliseconds = $ioLength
            ReadBytes = $read
            WriteBytes = $write
            ReadBytesPerSecond = $(if ($null -ne $read) { 1000.0 * [double]$read / $ioLength })
            WriteBytesPerSecond = $(if ($null -ne $write) { 1000.0 * [double]$write / $ioLength })
        }
    }
}

function Get-PCFixerProcessTrace {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateRange(1,[int]::MaxValue)][int]$ProcessId,
        [ValidateRange(5,300)][int]$DurationSeconds = 15,
        [ValidateRange(500,5000)][int]$SampleMilliseconds = 1000,
        [switch]$IncludeIo,
        [switch]$IncludeGpu,
        [scriptblock]$Progress
    )

    if (($IncludeIo -or $IncludeGpu) -and $SampleMilliseconds -lt 1000) {
        throw 'G/Ç ve GPU sayaçları için örnek aralığı en az 1000 ms olmalıdır.'
    }
    $planMilliseconds = 1000 * $DurationSeconds
    $requestedSamples = 1 + [int][Math]::Ceiling($planMilliseconds / [double]$SampleMilliseconds)
    $samples = [Collections.Generic.List[object]]::new()
    $process = $null
    try {
        try {
            $process = [Diagnostics.Process]::GetProcessById($ProcessId)
            $start = $process.StartTime.ToUniversalTime()
            $name = [regex]::Replace($process.ProcessName, '[\p{Cc}\p{Cf}]', '')
        }
        catch { throw 'Süreç bulunamadı veya başlangıç kimliğine erişilemiyor.' }

        $startedAtUtc = [datetime]::UtcNow
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $scheduled = 0.0
        $status = 'Complete'
        while ($true) {
            $delay = $scheduled - $watch.Elapsed.TotalMilliseconds
            if ($delay -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($delay)) }
            try { $sample = Read-PCFixerProcessSample -Process $process -StartUtc $start -Watch $watch -IncludeIo:$IncludeIo -IncludeGpu:$IncludeGpu }
            catch { $sample = $null }
            if ($null -eq $sample) {
                $status = if ($samples.Count -eq 0) { 'Unavailable' } else { 'ProcessUnavailable' }
                break
            }
            $samples.Add($sample)
            $elapsed = $watch.Elapsed.TotalMilliseconds
            if ($Progress) {
                $null = & $Progress ([int][Math]::Min(100, [Math]::Floor(100.0 * $elapsed / $planMilliseconds))) 'Süreç sayaçları örnekleniyor.'
            }
            if ($scheduled -ge $planMilliseconds) { break }
            $nextSlot = ([Math]::Floor($elapsed / $SampleMilliseconds) + 1) * $SampleMilliseconds
            $scheduled = [Math]::Min($planMilliseconds, $nextSlot)
        }
        $watch.Stop()
    }
    finally {
        if ($null -ne $process) { $process.Dispose() }
    }

    $intervals = @(Get-PCFixerProcessIntervals -Samples ($samples.ToArray()))
    $cpuIntervals = @($intervals | Where-Object { $null -ne $_.CpuCoreEquivalents })
    $readIntervals = @($intervals | Where-Object { $null -ne $_.ReadBytes })
    $writeIntervals = @($intervals | Where-Object { $null -ne $_.WriteBytes })
    $meanCores = $null
    if ($cpuIntervals.Count -gt 0) {
        $meanCores = ($cpuIntervals | Measure-Object CpuMilliseconds -Sum).Sum /
            ($cpuIntervals | Measure-Object IntervalMilliseconds -Sum).Sum
    }
    $readStatus = if (-not $IncludeIo) { 'NotRequested' } elseif ($readIntervals.Count -eq 0) { 'Unavailable' }
        elseif ($readIntervals.Count -ne $intervals.Count) { 'Partial' } else { 'Observed' }
    $writeStatus = if (-not $IncludeIo) { 'NotRequested' } elseif ($writeIntervals.Count -eq 0) { 'Unavailable' }
        elseif ($writeIntervals.Count -ne $intervals.Count) { 'Partial' } else { 'Observed' }
    $sampleCoverage = if ($samples.Count -eq $requestedSamples) { 'AllPlannedSamples' } elseif ($samples.Count -gt 0) { 'Partial' } else { 'Unavailable' }
    $gpuSamples = @($samples | ForEach-Object { if ($null -ne $_.Gpu) { $_.Gpu } })
    $gpuEngines = @($gpuSamples | Where-Object { $null -ne $_.BusiestEnginePercent })
    $gpuDedicated = @($gpuSamples | Where-Object { $null -ne $_.LargestAdapterDedicatedBytes })
    $gpuShared = @($gpuSamples | Where-Object { $null -ne $_.LargestAdapterSharedBytes })

    [pscustomobject]@{
        Process = $name
        ProcessId = $ProcessId
        ProcessStartUtc = $start.ToString('o')
        CaptureStartUtc = $startedAtUtc.ToString('o')
        RequestedSeconds = $DurationSeconds
        ElapsedSeconds = $watch.Elapsed.TotalSeconds
        SampleMilliseconds = $SampleMilliseconds
        RequestedSamples = $requestedSamples
        CollectedSamples = $samples.Count
        SampleCoverage = $sampleCoverage
        Status = $status
        ReadIoStatus = $readStatus
        WriteIoStatus = $writeStatus
        GpuRequested = $IncludeGpu.IsPresent
        GpuEngineStates = @($gpuSamples | Select-Object -ExpandProperty EngineState -Unique)
        GpuMemoryStates = @($gpuSamples | Select-Object -ExpandProperty MemoryState -Unique)
        Summary = [pscustomobject]@{
            MeanCpuCoreEquivalents = $meanCores
            PeakObservedCpuCoreEquivalents = $(if ($cpuIntervals.Count) { ($cpuIntervals | Measure-Object CpuCoreEquivalents -Maximum).Maximum })
            ValidCpuIntervals = $cpuIntervals.Count
            PeakObservedWorkingSetBytes = $(if ($samples.Count) { ($samples | Measure-Object WorkingSetBytes -Maximum).Maximum })
            PeakObservedPrivateBytes = $(if ($samples.Count) { ($samples | Measure-Object PrivateBytes -Maximum).Maximum })
            PrivateBytesChange = $(if ($samples.Count -gt 1) { $samples[$samples.Count - 1].PrivateBytes - $samples[0].PrivateBytes })
            ValidReadIoIntervals = $readIntervals.Count
            ValidWriteIoIntervals = $writeIntervals.Count
            ValidGpuEngineSamples = $gpuEngines.Count
            PeakObservedGpuEnginePercent = $(if ($gpuEngines.Count) { ($gpuEngines | Measure-Object BusiestEnginePercent -Maximum).Maximum })
            PeakObservedAdapterDedicatedGpuBytes = $(if ($gpuDedicated.Count) { ($gpuDedicated | Measure-Object LargestAdapterDedicatedBytes -Maximum).Maximum })
            PeakObservedAdapterSharedGpuBytes = $(if ($gpuShared.Count) { ($gpuShared | Measure-Object LargestAdapterSharedBytes -Maximum).Maximum })
        }
        Samples = $samples.ToArray()
        Intervals = $intervals
    }
}
