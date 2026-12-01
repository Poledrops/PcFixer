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

    $rank = @{ ok = 0; warn = 1; crit = 2 }
    $lines = [Collections.Generic.List[object]]::new()
    if ($null -eq $Previous) { return @() }
    $delta = $rank[[string]$Current.Verdict] - $rank[[string]$Previous.Verdict]
    $state = if ($delta -lt 0) { 'İyileşti' } elseif ($delta -gt 0) { 'Kötüleşti' } else { 'Değişmedi' }
    $lines.Add([pscustomobject]@{ Alan = 'Genel durum'; Değişim = $state; Ayrıntı = ('{0} -> {1}' -f $Previous.Verdict, $Current.Verdict) })
    if ($Current.Warnings -ne $Previous.Warnings -or $Current.Criticals -ne $Previous.Criticals) {
        $lines.Add([pscustomobject]@{ Alan = 'Uyarılar'; Değişim = $(if ($Current.Warnings + $Current.Criticals -lt $Previous.Warnings + $Previous.Criticals) { 'İyileşti' } else { 'Kötüleşti' })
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
    param($Report)
    $trend = @(Save-PCFixerHistoryAndCompare -Report $Report)
    $Report | Add-Member -NotePropertyName Trend -NotePropertyValue $trend -Force
    if ($trend.Count) {
        Write-Host 'Önceki bakıma göre değişim' -ForegroundColor Cyan
        $trend | Format-Table -Wrap -AutoSize | Out-Host
    }
}
