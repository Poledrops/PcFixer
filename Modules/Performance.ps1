function Get-PCFixerCounterData {
    param(
        [Parameter(Mandatory)][string]$Class,
        [Parameter(Mandatory)][string[]]$Property,
        [string]$Filter,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$Unavailable
    )

    $arguments = @{ ClassName = $Class; Property = $Property; OperationTimeoutSec = 3; ErrorAction = 'Stop' }
    if ($Filter) { $arguments.Filter = $Filter }
    try {
        $results = @(Get-CimInstance @arguments)
        if ($results.Count -eq 0) { [void]$Unavailable.Add($Class) }
        $results
    } catch {
        [void]$Unavailable.Add($Class)
    }
}

function Get-PCFixerSystemPerformance {
    [CmdletBinding()]
    param(
        [ValidateRange(2, 15)][int]$Samples = 3,
        [ValidateRange(1, 10)][int]$IntervalSeconds = 1,
        [ValidateRange(5,300)][int]$DurationSeconds,
        [int]$TargetProcessId,
        [switch]$Gaming,
        [switch]$StutterCounters,
        [scriptblock]$StopRequested,
        [scriptblock]$Progress
    )

    $unavailable = [System.Collections.Generic.HashSet[string]]::new()
    $processorClass = 'Win32_PerfFormattedData_PerfOS_Processor'
    $memoryClass = 'Win32_PerfFormattedData_PerfOS_Memory'
    $diskClass = 'Win32_PerfFormattedData_PerfDisk_PhysicalDisk'
    $gpuClass = 'Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine'
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $previousRaw = @{}

    $startUtc = [datetime]::UtcNow
    $captured = @(for ($index = 0; $index -lt $(if ($DurationSeconds) { 300 } else { $Samples }); $index++) {
        if ($index -gt 0) {
            if ($DurationSeconds -and $index -ge $DurationSeconds) { break }
            Start-Sleep -Seconds $IntervalSeconds
        }
        if (($StopRequested -and (& $StopRequested)) -or ($DurationSeconds -and $timer.Elapsed.TotalSeconds -ge $DurationSeconds)) { break }
        $sampleStartQpc = [Diagnostics.Stopwatch]::GetTimestamp()
        $processor = Get-PCFixerCounterData $processorClass @('Name', 'PercentProcessorTime') "Name='_Total'" $unavailable
        $memory = Get-PCFixerCounterData $memoryClass @('AvailableMBytes', 'CommittedBytes', 'CommitLimit', 'PagesInputPersec') -Unavailable $unavailable
        $disk = Get-PCFixerCounterData $diskClass @('Name', 'DiskBytesPersec', 'CurrentDiskQueueLength') "Name='_Total'" $unavailable
        $gpu = @(Get-PCFixerCounterData $gpuClass @('Name', 'UtilizationPercentage') -Unavailable $unavailable)

        # Per-process instances sharing an adapter and engine represent work on the same engine.
        $engines = @{}
        foreach ($instance in $gpu) {
            if ($instance.Name -match '^pid_\d+_(luid_0x[0-9a-f]+_0x[0-9a-f]+_phys_\d+_eng_\d+)_engtype_.+$' -and
                $null -ne $instance.UtilizationPercentage) {
                $engine = $Matches[1]
                if (-not $engines.ContainsKey($engine)) { $engines[$engine] = 0.0 }
                $engines[$engine] += [double]$instance.UtilizationPercentage
            }
        }
        $gpuMaximum = $null
        if ($engines.Count -gt 0) {
            $gpuMaximum = ($engines.Values | Measure-Object -Maximum).Maximum
            # Counters with inconsistent sample windows can sum above 100. Leave that sample unavailable.
            if ($gpuMaximum -gt 100 -or $gpuMaximum -lt 0) { $gpuMaximum = $null }
        }

        $sample = [ordered]@{
            TimestampUtc = [datetime]::UtcNow
            ElapsedSeconds = $timer.Elapsed.TotalSeconds
            CpuPercent = $(if ($processor) { $processor.PercentProcessorTime })
            AvailableRamMiB = $(if ($memory) { $memory.AvailableMBytes })
            CommittedBytes = $(if ($memory) { $memory.CommittedBytes })
            CommitLimitBytes = $(if ($memory) { $memory.CommitLimit })
            PagesReadFromDiskPerSecond = $(if ($memory) { $memory.PagesInputPersec })
            DiskBytesPerSecond = $(if ($disk) { $disk.DiskBytesPersec })
            DiskQueueLength = $(if ($disk) { $disk.CurrentDiskQueueLength })
            BusiestGpuEnginePercent = $gpuMaximum
        }
        if ($Gaming) {
            $sample.Gaming = Get-PCFixerGamingCounterSample -Unavailable $unavailable -TargetProcessId $TargetProcessId
            if ($StutterCounters) { $sample.StutterCounters = Get-PCFixerStutterCounters -TargetProcessId $TargetProcessId -Previous $previousRaw -Unavailable $unavailable }
            if ($TargetProcessId -and $index % 5 -eq 0) { $sample.NvidiaThermal = @(Get-PCFixerNvidiaThermal) }
            $sample.StartQpc = $sampleStartQpc
            $sample.EndQpc = [Diagnostics.Stopwatch]::GetTimestamp()
        }
        $sample.CompletedUtc = [datetime]::UtcNow
        [pscustomobject]$sample
        if ($Progress -and $DurationSeconds) {
            $null = & $Progress ([int][Math]::Min(99, [Math]::Floor(100 * $timer.Elapsed.TotalSeconds / $DurationSeconds))) 'Oyun kaynakları ölçülüyor.'
        }
    })
    $timer.Stop()

    $topMemory = foreach ($process in Get-Process -ErrorAction SilentlyContinue) {
        try {
            if ($process.Id -gt 0 -and $process.PrivateMemorySize64 -gt 0) {
                [pscustomobject]@{
                    Name = $process.ProcessName
                    Id = $process.Id
                    PrivateMemoryMiB = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
                    WorkingSetMiB = [math]::Round($process.WorkingSet64 / 1MB, 1)
                }
            }
        } catch {
            # Protected or recently exited process. Keep the remaining observations.
        } finally {
            $process.Dispose()
        }
    }

    [pscustomobject]@{
        StartedUtc = $startUtc
        FinishedUtc = [datetime]::UtcNow
        Samples = @($captured)
        ObservationSeconds = $timer.Elapsed.TotalSeconds
        UnavailableCounters = @($unavailable | Sort-Object)
        TopMemoryProcesses = @($topMemory | Sort-Object PrivateMemoryMiB -Descending | Select-Object -First 10)
    }
}

function Resolve-PCFixerLocalDataFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('.csv','.json','.exe')][string]$Extension,
        [switch]$AllowRemovable,
        [switch]$AllowMissingLeaf
    )

    if ($Path -match '^[\\/]{2}' -or $Path -match '^[^:]+::[\\/]{2}') {
        throw 'Ölçüm dosyası yerel bir diskte olmalıdır.'
    }
    $provider = $null
    $drive = $null
    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem' -or $fullPath -notmatch '\A[A-Za-z]:\\[^:]+\z' -or
        [IO.Path]::GetExtension($fullPath) -ne $Extension) {
        throw "Yerel diskte $Extension uzantılı bir dosya seçin."
    }
    $disk = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($fullPath))
    if ($disk.DriveType -ne 'Fixed' -and (-not $AllowRemovable -or $disk.DriveType -ne 'Removable')) {
        throw 'Ölçüm dosyası desteklenen yerel bir diskte olmalıdır.'
    }
    $parents = [Collections.Generic.Stack[string]]::new()
    $entryPath = [IO.Path]::GetDirectoryName($fullPath)
    while ($entryPath) {
        $parents.Push($entryPath)
        $entryPath = [IO.Path]::GetDirectoryName($entryPath)
    }
    foreach ($parent in $parents) {
        $entry = Get-Item -LiteralPath $parent -Force -ErrorAction Stop
        if (-not $entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Yönlendirilmiş veya dizin olmayan ölçüm yolları desteklenmiyor.'
        }
    }
    try { $file = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] {
        if ($AllowMissingLeaf) { return $fullPath }
        throw
    }
    if ($file -isnot [IO.FileInfo] -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Ölçüm kaydı yönlendirmesiz bir dosya olmalıdır.'
    }
    $fullPath
}

function Resolve-PCFixerFrameCsvPath {
    param([Parameter(Mandatory)][string]$Path)
    Resolve-PCFixerLocalDataFile -Path $Path -Extension '.csv' -AllowRemovable
}

function Get-PCFixerFrameLatencySummary {
    param([string]$Column, [System.Collections.Generic.List[double]]$Samples)

    if ($Samples.Count -eq 0) { return }
    $values = $Samples.ToArray()
    [Array]::Sort($values)
    $count = $values.Length
    $lower = [int][math]::Floor(($count - 1) / 2)
    $upper = [int][math]::Ceiling(($count - 1) / 2)
    [pscustomobject]@{
        SourceColumn = $Column
        SampleCount = $count
        MedianMs = ($values[$lower] + $values[$upper]) / 2.0
        P95Ms = $values[[int][math]::Ceiling($count * 0.95) - 1]
    }
}

function ConvertTo-PCFixerSwapChain {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Address)

    if ($Address -notmatch '^0x[0-9a-f]{1,16}$') { throw 'Geçersiz SwapChainAddress. 0x ile başlayan onaltılık adres bekleniyor.' }
    '0x' + [Convert]::ToUInt64($Address.Substring(2), 16).ToString('x')
}

function Get-PCFixerFrameCsvCore {
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('Auto', 'PresentMon', 'Neutral')][string]$Format = 'Auto',
        [ValidateSet('Presented', 'Displayed', 'CpuFrame')][string]$Metric = 'Presented',
        [string]$Application,
        [int]$ProcessId,
        [string]$SwapChain,
        [switch]$ListTargets,
        [switch]$IncludeFrameClock
    )

    if ($SwapChain) { $SwapChain = ConvertTo-PCFixerSwapChain $SwapChain }
    $fullPath = Resolve-PCFixerFrameCsvPath $Path
    $stream = [IO.File]::Open($fullPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $parser = $null
    $sha256 = $null
    try {
        if ($stream.Length -lt 1 -or $stream.Length -gt 128MB) { throw 'CSV boş veya 128 MiB boyut sınırını aşıyor.' }
        if (-not $ListTargets) {
            $sha256 = [Security.Cryptography.SHA256]::Create()
            $fileHash = [BitConverter]::ToString($sha256.ComputeHash($stream)).Replace('-', '')
            $stream.Position = 0
        }
        Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
        $parser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new($stream, [Text.UTF8Encoding]::new($false, $true), $true, $true)
        $parser.SetDelimiters(',')
        $parser.HasFieldsEnclosedInQuotes = $true
        $parser.TrimWhiteSpace = $true

        $columns = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase)
        $headers = $parser.ReadFields()
        if ($null -eq $headers) { throw 'CSV üst bilgisi bulunamadı.' }
        for ($index = 0; $index -lt $headers.Count; $index++) {
            $name = $headers[$index]
            if ([string]::IsNullOrWhiteSpace($name) -or $columns.ContainsKey($name)) { throw 'CSV sütun adları boş veya yinelenmiş.' }
            $columns.Add($name, $index)
        }
        foreach ($name in @('Application', 'ProcessID', 'SwapChainAddress')) {
            if (-not $columns.ContainsKey($name)) { throw "Eksik CSV sütunu: $name" }
        }

        $neutral = [ordered]@{ Presented = 'PresentedFrameTimeMs'; Displayed = 'DisplayedFrameTimeMs'; CpuFrame = 'CpuFrameTimeMs' }
        $presentMon = [ordered]@{ Presented = @('MsBetweenPresents'); Displayed = @('MsBetweenDisplayChange', 'DisplayedTime'); CpuFrame = @('FrameTime', 'MsBetweenAppStart') }
        if ($Format -eq 'Auto') {
            $hasNeutral = @($neutral.Values | Where-Object { $columns.ContainsKey($_) }).Count -gt 0
            $hasPresentMon = @($presentMon.Values | ForEach-Object { $_ } | Where-Object { $columns.ContainsKey($_) }).Count -gt 0
            if ($hasNeutral -eq $hasPresentMon) { throw 'CSV biçimi belirsiz veya desteklenmiyor.' }
            $Format = if ($hasNeutral) { 'Neutral' } else { 'PresentMon' }
        }
        $metricColumn = $null
        if ($Format -eq 'Neutral' -and $columns.ContainsKey($neutral[$Metric])) { $metricColumn = $neutral[$Metric] }
        if ($Format -eq 'PresentMon') {
            $metricColumn = $presentMon[$Metric] | Where-Object { $columns.ContainsKey($_) } | Select-Object -First 1
        }
        if (-not $ListTargets -and -not $metricColumn) { throw "Seçilen FPS ölçümü bu CSV dosyasında yok: $Metric" }
        $latencyColumns = [ordered]@{}
        $latencySamples = @{}
        if (-not $ListTargets -and $Format -eq 'PresentMon') {
            $latencyOptions = [ordered]@{
                ClickToPhoton = @('MsClickToPhotonLatency', 'ClickToPhotonLatency')
                AllInputToPhoton = @('MsAllInputToPhotonLatency', 'AllInputToPhotonLatency')
                PcInputToDisplaySubmission = @('MsPCLatency')
                PresentToRenderComplete = @('MsUntilRenderComplete', 'MsRenderPresentLatency')
                PresentToDisplay = @('MsUntilDisplayed')
            }
            foreach ($name in $latencyOptions.Keys) {
                $column = $latencyOptions[$name] | Where-Object { $columns.ContainsKey($_) } | Select-Object -First 1
                if ($column) {
                    $latencyColumns[$name] = $column
                    $latencySamples[$name] = [System.Collections.Generic.List[double]]::new()
                }
            }
        }
        $timestampColumn = $null
        $timestampFactor = 1.0
        $isQpc = $false
        if (-not $ListTargets -and $Format -eq 'PresentMon' -and $Metric -eq 'Presented') {
            if ($columns.ContainsKey('TimeInSeconds')) {
                $timestampColumn = 'TimeInSeconds'
                $timestampFactor = 1000.0
            } elseif ($columns.ContainsKey('TimeInMs')) {
                $timestampColumn = 'TimeInMs'
            } elseif ($columns.ContainsKey('TimeInQPC')) {
                $timestampColumn = 'TimeInQPC'
                $timestampFactor = 1000.0 / [Diagnostics.Stopwatch]::Frequency
                $isQpc = $true
            }
        }

        $targets = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        $intervals = [System.Collections.Generic.List[double]]::new()
        $frameClock = if ($IncludeFrameClock -and $isQpc) { ,([Collections.Generic.List[long]]::new()) }
        $intervalChanges = [System.Collections.Generic.List[double]]::new()
        $dropFlags = 0
        $dropped = 0
        $over50Ms = 0
        $over100Ms = 0
        $rows = 0
        $selectedRows = 0
        $missing = 0
        $selection = $null
        $previousTimestamp = $null
        $firstTimestamp = $null
        $spikes = [Collections.Generic.List[object]]::new()
        $presentModes = @{}
        $weakestSpike = 0
        $continuityVerified = $true
        $sawFirstDisplayInterval = $false
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $numberStyle = [Globalization.NumberStyles]::Float
        while (-not $parser.EndOfData) {
            $line = $parser.LineNumber
            $fields = $parser.ReadFields()
            if ($null -eq $fields) { break }
            $rows++
            if ($rows -gt 1000000) { throw 'CSV bir milyon satır sınırını aşıyor.' }
            if ($fields.Count -ne $headers.Count) { throw "CSV satırı $line sütun sayısına uymuyor." }

            $appName = $fields[$columns['Application']]
            $rawProcessId = $fields[$columns['ProcessID']]
            $rawSwapChain = $fields[$columns['SwapChainAddress']]
            $captureProcessId = 0
            if ([string]::IsNullOrWhiteSpace($appName) -or $appName.Length -gt 260 -or $appName -match '[\p{Cc}\p{Cf}]' -or
                -not [int]::TryParse($rawProcessId, [Globalization.NumberStyles]::None, $culture, [ref]$captureProcessId) -or $captureProcessId -lt 1) {
                throw "CSV satırı $line geçersiz uygulama veya işlem kimliği içeriyor."
            }
            $address = ConvertTo-PCFixerSwapChain $rawSwapChain
            if (($Application -and -not [string]::Equals($appName, $Application, [StringComparison]::OrdinalIgnoreCase)) -or
                ($ProcessId -and $captureProcessId -ne $ProcessId) -or ($SwapChain -and $address -ne $SwapChain)) { continue }

            $key = "$appName`0$captureProcessId`0$address"
            if (-not $targets.ContainsKey($key)) {
                if ($targets.Count -ge 10000) { throw 'CSV on bin hedef sınırını aşıyor.' }
                $targets[$key] = [pscustomobject]@{ Application = $appName; ProcessId = $captureProcessId; SwapChain = $address; Rows = 0 }
            }
            $selection = $targets[$key]
            $selection.Rows++
            if ($ListTargets) { continue }
            if ($targets.Count -gt 1) { throw 'Birden çok oyun işlemi veya görüntü zinciri var. Önce CSV hedeflerini listeleyip tek bir hedef seçin.' }
            $selectedRows++
            if ($Format -eq 'PresentMon' -and $columns.ContainsKey('Dropped')) {
                $dropFlag = $fields[$columns['Dropped']]
                if ($dropFlag -in @('0','1')) { $dropFlags++ }
                if ($dropFlag -eq '1') { $dropped++ }
            }
            if ($Format -eq 'PresentMon' -and $columns.ContainsKey('PresentMode')) {
                $mode = $fields[$columns['PresentMode']]
                if ($mode -match '\A[A-Za-z0-9: _-]{1,64}\z') {
                    if (-not $presentModes.ContainsKey($mode)) { $presentModes[$mode] = 0 }
                    $presentModes[$mode]++
                }
            }

            foreach ($name in $latencyColumns.Keys) {
                $rawLatency = $fields[$columns[$latencyColumns[$name]]]
                if ($rawLatency -in @('', 'NA', 'N/A')) { continue }
                $latencyMs = 0.0
                if (-not [double]::TryParse($rawLatency, $numberStyle, $culture, [ref]$latencyMs) -or
                    [double]::IsNaN($latencyMs) -or [double]::IsInfinity($latencyMs) -or $latencyMs -lt 0 -or $latencyMs -gt 3600000) {
                    throw "CSV satırı $line geçersiz giriş gecikmesi içeriyor."
                }
                if ($latencyMs -gt 0) { $latencySamples[$name].Add($latencyMs) }
            }

            $timestamp = 0.0
            if ($timestampColumn) {
                if (-not [double]::TryParse($fields[$columns[$timestampColumn]], $numberStyle, $culture, [ref]$timestamp) -or
                    [double]::IsNaN($timestamp) -or [double]::IsInfinity($timestamp) -or $timestamp -lt 0 -or $timestamp -gt $(if ($isQpc) { 9e15 } else { 1e12 }) -or
                    ($isQpc -and $timestamp -ne [Math]::Truncate($timestamp))) {
                    throw "CSV satırı $line geçersiz zaman damgası içeriyor."
                }
            }
            # An interval ending at the first selected present may start outside the measured segment.
            if ($Format -eq 'PresentMon' -and $Metric -eq 'Presented' -and $selectedRows -eq 1) {
                $previousTimestamp = $timestamp
                $firstTimestamp = $timestamp
                continue
            }
            $raw = $fields[$columns[$metricColumn]]
            if ($Format -eq 'PresentMon' -and $Metric -eq 'Displayed' -and $raw -in @('', 'NA', 'N/A')) {
                $missing++
                continue
            }
            $ms = 0.0
            if (-not [double]::TryParse($raw, $numberStyle, $culture, [ref]$ms) -or
                [double]::IsNaN($ms) -or [double]::IsInfinity($ms) -or $ms -lt 0 -or $ms -gt 3600000) {
                throw "CSV satırı $line geçersiz kare süresi içeriyor."
            }
            if ($Format -eq 'PresentMon' -and $Metric -eq 'Displayed' -and $ms -eq 0) {
                $missing++
                continue
            }
            if ($ms -lt 0.000001) { throw "CSV satırı $line pozitif bir kare süresi içermiyor." }
            if ($metricColumn -eq 'MsBetweenDisplayChange' -and -not $sawFirstDisplayInterval) {
                $sawFirstDisplayInterval = $true
                continue
            }

            if ($timestampColumn) {
                $clockMs = ($timestamp - $previousTimestamp) * $timestampFactor
                if ($clockMs -le 0 -or [math]::Abs($clockMs - $ms) -gt [math]::Max(0.1, $ms * 0.001)) { $continuityVerified = $false }
                $previousTimestamp = $timestamp
            }
            if ($isQpc -and ($spikes.Count -lt 12 -or $ms -gt $spikes[$weakestSpike].FrameTimeMs)) {
                $point = [pscustomobject]@{ Qpc = [long]$timestamp; FrameTimeMs = $ms }
                if ($spikes.Count -lt 12) { $spikes.Add($point) } else { $spikes[$weakestSpike] = $point }
                $weakestSpike = 0
                for ($i = 1; $i -lt $spikes.Count; $i++) {
                    if ($spikes[$i].FrameTimeMs -lt $spikes[$weakestSpike].FrameTimeMs) { $weakestSpike = $i }
                }
            }
            if ($intervals.Count) { $intervalChanges.Add([Math]::Abs($ms - $intervals[$intervals.Count - 1])) }
            if ($ms -ge 50) { $over50Ms++ }
            if ($ms -ge 100) { $over100Ms++ }
            $intervals.Add($ms)
            if ($null -ne $frameClock) { $frameClock.Add([long]$timestamp) }
        }

        if ($ListTargets) { return ($targets.Values | Sort-Object Application, ProcessId, SwapChain) }
        if ($intervals.Count -lt 2) { throw 'Seçilen hedefte en az iki geçerli kare aralığı bulunmalıdır.' }
        if (-not $continuityVerified) { throw 'Kare aralıkları kayıt zaman damgalarıyla uyuşmuyor. Kayıp veya filtrelenmiş kareler içeren kayıtları yeniden alın.' }

        $values = $intervals.ToArray()
        $bytes = [byte[]]::new($values.Length * 8)
        [Buffer]::BlockCopy($values, 0, $bytes, 0, $bytes.Length)
        $sequenceHash = [BitConverter]::ToString($sha256.ComputeHash($bytes)).Replace('-', '')
        [Array]::Sort($values)
        $count = $values.Length
        $sum = 0.0
        foreach ($value in $values) { $sum += $value }
        $slowCount = [int][math]::Ceiling($count * 0.01)
        $slowSum = 0.0
        for ($index = $count - $slowCount; $index -lt $count; $index++) { $slowSum += $values[$index] }
        $slowestCount = [int][math]::Ceiling($count * 0.001)
        $slowestSum = 0.0
        for ($index = $count - $slowestCount; $index -lt $count; $index++) { $slowestSum += $values[$index] }
        $latency = [ordered]@{ ClickToPhoton = $null; AllInputToPhoton = $null; PcInputToDisplaySubmission = $null }
        $renderLatency = [ordered]@{ PresentToRenderComplete = $null; PresentToDisplay = $null }
        foreach ($name in $latencyColumns.Keys) {
            $summary = Get-PCFixerFrameLatencySummary $latencyColumns[$name] $latencySamples[$name]
            if ($latency.Contains($name)) { $latency[$name] = $summary }
            else { $renderLatency[$name] = $summary }
        }
        $intervalChanges.Sort()
        $medianMs = ($values[[int][Math]::Floor(($count - 1) / 2.0)] + $values[[int][Math]::Ceiling(($count - 1) / 2.0)]) / 2.0
        $relativeThresholdMs = [Math]::Max(2 * $medianMs, $medianMs + 4)
        $relativeHitches = 0
        for ($index = $count - 1; $index -ge 0 -and $values[$index] -ge $relativeThresholdMs; $index--) { $relativeHitches++ }

        $result = [pscustomobject]@{
            Application = $selection.Application
            ProcessId = $selection.ProcessId
            SwapChain = $selection.SwapChain
            Format = $Format
            Metric = $Metric
            MetricColumn = $metricColumn
            FrameIntervals = $count
            SelectedRows = $selectedRows
            MissingDisplayIntervals = $missing
            MeasuredSeconds = $sum / 1000.0
            AverageFps = 1000.0 * $count / $sum
            OnePercentLowFps = 1000.0 * $slowCount / $slowSum
            PointOnePercentLowFps = $(if ($count -ge 1000) { 1000.0 * $slowestCount / $slowestSum })
            MeanFrameTimeMs = $sum / $count
            P95FrameTimeMs = $values[[int][math]::Ceiling($count * 0.95) - 1]
            P99FrameTimeMs = $values[[int][math]::Ceiling($count * 0.99) - 1]
            P999FrameTimeMs = $(if ($count -ge 1000) { $values[[int][math]::Ceiling($count * 0.999) - 1] })
            LongestFrameTimeMs = $values[$count - 1]
            Pacing = [pscustomobject]@{
                MedianFrameTimeMs = $medianMs
                P95AdjacentFrameChangeMs = $intervalChanges[[int][Math]::Ceiling(0.95 * $intervalChanges.Count) - 1]
                RelativeHitchThresholdMs = $relativeThresholdMs
                RelativeHitchCount = $relativeHitches
                AtLeast50MsPerMinute = 60000.0 * $over50Ms / $sum
                AtLeast100MsPerMinute = 60000.0 * $over100Ms / $sum
                DroppedPercent = $(if ($dropFlags -eq $selectedRows) { 100.0 * $dropped / $dropFlags })
            }
            InputLatency = [pscustomobject]$latency
            RenderLatency = [pscustomobject]$renderLatency
            TimestampValidated = [bool]$timestampColumn
            TimestampColumn = $timestampColumn
            FirstPresentQpc = $(if ($isQpc) { [long]$firstTimestamp })
            LastPresentQpc = $(if ($isQpc) { [long]$previousTimestamp })
            LongFrames = @($spikes.ToArray() | Sort-Object FrameTimeMs -Descending)
            PresentModes = @($presentModes.GetEnumerator() | Sort-Object Value -Descending | Select-Object @{n='Mode';e={$_.Name}},@{n='Count';e={$_.Value}})
            FileSha256 = $fileHash
            IntervalSha256 = $sequenceHash
        }
        if ($null -ne $frameClock) {
            $result | Add-Member -NotePropertyName FrameClock -NotePropertyValue $frameClock.ToArray()
            $hitchMask = [bool[]]::new($intervals.Count)
            for ($index = 0; $index -lt $intervals.Count; $index++) { $hitchMask[$index] = $intervals[$index] -ge $relativeThresholdMs }
            $result | Add-Member -NotePropertyName HitchMask -NotePropertyValue $hitchMask
        }
        $result
    } finally {
        if ($parser) { $parser.Dispose() }
        if ($sha256) { $sha256.Dispose() }
        $stream.Dispose()
    }
}

function Get-PCFixerFrameCsvTargets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('Auto', 'PresentMon', 'Neutral')][string]$Format = 'Auto'
    )
    Get-PCFixerFrameCsvCore @PSBoundParameters -ListTargets
}

function Measure-PCFixerFrameCsv {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('Auto', 'PresentMon', 'Neutral')][string]$Format = 'Auto',
        [ValidateSet('Presented', 'Displayed', 'CpuFrame')][string]$Metric = 'Presented',
        [string]$Application,
        [ValidateRange(1, [int]::MaxValue)][int]$ProcessId,
        [string]$SwapChain,
        [switch]$IncludeFrameClock
    )
    Get-PCFixerFrameCsvCore @PSBoundParameters
}

function Get-PCFixerFrameGroupSummary {
    param(
        [object[]]$Measurements,
        [string[]]$Properties = @('AverageFps', 'OnePercentLowFps', 'MeanFrameTimeMs', 'P95FrameTimeMs', 'P99FrameTimeMs')
    )

    $summary = [ordered]@{ RunCount = $Measurements.Count }
    foreach ($property in $Properties) {
        $ordered = @($Measurements | ForEach-Object { $_.$property } | Sort-Object)
        $lower = [int][math]::Floor(($ordered.Count - 1) / 2)
        $upper = [int][math]::Ceiling(($ordered.Count - 1) / 2)
        $summary[$property] = ($ordered[$lower] + $ordered[$upper]) / 2.0
    }
    [pscustomobject]$summary
}

function Compare-PCFixerFrameLatency {
    param([object[]]$Before, [object[]]$After, [string]$Category, [string[]]$Names)

    $comparison = [ordered]@{}
    foreach ($name in $Names) {
        $comparison[$name] = $null
        $beforeRuns = @($Before | ForEach-Object { if ($_.${Category}) { $_.${Category}.$name } })
        $afterRuns = @($After | ForEach-Object { if ($_.${Category}) { $_.${Category}.$name } })
        $measurements = @($beforeRuns + $afterRuns | Where-Object { $null -ne $_ })
        if ($measurements.Count -ne ($Before.Count + $After.Count) -or
            @($measurements | Where-Object { $_.SampleCount -lt 20 }).Count -gt 0 -or
            @($measurements | Select-Object -ExpandProperty SourceColumn -Unique).Count -ne 1) { continue }

        $beforeSummary = Get-PCFixerFrameGroupSummary $beforeRuns -Properties @('MedianMs', 'P95Ms')
        $afterSummary = Get-PCFixerFrameGroupSummary $afterRuns -Properties @('MedianMs', 'P95Ms')
        $comparison[$name] = [pscustomobject]@{
            SourceColumn = $measurements[0].SourceColumn
            Before = $beforeSummary
            After = $afterSummary
            DeltaMedianMs = $afterSummary.MedianMs - $beforeSummary.MedianMs
            DeltaP95Ms = $afterSummary.P95Ms - $beforeSummary.P95Ms
        }
    }
    [pscustomobject]$comparison
}

function Assert-PCFixerFrameContexts {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$BeforeContext,
        [Parameter(Mandatory)][System.Collections.IDictionary]$AfterContext
    )

    foreach ($key in @('Scenario', 'GraphicsSettings', 'Hardware', 'Driver', 'WindowsBuild', 'GameVersion', 'CaptureTool')) {
        if ($BeforeContext[$key] -isnot [string] -or $AfterContext[$key] -isnot [string] -or
            [string]::IsNullOrWhiteSpace($BeforeContext[$key]) -or [string]::IsNullOrWhiteSpace($AfterContext[$key])) {
            throw "İki kayıt grubu için de ölçüm bağlamını doldurun: $key"
        }
        if (-not [string]::Equals($BeforeContext[$key].Trim(), $AfterContext[$key].Trim(), [StringComparison]::Ordinal)) {
            throw "Önce ve sonra ölçümlerinin bağlamı eşleşmiyor: $key"
        }
    }
    $beforeDuration = 0.0
    $afterDuration = 0.0
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $numberStyle = [Globalization.NumberStyles]::Float
    if (-not [double]::TryParse([Convert]::ToString($BeforeContext['BenchmarkDurationSeconds'], $culture), $numberStyle, $culture, [ref]$beforeDuration) -or
        -not [double]::TryParse([Convert]::ToString($AfterContext['BenchmarkDurationSeconds'], $culture), $numberStyle, $culture, [ref]$afterDuration) -or
        [double]::IsNaN($beforeDuration) -or $beforeDuration -le 0 -or $beforeDuration -gt 3600 -or $beforeDuration -ne $afterDuration) {
        throw 'İki grupta planlanan ölçüm süresi aynı ve 0 ile 3600 saniye arasında olmalıdır.'
    }
    $beforeDuration
}

function Compare-PCFixerFrameMeasurements {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateCount(1, 15)][object[]]$Before,
        [Parameter(Mandatory)][ValidateCount(1, 15)][object[]]$After,
        [Parameter(Mandatory)][System.Collections.IDictionary]$BeforeContext,
        [Parameter(Mandatory)][System.Collections.IDictionary]$AfterContext
    )

    $beforeDuration = Assert-PCFixerFrameContexts -BeforeContext $BeforeContext -AfterContext $AfterContext
    $fpsMetrics = @('AverageFps', 'OnePercentLowFps', 'PointOnePercentLowFps')
    $metrics = @('AverageFps', 'OnePercentLowFps', 'MeanFrameTimeMs', 'P95FrameTimeMs', 'P99FrameTimeMs')
    $all = @($Before) + @($After)
    if (@($all | Where-Object { $_.FrameIntervals -lt 1000 }).Count -eq 0) {
        $metrics += @('PointOnePercentLowFps', 'P999FrameTimeMs')
    }
    $first = $all[0]
    $files = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $sequences = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $shortCapture = $false
    foreach ($measurement in $all) {
        if (-not [string]::Equals($measurement.Application, $first.Application, [StringComparison]::OrdinalIgnoreCase) -or
            $measurement.Metric -ne $first.Metric -or $measurement.Format -ne $first.Format -or $measurement.MetricColumn -ne $first.MetricColumn) {
            throw 'Uygulama, kaynak biçimi ve kare ölçüm türü bütün kayıtlarda eşleşmelidir.'
        }
        foreach ($property in $metrics + @('MeasuredSeconds', 'FrameIntervals')) {
            $value = [double]($measurement.$property)
            if ([double]::IsNaN($value) -or [double]::IsInfinity($value) -or $value -le 0) { throw "Geçersiz ölçüm: $property" }
        }
        if ($measurement.FileSha256 -notmatch '^[0-9A-Fa-f]{64}$' -or $measurement.IntervalSha256 -notmatch '^[0-9A-Fa-f]{64}$' -or
            -not $files.Add($measurement.FileSha256) -or -not $sequences.Add($measurement.IntervalSha256)) {
            throw 'Karşılaştırma için her ölçüm bağımsız olmalıdır. Bir dosya veya kare aralığı dizisi tekrar kullanılmış.'
        }
        if ($measurement.FrameIntervals -lt 1000 -or $measurement.MeasuredSeconds -lt 0.95 * $beforeDuration -or
            $measurement.MeasuredSeconds -gt 1.05 * $beforeDuration) { $shortCapture = $true }
    }

    $beforeSummary = Get-PCFixerFrameGroupSummary $Before -Properties $metrics
    $afterSummary = Get-PCFixerFrameGroupSummary $After -Properties $metrics
    $delta = [ordered]@{}
    $deltaPercent = [ordered]@{}
    foreach ($property in $metrics) {
        $delta[$property] = $afterSummary.$property - $beforeSummary.$property
        $deltaPercent[$property] = 100.0 * $delta[$property] / $beforeSummary.$property
    }

    $passed = $false
    $reason = 'Ölçülen fark, tekrarlı doğrulama eşiğini geçmedi.'
    if ($Before.Count -lt 3 -or $After.Count -lt 3) {
        $reason = 'Tekrarlı doğrulama için önce ve sonra gruplarının her birinde en az üç bağımsız ölçüm gerekir.'
    } elseif ($beforeDuration -lt 30 -or $shortCapture) {
        $reason = 'Her tekrar en az 1000 kare aralığı içermeli ve en az 30 saniyelik planlanan süreye yüzde 5 içinde uymalıdır.'
    } elseif ($first.Format -eq 'PresentMon' -and $first.Metric -eq 'Presented' -and @($all | Where-Object { -not $_.TimestampValidated }).Count -gt 0) {
        $reason = 'Sunulan karelerin sürekliliğini doğrulamak için TimeInSeconds, TimeInMs veya yerel TimeInQPC sütunu gerekir.'
    } else {
        $improved = $false
        $regression = $false
        foreach ($property in $metrics) {
            $old = $Before | Measure-Object -Property $property -Minimum -Maximum
            $new = $After | Measure-Object -Property $property -Minimum -Maximum
            if ($property -in $fpsMetrics) {
                if ($new.Minimum -ge $old.Maximum * 1.03) { $improved = $true }
                if ($new.Minimum -lt $old.Maximum * 0.995) { $regression = $true }
            } else {
                if ($new.Maximum -gt $old.Minimum * 1.005) { $regression = $true }
                if ($property -in @('P99FrameTimeMs','P999FrameTimeMs') -and
                    $old.Minimum - $new.Maximum -ge [Math]::Max(1.0, 0.10 * $old.Minimum)) { $improved = $true }
            }
        }
        if ($regression) {
            $reason = 'Sonraki ölçümlerin en zayıf sonucu, başlangıç grubunun en iyi sonucuna göre en az bir ölçütte yüzde 0,5 toleransı aştı.'
        } elseif ($improved) {
            $passed = $true
            $reason = 'Tekrarlı ölçümler FPS veya uzun kare süresi iyileşme eşiğini ve gerileme toleransını karşıladı.'
        }
    }

    $latency = Compare-PCFixerFrameLatency $Before $After 'InputLatency' @('ClickToPhoton','AllInputToPhoton','PcInputToDisplaySubmission')
    $renderLatency = Compare-PCFixerFrameLatency $Before $After 'RenderLatency' @('PresentToRenderComplete','PresentToDisplay')
    $latencyRegressions = @(foreach ($field in (@($latency.PSObject.Properties) + @($renderLatency.PSObject.Properties))) {
        if ($null -eq $field.Value) { continue }
        $value = $field.Value
        if ($value.DeltaMedianMs -gt [Math]::Max(1.0, $value.Before.MedianMs * 0.05) -or
            $value.DeltaP95Ms -gt [Math]::Max(1.0, $value.Before.P95Ms * 0.05)) { $field.Name }
    })
    if ($passed -and $latencyRegressions.Count -gt 0) {
        $passed = $false
        $reason = 'Performans eşiği geçildi ancak ölçülen giriş veya görüntüleme gecikmesi toleransı aştı.'
    }

    $pacing = @(foreach ($key in @('P95AdjacentFrameChangeMs','AtLeast50MsPerMinute','AtLeast100MsPerMinute','DroppedPercent')) {
        if (@($all | Where-Object { $null -eq $_.Pacing -or $null -eq $_.Pacing.$key }).Count) { continue }
        $old = (Get-PCFixerFrameGroupSummary -Measurements @($Before.Pacing) -Properties @($key)).$key
        $new = (Get-PCFixerFrameGroupSummary -Measurements @($After.Pacing) -Properties @($key)).$key
        $floor = if ($key -eq 'DroppedPercent') { 0.5 } elseif ($key -eq 'P95AdjacentFrameChangeMs') { 0.5 } else { 1.0 }
        [pscustomobject]@{ Metric = $key; Before = $old; After = $new; Regression = ($new - $old -gt [Math]::Max($floor, $old * 0.10)) }
    })
    if ($passed -and @($pacing | Where-Object Regression).Count) {
        $passed = $false
        $reason = 'Kare süresi değişkenliği, takılma sıklığı veya ekrana ulaşmayan kare oranı toleransı aştı.'
    }

    [pscustomobject]@{
        Application = $first.Application
        Metric = $first.Metric
        MetricColumn = $first.MetricColumn
        Before = $beforeSummary
        After = $afterSummary
        Deltas = [pscustomobject]$delta
        DeltasPercent = [pscustomobject]$deltaPercent
        InputLatency = $latency
        RenderLatency = $renderLatency
        Pacing = $pacing
        MeasuredLatencyRegressions = $latencyRegressions
        BeforeRuns = @($Before)
        AfterRuns = @($After)
        EvidencePassed = $passed
        EvidenceReason = $reason
    }
}

function Measure-PCFixerComparisonRun {
    param(
        [string]$Path, [hashtable]$Selector, [string]$TelemetryPath, [string]$WindowsBuild, [string]$RequiredPowerPlan,
        [datetime]$NotBefore = [datetime]::MinValue, [datetime]$NotAfter = [datetime]::MaxValue
    )
    $telemetry = $null
    if ($TelemetryPath) {
        $telemetry = Read-PCFixerGamingTelemetry -Path $TelemetryPath -WindowsBuild $WindowsBuild -RequiredPowerPlan $RequiredPowerPlan -NotBefore $NotBefore -NotAfter $NotAfter
        $target = $telemetry.Frame
        if (($Selector['Application'] -and $Selector.Application -ne $target.Application) -or
            ($Selector['ProcessId'] -and $Selector.ProcessId -ne $target.ProcessId) -or
            ($Selector['SwapChain'] -and (ConvertTo-PCFixerSwapChain $Selector.SwapChain) -ne $target.SwapChain)) {
            throw 'Bildirimin uygulama, işlem kimliği veya görüntü zinciri filtresi GameBenchmark raporuyla çakışıyor.'
        }
        $Selector = $Selector.Clone()
        $Selector.Application = $target.Application
        $Selector.ProcessId = $target.ProcessId
        $Selector.SwapChain = $target.SwapChain
    }
    $frame = Measure-PCFixerFrameCsv -Path $Path @Selector
    if ($telemetry -and ($frame.TimestampColumn -ne 'TimeInQPC' -or
        $target.FileSha256 -cne $frame.FileSha256 -or $target.IntervalSha256 -cne $frame.IntervalSha256 -or
        $target.FirstPresentQpc -ne $frame.FirstPresentQpc -or $target.LastPresentQpc -ne $frame.LastPresentQpc)) {
        throw 'GameBenchmark raporu seçilen kare dosyasıyla eşleşmiyor.'
    }
    [pscustomobject]@{ Frame = $frame; Telemetry = $telemetry }
}

function Compare-PCFixerFrameCsv {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateCount(1, 15)][string[]]$BeforePath,
        [Parameter(Mandatory)][ValidateCount(1, 15)][string[]]$AfterPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$BeforeContext,
        [Parameter(Mandatory)][System.Collections.IDictionary]$AfterContext,
        [ValidateSet('Auto', 'PresentMon', 'Neutral')][string]$Format = 'Auto',
        [ValidateSet('Presented', 'Displayed', 'CpuFrame')][string]$Metric = 'Presented',
        [string]$Application,
        [ValidateRange(1, [int]::MaxValue)][int]$BeforeProcessId,
        [string]$BeforeSwapChain,
        [ValidateRange(1, [int]::MaxValue)][int]$AfterProcessId,
        [string]$AfterSwapChain,
        [ValidateCount(1,15)][string[]]$BeforeTelemetryPath,
        [ValidateCount(1,15)][string[]]$AfterTelemetryPath
    )

    $beforeSelector = @{ Format = $Format; Metric = $Metric }
    if ($Application) { $beforeSelector.Application = $Application }
    $afterSelector = $beforeSelector.Clone()
    if ($BeforeProcessId) { $beforeSelector.ProcessId = $BeforeProcessId }
    if ($BeforeSwapChain) { $beforeSelector.SwapChain = $BeforeSwapChain }
    if ($AfterProcessId) { $afterSelector.ProcessId = $AfterProcessId }
    if ($AfterSwapChain) { $afterSelector.SwapChain = $AfterSwapChain }
    $useTelemetry = $PSBoundParameters.ContainsKey('BeforeTelemetryPath') -or $PSBoundParameters.ContainsKey('AfterTelemetryPath')
    if ($useTelemetry -and (-not $BeforeTelemetryPath -or -not $AfterTelemetryPath -or
        $BeforeTelemetryPath.Count -ne $BeforePath.Count -or $AfterTelemetryPath.Count -ne $AfterPath.Count -or
        @($BeforeTelemetryPath + $AfterTelemetryPath | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count)) {
        throw 'Her kare CSV dosyası için sırası eşleşen bir GameBenchmark JSON raporu gerekir.'
    }
    $beforeRuns = @(for ($index = 0; $index -lt $BeforePath.Count; $index++) {
        $telemetryPath = if ($useTelemetry) { $BeforeTelemetryPath[$index] }
        Measure-PCFixerComparisonRun -Path $BeforePath[$index] -Selector $beforeSelector -TelemetryPath $telemetryPath -WindowsBuild $BeforeContext['WindowsBuild']
    })
    $afterRuns = @(for ($index = 0; $index -lt $AfterPath.Count; $index++) {
        $telemetryPath = if ($useTelemetry) { $AfterTelemetryPath[$index] }
        Measure-PCFixerComparisonRun -Path $AfterPath[$index] -Selector $afterSelector -TelemetryPath $telemetryPath -WindowsBuild $AfterContext['WindowsBuild']
    })
    $comparison = Compare-PCFixerFrameMeasurements -Before @($beforeRuns.Frame) -After @($afterRuns.Frame) -BeforeContext $BeforeContext -AfterContext $AfterContext
    if ($useTelemetry) {
        Add-PCFixerGamingTelemetryComparison $comparison @($beforeRuns.Telemetry) @($afterRuns.Telemetry)
    }
    $comparison
}
