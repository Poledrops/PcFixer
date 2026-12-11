[CmdletBinding()]
param(
    [ValidateSet('Menu','Help','Profile','Hardware','Memory','Disk','Network','Startup','Performance',
        'Targets','Frames','Compare','PowerTrial','Gaming','GameBenchmark','DisplayRefresh','CleanupPreview','Cleanup','DiskCheck','DiskOptimization',
        'Integrity','ComponentStore','Status','Recover','Undo','Health','StorageHealth','FullAudit','ProcessTrace','Verify','AutoMaintenance','QuickCheck','IncidentTimeline','Troubleshoot','Drivers','Battery','History','AiDiagnosis')]
    [string]$Action = 'Menu',
    [string]$ReportPath,
    [switch]$NoPdf,
    [switch]$ApplyDisplayRefresh,
    [switch]$UndoDisplayRefresh,
    [string]$Path,
    [string]$Manifest,
    [string]$DpcPath,
    [string]$MeasurementsPath,
    [string]$PresentMonPath,
    [ValidateRange(0,30)][int]$CaptureDelaySeconds = 5,
    [string]$Application,
    [ValidateRange(1, [int]::MaxValue)][int]$ProcessId,
    [string]$SwapChain,
    [ValidateSet('Auto','PresentMon','Neutral')][string]$Format = 'Auto',
    [ValidateSet('Presented','Displayed','CpuFrame')][string]$Metric = 'Presented',
    [ValidatePattern('\A(?-i:[A-Za-z])\z')][string]$DriveLetter,
    [ValidateRange(1,30)][int]$EventDays = 7,
    [ValidateRange(5,300)][int]$DurationSeconds = 15,
    [ValidateRange(500,5000)][int]$SampleMilliseconds = 1000,
    [switch]$IncludeIo,
    [switch]$IncludeGpu,
    [string]$Id,
    [switch]$ProbeGateway,
    [switch]$Json,
    [string]$IncidentTime,
    [ValidateSet('Startup','DiskSpace','UnexpectedShutdown','GameStutter')][string]$Symptom
)

$ErrorActionPreference = 'Stop'
$durationSpecified = $PSBoundParameters.ContainsKey('DurationSeconds')
if ($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion -lt [version]'5.1') {
    throw 'PCFixer, Windows PowerShell 5.1 ile başlatılmalıdır. pcfixer.cmd dosyasını kullanın.'
}

# Elevated sessions must not autoload modules from users' PSModulePath entries.
$windowsModules = Join-Path $PSHOME 'Modules'
$machineModules = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)) 'WindowsPowerShell\Modules'
$env:PSModulePath = "$windowsModules;$machineModules"
foreach ($module in @('Assessment','Health','StorageHealth','Performance','StutterCounters','ProcessTrace','DisplayRefresh','Gaming','Transactions','Interface','Maintenance','Drivers','Battery','ReportExport','PdfReport','History','DiskUsage','Troubleshoot','AutomaticMaintenance','PowerTrial','Verification','Menu','AiSetup','AiDiagnosis')) {
    . (Join-Path $PSScriptRoot ("Modules\{0}.ps1" -f $module))
}

function Show-PCFixerHelp {
    Write-Host @'
PCFixer  |  Windows 10 / Windows 11

pcfixer.cmd                                  Renkli etkileşimli menü
pcfixer.cmd -Action AutoMaintenance           Güvenlik kontrollü otomatik bakım
pcfixer.cmd -Action AutoMaintenance -Json -NoPdf    Bakım raporunu JSON olarak konsola yaz
pcfixer.cmd -Action QuickCheck -Json          Disk alanı, güvenlik, güncelleme ve son olaylar
pcfixer.cmd -Action IncidentTimeline -EventDays 7   Çökme ve sistem olayları çizelgesi
pcfixer.cmd -Action IncidentTimeline -IncidentTime "2026-12-01 20:15"   Yerel saatin 15 dk çevresi
pcfixer.cmd -Action Troubleshoot -Symptom DiskSpace -DriveLetter C   Disk alanı ve klasör büyümesi
pcfixer.cmd -Action Troubleshoot -Symptom Startup   Açılış tanısı
pcfixer.cmd -Action Troubleshoot -Symptom UnexpectedShutdown   Beklenmedik kapanma tanısı
pcfixer.cmd -Action Troubleshoot -Symptom GameStutter  Oyun seçerek takılma ölçümü
pcfixer.cmd -Action AiDiagnosis               Yapay zekâ ile tanı (standart oturum)
                                              Bakım sonunda PDF raporu masaüstüne kaydedilir (-NoPdf ile kapatılır)
pcfixer.cmd -Action AutoMaintenance -ReportPath "C:\Raporlar\bakim.pdf"    Raporu .pdf, .html veya .json kaydet
pcfixer.cmd -Action Drivers -Json             Ekran, ağ, ses, Bluetooth ve depolama sürücüleri
pcfixer.cmd -Action Battery -Json             Pil kapasitesi, aşınma ve döngü sayısı
pcfixer.cmd -Action History -Json             Önceki bakım sonuçları (en çok 50 kayıt)
pcfixer.cmd -Action History -ReportPath ".\bakim-gecmisi.html"    Son 30 günün grafiği
pcfixer.cmd -Action Profile -Json             Donanım, RAM, disk, ağ ve başlangıç profili
pcfixer.cmd -Action Performance -Json         Gerçek Windows sayaçları
pcfixer.cmd -Action Hardware -Json            İşlemci, grafik, anakart ve güç bilgisi
pcfixer.cmd -Action Memory -Json              Bellek kullanımı ve en çok bellek kullanan süreçler
pcfixer.cmd -Action Disk -Json                Birimler, fiziksel diskler ve bakım uygunluğu
pcfixer.cmd -Action Startup -Json             Başlangıç kayıtları ve hizmetler
pcfixer.cmd -Action Gaming -Json              Oyun ayarları, grafik, sıcaklık, sürücü ve kaynak tanısı
pcfixer.cmd -Action DisplayRefresh -Json     Mevcut çözünürlükte etkin ve Windows'un sınadığı en yüksek Hz
pcfixer.cmd -Action DisplayRefresh -ApplyDisplayRefresh   15 saniyelik onaylı ekran modu denemesi
pcfixer.cmd -Action DisplayRefresh -UndoDisplayRefresh    Kaydedilen denemenin önceki hızına dön
pcfixer.cmd -Action GameBenchmark -ProcessId 1234 -DurationSeconds 45 -Path "oyun.csv" -ReportPath "oyun.json"
                                              -PresentMonPath "C:\Araclar\PresentMon.exe" ile kayıt da otomatik başlar
pcfixer.cmd -Action ProcessTrace -ProcessId 1234 -DurationSeconds 30 -IncludeGpu -Json
pcfixer.cmd -Action Verify -Json                 Standart CMD, testler ve canlı denetim
pcfixer.cmd -Action Health -EventDays 14 -Json   Güvenlik ve olay eğilimleri
pcfixer.cmd -Action StorageHealth -Json          Disk sağlığı, BitLocker, geri yükleme
pcfixer.cmd -Action FullAudit -Json              Birleşik sistem ve güvenlik denetimi
pcfixer.cmd -Action Targets -Path "oyun.csv"  CSV süreç ve swap chain listesi
pcfixer.cmd -Action Frames -Path "oyun.csv"   Tek kayıttan kare istatistikleri
pcfixer.cmd -Action Compare -Manifest "ab.json"
pcfixer.cmd -Action CleanupPreview            Eski Windows CBS günlüklerini listele
pcfixer.cmd -Action Cleanup                   Yönetici CMD, ölçülü ve geri alınabilir CBS sıkıştırması
pcfixer.cmd -Action Network -ProbeGateway     Yalnız yerel ağ geçidi için ICMP kontrolü
pcfixer.cmd -Action Integrity                Yönetici CMD, DISM ve SFC denetimleri
pcfixer.cmd -Action DiskCheck -DriveLetter C  Yönetici CMD, salt okunur CHKDSK
pcfixer.cmd -Action DiskOptimization -DriveLetter C
pcfixer.cmd -Action ComponentStore
pcfixer.cmd -Action PowerTrial -Manifest "ab.json"
pcfixer.cmd -Action Status                    Yönetici CMD, işlem günlüğü
pcfixer.cmd -Action Recover                   Yönetici CMD, yarım kalan işlemleri geri al
pcfixer.cmd -Action Undo -Id "işlem-kimliği"   Yönetici CMD, kayıtlı işlemi geri al

İşlem kapsamı, CSV biçimi ve örnek karşılaştırma bildirimi için README.md içindeki
ayrıntılı kullanım kılavuzu bağlantısını açın.
'@
}

function Get-PCFixerRequiredPath {
    param([string]$Value, [string]$Message)
    if ([string]::IsNullOrWhiteSpace($Value)) { throw $Message }
    $Value
}

# Read-only measurement for the AI diagnosis. Returns the report object, or nothing if it was not taken.
function Get-PCFixerAiMeasurement {
    param([string]$Module)

    try {
        if ($Module -eq 'GameStutter') {
            Write-Host 'Takılmayı ölçmek için oyun açık olmalı.' -ForegroundColor Cyan
            $script:PCFixerLastStutter = $null
            Invoke-PCFixerAction -Name 'Troubleshoot' -SelectedSymptom 'GameStutter' -FromMenu | Out-Host
            return $script:PCFixerLastStutter
        }
        if ($Module -eq 'DiskSpace') { Write-Host 'Klasör boyutları ölçülüyor…' -ForegroundColor Cyan }
        Get-PCFixerTroubleshootReport -Symptom $Module -Days $EventDays
    }
    catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
}

function Invoke-PCFixerAction {
    param([string]$Name, [switch]$FromMenu, [string]$SelectedSymptom = $Symptom, [switch]$DiagnoseStutter)
    if ($Json -and $Name -notin @('Profile','Hardware','Memory','Disk','Network','Startup',
        'Performance','Gaming','GameBenchmark','DisplayRefresh','Targets','Frames','Compare','CleanupPreview','Status','Health','StorageHealth','FullAudit','ProcessTrace','Verify','AutoMaintenance','QuickCheck','IncidentTimeline','Troubleshoot','Drivers','Battery','History')) {
        throw 'Bu işlem için JSON çıktı desteklenmiyor.'
    }
    switch ($Name) {
        'Help' { Show-PCFixerHelp }
        'AiDiagnosis' {
            try { Invoke-PCFixerAiDiagnosis -Compatibility $compatibility -Measure ${function:Get-PCFixerAiMeasurement} }
            catch {
                Write-Host ('Yapay zekâ tanısı kullanılamıyor: {0}' -f $_.Exception.Message) -ForegroundColor Yellow
                Write-Host 'Sorunumu bul menüsündeki diğer tanılar çalışmaya devam eder.'
                if (-not $FromMenu) { exit 1 }
            }
        }
        'AutoMaintenance' {
            if ($Json -and ($Manifest -or $ApplyDisplayRefresh)) {
                throw 'Etkileşimli güç planı ve ekran denemeleri için -Json olmadan çalıştırın.'
            }
            try { $targetReport = Resolve-PCFixerMaintenanceReportPath $ReportPath }
            catch {
                if (-not $Json) { throw }
                $invalidOutput = [pscustomobject]@{
                    Format = 'Report'
                    Required = $true; State = 'Failed'; Detail = $_.Exception.Message
                }
                $report = [pscustomobject]@{ Failed = $false; Cancelled = $false; Results = @(); ReportOutputs = @($invalidOutput) }
                ConvertTo-Json -InputObject (Get-PCFixerMaintenanceReportData -Report $report) -Depth 8
                exit 1
            }
            $maintenanceArgs = @{
                EventDays = $EventDays; ProbeGateway = $ProbeGateway
                PowerTrialManifest = $Manifest; TryDisplayRefresh = $ApplyDisplayRefresh
            }
            if ($Json) {
                $report = Invoke-PCFixerAutomaticMaintenance @maintenanceArgs 3> $null 6> $null
                Add-PCFixerReportTrend $report -Quiet 6> $null
                Save-PCFixerMaintenanceOutputs -Report $report -ReportPath $targetReport -NoPdf:$NoPdf 6> $null
                $export = Get-PCFixerMaintenanceReportData -Report $report
                ConvertTo-Json -InputObject $export -Depth 8
            }
            else {
                $report = Invoke-PCFixerAutomaticMaintenance @maintenanceArgs
                Write-PCFixerAutomaticReport $report
                Add-PCFixerReportTrend $report
                Save-PCFixerMaintenanceOutputs -Report $report -ReportPath $targetReport -NoPdf:$NoPdf
            }
            if (-not $FromMenu -and ($report.Failed -or @($report.ReportOutputs | Where-Object { $_.Required -and $_.State -eq 'Failed' }).Count)) { exit 1 }
        }
        'QuickCheck' { Write-PCFixerQuickCheck (Get-PCFixerQuickCheck -Days $EventDays) -Json:$Json }
        'IncidentTimeline' {
            $focus = $IncidentTime
            if ($FromMenu -and -not $focus) {
                $focus = ([string](Read-Host "Olayın yerel saati (YYYY-AA-GG SS:DD). Son $EventDays gün için Enter")).Trim()
            }
            Write-PCFixerIncidentTimeline (Get-PCFixerIncidentTimeline -Days $EventDays -IncidentTime $focus) -Json:$Json
        }
        'Troubleshoot' {
            if (-not $SelectedSymptom) { throw 'Bir sorun seçin: -Symptom Startup, DiskSpace, UnexpectedShutdown veya GameStutter.' }
            if ($SelectedSymptom -eq 'GameStutter') {
                Invoke-PCFixerAction -Name 'GameBenchmark' -FromMenu:$FromMenu -DiagnoseStutter
                return
            }
            $letter = $DriveLetter
            $focus = $IncidentTime
            if ($FromMenu -and $SelectedSymptom -eq 'DiskSpace' -and -not $letter) {
                foreach ($volume in (Get-PCFixerFixedDriveSpace).Volumes) {
                    Write-Host ('{0}: boş alan %{1} ({2:N1} GB)' -f $volume.DriveLetter, $volume.FreePercent, ($volume.FreeBytes / 1GB))
                }
                $letter = ([string](Read-Host 'Sürücü harfi | Windows sürücüsü için Enter')).Trim()
                if ($letter -and $letter -cnotmatch '\A[A-Za-z]\z') { throw 'Geçerli bir sürücü harfi girin.' }
            }
            if ($FromMenu -and $SelectedSymptom -eq 'UnexpectedShutdown' -and -not $focus) {
                $focus = ([string](Read-Host "Kapanma saati (YYYY-AA-GG SS:DD) | Son $EventDays gün için Enter")).Trim()
            }
            if (-not $Json -and $SelectedSymptom -eq 'DiskSpace') { Write-Host 'Klasör boyutları ölçülüyor…' -ForegroundColor Cyan }
            $report = Get-PCFixerTroubleshootReport -Symptom $SelectedSymptom -Days $EventDays -DriveLetter $letter -IncidentTime $focus
            Write-PCFixerTroubleshootReport -Report $report -Json:$Json -FromMenu:$FromMenu
        }
        'Drivers' { Write-PCFixerReport (Get-PCFixerDriverAssessment) -Json:$Json }
        'Battery' { Write-PCFixerReport (Get-PCFixerBatteryAssessment) -Json:$Json }
        'History' {
            $entries = @(Read-PCFixerHistory)
            if ($ReportPath) {
                $saved = Export-PCFixerHistoryReport -Entries $entries -Path $ReportPath
                if (-not $Json) { Write-Host ('Bakım geçmişi grafiği kaydedildi | {0}' -f $saved) -ForegroundColor Cyan; return }
            }
            Write-PCFixerReport $entries -Json:$Json
        }
        'Profile' {
            $stageProgress = $null
            if (-not $Json) { $stageProgress = { param($Percent,$Stage) Write-PCFixerProgress $Percent $Stage } }
            $profile = Get-PCFixerProfile -Progress $stageProgress -ProbeGateway:$ProbeGateway
            if ($Json) { Write-PCFixerReport $profile -Json }
            else {
                foreach ($section in $profile.PSObject.Properties) {
                    Write-Host ''
                    Write-Host ("=== {0} ===" -f $section.Name) -ForegroundColor Cyan
                    Write-PCFixerReport $section.Value
                }
            }
        }
        'Hardware' { Write-PCFixerReport (Get-PCFixerHardware) -Json:$Json }
        'Memory' { Write-PCFixerReport (Get-PCFixerMemoryAssessment) -Json:$Json }
        'Disk' { Write-PCFixerReport (Get-PCFixerDiskAssessment) -Json:$Json }
        'Network' {
            $probe = $ProbeGateway
            if ($FromMenu -and (Read-Host 'Yerel ağ geçidine ICMP ölçümü gönderilsin mi? [e/H]') -ieq 'E') { $probe = $true }
            Write-PCFixerReport (Get-PCFixerNetworkAssessment -ProbeGateway:$probe) -Json:$Json
        }
        'Startup' { Write-PCFixerReport (Get-PCFixerStartupAssessment) -Json:$Json }
        'Health' {
            if (-not $Json) { Write-PCFixerProgress 0 'Güvenlik sağlayıcıları ve sistem olayları sorgulanıyor.' }
            $report = Get-PCFixerHealthAudit -Days $EventDays
            if (-not $Json) { Write-PCFixerProgress 100 'Güvenlik denetimi tamamlandı.' }
            Write-PCFixerHealthReport $report -Json:$Json
        }
        'StorageHealth' {
            if (-not $Json) { Write-PCFixerProgress 0 'Disk güvenilirliği, BitLocker ve geri yükleme durumu sorgulanıyor.' }
            $report = Get-PCFixerStorageHealth
            if (-not $Json) { Write-PCFixerProgress 100 'Depolama sağlık denetimi tamamlandı.' }
            Write-PCFixerReport $report -Json:$Json
        }
        'FullAudit' {
            $stageProgress = $null
            if (-not $Json) { $stageProgress = { param($Percent,$Stage) Write-PCFixerProgress ([int]($Percent * 0.45)) $Stage } }
            $profile = Get-PCFixerProfile -Progress $stageProgress -ProbeGateway:$ProbeGateway
            if (-not $Json) { Write-PCFixerProgress 50 'Güvenlik ve sistem olayları.' }
            $health = Get-PCFixerHealthAudit -Days $EventDays
            if (-not $Json) { Write-PCFixerProgress 80 'Disk güvenilirliği, BitLocker ve geri yükleme.' }
            $storage = Get-PCFixerStorageHealth
            $audit = [pscustomobject]@{ Profile = $profile; Health = $health; StorageHealth = $storage }
            if ($Json) { Write-PCFixerReport $audit -Json }
            else {
                Write-PCFixerProgress 100 'Birleşik denetim tamamlandı.'
                Write-PCFixerReport $profile
                Write-PCFixerHealthReport $health
                Write-PCFixerReport $storage
            }
        }
        'Performance' {
            if (-not $Json) { Write-PCFixerProgress 0 'Windows performans sayaçları örnekleniyor.' }
            $result = Get-PCFixerSystemPerformance -Samples 5 -IntervalSeconds 1
            if (-not $Json) { Write-PCFixerProgress 100 'Sayaç örnekleri alındı.' }
            Write-PCFixerReport $result -Json:$Json
        }
        'Gaming' {
            if (-not $Json) { Write-PCFixerProgress 0 'Donanım ve oyun sayaçları okunuyor.' }
            $gamingProfile = [pscustomobject]@{ Hardware = Get-PCFixerHardware }
            $live = Get-PCFixerSystemPerformance -Gaming -Samples 5
            if (-not $Json) { Write-PCFixerProgress 55 'Grafik uyumluluğu, sıcaklık ve olaylar inceleniyor.' }
            $gamingAudit = Get-PCFixerGamingAudit -Compatibility $compatibility -Profile $gamingProfile -Performance $live -EventDays $EventDays -DpcPath $DpcPath
            if ($ReportPath) { Export-PCFixerGamingJson -Report $gamingAudit -Path $ReportPath }
            if ($Json) { Write-PCFixerReport $gamingAudit -Json }
            else {
                Write-PCFixerProgress 100 'Oyun tanısı hazır.'
                Write-PCFixerGamingAudit $gamingAudit
            }
        }
        'DisplayRefresh' {
            if (($ApplyDisplayRefresh -or $UndoDisplayRefresh) -and $Json) { throw 'Ekran modu değişiklikleri için -Json olmadan çalıştırın.' }
            if ($ApplyDisplayRefresh -and $UndoDisplayRefresh) { throw 'Ekran denemesi ve geri alma ayrı komutlardır.' }
            $undo = $UndoDisplayRefresh
            if ($FromMenu -and -not $undo) {
                Initialize-PCFixerDisplayRefresh
                if ([PCFixer.DisplayRefresh]::HasSavedUndo()) {
                    $undo = (Read-Host 'Kayıtlı ekran denemesini geri almak için G yazın | Tanı için Enter') -ieq 'G'
                }
            }
            if ($undo) { Write-PCFixerReport (Invoke-PCFixerDisplayRefreshUndo) }
            elseif ($ApplyDisplayRefresh -or $FromMenu) { Write-PCFixerReport (Invoke-PCFixerDisplayRefresh) }
            $screens = @(Get-PCFixerDisplayRefresh)
            if ($Json) { Write-PCFixerReport ([pscustomobject]@{ Screens = $screens }) -Json }
            else { Write-PCFixerDisplayScreens $screens }
        }
        'GameBenchmark' {
            $targetId = $ProcessId
            $framePath = $Path
            $outputPath = $ReportPath
            $capturePath = $PresentMonPath
            $seconds = $DurationSeconds
            if (-not $durationSpecified) { $seconds = 45 }
            $interactiveStutter = $DiagnoseStutter -and ($FromMenu -or (-not $targetId -and -not $Json -and -not [Console]::IsInputRedirected))
            if ($interactiveStutter) {
                if (-not $targetId) { $targetId = Read-PCFixerGameStutterProcess }
                if (-not $targetId) { return }
                if (-not $framePath) { $framePath = Join-Path ([IO.Path]::GetTempPath()) ('PCFixer-Oyun-' + [guid]::NewGuid().ToString('N') + '.csv') }
                if (-not $compatibility.IsAdministrator -and -not $capturePath) {
                    $capturePath = Read-PCFixerPathInput 'PresentMon.exe yolu | İkinci CMD ile elle kayıt için Enter'
                }
                if ($capturePath -and -not $durationSpecified) { $seconds = 30 }
                if (-not $capturePath) {
                    $recordSeconds = [Math]::Max(3, $seconds - 15)
                    Write-Host 'Sayaçlar başladığında ikinci CMD penceresinde şu komutu çalıştırın. Ardından oyuna dönün.' -ForegroundColor Cyan
                    Write-Host ('PresentMon.exe --process_id {0} --v1_metrics --qpc_time --timed {1} --terminate_after_timed --output_file "{2}"' -f $targetId,$recordSeconds,$framePath)
                    if ($compatibility.IsAdministrator) { Write-Host 'Otomatik kayıt için standart CMD penceresinde pcfixer.cmd -Action Troubleshoot -Symptom GameStutter komutunu çalıştırabilirsiniz.' }
                    if (Read-Host 'Başlatmak için Enter | Geri dönmek için bir karakter girin') { return }
                }
            }
            elseif ($FromMenu) {
                if (-not [int]::TryParse((Read-Host 'Çalışan oyunun işlem kimliği (PID)'), [ref]$targetId)) { throw 'Sayısal bir PID girin.' }
                $framePath = Read-PCFixerPathInput 'PresentMon tarafından oluşturulacak yeni CSV dosyası'
                $outputPath = Read-PCFixerPathInput 'Kaydedilecek yeni JSON dosyası (isteğe bağlı)'
                if (-not $compatibility.IsAdministrator -and -not $capturePath) {
                    $capturePath = Read-PCFixerPathInput 'Otomatik kayıt için PresentMon.exe yolu (elle kayıt için boş bırakın)'
                }
            }
            if ($targetId -lt 1) { throw 'Oyun süreci için -ProcessId kullanın.' }
            $framePath = Get-PCFixerRequiredPath $framePath 'Yeni CSV yolu için -Path kullanın.'
            if ($outputPath) {
                $outputPath = Resolve-PCFixerLocalDataFile -Path $outputPath -Extension '.json' -AllowMissingLeaf
                if ([IO.File]::Exists($outputPath)) { throw 'Rapor için kullanılmayan yeni bir JSON yolu seçin.' }
            }
            $stageProgress = if (-not $Json) { { param($Percent,$Stage) Write-PCFixerProgress $Percent $Stage } }
            $benchmark = Invoke-PCFixerGamingBenchmark -TargetId $targetId -FramePath $framePath -SwapChain $SwapChain -Seconds $seconds `
                -Progress $stageProgress -MeasurementsPath $MeasurementsPath -PresentMonPath $capturePath -CaptureDelaySeconds $CaptureDelaySeconds -DiagnoseStutter:$DiagnoseStutter
            if ($outputPath) { Export-PCFixerGamingJson -Report $benchmark -Path $outputPath }
            if ($Json) { Write-PCFixerReport $benchmark -Json }
            elseif ($DiagnoseStutter) { $script:PCFixerLastStutter = $benchmark; Write-PCFixerGameStutterReport -Benchmark $benchmark -FramePath $framePath }
            else {
                Write-PCFixerReport $benchmark.Frame
                $benchmark.Summary | Format-Table -AutoSize | Out-Host
                $benchmark.ResourceSignals | Format-Table -AutoSize | Out-Host
                $benchmark.LongFrameContext | Select-Object OffsetSeconds,FrameTimeMs,SampleRelation | Format-Table -AutoSize | Out-Host
                $benchmark.ExternalMeasurements | Format-Table -AutoSize | Out-Host
                $benchmark.PresentationFindings | Format-List Section,Evidence,Review | Out-Host
                Write-Host 'Sayaç ve sıcaklık ayrıntılarını JSON raporunda inceleyebilirsiniz.'
            }
        }
        'Verify' {
            $stageProgress = $null
            if (-not $Json) { $stageProgress = { param($Percent,$Stage) Write-PCFixerProgress $Percent $Stage } }
            $verification = Invoke-PCFixerVerification -Progress $stageProgress
            Write-PCFixerReport $verification -Json:$Json
            if (-not $FromMenu -and $verification.Status -eq 'Failed') { exit 1 }
        }
        'ProcessTrace' {
            $targetProcessId = $ProcessId
            $traceIo = $IncludeIo
            $traceGpu = $IncludeGpu
            if ($FromMenu) {
                $targetProcessId = 0
                if (-not [int]::TryParse((Read-Host 'Görev Yöneticisinden alınan işlem kimliği (PID)'), [ref]$targetProcessId)) {
                    throw 'Sayısal bir PID girin.'
                }
                if ((Read-Host 'G/Ç ve GPU sayaçları da izlensin mi? [e/H]') -ieq 'E') {
                    $traceIo = $true
                    $traceGpu = $true
                }
            }
            if ($targetProcessId -lt 1) { throw 'İşlem kimliği için -ProcessId kullanın.' }
            $stageProgress = $null
            if (-not $Json) { $stageProgress = { param($Percent,$Stage) Write-PCFixerProgress $Percent $Stage } }
            $trace = Get-PCFixerProcessTrace -ProcessId $targetProcessId -DurationSeconds $DurationSeconds -SampleMilliseconds $SampleMilliseconds -IncludeIo:$traceIo -IncludeGpu:$traceGpu -Progress $stageProgress
            if ($Json) { Write-PCFixerReport $trace -Json }
            else {
                Write-PCFixerReport ($trace | Select-Object -Property * -ExcludeProperty Samples,Intervals)
                Write-Host 'Tüm zaman serisi için -Json kullanın.'
            }
        }
        { $_ -in @('Frames','Targets') } {
            $source = $Path
            if ($FromMenu) { $source = Read-PCFixerPathInput 'Yerel kare ölçümü CSV yolu' }
            $source = Get-PCFixerRequiredPath $source 'CSV yolu için -Path kullanın.'
            if ($Name -eq 'Frames') {
                $selector = @{ Format = $Format; Metric = $Metric }
                if ($Application) { $selector.Application = $Application }
                if ($ProcessId) { $selector.ProcessId = $ProcessId }
                if ($SwapChain) { $selector.SwapChain = $SwapChain }
                Write-PCFixerReport (Measure-PCFixerFrameCsv -Path $source @selector) -Json:$Json
            }
            else { Write-PCFixerReport @(Get-PCFixerFrameCsvTargets -Path $source -Format $Format) -Json:$Json }
        }
        { $_ -in @('Compare','PowerTrial') } {
            $source = $Manifest
            if ($FromMenu) { $source = Read-PCFixerPathInput 'A/B karşılaştırma JSON bildirimi yolu' }
            $source = Get-PCFixerRequiredPath $source 'JSON yolu için -Manifest kullanın.'
            if ($Name -eq 'Compare') {
                if (-not $Json) { Write-PCFixerProgress 0 'Kare kayıtları ve ölçüm koşulları doğrulanıyor.' }
                $options = Get-PCFixerComparisonOptions -Manifest $source
                $comparison = Compare-PCFixerFrameCsv @options
                if ($ReportPath) { Export-PCFixerGamingJson -Report $comparison -Path $ReportPath }
                if ($Json) { Write-PCFixerReport $comparison -Json }
                else {
                    Write-PCFixerProgress 100 'Önce ve sonra ölçümleri hesaplandı.'
                    Show-PCFixerComparison $comparison
                }
            }
            else { Write-PCFixerReport (Invoke-PCFixerPowerTrial -Manifest $source -ComparisonPath $ReportPath) }
        }
        'CleanupPreview' { Write-PCFixerReport (Get-PCFixerCleanupPreview) -Json:$Json }
        { $_ -in @('Status','Recover','Undo','Cleanup') } {
            Write-PCFixerReport @(Invoke-PCFixerJournalMenu -Operation $Name -Id $Id) -Json:$Json
        }
        { $_ -in @('DiskCheck','DiskOptimization','Integrity','ComponentStore') } {
            $check = if ($Name -eq 'DiskCheck') { 'Disk' } else { $Name }
            $argsForCheck = @{ Check = $check }
            if ($DriveLetter) { $argsForCheck.DriveLetter = $DriveLetter }
            $scans = @(Invoke-PCFixerSystemCheck @argsForCheck)
            $scans | Format-Table -Property Tool,Volume,ExitCode,Status,Detail,NextStep -Wrap -AutoSize | Out-Host
            if (@($scans | Where-Object { $_.ExitCode -ne 0 -or $_.State -in @('Finding','Error') }).Count -gt 0) {
                throw 'En az bir Windows denetimi dikkat gerektiriyor. Araç sonuçlarını inceleyin.'
            }
        }
    }
}

function Show-PCFixerDetailMenu {
    param($Compatibility)

    $groups = @(Get-PCFixerMenuGroups)
    $menuActions = @{}
    foreach ($group in $groups) {
        foreach ($item in $group.Items.GetEnumerator()) { $menuActions[$item.Key] = $item.Value }
    }
    while ($true) {
        Write-PCFixerDashboard -Compatibility $Compatibility -Groups $groups
        $choice = Read-Host 'Seçim'
        if ($null -eq $choice -or $choice.Trim() -eq '0') { return 'Exit' }
        $choice = $choice.Trim().ToUpperInvariant() -replace '\A0(?=[1-9]\z)', ''
        if ($choice -eq 'M') { return 'Home' }
        if ($choice -notin @('W','H') -and -not $menuActions.ContainsKey($choice)) { return 'Invalid' }

        Write-Host ''
        try {
            if ($choice -eq 'W') {
                $view = Read-Host 'Gaming / Graphics / Startup / Storage / Network / Recovery / Drives'
                if ($view -notin @('Gaming','Graphics','Startup','Storage','Network','Recovery','Drives')) { return 'Invalid' }
                Open-PCFixerWindowsView -View $view
            }
            elseif ($choice -eq 'H') { Invoke-PCFixerAction -Name 'Help' -FromMenu }
            else {
                $selected = $menuActions[$choice]
                Write-Host $selected[0] -ForegroundColor Cyan
                Invoke-PCFixerAction -Name $selected[1] -FromMenu
            }
        }
        catch { Write-Host $_.Exception.Message -ForegroundColor Red }
        Write-Host ''
        $next = Read-Host 'Enter ayrıntılı menü | M ana menü | 0 çıkış'
        if ($null -eq $next -or $next.Trim() -eq '0') { return 'Exit' }
        if ($next.Trim() -ieq 'M') { return 'Home' }
        if ($next.Trim()) { return 'Invalid' }
        Write-Host ''
    }
}

function Test-PCFixerMaintenanceStopKey {
    while ([Console]::KeyAvailable) {
        if ([Console]::ReadKey($true).KeyChar -eq '0') {
            Write-Host 'Durdurma isteği alındı. Devam eden işlem güvenli biçimde tamamlanınca bakım duracak.' -ForegroundColor Yellow
            return $true
        }
    }
    return $false
}

function Show-PCFixerMenu {
    param($Compatibility)

    $invalid = $false
    :mainMenuLoop while ($true) {
        Write-PCFixerDashboard -Compatibility $Compatibility -MainMenu
        if ($invalid) { Write-Host 'Geçersiz giriş. 1, 2, 3, 4, M, H veya 0 tuşunu kullanın.' -ForegroundColor Yellow }
        $invalid = $false
        Write-Host 'Seçim: ' -NoNewline
        $choice = [Console]::ReadKey($true).KeyChar.ToString().ToUpperInvariant()
        Write-Host ''
        switch ($choice) {
            '0' { return }
            'M' {
                $detailResult = Show-PCFixerDetailMenu -Compatibility $Compatibility
                if ($detailResult -eq 'Exit') { return }
                $invalid = $detailResult -eq 'Invalid'
                continue mainMenuLoop
            }
            '1' {
                Write-Host 'Oyun tanısı ve bakım başladı. Güvenli durdurma için 0 tuşuna basabilirsiniz.' -ForegroundColor Cyan
                try {
                    $targetReport = Resolve-PCFixerMaintenanceReportPath $ReportPath
                    $maintenanceArgs = @{
                        EventDays = $EventDays; ProbeGateway = $ProbeGateway; PowerTrialManifest = $Manifest
                        StopRequested = ${function:Test-PCFixerMaintenanceStopKey}; TryDisplayRefresh = $true
                    }
                    $report = Invoke-PCFixerAutomaticMaintenance @maintenanceArgs
                    Write-PCFixerAutomaticReport $report
                    Add-PCFixerReportTrend $report
                    Save-PCFixerMaintenanceOutputs -Report $report -ReportPath $targetReport -NoPdf:$NoPdf
                    if ($report.Cancelled) { return }
                }
                catch { Write-Host $_.Exception.Message -ForegroundColor Red }
            }
            { $_ -in @('2', '3') } {
                $diagnostics = @{ '2' = 'QuickCheck'; '3' = 'IncidentTimeline' }
                try { Invoke-PCFixerAction -Name $diagnostics[$choice] -FromMenu }
                catch { Write-Host $_.Exception.Message -ForegroundColor Red }
            }
            '4' {
                $selectedSymptom = Read-PCFixerTroubleshootSymptom
                if (-not $selectedSymptom) { continue mainMenuLoop }
                try {
                    if ($selectedSymptom -eq 'AiDiagnosis') { Invoke-PCFixerAction -Name 'AiDiagnosis' -FromMenu }
                    else { Invoke-PCFixerAction -Name 'Troubleshoot' -SelectedSymptom $selectedSymptom -FromMenu }
                }
                catch { Write-Host $_.Exception.Message -ForegroundColor Red }
            }
            'H' { Show-PCFixerHelp }
            default { $invalid = $true; continue mainMenuLoop }
        }
        Write-Host 'M ana menü | 0 güvenli çıkış: ' -NoNewline
        $next = [Console]::ReadKey($true)
        $nextChoice = $next.KeyChar.ToString().ToUpperInvariant()
        Write-Host ''
        if ($nextChoice -eq '0') { return }
        $invalid = $nextChoice -ne 'M' -and $next.Key -ne 'Enter'
    }
}

try {
    if ($UndoDisplayRefresh -and $Action -ne 'DisplayRefresh') { throw '-UndoDisplayRefresh için -Action DisplayRefresh kullanın.' }
    if ($Action -ne 'Help') {
        $compatibility = Get-PCFixerCompatibility
        if (-not $compatibility.IsSupported -or -not $compatibility.IsNativeProcess) {
            throw 'Windows 10 veya Windows 11 istemcisi ve yerel Windows PowerShell 5.1 gerekir.'
        }
    }
    if ($Action -eq 'Menu') {
        if ([Console]::IsInputRedirected) { throw 'Etkileşimsiz kullanımda bir -Action seçin. Örnek: -Action Help' }
        Show-PCFixerMenu -Compatibility $compatibility
        Write-Host 'PCFixer güvenli şekilde kapatıldı.' -ForegroundColor Gray
    }
    else { Invoke-PCFixerAction -Name $Action }
}
catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
