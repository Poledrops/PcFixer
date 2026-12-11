#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\PdfReport.ps1')

function Assert-PdfTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function New-PdfFixture {
    param([bool]$DefenderOn = $true, [double]$FreeFraction = 0.5, [bool]$Unsigned = $false)
    $driverFindings = @()
    if ($Unsigned) { $driverFindings = @([pscustomobject]@{ Severity = 'Warning'; Class = 'NET'; Device = 'Ağ <b>kartı</b>'; Finding = 'İmzasız.' }) }
    [pscustomobject]@{
        Cancelled = $false
        Failed = $false
        Results = @(
            [pscustomobject]@{ Adım = 'Güvenlik ve güncelleme'; Durum = 'Tamamlandı'; Ayrıntı = 'Şğüıöç ÇĞİÖŞÜ <script>alert(1)</script>' }
            [pscustomobject]@{ Adım = 'Disk denetimi'; Durum = 'Atlandı'; Ayrıntı = 'Yönetici CMD gerekir.' }
        )
        Findings = @([pscustomobject]@{ Section = 'Disk'; Evidence = 'NTFS · 3'; Review = 'İnceleyin.' })
        DriverFindings = $driverFindings
        Recommendations = @([pscustomobject]@{ Section = 'GPU'; Evidence = 'Bulundu'; Review = 'Ölçün.' })
        Context = [pscustomobject]@{
            Compatibility = [pscustomobject]@{ WindowsFamily = 'Windows 11'; DisplayVersion = '26H2'; BuildNumber = 26300; IsAdministrator = $false }
            Profile = [pscustomobject]@{
                Hardware = [pscustomobject]@{ SystemManufacturer = 'Üretici'; SystemModel = 'Model'; FormFactor = 'Desktop'; InstalledRamBytes = 32GB
                    Processors = @([pscustomobject]@{ Name = 'CPU'; Cores = 6; LogicalProcessors = 12 }); GraphicsAdapters = @([pscustomobject]@{ Name = 'GPU'; DriverVersion = '1.0' }) }
                Memory = [pscustomobject]@{ AvailablePercent = 50; CommittedPercent = 40; AvailableBytes = 16GB; VisibleBytes = 32GB }
                Disk = [pscustomobject]@{ Volumes = @([pscustomobject]@{ DriveLetter = 'C'; BusType = 'NVMe'; MediaType = 'SSD'; SizeBytes = 100GB; FreeBytes = [int64](100GB * $FreeFraction) }) }
            }
            Health = [pscustomobject]@{
                Days = 7
                Defender = [pscustomobject]@{ Availability = 'Available'; RunningMode = 'Normal'; AntivirusEnabled = $DefenderOn; RealTimeProtectionEnabled = $DefenderOn; TamperProtectionEnabled = $true; SignaturesOutOfDate = $false; SignatureVersion = '1.0' }
                Firewall = [pscustomobject]@{ Availability = 'Available'; Profiles = @([pscustomobject]@{ Name = 'Public'; Enabled = $true; DefaultInboundAction = 'Block' }) }
                WindowsUpdate = [pscustomobject]@{ State = 'NotReported' }
                Reliability = [pscustomobject]@{ Availability = 'Available'; Signals = @([pscustomobject]@{ Signal = 'DiskIo'; ObservedCount = 0 }, [pscustomobject]@{ Signal = 'FileSystemNtfs'; ObservedCount = 0 }) }
            }
            Storage = [pscustomobject]@{ PhysicalDisks = [pscustomobject]@{ InventoryState = 'Available'; Devices = @([pscustomobject]@{ ReportedHealth = 'Healthy' }) } }
            Performance = [pscustomobject]@{ ObservationSeconds = 4; Samples = @(
                [pscustomobject]@{ CpuPercent = 10; DiskBytesPerSecond = 1MB; AvailableRamMiB = 8192; DiskQueueLength = 1 }
                [pscustomobject]@{ CpuPercent = 20; DiskBytesPerSecond = 2MB; AvailableRamMiB = 8000; DiskQueueLength = 0 }) }
            Drivers = [pscustomobject]@{ SourceState = 'Available'; Drivers = @([pscustomobject]@{ Class = 'NET'; Device = 'Ağ'; Provider = 'X'; Version = '1'; Date = '2026-01-01'; IsSigned = (-not $Unsigned) }); Findings = $driverFindings }
        }
    }
}

# Değerlendirme kuralları
$good = New-PdfFixture
$verdict = Get-PCFixerOverallVerdict -Items @(Get-PCFixerAssessmentItems -Report $good)
Assert-PdfTest ($verdict.Level -eq 'ok') 'A healthy system must yield an ok verdict.'
$diskEvidence = New-PdfFixture
$diskEvidence.Context.Health.Reliability.Signals[1].ObservedCount = 3
$diskEvidence.Context.Storage.PhysicalDisks.Devices[0] | Add-Member -NotePropertyName Observations -NotePropertyValue @('UncorrectedErrorsReported')
$findings = @(Get-PCFixerAssessmentItems $diskEvidence)
Assert-PdfTest (@($findings | Where-Object { $_.Level -eq 'warn' -and $_.Area -in @('NTFS dosya sistemi','Düzeltilemeyen disk hataları') }).Count -eq 2) 'NTFS and uncorrected errors must warn even with otherwise healthy storage.'
$gaps = New-PdfFixture
$gaps.Context.Profile.Memory.AvailablePercent = $null
$gaps.Context.Profile.Memory.CommittedPercent = 95
$gaps.Context | Add-Member -NotePropertyName Battery -NotePropertyValue ([pscustomobject]@{ SourceState = 'Unavailable' })
$gapItems = @(Get-PCFixerAssessmentItems $gaps)
$gapVerdict = Get-PCFixerOverallVerdict $gapItems
Assert-PdfTest ($gapVerdict.Level -eq 'warn' -and $gapVerdict.MissingAreas -contains 'Bellek' -and $gapVerdict.MissingAreas -contains 'Pil') 'Unknown RAM or battery data must not erase known high commit pressure.'
$noDefender = Get-PCFixerOverallVerdict -Items @(Get-PCFixerAssessmentItems -Report (New-PdfFixture -DefenderOn $false))
Assert-PdfTest ($noDefender.Level -eq 'crit') 'Disabled Defender must be critical.'
$lowDisk = @(Get-PCFixerAssessmentItems -Report (New-PdfFixture -FreeFraction 0.05) | Where-Object { $_.Area -like 'C:*' })[0]
Assert-PdfTest ($lowDisk.Level -eq 'crit') 'Under 10 percent free space must be critical.'
$midDisk = @(Get-PCFixerAssessmentItems -Report (New-PdfFixture -FreeFraction 0.15) | Where-Object { $_.Area -like 'C:*' })[0]
Assert-PdfTest ($midDisk.Level -eq 'warn') 'Under 20 percent free space must be a warning.'
$unsigned = Get-PCFixerOverallVerdict -Items @(Get-PCFixerAssessmentItems -Report (New-PdfFixture -Unsigned $true))
Assert-PdfTest ($unsigned.Level -eq 'warn') 'Unsigned drivers must be a warning.'
$bare = [pscustomobject]@{ Cancelled = $false; Failed = $false; Results = @(); Findings = @(); DriverFindings = @(); Recommendations = @() }
$bareVerdict = Get-PCFixerOverallVerdict -Items @(Get-PCFixerAssessmentItems -Report $bare)
Assert-PdfTest ($bareVerdict.Level -eq 'incomplete' -and $bareVerdict.MissingAreas -contains 'Microsoft Defender' -and $bareVerdict.MissingAreas -contains 'Sistem olay günlüğü') 'A report without context must expose missing coverage.'
$missing = New-PdfFixture -DefenderOn $false
$missing.Context.Health.Reliability.Availability = 'Partial'
$criticalWithGaps = Get-PCFixerOverallVerdict -Items @(Get-PCFixerAssessmentItems $missing)
Assert-PdfTest ($criticalWithGaps.Level -eq 'crit' -and $criticalWithGaps.MissingAreas -contains 'Sistem olay günlüğü') 'Incomplete coverage must coexist with critical findings.'
$chart = New-PCFixerColumnChartSvg -Values @($null, 0) -Unit '%' -Max 100
Assert-PdfTest ($chart.Contains('>—</text>') -and $chart.Contains('>0</text>')) 'Missing samples must remain distinct from measured zeros.'

$priorityReport = New-PdfFixture -DefenderOn $false -FreeFraction 0.08 -Unsigned $true
$priorityReport.Context.Health.WindowsUpdate.State = 'Required'
$priorities = @(Get-PCFixerMaintenancePriorities -Items @(Get-PCFixerAssessmentItems $priorityReport))
Assert-PdfTest ($priorities.Count -eq 3) 'The maintenance summary shows at most three findings.'
Assert-PdfTest (($priorities.Level -join ',') -eq 'crit,crit,warn') 'Critical findings must precede warnings.'
Assert-PdfTest ($priorities[1].Area -eq 'C: sürücüsü' -and $priorities[1].NextStep.Contains('Depolama')) 'The low disk result must include a drive-specific action.'
$priorityHtml = New-PCFixerPdfHtml -Report $priorityReport
$summaryIndex = $priorityHtml.IndexOf('Şimdi ne yapmalıyım?')
Assert-PdfTest ($summaryIndex -ge 0 -and $summaryIndex -lt $priorityHtml.IndexOf('Genel değerlendirme')) 'The action summary must appear before the report details.'
Assert-PdfTest ($priorityHtml.Contains('Sıradaki adım') -and $priorityHtml.Contains('Sistem &gt; Depolama')) 'The next step must be present and HTML-encoded.'
$storageReport = New-PdfFixture
$storageReport.Context.Storage.PhysicalDisks.Devices[0].ReportedHealth = 'Unhealthy'
$diskPriorities = @(Get-PCFixerMaintenancePriorities -Items @(Get-PCFixerAssessmentItems $storageReport))
Assert-PdfTest ($diskPriorities.Count -eq 1 -and $diskPriorities[0].Level -eq 'crit' -and $diskPriorities[0].NextStep.Contains('yedeğini')) 'An unhealthy physical disk must surface a backup-related action.'
$good | Add-Member -NotePropertyName NativeChecks -NotePropertyValue @([pscustomobject]@{
    Stage = 'CHKDSK'; Tool = 'chkdsk.exe'; Volume = 'C:'; ExitCode = 1; State = 'Finding'; Status = 'Bulgu'; Detail = 'Dosya sistemi bulgusu'; NextStep = 'Yedeği kontrol edin.'
})
$nativeHtml = New-PCFixerPdfHtml -Report $good
Assert-PdfTest ($nativeHtml.Contains('Windows araçları') -and $nativeHtml.Contains('chkdsk.exe') -and $nativeHtml.Contains('Yedeği kontrol edin.')) 'The PDF source must render the native result and its next step.'
$good.PSObject.Properties.Remove('NativeChecks')

# Pil
function New-BatteryReport { param([double]$Wear)
    $r = New-PdfFixture
    $r.Context | Add-Member -NotePropertyName Battery -NotePropertyValue ([pscustomobject]@{ SourceState = 'Available'
        Batteries = @([pscustomobject]@{ ChargePercent = 80; HealthPercent = 100 - $Wear; WearPercent = $Wear; CycleCount = 321 })
        Findings = @($(if ($Wear -ge 30) { [pscustomobject]@{ Severity = 'Warning'; Finding = 'x' } }))
    })
    $r
}
Assert-PdfTest (@(Get-PCFixerAssessmentItems -Report (New-BatteryReport 40) | Where-Object { $_.Area -eq 'Pil' -and $_.Level -eq 'warn' }).Count -eq 1) 'Heavy battery wear must warn.'
Assert-PdfTest (@(Get-PCFixerAssessmentItems -Report (New-BatteryReport 5) | Where-Object { $_.Area -eq 'Pil' -and $_.Level -eq 'ok' }).Count -eq 1) 'A healthy battery must be ok.'
Assert-PdfTest (@(Get-PCFixerAssessmentItems -Report $good | Where-Object Area -eq 'Pil').Count -eq 0) 'Desktops must not show a battery item.'
$batteryHtml = New-PCFixerPdfHtml -Report (New-BatteryReport 40)
Assert-PdfTest ($batteryHtml.Contains('Pil durumu') -and $batteryHtml.Contains('321') -and -not (New-PCFixerPdfHtml -Report $good).Contains('Pil durumu')) 'Battery section must appear only when a battery exists.'

# HTML
$html = New-PCFixerPdfHtml -Report (New-PdfFixture -Unsigned $true) -Now ([datetime]::new(2026, 12, 1, 22, 30, 0))
foreach ($needle in @('ŞğüıöçÇĞİÖŞÜ'.Substring(0, 0), 'charset="utf-8"', '@page', 'Sayfa " counter(page)', '01 Aralık 2026 22:30', 'Genel değerlendirme', 'Sürücü durumu')) {
    Assert-PdfTest ($html.Contains($needle)) ("HTML is missing: " + $needle)
}
Assert-PdfTest ($html.Contains('ÇĞİÖŞÜ') -and $html.Contains('Şğüıöç')) 'Turkish characters must survive into the HTML.'
Assert-PdfTest (-not $html.Contains('<script>') -and $html.Contains('&lt;script&gt;')) 'Report values must be HTML-encoded.'
Assert-PdfTest (-not $html.Contains('<b>kartı</b>') -and $html.Contains('&lt;b&gt;kartı')) 'Driver names must be HTML-encoded.'
Assert-PdfTest ($html.Contains('<td>İmzalar güncel</td><td>Evet</td>') -and $html.Contains('<td>Etkin | varsayılan gelen: Engelle</td>')) 'Known Defender and firewall states must render as read.'
$unknownSecurity = [pscustomobject]@{ Context = [pscustomobject]@{ Health = [pscustomobject]@{
    Defender = [pscustomobject]@{ RunningMode = 'Normal'; AntivirusEnabled = $true; RealTimeProtectionEnabled = $true; SignaturesOutOfDate = $null }
    Firewall = [pscustomobject]@{ Availability = 'Unavailable'; Profiles = @([pscustomobject]@{ Name = 'Private'; Enabled = $null; DefaultInboundAction = $null }) }
} } }
$unknownHtml = New-PCFixerPdfHtml -Report $unknownSecurity
Assert-PdfTest ($unknownHtml.Contains('<td>İmzalar güncel</td><td>-</td>')) 'Unknown signature freshness must not render as up to date.'
Assert-PdfTest ($unknownHtml.Contains('<td>- | varsayılan gelen: -</td>') -and -not $unknownHtml.Contains('Kapalı |')) 'An unread firewall profile must not render as disabled.'
$noContext = New-PCFixerPdfHtml -Report $bare
Assert-PdfTest ($noContext.Contains('Kayıt yok.')) 'Empty tables must say so.'
Assert-PdfTest (-not $noContext.Contains('Önceki bakıma göre')) 'No trend section without a trend.'
$withTrend = New-Object psobject; foreach ($p in (New-PdfFixture -Unsigned $false).PSObject.Properties) { $withTrend | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }
$withTrend | Add-Member -NotePropertyName Trend -NotePropertyValue @([pscustomobject]@{ Alan = 'C: boş alan'; Değişim = 'Azaldı'; Ayrıntı = '%50 -> %8 <x>' })
$trendHtml = New-PCFixerPdfHtml -Report $withTrend
Assert-PdfTest ($trendHtml.Contains('Önceki bakıma göre değişim') -and $trendHtml.Contains('Azaldı') -and $trendHtml.Contains('&lt;x&gt;')) 'Trend section must render encoded rows.'

# PDF dosyası
$directory = Join-Path ([IO.Path]::GetTempPath()) ('pcfixer-pdf-test-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($directory)
try {
    foreach ($case in @(
        @{ Path = (Join-Path $directory 'rapor.txt'); Why = 'extension' }
        @{ Path = (Join-Path $directory 'yok\rapor.pdf'); Why = 'missing folder' }
    )) {
        $rejected = $false
        try { [void](Export-PCFixerPdfReport -Report $good -Path $case.Path) } catch { $rejected = $true }
        Assert-PdfTest $rejected ('PDF export must reject: ' + $case.Why)
    }
    if (Get-PCFixerEdgePath) {
        $target = Join-Path $directory 'rapor.pdf'
        $saved = Export-PCFixerPdfReport -Report (New-PdfFixture -Unsigned $true) -Path $target
        $bytes = [IO.File]::ReadAllBytes($saved)
        Assert-PdfTest ($bytes.Length -gt 5000 -and [Text.Encoding]::ASCII.GetString($bytes, 0, 5) -eq '%PDF-') 'Edge must produce a real PDF.'
        $rejected = $false
        try { [void](Export-PCFixerPdfReport -Report $good -Path $target) } catch { $rejected = $true }
        Assert-PdfTest ($rejected -and [IO.File]::ReadAllBytes($target).Length -eq $bytes.Length) 'An existing PDF must never be overwritten.'
        $left = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'pcfixer-pdf-*' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne (Split-Path -Leaf $directory) -and $_.LastWriteTime -gt (Get-Date).AddMinutes(-2) })
        Assert-PdfTest ($left.Count -eq 0) 'Temporary rendering folders must be removed.'
    }
    else { Write-Host 'Edge bulunamadı, gerçek PDF üretimi atlandı.' }

    # Çıktı kaydetme: -NoPdf ve yol yok ise hiçbir şey yazılmaz.
    $before = @(Get-ChildItem -LiteralPath $directory).Count
    Save-PCFixerMaintenanceOutputs -Report $good -NoPdf
    Assert-PdfTest (@(Get-ChildItem -LiteralPath $directory).Count -eq $before) '-NoPdf must not write files.'
    Save-PCFixerMaintenanceOutputs -Report $good -ReportPath (Join-Path $directory 'missing\report.pdf') 6>$null
    Assert-PdfTest ($good.ReportOutputs[0].Required -and $good.ReportOutputs[0].State -eq 'Failed') 'An explicit PDF failure must remain available after host output is suppressed.'
}
finally { Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host 'PDF report tests passed (assessment rules, Turkish text, HTML encoding, real PDF, no overwrite and cleanup).'
