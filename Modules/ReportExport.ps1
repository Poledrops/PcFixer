function ConvertTo-PCFixerCellText {
    param($Value)

    if ($null -eq $Value) { return '' }
    if ($Value -is [array]) { return (($Value | ForEach-Object { ConvertTo-PCFixerCellText $_ }) -join ', ') }
    if ($Value -is [ValueType] -or $Value -is [string]) { return [string]$Value }
    $pairs = foreach ($property in $Value.PSObject.Properties) {
        '{0}={1}' -f $property.Name, (ConvertTo-PCFixerCellText $property.Value)
    }
    $pairs -join '; '
}

function ConvertTo-PCFixerHtmlTable {
    param([string]$Title, [AllowNull()][object[]]$Rows)

    $items = @($Rows | Where-Object { $null -ne $_ })
    $builder = [Text.StringBuilder]::new()
    [void]$builder.AppendFormat('<h2>{0}</h2>', [Net.WebUtility]::HtmlEncode($Title))
    if ($items.Count -eq 0) { [void]$builder.Append('<p class="empty">Kayıt yok.</p>'); return $builder.ToString() }
    $columns = @($items[0].PSObject.Properties.Name)
    [void]$builder.Append('<div class="scroll"><table><thead><tr>')
    foreach ($column in $columns) { [void]$builder.AppendFormat('<th>{0}</th>', [Net.WebUtility]::HtmlEncode($column)) }
    [void]$builder.Append('</tr></thead><tbody>')
    foreach ($item in $items) {
        [void]$builder.Append('<tr>')
        foreach ($column in $columns) {
            $text = ConvertTo-PCFixerCellText $item.$column
            [void]$builder.AppendFormat('<td>{0}</td>', [Net.WebUtility]::HtmlEncode($text))
        }
        [void]$builder.Append('</tr>')
    }
    [void]$builder.Append('</tbody></table></div>')
    $builder.ToString()
}

function ConvertTo-PCFixerMaintenanceHtml {
    param($Export)

    $status = if ($Export.Cancelled) { 'Durduruldu' } elseif ($Export.Failed) { 'Hata var' } else { 'Tamamlandı' }
    $sections = @(
        ConvertTo-PCFixerHtmlTable 'Genel değerlendirme' @([pscustomobject]@{ Durum = $Export.Assessment.Title; Ayrıntı = $Export.Assessment.Text })
        ConvertTo-PCFixerHtmlTable 'Adım sonuçları' $Export.Results
        if ($Export.NativeChecks.Count) { ConvertTo-PCFixerHtmlTable 'Windows araçları' $Export.NativeChecks }
        ConvertTo-PCFixerHtmlTable 'Güvenlik bulguları' $Export.Findings
        ConvertTo-PCFixerHtmlTable 'Sürücü bulguları' $Export.DriverFindings
        ConvertTo-PCFixerHtmlTable 'Sistem önerileri' $Export.Recommendations
        if ($Export.PSObject.Properties['GamingMetrics']) {
            ConvertTo-PCFixerHtmlTable 'Oyun ve sistem sayaçları' $Export.GamingMetrics
            ConvertTo-PCFixerHtmlTable 'Oyun kararlılığı olayları' $Export.GamingEvents
        }
        if ($Export.PSObject.Properties['DisplayRefresh']) {
            ConvertTo-PCFixerHtmlTable 'Ekran yenileme hızı' $Export.DisplayRefresh
        }
        if ($Export.PSObject.Properties['HistoryTrend']) {
            New-PCFixerHistoryTrendHtml $Export.HistoryTrend
        }
        if ($Export.Trend.Count) { ConvertTo-PCFixerHtmlTable 'Önceki bakıma göre değişim' $Export.Trend }
    ) -join "`n"
    $meta = '{0} · {1} · {2}' -f $Export.GeneratedUtc, $Export.Windows, $status
    New-PCFixerHtmlDocument -Title 'PCFixer bakım raporu' -Meta $meta -Sections $sections
}

function New-PCFixerHtmlDocument {
    param([string]$Title, [string]$Meta, [string]$Sections)

    $safeTitle = [Net.WebUtility]::HtmlEncode($Title)
@"
<!doctype html>
<html lang="tr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$safeTitle</title>
<style>
:root { --bg:#fff; --fg:#1b1f24; --muted:#59636e; --line:#d1d9e0; --head:#f6f8fa; --accent:#0969da; }
@media (prefers-color-scheme: dark) { :root { --bg:#0d1117; --fg:#e6edf3; --muted:#8b949e; --line:#30363d; --head:#161b22; --accent:#4493f8; } }
body { margin:0; padding:24px 16px; background:var(--bg); color:var(--fg); font:15px/1.5 system-ui,"Segoe UI",sans-serif; }
main { max-width:1000px; margin:0 auto; }
h1 { margin:0 0 4px; font-size:1.6rem; }
h2 { margin:28px 0 8px; font-size:1.1rem; color:var(--accent); }
h3 { margin:16px 0 6px; font-size:1rem; }
.meta, .empty, .muted { color:var(--muted); margin:0; }
.scroll { overflow-x:auto; }
table { border-collapse:collapse; width:100%; }
th, td { text-align:left; vertical-align:top; padding:6px 10px; border:1px solid var(--line); }
th { background:var(--head); }
</style>
</head>
<body>
<main>
<h1>$safeTitle</h1>
<p class="meta">$([Net.WebUtility]::HtmlEncode($Meta))</p>
$Sections
</main>
</body>
</html>
"@
}

function Get-PCFixerNewReportPath {
    param([string]$Path)

    $full = [IO.Path]::GetFullPath($Path)
    $directory = [IO.Path]::GetDirectoryName($full)
    if (-not [IO.Directory]::Exists($directory)) { throw 'Rapor klasörü bulunamadı. Önce klasörü oluşturun.' }
    if ([IO.File]::Exists($full) -or [IO.Directory]::Exists($full)) { throw 'Rapor dosyası zaten var. Üzerine yazılmaz, yeni bir ad seçin.' }
    $full
}

function Write-PCFixerNewReportFile {
    param([string]$Path, [string]$Text)

    $temporary = Join-Path ([IO.Path]::GetDirectoryName($Path)) ('.pcfixer-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temporary, $Text, [Text.UTF8Encoding]::new($false))
        [IO.File]::Move($temporary, $Path)
    }
    finally { [IO.File]::Delete($temporary) }
    $Path
}

function Export-PCFixerHistoryReport {
    param([object[]]$Entries, [Parameter(Mandatory)][string]$Path)

    if ([IO.Path]::GetExtension($Path) -ne '.html') { throw 'Bakım geçmişi grafiği için rapor yolu .html ile bitmelidir.' }
    $full = Get-PCFixerNewReportPath -Path $Path
    $history = Get-PCFixerHistoryTrend -Entries $Entries
    $html = New-PCFixerHtmlDocument -Title 'PCFixer bakım geçmişi' -Meta 'Yerel bakım kayıtları' -Sections (New-PCFixerHistoryTrendHtml $history)
    Write-PCFixerNewReportFile -Path $full -Text $html
}

function Get-PCFixerMaintenanceReportData {
    param([Parameter(Mandatory)]$Report)
    $compatibility = Get-PCFixerCompatibility
    $items = @(Get-PCFixerAssessmentItems -Report $Report)
    $export = [pscustomobject]@{
        GeneratedUtc = [datetime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss') + ' UTC'
        Windows = ('{0} {1}' -f $compatibility.WindowsFamily, $compatibility.BuildNumber).Trim()
        Cancelled = [bool]$Report.Cancelled
        Failed = [bool]$Report.Failed
        Assessment = Get-PCFixerOverallVerdict -Items $items
        Results = @($Report.Results)
        NativeChecks = @(Get-PCFixerList $Report 'NativeChecks')
        Trend = @(Get-PCFixerList $Report 'Trend')
        Findings = @($Report.Findings)
        DriverFindings = @($Report.DriverFindings)
        Recommendations = @($Report.Recommendations)
    }
    if ($Report.PSObject.Properties['Context'] -and $Report.Context.PSObject.Properties['Gaming'] -and $Report.Context.Gaming) {
        $export | Add-Member -NotePropertyName GamingMetrics -NotePropertyValue $Report.Context.Gaming.Summary
        $export | Add-Member -NotePropertyName GamingEvents -NotePropertyValue $Report.Context.Gaming.Events
        if ($Report.Context.Gaming.PSObject.Properties['DisplayRefresh']) {
            $export | Add-Member -NotePropertyName DisplayRefresh -NotePropertyValue @($Report.Context.Gaming.DisplayRefresh)
        }
    }
    $export
}

# Writes a new .html or .json report. Existing files are never overwritten.
function Export-PCFixerMaintenanceReport {
    param([Parameter(Mandatory)]$Report, [Parameter(Mandatory)][string]$Path)

    $extension = [IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($extension -notin @('.html', '.json')) { throw 'Rapor yolu .html veya .json ile bitmelidir.' }
    $full = Get-PCFixerNewReportPath -Path $Path
    $export = Get-PCFixerMaintenanceReportData -Report $Report
    if ($extension -eq '.html' -and $Report.PSObject.Properties['HistoryTrend']) {
        $export | Add-Member -NotePropertyName HistoryTrend -NotePropertyValue $Report.HistoryTrend
    }
    $text = if ($extension -eq '.json') { ConvertTo-Json -InputObject $export -Depth 8 }
            else { ConvertTo-PCFixerMaintenanceHtml $export }
    Write-PCFixerNewReportFile -Path $full -Text $text
}
