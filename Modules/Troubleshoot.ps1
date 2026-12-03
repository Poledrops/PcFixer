function Read-PCFixerTroubleshootSymptom {
    $options = [ordered]@{
        '1' = @('Yavaş açılıyor', 'Startup')
        '2' = @('Disk doluyor', 'DiskSpace')
        '3' = @('Kendi kendine kapanıyor', 'UnexpectedShutdown')
        '4' = @('Oyun takılıyor', 'GameStutter')
    }
    Write-Host 'Sorunumu bul' -ForegroundColor Cyan
    foreach ($option in $options.GetEnumerator()) { Write-Host ('{0}  {1}' -f $option.Key, $option.Value[0]) }
    Write-Host '0  Ana menü'
    while ($true) {
        Write-Host 'Seçim: ' -NoNewline
        $key = [Console]::ReadKey($true).KeyChar.ToString()
        Write-Host ''
        if ($key -eq '0') { return }
        if ($options.Contains($key)) { return $options[$key][1] }
        Write-Host 'Geçersiz giriş. 1, 2, 3, 4 veya 0 tuşunu kullanın.' -ForegroundColor Yellow
    }
}

function Read-PCFixerGameStutterProcess {
    $current = [Diagnostics.Process]::GetCurrentProcess()
    try { $sessionId = $current.SessionId }
    finally { $current.Dispose() }
    $games = @(foreach ($process in (Get-Process -ErrorAction SilentlyContinue)) {
        try {
            if ($process.Id -ne $PID -and $process.SessionId -eq $sessionId -and $process.MainWindowHandle -ne [IntPtr]::Zero) {
                [pscustomobject]@{ Name = $process.ProcessName; ProcessId = $process.Id }
            }
        }
        catch { }
        finally { $process.Dispose() }
    }) | Sort-Object Name,ProcessId
    $games = @($games | Where-Object { $_ })
    for ($index = 0; $index -lt $games.Count; $index++) {
        Write-Host ('{0,2} | {1}.exe | PID {2}' -f ($index + 1), $games[$index].Name, $games[$index].ProcessId)
    }
    while ($true) {
        $choice = ([string](Read-Host 'Oyun numarası | Listede yoksa PID 1234 | Geri dönmek için Enter')).Trim()
        if (-not $choice) { return }
        $number = 0
        if ([int]::TryParse($choice, [ref]$number) -and $number -ge 1 -and $number -le $games.Count) { return $games[$number - 1].ProcessId }
        if ($choice -match '\APID\s+([0-9]+)\z' -and [int]::TryParse($Matches[1], [ref]$number) -and $number -gt 0) { return $number }
        Write-Host 'Listedeki bir numarayı veya PID ve işlem kimliğini girin.' -ForegroundColor Yellow
    }
}

function Write-PCFixerGameStutterReport {
    param($Benchmark, [string]$FramePath)

    $stutter = $Benchmark.Stutter
    Write-Host ('Oyun takılıyor | {0} | {1:N1} ortalama FPS | en uzun kare {2:N1} ms' -f $Benchmark.Frame.Application, $Benchmark.Frame.AverageFps, $Benchmark.Frame.LongestFrameTimeMs) -ForegroundColor Cyan
    Write-Host ('Takılma eşiği {0:N1} ms | eşiği geçen {1} kare | öne çıkan karelerle çakışan {2} sayaç örneği' -f $stutter.ThresholdMs, $stutter.HitchCount, $stutter.LinkedSamples)
    if ($stutter.LongFrames.Count) {
        $relations = @{ OverlapsFrame = 'Çakışıyor'; PrecedesFrame = 'Öncesinde'; NoNearbySample = 'Yakın örnek yok' }
        $stutter.LongFrames | ForEach-Object {
            [pscustomobject]@{
                Saniye = $_.OffsetSeconds; 'Kare ms' = $_.FrameTimeMs; 'Durum' = $relations[$_.SampleRelation]
                'Çakışan örnek' = $_.SampleIndices.Count
            }
        } | Format-Table -AutoSize | Out-Host
    }
    $stutter.Resources | Select-Object @{n='Kaynak';e={$_.Resource}}, @{n='Takılma ort.';e={$_.DuringHitch}}, @{n='Diğer örneklerin ort.';e={$_.OtherSamples}}, @{n='Gözlem';e={$_.State}} | Format-Table -Wrap -AutoSize | Out-Host
    Write-Host $stutter.TimingDetail
    foreach ($finding in $stutter.Resources | Where-Object NextStep) { Write-Host $finding.NextStep }
    Write-Host $stutter.NextStep
    Write-Host ('Kare kaydı | {0}' -f $FramePath)
}

function Get-PCFixerRecentBootTimes {
    param([int]$Days)

    $filter = @{
        LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'
        Id = 100
        StartTime = (Get-Date).AddDays(-$Days)
    }
    $events = [Collections.Generic.List[object]]::new()
    $available = $true
    try {
        Get-WinEvent -FilterHashtable $filter -MaxEvents 5 -ErrorAction Stop | ForEach-Object {
            try {
                $record = [xml]$_.ToXml()
                $bootTime = $record.SelectSingleNode("//*[local-name()='Data' and @Name='BootTime']")
                $milliseconds = 0L
                if ($bootTime -and $_.TimeCreated -and [long]::TryParse($bootTime.InnerText, [ref]$milliseconds) -and $milliseconds -gt 0) {
                    $events.Add([pscustomobject]@{
                        TimeUtc = $_.TimeCreated.ToUniversalTime().ToString('o'); BootMilliseconds = $milliseconds
                    })
                }
            }
            finally { $_.Dispose() }
        }
    }
    catch { $available = (($_.FullyQualifiedErrorId -split ',')[0] -eq 'NoMatchingEventsFound') }
    [pscustomobject]@{ Available = $available; Recent = $events.ToArray() }
}

function Get-PCFixerTroubleshootReport {
    param(
        [ValidateSet('Startup','DiskSpace','UnexpectedShutdown')][string]$Symptom,
        [int]$Days,
        [string]$DriveLetter,
        [string]$IncidentTime
    )

    switch ($Symptom) {
        'Startup' {
            $startup = Get-PCFixerStartupAssessment
            $boot = Get-PCFixerRecentBootTimes -Days $Days
            [pscustomobject]@{
                Symptom = $Symptom; Days = $Days; Boot = $boot
                Startup = ($startup | Select-Object StartupInventoryAvailable,StartupEntryCount,StartupInventoryScope,ServicesAvailable,AutoStartServiceCount)
                NextStep = 'Görev Yöneticisi > Başlangıç uygulamaları > Başlangıç etkisi sütununu inceleyin.'
            }
        }
        'DiskSpace' {
            $disk = if ($DriveLetter) { Get-PCFixerDiskUsage -Letter $DriveLetter } else { Get-PCFixerDiskUsage }
            [pscustomobject]@{ Symptom = $Symptom; Disk = $disk }
        }
        'UnexpectedShutdown' {
            $timeline = Get-PCFixerIncidentTimeline -Days $Days -IncidentTime $IncidentTime
            $signals = @($timeline.Events | ForEach-Object { $_.Signal })
            $next = if ('BugCheck1001' -in $signals) { 'Mavi ekran kaydı var. Aynı saatteki durdurma kodunu Windows Güvenilirlik Geçmişi ekranında inceleyin.' }
                elseif ('HardwareWhea' -in $signals) { 'Donanım uyarısı var. Kapanma saatiyle çakışan WHEA kayıtlarını inceleyin.' }
                elseif (@($signals | Where-Object { $_ -in @('DiskIo','StorageTimeout','FileSystemNtfs') }).Count) { 'Depolama uyarısı var. Önemli dosyaları yedekleyip Disk ve kurtarma tanısına bakın.' }
                elseif ('KernelPower41' -in $signals -or 'UnexpectedShutdown6008' -in $signals) { 'Beklenmedik kapanma kaydı var. Nedeni belirsiz. Tekrarlarsa saati not edip bu ekranı o saate odaklayın.' }
                elseif ($timeline.Availability -eq 'Unavailable') { 'Windows Sistem günlüğüne erişimi kontrol edin.' }
                elseif ($timeline.Availability -eq 'Partial') { 'Olay günlüğü kapsamı eksik. Kapanma saatini girip daha dar bir aralık sorgulayın.' }
                else { 'Seçili türlerde olay bulunamadı. Sorun tekrarlarsa saati not edip o aralığı kontrol edin.' }
            [pscustomobject]@{ Symptom = $Symptom; Timeline = $timeline; NextStep = $next }
        }
    }
}

function Format-PCFixerDiskUsageBytes {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    '{0} B' -f $Bytes
}

function Write-PCFixerTroubleshootReport {
    param($Report, [switch]$Json, [switch]$FromMenu)
    if ($Json) { Write-PCFixerReport $Report -Json; return }

    switch ($Report.Symptom) {
        'Startup' {
            Write-Host 'Yavaş açılıyor' -ForegroundColor Cyan
            if ($Report.Boot.Recent.Count) {
                Write-Host 'Windows günlüğündeki son açılış süreleri' -ForegroundColor Cyan
                foreach ($boot in $Report.Boot.Recent) {
                    Write-Host ('{0:yyyy-MM-dd HH:mm} | {1:N1} sn' -f ([datetimeoffset]::Parse($boot.TimeUtc).ToLocalTime()), ($boot.BootMilliseconds / 1000))
                }
            }
            elseif ($Report.Boot.Available) { Write-Host ('Son {0} gün için açılış süresi bulunamadı.' -f $Report.Days) }
            else { Write-Host 'Windows açılış günlüğü okunamadı.' -ForegroundColor Yellow }
            if ($Report.Startup.StartupInventoryAvailable) {
                Write-Host ('Windows başlangıç envanteri | {0} kayıt' -f $Report.Startup.StartupEntryCount)
            }
            else { Write-Host 'Windows başlangıç envanteri okunamadı.' -ForegroundColor Yellow }
            Write-Host ('Sıradaki adım | {0}' -f $Report.NextStep)
        }
        'DiskSpace' {
            $disk = $Report.Disk
            Write-Host ('{0}: boş alan {1:N2} / {2:N2} GB' -f $disk.Drive, ($disk.FreeBytes / 1GB), ($disk.TotalBytes / 1GB)) -ForegroundColor Cyan
            if ($disk.PreviousCapturedUtc) {
                $previousLocal = [datetimeoffset]::Parse($disk.PreviousCapturedUtc).ToLocalTime()
                Write-Host ('Önceki tarama {0:yyyy-MM-dd HH:mm} | Boş alan farkı {1:+0.00;-0.00;0.00} GB' -f $previousLocal, ($disk.FreeChangeBytes / 1GB))
            }
            elseif ($disk.SnapshotSaved) { Write-Host 'İlk ölçüm kaydedildi. Büyümeyi görmek için aynı sürücüyü daha sonra tekrar tarayın.' }
            if (-not $disk.SnapshotSaved) { Write-Host 'Bu ölçüm sonraki karşılaştırma için kaydedilemedi.' -ForegroundColor Yellow }
            if ($disk.UnreadableEntries -or $disk.ScanLimitReached -or $disk.FolderLimitReached) {
                Write-Host 'Tarama kısmi. Erişim veya tarama sınırı nedeniyle bazı konumlar eksik olabilir.' -ForegroundColor Yellow
            }
            if ($disk.ExcludedEntries) { Write-Host ('Atlanan bağlantı veya çevrimdışı giriş | {0}' -f $disk.ExcludedEntries) }
            if ($disk.RootFilesBytes) { Write-Host ('Doğrudan sürücü kökündeki ölçülen dosyalar | {0}' -f (Format-PCFixerDiskUsageBytes $disk.RootFilesBytes)) }
            Write-Host 'Klasörler ana dosya akışları için diskte ayrılan alanı gösterir. Alt klasörler üst klasör toplamına dahildir.'
            if ($disk.SharedFileCount) {
                Write-Host ('Birden çok sabit bağlantısı olan dosyalar | {0} dosya | {1} ortak alan' -f $disk.SharedFileCount,(Format-PCFixerDiskUsageBytes $disk.SharedFileBytes))
            }
            $paths = [Collections.Generic.List[string]]::new()
            Write-Host 'En büyük ölçülen klasörler' -ForegroundColor Cyan
            if (-not $disk.LargestFolders.Count) { Write-Host 'Listelenecek klasör bulunamadı.' }
            foreach ($folder in $disk.LargestFolders) {
                $paths.Add($folder.Path)
                $scope = if (-not $folder.Complete) { ' (kısmi)' } else { '' }
                Write-Host ('{0,2} | {1,12} | {2}{3}' -f $paths.Count, (Format-PCFixerDiskUsageBytes $folder.Bytes), $folder.Path, $scope)
            }
            if ($disk.PreviousCapturedUtc -and -not $disk.FolderGrowthComparable) {
                Write-Host 'Önceki taramada klasör karşılaştırması için gerekli sabit bağlantı bilgisi yok. Sonraki taramada karşılaştırılabilir.'
            }
            elseif ($disk.PreviousCapturedUtc) {
                Write-Host ('En çok büyüyen klasörler | {0} karşılaştırılabilir klasör' -f $disk.ComparableFolders) -ForegroundColor Cyan
                if ($disk.SharedFoldersSkipped) {
                    Write-Host ('Sabit bağlantı içeren {0} klasör karşılaştırma dışında tutuldu.' -f $disk.SharedFoldersSkipped)
                }
                if (-not $disk.GrowingFolders.Count) { Write-Host 'Karşılaştırılabilen klasörlerde büyüme bulunamadı.' }
                foreach ($folder in $disk.GrowingFolders) {
                    $paths.Add($folder.Path)
                    Write-Host ('{0,2} | +{1,-11} | {2}' -f $paths.Count, (Format-PCFixerDiskUsageBytes $folder.ChangeBytes), $folder.Path)
                }
            }
            if ($FromMenu -and $paths.Count) {
                $choice = Read-Host 'Dosya Gezgini ile açmak için klasör numarası | Devam etmek için Enter'
                if ($choice) {
                    $number = 0
                    if (-not [int]::TryParse($choice, [ref]$number) -or $number -lt 1 -or $number -gt $paths.Count) {
                        Write-Host 'Listede bu numarada bir klasör yok.' -ForegroundColor Yellow
                    }
                    else {
                        $folderPath = $paths[$number - 1]
                        if (-not [IO.Directory]::Exists($folderPath)) { throw 'Klasör artık erişilebilir değil.' }
                        $explorer = Join-Path ([IO.Path]::GetDirectoryName([Environment]::SystemDirectory)) 'explorer.exe'
                        Start-Process -FilePath $explorer -ArgumentList ('"{0}"' -f $folderPath) -ErrorAction Stop
                    }
                }
            }
        }
        'UnexpectedShutdown' {
            Write-PCFixerIncidentTimeline $Report.Timeline -Title 'Kendi kendine kapanıyor'
            Write-Host ('Sıradaki adım | {0}' -f $Report.NextStep)
        }
    }
}
