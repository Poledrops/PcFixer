function Get-PCFixerCounterQpc {
    param($Counter, [long]$ReadEndQpc)

    if (-not $Counter -or $Counter.Frequency_PerfTime -ne [Diagnostics.Stopwatch]::Frequency -or
        $Counter.Timestamp_PerfTime -le 0 -or $Counter.Timestamp_PerfTime -gt $ReadEndQpc) { return }
    [long]$Counter.Timestamp_PerfTime
}

function Measure-PCFixerRawUsageWindow {
    param($Reading, $Previous, [switch]$IdleCounter)

    if (-not $Previous -or $Reading.Qpc -le $Previous.Qpc) { return }
    $wallTicks = [decimal]$Reading.SystemTime - [decimal]$Previous.SystemTime
    $busyTicks = [decimal]$Reading.Raw - [decimal]$Previous.Raw
    $elapsedTicks = ($Reading.Qpc - $Previous.Qpc) * (10000000.0 / [Diagnostics.Stopwatch]::Frequency)
    if ($wallTicks -le 0 -or $busyTicks -lt 0 -or $busyTicks -gt $wallTicks -or
        [Math]::Abs([double]$wallTicks - $elapsedTicks) -gt [Math]::Max(100000, $elapsedTicks * 0.01)) { return }
    $fraction = $busyTicks / $wallTicks
    if ($IdleCounter) { $fraction = 1 - $fraction }
    [pscustomobject]@{ Value = [double](100 * $fraction); StartQpc = $Previous.Qpc; EndQpc = $Reading.Qpc }
}

function Get-PCFixerStutterCounters {
    param([int]$TargetProcessId, [hashtable]$Previous, [Collections.Generic.HashSet[string]]$Unavailable)

    $clockFields = @('Timestamp_PerfTime','Frequency_PerfTime')
    $systemFields = @('Timestamp_Sys100NS','Frequency_Sys100NS')
    $cpu = @(Get-PCFixerCounterData 'Win32_PerfRawData_PerfOS_Processor' (@('Name','PercentProcessorTime') + $clockFields + $systemFields) -Unavailable $Unavailable)
    $readEnd = [Diagnostics.Stopwatch]::GetTimestamp()
    $anchor = $null
    $cpuHistory = @{}
    $cpuPeak = $null
    foreach ($row in $cpu) {
        $qpc = Get-PCFixerCounterQpc $row $readEnd
        if (-not $qpc -or $row.Frequency_Sys100NS -ne 10000000 -or $row.Timestamp_Sys100NS -le 0) { continue }
        if (-not $anchor) { $anchor = [pscustomobject]@{ Qpc = $qpc; SystemTime = $row.Timestamp_Sys100NS } }
        if ($row.Name -notmatch '\A\d+(,\d+)?\z' -or $null -eq $row.PercentProcessorTime) { continue }
        $reading = [pscustomobject]@{ Qpc = $qpc; SystemTime = $row.Timestamp_Sys100NS; Raw = $row.PercentProcessorTime }
        $cpuHistory[$row.Name] = $reading
        $window = if ($Previous['CPU']) { Measure-PCFixerRawUsageWindow $reading $Previous['CPU'][$row.Name] -IdleCounter }
        if ($window -and (-not $cpuPeak -or $window.Value -gt $cpuPeak.Value)) { $cpuPeak = $window }
    }
    $Previous['CPU'] = $cpuHistory

    $memory = Get-PCFixerCounterData 'Win32_PerfRawData_PerfOS_Memory' (@('AvailableMBytes') + $clockFields) -Unavailable $Unavailable
    $memoryQpc = Get-PCFixerCounterQpc $memory ([Diagnostics.Stopwatch]::GetTimestamp())
    $ram = if ($memoryQpc -and $null -ne $memory.AvailableMBytes) {
        [pscustomobject]@{ Value = $memory.AvailableMBytes; StartQpc = $memoryQpc; EndQpc = $memoryQpc }
    }

    $disk = Get-PCFixerCounterData 'Win32_PerfRawData_PerfDisk_PhysicalDisk' (@('Name','CurrentDiskQueueLength','DiskBytesPersec') + $clockFields + $systemFields) "Name='_Total'" $Unavailable
    $diskQpc = Get-PCFixerCounterQpc $disk ([Diagnostics.Stopwatch]::GetTimestamp())
    $queue = if ($diskQpc -and $null -ne $disk.CurrentDiskQueueLength) {
        [pscustomobject]@{ Value = $disk.CurrentDiskQueueLength; StartQpc = $diskQpc; EndQpc = $diskQpc }
    }
    $diskBytes = $null
    if ($diskQpc -and $null -ne $disk.DiskBytesPersec) {
        $old = $Previous['Disk']
        if ($old -and $diskQpc -gt $old.Qpc -and $disk.DiskBytesPersec -ge $old.Raw) {
            $seconds = ($diskQpc - $old.Qpc) / [double][Diagnostics.Stopwatch]::Frequency
            $bytes = [decimal]$disk.DiskBytesPersec - [decimal]$old.Raw
            $diskBytes = [pscustomobject]@{ Value = [double]$bytes / $seconds / 1MB; StartQpc = $old.Qpc; EndQpc = $diskQpc }
        }
        $Previous['Disk'] = [pscustomobject]@{ Qpc = $diskQpc; Raw = $disk.DiskBytesPersec }
    }
    else { $Previous['Disk'] = $null }
    if (-not $anchor -and $diskQpc -and $disk.Frequency_Sys100NS -eq 10000000 -and $disk.Timestamp_Sys100NS -gt 0) {
        $anchor = [pscustomobject]@{ Qpc = $diskQpc; SystemTime = $disk.Timestamp_Sys100NS }
    }

    $gpuPeak = $null
    if ($TargetProcessId -and $anchor) {
        $gpuHistory = @{}
        $prefix = 'pid_{0}_' -f $TargetProcessId
        $gpuStart = [Diagnostics.Stopwatch]::GetTimestamp()
        $gpuRows = @(Get-PCFixerCounterData 'Win32_PerfRawData_GPUPerformanceCounters_GPUEngine' (@('Name','UtilizationPercentage') + $systemFields) -Filter "Name LIKE '${prefix}%'" -Unavailable $Unavailable)
        $gpuEnd = [Diagnostics.Stopwatch]::GetTimestamp()
        $qpcPerSystemTick = [Diagnostics.Stopwatch]::Frequency / 10000000.0
        $tolerance = [Diagnostics.Stopwatch]::Frequency / 100.0
        foreach ($row in $gpuRows) {
            if (-not $row.Name.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or
                $row.Frequency_Sys100NS -ne 10000000 -or $row.Timestamp_Sys100NS -le 0 -or $null -eq $row.UtilizationPercentage) { continue }
            # This provider can omit QPC. Estimate it from the paired clocks in the CPU or disk snapshot.
            $delta = [decimal]$row.Timestamp_Sys100NS - [decimal]$anchor.SystemTime
            $qpc = [long]($anchor.Qpc + [double]$delta * $qpcPerSystemTick)
            if ($qpc -lt $gpuStart - $tolerance -or $qpc -gt $gpuEnd + $tolerance) { continue }
            $reading = [pscustomobject]@{ Qpc = $qpc; SystemTime = $row.Timestamp_Sys100NS; Raw = $row.UtilizationPercentage }
            $gpuHistory[$row.Name] = $reading
            $window = if ($Previous['GPU']) { Measure-PCFixerRawUsageWindow $reading $Previous['GPU'][$row.Name] }
            if ($window -and (-not $gpuPeak -or $window.Value -gt $gpuPeak.Value)) { $gpuPeak = $window }
        }
        $Previous['GPU'] = $gpuHistory
    }
    else { $Previous['GPU'] = $null }

    [pscustomobject]@{
        CpuPeakPercent = $cpuPeak
        GameGpuPercent = $gpuPeak
        AvailableRamMiB = $ram
        DiskQueueLength = $queue
        DiskMiBPerSecond = $diskBytes
    }
}
