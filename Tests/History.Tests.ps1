#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\Assessment.ps1')
. (Join-Path $PSScriptRoot '..\Modules\PdfReport.ps1')
. (Join-Path $PSScriptRoot '..\Modules\History.ps1')
. (Join-Path $PSScriptRoot '..\Modules\ReportExport.ps1')

function Assert-HistoryTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function New-Report {
    param([double]$FreePercent, [double]$Memory = 50)
    [pscustomobject]@{
        Cancelled = $false; Failed = $false; Results = @()
        Context = [pscustomobject]@{
            Profile = [pscustomobject]@{
                Disk = [pscustomobject]@{ Volumes = @([pscustomobject]@{ DriveLetter = 'C'; SizeBytes = 1000GB; FreeBytes = [long](10GB * $FreePercent) }) }
                Memory = [pscustomobject]@{ AvailablePercent = $Memory; CommittedPercent = 40 }
            }
        }
    }
}

function New-HistoryTestEntry {
    param([datetime]$Time, [int]$Warnings, [int]$Criticals, [hashtable]$Drives)
    [pscustomobject]@{
        Date = $Time.ToUniversalTime().ToString('o')
        Warnings = $Warnings
        Criticals = $Criticals
        Volumes = @(foreach ($drive in $Drives.Keys) { [pscustomobject]@{ Drive = $drive; FreePercent = $Drives[$drive] } })
    }
}

$dir = Join-Path ([IO.Path]::GetTempPath()) ('pcfixer-history-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
try {
    $path = Join-Path $dir 'sub\history.json'
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 0) 'Missing history must read as empty.'

    $first = @(Save-PCFixerHistoryAndCompare -Report (New-Report 50) -Path $path)
    Assert-HistoryTest ($first.Count -eq 0) 'First run has nothing to compare.'
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 1) 'First run must be stored.'

    $second = @(Save-PCFixerHistoryAndCompare -Report (New-Report 8 -Memory 30) -Path $path)
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 2) 'Second run must be appended.'
    Assert-HistoryTest (@($second | Where-Object { $_.Alan -eq 'Genel durum' -and $_.Değişim -eq 'Kötüleşti' }).Count -eq 1) 'Verdict regression must be reported.'
    Assert-HistoryTest (@($second | Where-Object { $_.Alan -eq 'C: boş alan' -and $_.Değişim -eq 'Azaldı' }).Count -eq 1) 'Free space drop must be reported.'
    Assert-HistoryTest (@($second | Where-Object Alan -eq 'Kullanılabilir bellek').Count -eq 1) 'Large memory change must be reported.'

    $critical = [pscustomobject]@{ Verdict = 'crit'; Warnings = 0; Criticals = 1; Volumes = @(); AvailableMemoryPercent = $null }
    $warning = [pscustomobject]@{ Verdict = 'warn'; Warnings = 1; Criticals = 0; Volumes = @(); AvailableMemoryPercent = $null }
    $improved = @(Compare-PCFixerHistory -Previous $critical -Current $warning)
    Assert-HistoryTest (($improved.Değişim -join ',') -eq 'İyileşti,İyileşti') 'A critical finding changing to a warning must improve both rows for legacy entries.'
    $healthy = [pscustomobject]@{ Verdict = 'ok'; Warnings = 0; Criticals = 0; Volumes = @(); AvailableMemoryPercent = $null; MissingAreas = @() }
    $partial = [pscustomobject]@{ Verdict = 'incomplete'; Warnings = 0; Criticals = 0; Volumes = @(); AvailableMemoryPercent = $null; MissingAreas = @('Defender') }
    $differentScope = @(Compare-PCFixerHistory -Previous $healthy -Current $partial)
    Assert-HistoryTest ($differentScope[0].Değişim -eq 'Kapsam değişti' -and $differentScope[1].Ayrıntı -match 'Defender') 'Coverage changes must be visible without reporting a health improvement or regression.'

    $cancelled = New-Report 50; $cancelled.Cancelled = $true
    Assert-HistoryTest (@(Save-PCFixerHistoryAndCompare -Report $cancelled -Path $path).Count -eq 0 -and @(Read-PCFixerHistory -Path $path).Count -eq 2) 'Cancelled runs must not be recorded.'

    for ($i = 0; $i -lt 55; $i++) { $null = Add-PCFixerHistoryEntry -Snapshot (New-PCFixerHistorySnapshot -Report (New-Report 50)) -Path $path }
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 50) 'History must be capped at 50 entries.'

    $original = [IO.File]::ReadAllText($path)
    $hold = [IO.File]::Open($path, 'Open', 'Read', 'Read')
    try {
        $replaceFailed = $false
        try { $null = Add-PCFixerHistoryEntry -Snapshot (New-PCFixerHistorySnapshot -Report (New-Report 20)) -Path $path }
        catch [IO.IOException] { $replaceFailed = $true }
        Assert-HistoryTest ($replaceFailed -and [IO.File]::ReadAllText($path) -ceq $original) 'A failed replacement must preserve the existing history.'
    }
    finally { $hold.Dispose() }

    [IO.File]::WriteAllText($path, '{bozuk', [Text.Encoding]::UTF8)
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 0) 'Corrupt history must read as empty.'
    Assert-HistoryTest ((ConvertTo-Json -InputObject (New-PCFixerHistorySnapshot -Report (New-Report 50)) -Depth 5) -notmatch 'Machine|User') 'Snapshot must not hold identifiers.'

    $localTime = [datetime]::new(2026, 12, 2, 18, 0, 0, [DateTimeKind]::Local)
    $chartEntries = @(
        New-HistoryTestEntry $localTime.AddDays(-29) 2 1 @{ C = 39.5; D = 80 }
        New-HistoryTestEntry $localTime.AddDays(-15) 4 2 @{ C = 25 }
        New-HistoryTestEntry $localTime.AddHours(-1) 0 1 @{ C = 0; D = 72.5; E = 101 }
        New-HistoryTestEntry $localTime.AddHours(-2) 7 3 @{ C = 5; D = 74 }
        New-HistoryTestEntry $localTime.AddDays(-30) 99 99 @{ Z = 100 }
        New-HistoryTestEntry $localTime.AddMinutes(1) 99 99 @{ Z = 100 }
        [pscustomobject]@{ Date = 'invalid'; Volumes = @() }
    )
    $historyTrend = Get-PCFixerHistoryTrend -Entries $chartEntries -Now $localTime
    Assert-HistoryTest (($historyTrend.Days.Offset -join ',') -eq '0,14,29') 'The 30-day timeline includes its end dates and preserves gaps between maintenance days.'
    $today = $historyTrend.Days[-1]
    Assert-HistoryTest ($today.Warnings -eq 0 -and $today.Volumes['C'] -eq 0 -and $today.Volumes['D'] -eq 72.5) 'The newest daily observation replaces older observations and preserves zero values.'
    Assert-HistoryTest (-not $historyTrend.Days[1].Volumes.ContainsKey('D') -and -not $today.Volumes.ContainsKey('E')) 'Missing and out-of-range disk measurements are excluded.'
    $chartMarkup = New-PCFixerHistoryTrendHtml $historyTrend
    Assert-HistoryTest (([regex]::Matches($chartMarkup, 'role="img"')).Count -eq 2 -and $chartMarkup.Contains('02.12.2026 · 0%') -and -not $chartMarkup.Contains('>Z:')) 'Both trend plots render with bounded daily data and genuine zero measurements.'
    $emptyMarkup = New-PCFixerHistoryTrendHtml (Get-PCFixerHistoryTrend -Entries @() -Now $localTime)
    Assert-HistoryTest ($emptyMarkup.Contains('kayıtlı bakım yok') -and -not $emptyMarkup.Contains('<svg')) 'An empty history must explain why the chart has no points.'

    $maintenanceReport = New-Report 14
    foreach ($property in @('Findings', 'DriverFindings', 'Recommendations')) {
        $maintenanceReport | Add-Member -NotePropertyName $property -NotePropertyValue @()
    }
    Add-PCFixerReportTrend -Report $maintenanceReport -Path $path
    Assert-HistoryTest ($maintenanceReport.HistoryTrend.Days.Count -eq 1) 'Maintenance attaches the latest saved entry to its history chart.'
    $backups = @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($path), 'history.json.corrupt.*'))
    Assert-HistoryTest ($backups.Count -eq 1 -and [IO.File]::ReadAllText($backups[0]) -eq '{bozuk') 'A corrupt history file must be preserved when recording resumes.'
    $validEntry = @(Read-PCFixerHistory -Path $path)[0]
    $mixedJson = ConvertTo-Json -InputObject @($validEntry,[pscustomobject]@{ Date = '2026-12-01T12:00:00Z' },$null) -Depth 6
    [IO.File]::WriteAllText($path, $mixedJson)
    $null = Save-PCFixerHistoryAndCompare -Report (New-Report 33) -Path $path
    $backups = @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($path), 'history.json.corrupt.*'))
    $matching = @($backups | Where-Object { [IO.File]::ReadAllText($_) -ceq $mixedJson })
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 2 -and $matching.Count -eq 1) 'Wrong schema must back up the whole file and retain every valid entry.'
    $trailingContent = '[],"Extra":[]'
    [IO.File]::WriteAllText($path, $trailingContent)
    $null = Save-PCFixerHistoryAndCompare -Report (New-Report 34) -Path $path
    $backups = @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($path), 'history.json.corrupt.*'))
    $matching = @($backups | Where-Object { [IO.File]::ReadAllText($_) -ceq $trailingContent })
    Assert-HistoryTest (@(Read-PCFixerHistory -Path $path).Count -eq 1 -and $matching.Count -eq 1) 'A history file with trailing content must be preserved verbatim before replacement.'
    $maintenanceHtml = Export-PCFixerMaintenanceReport -Report $maintenanceReport -Path (Join-Path $dir 'maintenance.html')
    Assert-HistoryTest (([IO.File]::ReadAllText($maintenanceHtml)).Contains('Son 30 günün bakım trendi')) 'Maintenance HTML includes the chart.'
    Assert-HistoryTest ((New-PCFixerPdfHtml -Report $maintenanceReport).Contains('Son 30 günün bakım trendi')) 'Maintenance PDF markup includes the chart.'
    $historyHtml = Export-PCFixerHistoryReport -Entries @(Read-PCFixerHistory -Path $path) -Path (Join-Path $dir 'history.html')
    Assert-HistoryTest (([Net.WebUtility]::HtmlDecode([IO.File]::ReadAllText($historyHtml))).Contains('PCFixer bakım geçmişi')) 'The stored history can be exported without running maintenance.'
}
finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host 'History tests passed (append, compare, cap, cancelled run, 30-day window, data gaps and chart export).'
