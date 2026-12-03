function Assert-PCFixerAutomaticWritePreflight {
    if ((Get-PCFixerPendingRestart).State -ne 'NotReported') {
        throw 'Windows Update yeniden başlatma durumu doğrulanamadı veya yeniden başlatma gerekiyor.'
    }
}

function Invoke-PCFixerAutomaticScan {
    param([string]$Check, [string]$DriveLetter, [scriptblock]$StopRequested, [Collections.Generic.List[object]]$ResultLog)

    $params = @{ Check = $Check; StopRequested = $StopRequested; QuietProgress = $true }
    if ($DriveLetter) { $params.DriveLetter = $DriveLetter }
    $results = @(Invoke-PCFixerSystemCheck @params)
    $ResultLog.AddRange($results)
    if (& $StopRequested) { return }
    if (@($results | Where-Object State -eq 'TimedOut').Count) { throw 'Windows aracı zaman sınırını aştı. Kalan Windows taramaları ertelendi.' }
    if (@($results | Where-Object State -eq 'Error').Count) { throw 'En az bir Windows aracı denetimi tamamlayamadı. Araç sonuçlarına bakın.' }
    if (@($results | Where-Object State -eq 'Finding').Count) { return 'Bulgu' }
    if ($results.Count -eq 0 -or @($results | Where-Object State -notin @('Clear', 'Completed')).Count) { return 'Eksik ölçüm' }
    'Tamamlandı'
}

function Invoke-PCFixerAutomaticMaintenance {
    param(
        [ValidateRange(1,30)][int]$EventDays = 7,
        [switch]$ProbeGateway,
        [scriptblock]$StopRequested,
        [string]$PowerTrialManifest,
        [switch]$TryDisplayRefresh
    )

    $compatibility = Get-PCFixerCompatibility
    if (-not $compatibility.IsSupported -or -not $compatibility.IsNativeProcess) {
        throw 'Otomatik bakım için desteklenen Windows istemcisi ve yerel PowerShell gerekir.'
    }
    $state = @{
        Cancelled = $false
        JournalReady = $false
        NativeIntegrityComplete = $false
        ComponentStoreComplete = $false
        SystemDiskReadyForWrites = $false
        Profile = $null
        Health = $null
        Storage = $null
        Performance = $null
        Gaming = $null
        Drivers = $null
        Battery = $null
        Cleanup = $null
        Volumes = @()
        CheckedVolumes = @()
        NativeChecks = [Collections.Generic.List[object]]::new()
    }
    # Not: Betik blokları dinamik kapsamla çözüldüğünden, iç fonksiyonlardaki $StopRequested
    # parametresiyle çakışmaması için kullanıcı geri çağrısı ayrı bir adla saklanır.
    $userStopRequested = $StopRequested
    $shouldStop = {
        if (-not $state.Cancelled -and $userStopRequested -and (& $userStopRequested)) { $state.Cancelled = $true }
        $state.Cancelled
    }

    $stages = @(
        @{ Name = 'Sistem ve donanım'; Run = {
            $state.Profile = Get-PCFixerProfile -ProbeGateway:$ProbeGateway
            $state.Volumes = @($state.Profile.Disk.Volumes | Where-Object DriveLetter -match '\A[A-Za-z]\z')
            @{ Status = 'Tamamlandı'; Detail = 'Donanım, bellek, disk, ağ ve başlangıç profili alındı.' }
        }}
        @{ Name = 'Güvenlik ve güncelleme'; Run = {
            $state.Health = Get-PCFixerHealthAudit -Days $EventDays
            $pending = switch ($state.Health.WindowsUpdate.State) {
                'Required' { 'Yeniden başlatma gerekiyor.' }
                'NotReported' { 'Windows Update yeniden başlatma bildirmedi.' }
                default { 'Yeniden başlatma durumu okunamadı.' }
            }
            @{ Status = 'Tamamlandı'; Detail = $pending }
        }}
        @{ Name = 'Disk ve kurtarma sağlığı'; Run = {
            $state.Storage = Get-PCFixerStorageHealth
            $sourceText = { param($value) switch ($value) { 'Available' { 'okundu' } 'Unavailable' { 'okunamadı' } default { [string]$value } } }
            @{ Status = 'Tamamlandı'; Detail = ('Disk envanteri {0} | BitLocker {1} | Geri yükleme {2}' -f
                (& $sourceText $state.Storage.PhysicalDisks.InventoryState), (& $sourceText $state.Storage.BitLocker.SourceState), (& $sourceText $state.Storage.SystemRestore.SourceState)) }
        }}
        @{ Name = 'İşlem kurtarma'; Admin = $true; Run = {
            $records = @(Restore-PCFixerInterruptedSession)
            $state.JournalReady = $true
            $detail = if ($records.Count) { "$($records.Count) yarım işlem geri alındı." } else { 'Yarım işlem bulunamadı.' }
            @{ Status = 'Tamamlandı'; Detail = $detail }
        }}
        @{ Name = 'Performans sayaçları'; Run = {
            $state.Performance = Get-PCFixerSystemPerformance -Samples 5 -IntervalSeconds 1 -Gaming -StopRequested $shouldStop
            @{ Status = 'Tamamlandı'; Detail = ('{0} örnek | Erişilemeyen sayaç grubu {1}' -f
                @($state.Performance.Samples).Count, @($state.Performance.UnavailableCounters).Count) }
        }}
        @{ Name = 'Oyun ve grafik tanısı'; Run = {
            $reliability = if ($state.Health -and $state.Health.PSObject.Properties['Reliability']) { $state.Health.Reliability }
            $state.Gaming = Get-PCFixerGamingAudit -Compatibility $compatibility -Profile $state.Profile -Performance $state.Performance -EventDays $EventDays -Reliability $reliability
            @{ Status = 'Tamamlandı'; Detail = 'Grafik, güç, sıcaklık, hata ve oyun kaynakları incelendi. FPS için oyun kaydı gerekir.' }
        }}
        @{ Name = 'Ekran yenileme hızı'; Run = {
            if (-not $state.Gaming -or -not $state.Gaming.PSObject.Properties['DisplayRefresh']) {
                return @{ Status = 'Atlandı'; Detail = 'Ekran tanısı kullanılamıyor.' }
            }
            $primaryScreen = $state.Gaming.DisplayRefresh | Where-Object Primary | Select-Object -First 1
            if (-not $primaryScreen) { return @{ Status = 'Atlandı'; Detail = 'Birincil ekran modu okunamadı.' } }
            if ($primaryScreen.State -ne 'UpgradeAvailable') {
                return @{ Status = 'Tamamlandı'; Detail = ('Etkin {0:N2} Hz | {1}' -f $primaryScreen.ActiveHz,$primaryScreen.State) }
            }
            if (-not $TryDisplayRefresh) {
                return @{ Status = 'Önizleme'; Detail = ('Etkin {0:N2} Hz | {1} Hz sınandı. Ekran denemesi için -ApplyDisplayRefresh kullanın.' -f $primaryScreen.ActiveHz,$primaryScreen.MaxTestedHz) }
            }
            $displayTrial = Invoke-PCFixerDisplayRefresh -OnStop { $state.Cancelled = $true }
            if ($displayTrial.State -eq 'Kept') { $state.Gaming.DisplayRefresh = @(Get-PCFixerDisplayRefresh) }
            $status = switch ($displayTrial.State) {
                'Kept' { 'Tamamlandı' }
                'RolledBack' { 'Geri alındı' }
                'Cancelled' { 'Durduruldu' }
                default { 'Atlandı' }
            }
            @{ Status = $status; Detail = $displayTrial.Detail }
        }}
        @{ Name = 'Windows bütünlüğü'; Admin = $true; Run = {
            $status = Invoke-PCFixerAutomaticScan -Check Integrity -StopRequested $shouldStop -ResultLog $state.NativeChecks
            if (& $shouldStop) { return }
            $state.NativeIntegrityComplete = $status -eq 'Tamamlandı'
            @{ Status = $status; Detail = 'DISM ve SFC sonuçları Windows araçları bölümünde.' }
        }}
        @{ Name = 'Bileşen deposu'; Admin = $true; Run = {
            $status = Invoke-PCFixerAutomaticScan -Check ComponentStore -StopRequested $shouldStop -ResultLog $state.NativeChecks
            if (& $shouldStop) { return }
            $state.ComponentStoreComplete = $status -eq 'Tamamlandı'
            @{ Status = $status; Detail = 'DISM analizi Windows araçları bölümünde.' }
        }}
        @{ Name = 'Disk denetimi'; Admin = $true; Run = {
            $eligible = @($state.Volumes | Where-Object { $_.DriveType -in @('Fixed','3') -and $_.FileSystem -eq 'NTFS' })
            foreach ($volume in ($state.Volumes | Where-Object { $_.DriveType -notin @('Fixed','3') -or $_.FileSystem -ne 'NTFS' })) {
                $state.NativeChecks.Add([pscustomobject]@{
                    Stage = 'CHKDSK salt okunur birim denetimi'; Tool = 'chkdsk.exe'; Volume = ($volume.DriveLetter + ':')
                    ExitCode = $null; State = 'NotApplicable'; Status = 'Atlandı'; Detail = ('Yerel sabit NTFS birimi kapsamı dışında ({0}, {1}).' -f $volume.DriveType,$volume.FileSystem); NextStep = ''
                    ElapsedSeconds = $null
                })
            }
            if ($eligible.Count -eq 0) { return @{ Status = 'Atlandı'; Detail = 'Denetime uygun yerel NTFS birimi yok.' } }
            $diskStatuses = [Collections.Generic.List[string]]::new()
            $failed = @(
                foreach ($volume in $eligible) {
                    if (& $shouldStop) { break }
                    try {
                        $status = Invoke-PCFixerAutomaticScan -Check Disk -DriveLetter $volume.DriveLetter -StopRequested $shouldStop -ResultLog $state.NativeChecks
                        if (-not (& $shouldStop)) {
                            $diskStatuses.Add($status)
                            if ($status -eq 'Tamamlandı') {
                                $state.CheckedVolumes += $volume
                                if ($volume.CanAnalyze -and ($volume.DriveLetter + ':') -eq $compatibility.SystemDrive) { $state.SystemDiskReadyForWrites = $true }
                            }
                        }
                    }
                    catch {
                        Write-Host $_.Exception.Message -ForegroundColor Yellow
                        $volume.DriveLetter
                        if (@($state.NativeChecks | Where-Object State -eq 'TimedOut').Count) { break }
                        if (-not @($state.NativeChecks | Where-Object { $_.Tool -eq 'chkdsk.exe' -and $_.Volume -eq ($volume.DriveLetter + ':') }).Count) {
                            $state.NativeChecks.Add([pscustomobject]@{
                                Stage = 'CHKDSK salt okunur birim denetimi'; Tool = 'chkdsk.exe'; Volume = ($volume.DriveLetter + ':')
                                ExitCode = $null; State = 'Error'; Status = 'Hata'; Detail = $_.Exception.Message; NextStep = 'Birimin hazır olduğunu doğrulayıp disk denetimini yeniden çalıştırın.'
                                ElapsedSeconds = $null
                            })
                        }
                    }
                }
            )
            if (& $shouldStop) { return }
            if ($failed.Count) { throw ('Denetim hatası olan birimler: ' + ($failed -join ', ')) }
            $status = if ($diskStatuses.Contains('Bulgu')) { 'Bulgu' }
                elseif ($diskStatuses.Contains('Eksik ölçüm')) { 'Eksik ölçüm' } else { 'Tamamlandı' }
            @{ Status = $status; Detail = 'Salt okunur CHKDSK sonuçları Windows araçları bölümünde.' }
        }}
        @{ Name = 'Disk optimizasyon analizi'; Admin = $true; Run = {
            $eligible = @($state.CheckedVolumes | Where-Object CanAnalyze)
            $excluded = @($state.CheckedVolumes | Where-Object { -not $_.CanAnalyze })
            $excludedDetail = if ($excluded.Count) { ' Optimizasyon analizi dışında kalan birimler ' + (($excluded | ForEach-Object { '{0}: ({1})' -f $_.DriveLetter,$_.Reason }) -join ', ') + '.' } else { '' }
            if ($eligible.Count -eq 0) { return @{ Status = 'Atlandı'; Detail = 'Disk denetimini tamamlayan ve optimizasyon analizine uygun olan birim yok.' + $excludedDetail } }
            $failed = @(foreach ($volume in $eligible) {
                if (& $shouldStop) { break }
                try { $null = Invoke-PCFixerAutomaticScan -Check DiskOptimization -DriveLetter $volume.DriveLetter -StopRequested $shouldStop -ResultLog $state.NativeChecks }
                catch {
                    Write-Host $_.Exception.Message -ForegroundColor Yellow
                    $volume.DriveLetter
                    if (@($state.NativeChecks | Where-Object State -eq 'TimedOut').Count) { break }
                }
            })
            if (& $shouldStop) { return }
            if ($failed.Count) { throw ('Optimizasyon analizi başarısız birimler: ' + ($failed -join ', ')) }
            @{ Status = 'Tamamlandı'; Detail = 'Windows, uygun yerel birimleri analiz etti.' + $excludedDetail }
        }}
        @{ Name = 'Sürücü durumu'; Run = {
            $state.Drivers = Get-PCFixerDriverAssessment
            if ($state.Drivers.SourceState -eq 'Unavailable') {
                return @{ Status = 'Atlandı'; Detail = 'Sürücü envanteri okunamadı.' }
            }
            @{ Status = 'Tamamlandı'; Detail = ('{0} sürücü | {1} bulgu' -f @($state.Drivers.Drivers).Count, @($state.Drivers.Findings).Count) }
        }}
        @{ Name = 'Pil sağlığı'; Run = {
            $state.Battery = Get-PCFixerBatteryAssessment
            switch ($state.Battery.SourceState) {
                'NoBattery' { return @{ Status = 'Atlandı'; Detail = 'Bu bilgisayarda pil yok.' } }
                'Unavailable' { return @{ Status = 'Atlandı'; Detail = 'Pil bilgisi okunamadı.' } }
            }
            $cells = @($state.Battery.Batteries)
            $measured = @($cells | Where-Object { $null -ne $_.WearPercent })
            $status = if ($measured.Count -eq $cells.Count -and $cells.Count) { 'Tamamlandı' } else { 'Eksik ölçüm' }
            @{ Status = $status; Detail = ('{0}/{1} pilin aşınması ölçüldü | {2} bulgu' -f $measured.Count,$cells.Count,@($state.Battery.Findings).Count) }
        }}
        @{ Name = 'Geri alınabilir CBS temizliği'; Writes = $true; Run = {
            $preview = Get-PCFixerCleanupPreview
            if (-not $preview.Available) { return @{ Status = 'Atlandı'; Detail = $preview.Detail } }
            if ($preview.Count -eq 0) { return @{ Status = 'Atlandı'; Detail = 'Sıkıştırılacak uygun eski CBS günlüğü yok.' } }
            if (-not $compatibility.IsAdministrator) {
                return @{ Status = 'Önizleme'; Detail = "$($preview.Count) aday bulundu. Sıkıştırma için yönetici CMD gerekir." }
            }
            if ($PowerTrialManifest) {
                return @{ Status = 'Önizleme'; Detail = "$($preview.Count) aday bulundu. İstenen güç planı denemesi için geri yükleme noktası önceliği ayrıldı. CBS temizliği ayrı bir bakımda uygulanabilir." }
            }
            if (-not $state.JournalReady -or -not $state.NativeIntegrityComplete -or -not $state.ComponentStoreComplete -or -not $state.SystemDiskReadyForWrites) {
                return @{ Status = 'Atlandı'; Detail = 'İşlem günlüğü, bütünlük taraması veya sistem diskinin sağlığı ve denetimi doğrulanmadı.' }
            }
            if ($null -eq $state.Health -or $state.Health.WindowsUpdate.State -ne 'NotReported') {
                return @{ Status = 'Atlandı'; Detail = 'Windows Update yeniden başlatma önkoşulu sağlanmadı.' }
            }
            if (& $shouldStop) { return }
            $state.Cleanup = Invoke-PCFixerProtectedLogCleanup -Candidates @($preview.Candidates) -Preflight ${function:Assert-PCFixerAutomaticWritePreflight}
            if ($null -eq $state.Cleanup) { return @{ Status = 'Atlandı'; Detail = 'Güvenlik denetiminden geçen günlük kalmadı.' } }
            @{ Status = 'Tamamlandı'; Detail = ('İşlem kimliği {0}' -f $state.Cleanup.Id) }
        }}
        @{ Name = 'Ölçüme dayalı oyun optimizasyonu'; Writes = $true; Run = {
            if (-not $PowerTrialManifest) {
                return @{ Status = 'Atlandı'; Detail = 'Güç denemesi için GameBenchmark kayıtları ve -Manifest gerekir.' }
            }
            if (-not $state.JournalReady -or -not $state.NativeIntegrityComplete -or -not $state.SystemDiskReadyForWrites) {
                return @{ Status = 'Atlandı'; Detail = 'Güç denemesi için yönetici oturumu, doğrulanmış sistem diski sağlığı ve tamamlanmış bütünlük denetimleri gerekir.' }
            }
            $trial = Invoke-PCFixerPowerTrial -Manifest $PowerTrialManifest -OnStop { $state.Cancelled = $true }
            if ($state.Cancelled) { return }
            if (-not $trial) { return @{ Status = 'Atlandı'; Detail = 'Güç denemesi başlatılmadı.' } }
            @{ Status = 'Tamamlandı'; Detail = ('Doğrulanan güç planı işlemi {0}' -f $trial.Id) }
        }}
    )
    $results = @(for ($index = 0; $index -lt $stages.Count; $index++) {
        if (& $shouldStop) { break }
        $stage = $stages[$index]
        Write-PCFixerProgress ([int][Math]::Floor(100.0 * $index / $stages.Count)) $stage.Name
        if ($stage['Admin'] -and -not $compatibility.IsAdministrator) {
            $outcome = @{ Status = 'Atlandı'; Detail = 'Yönetici CMD gerekir.' }
        }
        elseif (($stage['Admin'] -or $stage['Writes']) -and @($state.NativeChecks | Where-Object State -eq 'TimedOut').Count) {
            $outcome = @{ Status = 'Atlandı'; Detail = 'Önceki Windows aracının zaman aşımı nedeniyle ertelendi.' }
        }
        else {
            try { $outcome = & $stage.Run }
            catch { $outcome = @{ Status = 'Hata'; Detail = $_.Exception.Message } }
        }
        if (& $shouldStop) {
            if ($null -eq $outcome) { $outcome = @{ Status = 'Durduruldu'; Detail = 'Bir sonraki işleme geçilmedi.' } }
            [pscustomobject]@{ Adım = $stage.Name; Durum = $outcome.Status; Ayrıntı = $outcome.Detail }
            break
        }
        [pscustomobject]@{ Adım = $stage.Name; Durum = $outcome.Status; Ayrıntı = $outcome.Detail }
    })
    if (-not $state.Cancelled) { Write-PCFixerProgress 100 'Bakım raporu hazır.' }
    [pscustomobject]@{
        Cancelled = $state.Cancelled
        Failed = @($results | Where-Object Durum -eq 'Hata').Count -gt 0
        Results = $results
        NativeChecks = $state.NativeChecks.ToArray()
        Recommendations = $(if ($null -ne $state.Profile) { $state.Profile.Recommendations })
        Findings = $(if ($null -ne $state.Health) { $state.Health.Findings })
        DriverFindings = $(if ($null -ne $state.Drivers) { $state.Drivers.Findings })
        Context = [pscustomobject]@{
            Profile = $state.Profile
            Health = $state.Health
            Storage = $state.Storage
            Performance = $state.Performance
            Gaming = $state.Gaming
            Drivers = $state.Drivers
            Battery = $state.Battery
            Compatibility = $compatibility
        }
    }
}

function Write-PCFixerAutomaticReport {
    param($Report)
    Write-Host ''
    $title = if ($Report.Cancelled) { 'Bakım güvenli adım sınırında durduruldu.' } else { 'Otomatik bakım raporu' }
    Write-Host $title -ForegroundColor Cyan
    if (@($Report.Results).Count) { $Report.Results | Format-Table -Wrap -AutoSize | Out-Host }
    if ($Report.NativeChecks) {
        Write-Host 'Windows araçları' -ForegroundColor Cyan
        $Report.NativeChecks | Format-Table -Property Tool,Volume,ExitCode,Status,Detail,NextStep -Wrap -AutoSize | Out-Host
    }
    if ($Report.Findings) {
        Write-Host 'Güvenlik bulguları' -ForegroundColor Cyan
        $Report.Findings | Format-Table -Wrap -AutoSize | Out-Host
    }
    if ($Report.DriverFindings) {
        Write-Host 'Sürücü bulguları' -ForegroundColor Cyan
        $Report.DriverFindings | Format-Table -Wrap -AutoSize | Out-Host
    }
    if ($Report.Context.Gaming) { Write-PCFixerGamingAudit $Report.Context.Gaming }
    if ($Report.Recommendations) {
        Write-Host 'Sistem önerileri' -ForegroundColor Cyan
        $Report.Recommendations | Format-Table -Wrap -AutoSize | Out-Host
    }
    $items = @(Get-PCFixerAssessmentItems -Report $Report)
    $verdict = Get-PCFixerOverallVerdict -Items $items
    Write-Host ('{0} | {1}' -f $verdict.Title, $verdict.Text) -ForegroundColor Cyan
    $priorities = @(Get-PCFixerMaintenancePriorities -Items $items)
    Write-Host ''
    Write-Host 'Şimdi ne yapmalıyım?' -ForegroundColor Cyan
    if (-not $priorities.Count) { Write-Host 'Tamamlanan kontrollerde öncelikli bulgu yok.' }
    foreach ($item in $priorities) {
        if ($item.Level -eq 'crit') { Write-Host ("[Kritik] {0}" -f $item.Area) -ForegroundColor Red }
        else { Write-Host ("[Uyarı] {0}" -f $item.Area) -ForegroundColor Yellow }
        Write-Host ('  {0}' -f $item.Text)
        Write-Host ('  Sıradaki adım | {0}' -f $item.NextStep)
    }
}
