#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\PdfReport.ps1')
. (Join-Path $PSScriptRoot '..\Modules\ReportExport.ps1')

function Assert-ExportTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Get-PCFixerCompatibility { [pscustomobject]@{ WindowsFamily = 'Windows 11'; BuildNumber = 26300 } }

$report = [pscustomobject]@{
    Cancelled = $false
    Failed = $false
    Results = @([pscustomobject]@{ Adım = 'Test <b>'; Durum = 'Tamamlandı'; Ayrıntı = 'a & b' })
    NativeChecks = @([pscustomobject]@{ Stage = 'DISM'; Tool = 'dism.exe'; Volume = $null; ExitCode = 0; State = 'Unknown'; Status = 'Eksik ölçüm'; Detail = 'Sonuç okunamadı.'; NextStep = 'DISM çıktısını inceleyin.' })
    Findings = @()
    DriverFindings = @([pscustomobject]@{ Severity = 'Warning'; Device = 'Aygıt'; Finding = 'İmzasız' })
    Recommendations = @([pscustomobject]@{ Area = 'RAM'; Tags = @('x', 'y') })
    Context = [pscustomobject]@{
        Profile = [pscustomobject]@{
            Disk = [pscustomobject]@{ Volumes = @([pscustomobject]@{ DriveLetter = 'C'; SizeBytes = 100GB; FreeBytes = 0 }) }
            Memory = [pscustomobject]@{ AvailablePercent = $null; CommittedPercent = 75 }
        }
        Battery = [pscustomobject]@{ SourceState = 'Available'; Batteries = @([pscustomobject]@{ WearPercent = 25 }) }
    }
}
$directory = Join-Path ([IO.Path]::GetTempPath()) ('pcfixer-export-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($directory)
try {
    $html = Export-PCFixerMaintenanceReport -Report $report -Path (Join-Path $directory 'rapor.html')
    $text = [IO.File]::ReadAllText($html, [Text.Encoding]::UTF8)
    Assert-ExportTest ($text -match '<!doctype html>' -and $text -match 'Windows 11 26300') 'HTML report must be a complete page with the Windows build.'
    Assert-ExportTest ($text -notmatch '<b>' -and $text -match 'Test &lt;b&gt;' -and $text -match 'a &amp; b') 'Report values must be HTML-encoded.'
    Assert-ExportTest ($text -match 'İmzasız' -and $text -match 'x, y') 'Findings and array values must be rendered.'
    Assert-ExportTest ($text -match 'Kayıt yok') 'Empty sections must say so.'
    $decoded = [Net.WebUtility]::HtmlDecode($text)
    Assert-ExportTest ($decoded -match 'Eksik ölçüm' -and $decoded -match 'Windows araçları' -and $decoded -match 'DISM çıktısını inceleyin') 'HTML must report coverage and native findings.'

    $json = Export-PCFixerMaintenanceReport -Report $report -Path (Join-Path $directory 'rapor.json')
    $parsed = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($json, [Text.Encoding]::UTF8))
    Assert-ExportTest (@($parsed.Results).Count -eq 1 -and $parsed.Failed -eq $false) 'JSON report must round-trip.'
    Assert-ExportTest ($parsed.Assessment.Level -eq 'crit' -and $parsed.NativeChecks[0].Tool -eq 'dism.exe' -and $parsed.NativeChecks[0].ExitCode -eq 0) 'JSON must retain the assessment and structured native results.'
    Assert-ExportTest ($parsed.Measurements.Volumes[0].FreeBytes -eq 0 -and $null -eq $parsed.Measurements.Memory.AvailablePercent -and $parsed.Measurements.Battery.Batteries[0].WearPercent -eq 25 -and @($parsed.AssessmentItems).Count -gt 0) 'Export must retain measured zero, unavailable values, battery and assessment evidence.'
    Assert-ExportTest ($decoded.Contains('Değerlendirme ayrıntıları') -and $decoded.Contains('CommittedPercent') -and $decoded.Contains('WearPercent')) 'HTML must expose the measured values and itemized findings.'
    $bytes = [IO.File]::ReadAllBytes($json)
    Assert-ExportTest (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) 'JSON report must not start with a BOM.'

    foreach ($case in @(
        @{ Path = (Join-Path $directory 'rapor.html'); Why = 'overwrite' }
        @{ Path = (Join-Path $directory 'rapor.txt'); Why = 'extension' }
        @{ Path = (Join-Path $directory 'yok\rapor.html'); Why = 'missing folder' }
    )) {
        $rejected = $false
        try { [void](Export-PCFixerMaintenanceReport -Report $report -Path $case.Path) } catch { $rejected = $true }
        Assert-ExportTest $rejected ("Export must reject: " + $case.Why)
    }
    $before = [IO.File]::ReadAllText($html, [Text.Encoding]::UTF8)
    Assert-ExportTest ($before -eq $text) 'A rejected export must leave the existing file untouched.'
}
finally { Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host 'Report export tests passed (HTML encoding, JSON, no overwrite, extension and folder checks).'
