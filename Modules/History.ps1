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
    param([string]$Path = (Get-PCFixerHistoryPath))
    if (-not [IO.File]::Exists($Path)) { return @() }
    try {
        $data = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)) -ErrorAction Stop
        @($data | Where-Object { $null -ne $_ -and $_.Date })
    }
    catch { @() }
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

# Appends atomically (temp file + move) and keeps only the newest entries.
function Add-PCFixerHistoryEntry {
    param([Parameter(Mandatory)]$Snapshot, [string]$Path = (Get-PCFixerHistoryPath))
    $directory = [IO.Path]::GetDirectoryName($Path)
    if (-not [IO.Directory]::Exists($directory)) { $null = [IO.Directory]::CreateDirectory($directory) }
    $entries = @(@(Read-PCFixerHistory -Path $Path) + $Snapshot)
    if ($entries.Count -gt $script:PCFixerHistoryLimit) { $entries = @($entries | Select-Object -Last $script:PCFixerHistoryLimit) }
    $json = ConvertTo-Json -InputObject @($entries) -Depth 6
    $temp = $Path + '.tmp'
    [IO.File]::WriteAllText($temp, $json, [Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
    [IO.File]::Move($temp, $Path)
    $Path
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
        $previous = @(Read-PCFixerHistory -Path $Path) | Select-Object -Last 1
        $null = Add-PCFixerHistoryEntry -Snapshot $snapshot -Path $Path
        @(Compare-PCFixerHistory -Previous $previous -Current $snapshot)
    }
    catch { Write-Host ('Geçmiş kaydedilemedi: {0}' -f $_.Exception.Message) -ForegroundColor Yellow; @() }
}

# Records the run, attaches the comparison to the report (for the PDF/HTML) and prints it.
function Add-PCFixerReportTrend {
    param($Report, [string]$Path = (Get-PCFixerHistoryPath))
    $trend = @(Save-PCFixerHistoryAndCompare -Report $Report -Path $Path)
    $Report | Add-Member -NotePropertyName Trend -NotePropertyValue $trend -Force
    $historyTrend = Get-PCFixerHistoryTrend -Entries @(Read-PCFixerHistory -Path $Path)
    $Report | Add-Member -NotePropertyName HistoryTrend -NotePropertyValue $historyTrend -Force
    if ($trend.Count) {
        Write-Host 'Önceki bakıma göre değişim' -ForegroundColor Cyan
        $trend | Format-Table -Wrap -AutoSize | Out-Host
    }
}
