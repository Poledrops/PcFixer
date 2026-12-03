$script:PCFixerHistoryLimit = 50

function Get-PCFixerHistoryPath {
    $base = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if (-not $base) { throw 'LocalAppData konumu bulunamadı.' }
    Join-Path (Join-Path $base 'PCFixer') 'history.json'
}

# Compact, identifier-free snapshot of one maintenance run.
function New-PCFixerHistorySnapshot {
    param($Report, [datetime]$Now = [datetime]::UtcNow)

    $items = @(Get-PCFixerAssessmentItems -Report $Report)
    $verdict = Get-PCFixerOverallVerdict -Items $items
    $context = Get-PCFixerProp $Report 'Context'
    $profile = Get-PCFixerProp $context 'Profile'
    $memory = Get-PCFixerProp $profile 'Memory'
    $volumes = @(foreach ($volume in @(Get-PCFixerList (Get-PCFixerProp $profile 'Disk') 'Volumes')) {
        $size = Get-PCFixerProp $volume 'SizeBytes'
        $free = Get-PCFixerProp $volume 'FreeBytes'
        if (-not $size -or $null -eq $free) { continue }
        [pscustomobject]@{ Drive = [string](Get-PCFixerProp $volume 'DriveLetter'); FreePercent = [Math]::Round(100.0 * $free / $size, 1) }
    })
    [pscustomobject]@{
        Date = $Now.ToString('yyyy-MM-ddTHH:mm:ssZ')
        Verdict = $verdict.Level
        MissingAreas = $verdict.MissingAreas
        Warnings = @($items | Where-Object Level -eq 'warn').Count
        Criticals = @($items | Where-Object Level -eq 'crit').Count
        Failed = [bool](Get-PCFixerProp $Report 'Failed')
        AvailableMemoryPercent = Get-PCFixerProp $memory 'AvailablePercent'
        CommittedMemoryPercent = Get-PCFixerProp $memory 'CommittedPercent'
        Volumes = $volumes
    }
}

function Read-PCFixerHistory {
    param([string]$Path = (Get-PCFixerHistoryPath), [switch]$Strict, [ref]$Invalid)
    if (-not [IO.File]::Exists($Path)) { return @() }
    $stream = $reader = $null
    try {
        $stream = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
        $json = $reader.ReadToEnd()
        try { $data = ConvertFrom-Json -InputObject $json -ErrorAction Stop }
        catch { throw [IO.InvalidDataException]::new('Mevcut bakım geçmişi okunamadı.', $_.Exception) }
        if ($data -isnot [array]) { throw [IO.InvalidDataException]::new('Bakım geçmişi kayıt dizisi içermiyor.') }
        foreach ($entry in $data) {
            $timestamp = [datetimeoffset]::MinValue
            $date = Get-PCFixerProp $entry 'Date'
            $warnings = Get-PCFixerProp $entry 'Warnings'
            $criticals = Get-PCFixerProp $entry 'Criticals'
            if ($entry -isnot [pscustomobject] -or ($date -isnot [datetime] -and
                -not [datetimeoffset]::TryParse([string]$date, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$timestamp)) -or
                (Get-PCFixerProp $entry 'Verdict') -notin @('ok','warn','crit','incomplete') -or
                ($warnings -isnot [int] -and $warnings -isnot [long]) -or $warnings -lt 0 -or
                ($criticals -isnot [int] -and $criticals -isnot [long]) -or $criticals -lt 0 -or
                -not $entry.PSObject.Properties['Volumes'] -or $entry.Volumes -isnot [array]) {
                if ($null -ne $Invalid) { $Invalid.Value = $true }
                continue
            }
            $invalidVolume = @($entry.Volumes | Where-Object {
                $percent = Get-PCFixerProp $_ 'FreePercent'
                (Get-PCFixerProp $_ 'Drive') -notmatch '\A[A-Z]\z' -or $percent -isnot [ValueType] -or
                    $percent -is [bool] -or -not ($percent -ge 0 -and $percent -le 100)
            })
            if ($invalidVolume.Count) {
                if ($null -ne $Invalid) { $Invalid.Value = $true }
                continue
            }
            $entry
        }
    }
    catch {
        if ($_.Exception -is [IO.InvalidDataException] -and $null -ne $Invalid) { $Invalid.Value = $true }
        elseif ($Strict) { throw }
    }
    finally {
        if ($reader) { $reader.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function Get-PCFixerHistoryTrend {
    param([object[]]$Entries, [datetimeoffset]$Now = [datetimeoffset]::Now)

    $end = $Now.LocalDateTime.Date
    $start = $end.AddDays(-29)
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $daily = @{}
    foreach ($entry in $Entries) {
        $instant = [datetimeoffset]::MinValue
        $date = Get-PCFixerProp $entry 'Date'
        if ($date -is [datetime]) { $instant = [datetimeoffset]$date }
        elseif (-not [datetimeoffset]::TryParse([string]$date, $culture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$instant)) { continue }
        if ($instant -gt $Now) { continue }
        $offset = ($instant.LocalDateTime.Date - $start).Days
        if ($offset -lt 0 -or $offset -gt 29) { continue }
        if ($daily.ContainsKey($offset) -and $daily[$offset].Time -gt $instant) { continue }
        $daily[$offset] = @{ Time = $instant; Entry = $entry }
    }

    $days = @(foreach ($offset in ($daily.Keys | Sort-Object)) {
        $entry = $daily[$offset].Entry
        $volumes = @{}
        foreach ($volume in @(Get-PCFixerList $entry 'Volumes')) {
            $drive = [string](Get-PCFixerProp $volume 'Drive')
            $percent = 0.0
            if ($drive -match '\A[A-Za-z]\z' -and
                [double]::TryParse([string](Get-PCFixerProp $volume 'FreePercent'), [Globalization.NumberStyles]::Float, $culture, [ref]$percent) -and
                $percent -ge 0 -and $percent -le 100) {
                $volumes[$drive.ToUpperInvariant()] = $percent
            }
        }
        $warnings = 0
        $criticals = 0
        [pscustomobject]@{
            Offset = [int]$offset
            Volumes = $volumes
            Warnings = $(if ([int]::TryParse([string](Get-PCFixerProp $entry 'Warnings'), [ref]$warnings) -and $warnings -ge 0) { $warnings } else { $null })
            Criticals = $(if ([int]::TryParse([string](Get-PCFixerProp $entry 'Criticals'), [ref]$criticals) -and $criticals -ge 0) { $criticals } else { $null })
        }
    })
    [pscustomobject]@{ StartDate = $start; Days = $days }
}

function Add-PCFixerHistoryEntry {
    param([Parameter(Mandatory)]$Snapshot, [string]$Path = (Get-PCFixerHistoryPath), [ref]$Previous)
    $Path = [IO.Path]::GetFullPath($Path)
    $directory = [IO.Path]::GetDirectoryName($Path)
    $null = [IO.Directory]::CreateDirectory($directory)
    $lock = $null
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    # Leave the lock file in place so every writer locks the same file.
    while ($null -eq $lock) {
        try { $lock = [IO.File]::Open($Path + '.lock', 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] {
            $code = $_.Exception.GetBaseException().HResult -band 0xffff
            if ($code -notin @(32, 33) -or $deadline.ElapsedMilliseconds -ge 5000) { throw }
            Start-Sleep -Milliseconds 50
        }
    }
    $temp = $null
    try {
        $backup = [NullString]::Value
        $invalid = $false
        $existing = @(Read-PCFixerHistory -Path $Path -Strict -Invalid ([ref]$invalid))
        if ($invalid) {
            $backup = $Path + '.corrupt.' + [guid]::NewGuid().ToString('N')
        }
        $entries = @($existing + $Snapshot | Select-Object -Last $script:PCFixerHistoryLimit)
        $json = ConvertTo-Json -InputObject $entries -Depth 6
        $candidate = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        $file = [IO.File]::Open($candidate, 'CreateNew', 'Write', 'None')
        $temp = $candidate
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $file.Write($bytes, 0, $bytes.Length)
            $file.Flush($true)
        }
        finally { $file.Dispose() }
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, $backup) }
        else { [IO.File]::Move($temp, $Path) }
        $temp = $null
        if ($null -ne $Previous) { $Previous.Value = $existing | Select-Object -Last 1 }
        $Path
    }
    finally {
        $lock.Dispose()
        if ($temp) { [IO.File]::Delete($temp) }
    }
}

function Compare-PCFixerHistory {
    param($Previous, [Parameter(Mandatory)]$Current)

    $rank = @{ ok = 0; incomplete = 0; warn = 1; crit = 2 }
    $labels = @{ ok = 'Sağlıklı'; incomplete = 'Eksik ölçüm'; warn = 'Uyarı'; crit = 'Kritik' }
    $lines = [Collections.Generic.List[object]]::new()
    if ($null -eq $Previous) { return @() }
    $previousVerdict = [string]$Previous.Verdict
    $currentVerdict = [string]$Current.Verdict
    $previousMissing = @(Get-PCFixerList $Previous 'MissingAreas' | Sort-Object -Unique) -join ', '
    $currentMissing = @(Get-PCFixerList $Current 'MissingAreas' | Sort-Object -Unique) -join ', '
    $coverageChanged = $previousMissing -ne $currentMissing -or (($previousVerdict -eq 'incomplete' -or $currentVerdict -eq 'incomplete') -and
        (-not $Previous.PSObject.Properties['MissingAreas'] -or -not $Current.PSObject.Properties['MissingAreas']))
    $delta = $rank[$currentVerdict] - $rank[$previousVerdict]
    $state = if ($coverageChanged) { 'Kapsam değişti' } elseif ($delta -lt 0) { 'İyileşti' } elseif ($delta -gt 0) { 'Kötüleşti' } else { 'Değişmedi' }
    $lines.Add([pscustomobject]@{ Alan = 'Genel durum'; Değişim = $state; Ayrıntı = ('{0} -> {1}' -f $labels[$previousVerdict], $labels[$currentVerdict]) })
    if ($coverageChanged) {
        $beforeCoverage = if ($previousMissing) { $previousMissing } elseif ($Previous.PSObject.Properties['MissingAreas']) { 'Tam' } else { 'Kaydedilmemiş' }
        $afterCoverage = if ($currentMissing) { $currentMissing } elseif ($Current.PSObject.Properties['MissingAreas']) { 'Tam' } else { 'Kaydedilmemiş' }
        $lines.Add([pscustomobject]@{ Alan = 'Ölçüm kapsamı'; Değişim = 'Değişti'; Ayrıntı = ('{0} -> {1}' -f $beforeCoverage, $afterCoverage) })
    }
    if ($Current.Warnings -ne $Previous.Warnings -or $Current.Criticals -ne $Previous.Criticals) {
        $findingDelta = $Current.Criticals - $Previous.Criticals
        if ($findingDelta -eq 0) { $findingDelta = $Current.Warnings - $Previous.Warnings }
        $change = if ($coverageChanged) { 'Kapsam değişti' } elseif ($findingDelta -lt 0) { 'İyileşti' } else { 'Kötüleşti' }
        $lines.Add([pscustomobject]@{ Alan = 'Uyarılar'; Değişim = $change
            Ayrıntı = ('uyarı {0} -> {1}, kritik {2} -> {3}' -f $Previous.Warnings, $Current.Warnings, $Previous.Criticals, $Current.Criticals) })
    }
    foreach ($volume in @($Current.Volumes)) {
        $before = @($Previous.Volumes | Where-Object Drive -eq $volume.Drive)[0]
        if ($null -eq $before) { continue }
        $diff = [Math]::Round($volume.FreePercent - $before.FreePercent, 1)
        if ([Math]::Abs($diff) -lt 1) { continue }
        $lines.Add([pscustomobject]@{ Alan = ('{0}: boş alan' -f $volume.Drive); Değişim = $(if ($diff -gt 0) { 'Arttı' } else { 'Azaldı' })
            Ayrıntı = ('%{0} -> %{1} ({2:+0.0;-0.0})' -f $before.FreePercent, $volume.FreePercent, $diff) })
    }
    if ($null -ne $Current.AvailableMemoryPercent -and $null -ne $Previous.AvailableMemoryPercent) {
        $diff = [Math]::Round($Current.AvailableMemoryPercent - $Previous.AvailableMemoryPercent, 1)
        if ([Math]::Abs($diff) -ge 5) {
            $lines.Add([pscustomobject]@{ Alan = 'Kullanılabilir bellek'; Değişim = $(if ($diff -gt 0) { 'Arttı' } else { 'Azaldı' })
                Ayrıntı = ('%{0} -> %{1}' -f $Previous.AvailableMemoryPercent, $Current.AvailableMemoryPercent) })
        }
    }
    $lines.ToArray()
}

# Records the run and returns the comparison against the previous one. Never fails the maintenance.
function Save-PCFixerHistoryAndCompare {
    param($Report, [string]$Path = (Get-PCFixerHistoryPath))
    if ($Report.Cancelled) { return @() }
    try {
        $snapshot = New-PCFixerHistorySnapshot -Report $Report
        $previous = $null
        $null = Add-PCFixerHistoryEntry -Snapshot $snapshot -Path $Path -Previous ([ref]$previous)
        @(Compare-PCFixerHistory -Previous $previous -Current $snapshot)
    }
    catch { Write-Host ('Geçmiş kaydedilemedi: {0}' -f $_.Exception.Message) -ForegroundColor Yellow; @() }
}

# Records the run, attaches the comparison to the report (for the PDF/HTML) and prints it.
function Add-PCFixerReportTrend {
    param($Report, [string]$Path = (Get-PCFixerHistoryPath), [switch]$Quiet)
    $trend = @(Save-PCFixerHistoryAndCompare -Report $Report -Path $Path)
    $Report | Add-Member -NotePropertyName Trend -NotePropertyValue $trend -Force
    $historyTrend = Get-PCFixerHistoryTrend -Entries @(Read-PCFixerHistory -Path $Path)
    $Report | Add-Member -NotePropertyName HistoryTrend -NotePropertyValue $historyTrend -Force
    if ($trend.Count -and -not $Quiet) {
        Write-Host 'Önceki bakıma göre değişim' -ForegroundColor Cyan
        $trend | Format-Table -Wrap -AutoSize | Out-Host
    }
}
