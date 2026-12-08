function Write-PCFixerProgress {
    param([ValidateRange(0, 100)][int]$Percent, [string]$Stage)
    $filled = [int][Math]::Floor($Percent * 12 / 100)
    $bar = ('#' * $filled) + ('-' * (12 - $filled))
    Write-Host ('[{0}] {1,3}%  {2}' -f $bar, $Percent, $Stage) -ForegroundColor Cyan
}

function Write-PCFixerReport {
    param([AllowNull()]$Report, [switch]$Json)
    if ($Json) {
        ConvertTo-Json -InputObject $Report -Depth 12
        return
    }
    if ($null -eq $Report) { return }
    if ($Report -is [array]) {
        if ($Report.Count -gt 0) { $Report | Format-List * | Out-Host }
        else { Write-Host 'Listelenecek kayıt yok.' }
        return
    }
    if ($Report -is [string]) { Write-Host $Report; return }
    foreach ($property in $Report.PSObject.Properties) {
        $value = $property.Value
        if ($null -eq $value -or $value -is [ValueType] -or $value -is [string]) {
            Write-Host ('{0,-27} {1}' -f $property.Name, $value)
        }
        elseif ($value -is [array] -and @($value | Where-Object {
            $null -ne $_ -and $_ -isnot [ValueType] -and $_ -isnot [string]
        }).Count -eq 0) {
            $text = if ($value.Count -eq 0) { '—' } else { $value -join ', ' }
            Write-Host ('{0,-27} {1}' -f $property.Name, $text)
        }
        else {
            Write-Host ''
            Write-Host $property.Name -ForegroundColor Cyan
            $value | Format-List * | Out-Host
        }
    }
}

function Write-PCFixerHealthReport {
    param($Report, [switch]$Json)
    if ($Json) { Write-PCFixerReport $Report -Json; return }
    Write-PCFixerReport ($Report | Select-Object TimestampUtc,Days,Defender,WindowsUpdate)
    Write-Host 'Etkin güvenlik duvarı profilleri' -ForegroundColor Cyan
    Write-PCFixerReport $Report.Firewall
    Write-Host 'Sistem olayları' -ForegroundColor Cyan
    Write-PCFixerReport $Report.Reliability
    Write-Host 'Bulgular' -ForegroundColor Cyan
    Write-PCFixerReport @($Report.Findings)
}

function Write-PCFixerIncidentTimeline {
    param($Report, [switch]$Json, [string]$Title = 'Çökme ve sistem olayları çizelgesi')
    if ($Json) { Write-PCFixerReport $Report -Json; return }

    $toLocal = {
        param([string]$Utc)
        ([datetimeoffset]::Parse($Utc, [Globalization.CultureInfo]::InvariantCulture)).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz')
    }
    Write-Host $Title -ForegroundColor Cyan
    Write-Host ('Yerel saat aralığı {0} – {1}' -f (& $toLocal $Report.StartUtc), (& $toLocal $Report.EndUtc))
    if ($Report.Availability -eq 'Unavailable') { Write-Host 'Windows Sistem günlüğü okunamadı.' -ForegroundColor Yellow; return }
    if ($Report.Availability -eq 'Partial') { Write-Host 'Sistem günlüğü bu aralığı kısmen kapsıyor veya bazı sorgular tamamlanamadı.' -ForegroundColor Yellow }
    if ($Report.Truncated) { Write-Host ('En yeni {0} kayıt gösteriliyor.' -f $Report.Events.Count) }
    if (-not $Report.Events.Count) { Write-Host 'Okunabilen kayıtlarda seçili türlerden olay bulunamadı.'; return }

    $labels = @{
        HardwareWhea = 'Donanım (WHEA)'
        DiskIo = 'Disk G/Ç'
        StorageTimeout = 'Depolama zaman aşımı'
        FileSystemNtfs = 'NTFS dosya sistemi'
        KernelPower41 = 'Beklenmedik yeniden başlatma'
        UnexpectedShutdown6008 = 'Beklenmedik kapanma'
        BugCheck1001 = 'Mavi ekran (BugCheck)'
    }
    $Report.Events | ForEach-Object {
        [pscustomobject]@{ 'Yerel saat' = & $toLocal $_.TimeUtc; Olay = $labels[$_.Signal]; Kimlik = $_.EventId; Kaynak = $_.Provider }
    } | Format-Table -Wrap -AutoSize | Out-Host
    Write-Host 'Aynı kapanma birden fazla kayıt oluşturabilir. Yakın zamanlı olaylar olası bir bağlantıyı gösterir.'
}

function Write-PCFixerQuickCheck {
    param($Report, [switch]$Json)
    if ($Json) { Write-PCFixerReport $Report -Json; return }

    $protectionText = {
        param($Enabled)
        if ($null -eq $Enabled) { 'Bilinmiyor' } elseif ($Enabled) { 'Açık' } else { 'Kapalı' }
    }
    Write-Host 'Hızlı kontrol' -ForegroundColor Cyan
    # Aynı eşikler ve sıradaki adımlar bakım raporunda da kullanılır.
    $items = @(Get-PCFixerAssessmentItems -Report ([pscustomobject]@{ Context = [pscustomobject]@{
        Health = [pscustomobject]@{ Defender = $Report.Defender; Firewall = $Report.Firewall; WindowsUpdate = $Report.WindowsUpdate }
        Profile = [pscustomobject]@{ Disk = $Report.Disk }
    } }))
    foreach ($drive in $Report.Disk.Volumes) {
        $level = $items | Where-Object Area -eq ('{0}: sürücüsü' -f $drive.DriveLetter) | Select-Object -First 1 -ExpandProperty Level
        $color = @{}
        if ($level -eq 'crit') { $color.ForegroundColor = 'Red' }
        elseif ($level -eq 'warn') { $color.ForegroundColor = 'Yellow' }
        Write-Host ('{0}: boş alan %{1} ({2:N1} GB)' -f $drive.DriveLetter, $drive.FreePercent, ($drive.FreeBytes / 1GB)) @color
    }
    if (-not $Report.Disk.Volumes.Count -and $Report.Disk.Availability -eq 'Available') { Write-Host 'Yerel sabit sürücü bulunamadı.' }
    if ($Report.Disk.Availability -ne 'Available') { Write-Host 'Bazı yerel sürücülerin boş alanı okunamadı.' -ForegroundColor Yellow }
    $mode = switch ($Report.Defender.RunningMode) {
        'Normal' { 'Normal' }
        { $_ -in @('Passive','SxS Passive Mode') } { 'Pasif' }
        'EDR Block Mode' { 'EDR engelleme modu' }
        default { 'Bilinmiyor' }
    }
    Write-Host ('Defender modu {0} | Gerçek zamanlı koruma {1}' -f $mode, (& $protectionText $Report.Defender.RealTimeProtectionEnabled))
    $profiles = @{ Domain = 'Etki alanı'; Private = 'Özel'; Public = 'Genel' }
    $firewall = foreach ($profile in $Report.Firewall.Profiles) {
        '{0} {1}' -f $profiles[$profile.Name], (& $protectionText $profile.Enabled)
    }
    Write-Host ('Güvenlik duvarı | {0}' -f ($firewall -join ' · '))
    $restart = @{ Required = 'Yeniden başlatma gerekiyor'; NotReported = 'Güncelleme için yeniden başlatma beklenmiyor'; Unknown = 'Yeniden başlatma durumu okunamadı' }
    Write-Host ('Windows Update | {0}' -f $restart[$Report.WindowsUpdate.State])
    Write-Host ''
    Write-PCFixerIncidentTimeline $Report.Timeline -Title 'Son önemli sistem olayları'
    Write-Host ''
    Write-Host 'Şimdi ne yapmalıyım?' -ForegroundColor Cyan
    $priorities = @(Get-PCFixerMaintenancePriorities -Items $items)
    if (-not $priorities.Count) { Write-Host 'Okunabilen disk, koruma ve güncelleme bilgilerinde öncelikli bulgu yok.' }
    Write-PCFixerPriorities $priorities
}

function Write-PCFixerPriorities {
    param([object[]]$Items)
    foreach ($item in $Items) {
        if ($item.Level -eq 'crit') { Write-Host ('[Kritik] {0}' -f $item.Area) -ForegroundColor Red }
        else { Write-Host ('[Uyarı] {0}' -f $item.Area) -ForegroundColor Yellow }
        Write-Host ('  {0}' -f $item.Text)
        Write-Host ('  Sıradaki adım | {0}' -f $item.NextStep)
    }
}

# Pencereye sürüklenen dosyalar tırnak içinde gelir.
function Read-PCFixerPathInput {
    param([string]$Prompt)
    ([string](Read-Host $Prompt)).Trim().Trim('"').Trim()
}

function Read-PCFixerLocalJson {
    param([Parameter(Mandatory)][string]$Path, [int]$MaximumBytes = 64KB)
    $fullPath = Resolve-PCFixerLocalDataFile -Path $Path -Extension '.json'
    $stream = [IO.File]::Open($fullPath, 'Open', 'Read', 'Read')
    try {
        if ($stream.Length -gt $MaximumBytes) { throw ('JSON dosyası {0} KiB sınırını aşıyor.' -f ($MaximumBytes / 1KB)) }
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true, 4096, $true)
        try { $content = $reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop }
        finally { $reader.Dispose() }
    }
    finally { $stream.Dispose() }
    if ($content -isnot [pscustomobject]) { throw 'JSON kökü bir nesne olmalıdır.' }
    $content
}

function ConvertTo-PCFixerContext {
    param($Value)
    if ($Value -isnot [pscustomobject]) { throw 'Kare ölçüm bağlamı bir JSON nesnesi olmalıdır.' }
    $context = @{}
    foreach ($property in $Value.PSObject.Properties) { $context[$property.Name] = $property.Value }
    $context
}

function Get-PCFixerComparisonOptions {
    param([string]$Manifest)
    $document = Read-PCFixerLocalJson $Manifest
    foreach ($key in @('BeforePath','AfterPath','BeforeContext','AfterContext')) {
        if (-not $document.PSObject.Properties[$key]) { throw "Karşılaştırma bildirimi alanı eksik: $key" }
    }
    $options = @{
        BeforePath = [string[]]@($document.BeforePath)
        AfterPath = [string[]]@($document.AfterPath)
        BeforeContext = ConvertTo-PCFixerContext $document.BeforeContext
        AfterContext = ConvertTo-PCFixerContext $document.AfterContext
    }
    foreach ($key in @('Application','Metric','Format','BeforeProcessId','AfterProcessId','BeforeSwapChain','AfterSwapChain')) {
        if ($document.PSObject.Properties[$key]) { $options[$key] = $document.$key }
    }
    foreach ($key in @('BeforeTelemetryPath','AfterTelemetryPath')) {
        if ($document.PSObject.Properties[$key]) { $options[$key] = [string[]]@($document.$key) }
    }
    $options
}

function Show-PCFixerComparison {
    param($Comparison)
    $rows = foreach ($key in @('AverageFps','OnePercentLowFps','PointOnePercentLowFps','MeanFrameTimeMs','P95FrameTimeMs','P99FrameTimeMs','P999FrameTimeMs')) {
        if (-not $Comparison.Before.PSObject.Properties[$key]) { continue }
        [pscustomobject]@{
            Metric = $key
            Before = [Math]::Round($Comparison.Before.$key, 3)
            After = [Math]::Round($Comparison.After.$key, 3)
            DeltaPercent = [Math]::Round($Comparison.DeltasPercent.$key, 2)
        }
    }
    $rows | Format-Table -AutoSize | Out-Host
    if ($Comparison.PSObject.Properties['Telemetry'] -and $Comparison.Telemetry) {
        Write-Host 'Oyun sırasında kaynak karşılaştırması' -ForegroundColor Cyan
        $Comparison.Telemetry.Metrics | Format-Table -AutoSize | Out-Host
        Write-Host ("GPU sıcaklık kısıtlaması | Önce {0} | Sonra {1}" -f $Comparison.Telemetry.ThermalBefore, $Comparison.Telemetry.ThermalAfter)
        $Comparison.Telemetry.ExternalMeasurements | Format-Table -AutoSize | Out-Host
    }
    $Comparison.Pacing | Format-Table -AutoSize | Out-Host
    foreach ($item in (@($Comparison.InputLatency.PSObject.Properties) + @($Comparison.RenderLatency.PSObject.Properties))) {
        if ($null -eq $item.Value) { continue }
        Write-Host ("Gecikme | {0}" -f $item.Name) -ForegroundColor Cyan
        $item.Value | Format-List * | Out-Host
    }
    $color = if ($Comparison.EvidencePassed) { 'Green' } else { 'Yellow' }
    Write-Host $Comparison.EvidenceReason -ForegroundColor $color
    Write-Host 'FPS artışı ile kare süresi azalışı iyileşme yönüdür.'
}

function Read-PCFixerConfirmation {
    param([string]$Prompt, [scriptblock]$OnStop)
    $answer = Read-Host "$Prompt Onaylamak için UYGULA yazın"
    if ($answer -eq '0' -and $OnStop) { $null = & $OnStop }
    $answer -ceq 'UYGULA'
}

function Assert-PCFixerWritableSession {
    $compatibility = Get-PCFixerCompatibility
    if (-not $compatibility.IsSupported -or -not $compatibility.IsNativeProcess -or
        -not $compatibility.IsAdministrator -or $PSVersionTable.PSEdition -ne 'Desktop' -or
        $PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1) {
        throw 'Bu işlem için Komut İstemi uygulamasını yönetici olarak açıp pcfixer.cmd dosyasını çalıştırın.'
    }
}

function Assert-PCFixerNewChangePreflight {
    $restart = Get-PCFixerPendingRestart
    if ($restart.State -eq 'Required') {
        throw 'Windows Update yeniden başlatma bekliyor. Yeni PCFixer değişikliğini başlatmak için güncelleme yeniden başlatmasını tamamlayın.'
    }
    if ($restart.State -eq 'Unknown') {
        Write-Host 'Windows Update yeniden başlatma durumu okunamadı. Geri yükleme noktası ayrıca doğrulanacak.' -ForegroundColor Yellow
    }
}

function Invoke-PCFixerJournalMenu {
    param([ValidateSet('Status','Recover','Undo','Cleanup')][string]$Operation, [string]$Id)
    Assert-PCFixerWritableSession
    $candidates = @()
    if ($Operation -eq 'Cleanup') {
        $preview = Get-PCFixerCleanupPreview
        if (-not $preview.Available) { throw $preview.Detail }
        $candidates = @($preview.Candidates)
        if ($candidates.Count -eq 0) { Write-Host 'Uygun eski CBS günlüğü bulunamadı.'; return }
        $candidates | Format-Table -AutoSize | Out-Host
        Write-Host 'NTFS sıkıştırma kısa süreli G/Ç üretir. Geri alma için birimde boş alan gerekir.' -ForegroundColor Yellow
        if (-not (Read-PCFixerConfirmation 'Listelenen günlüklerde geri alınabilir sıkıştırma denensin mi?')) { return }
        Invoke-PCFixerProtectedLogCleanup -Candidates $candidates -Preflight ${function:Assert-PCFixerNewChangePreflight}
        return
    }
    elseif ($Operation -eq 'Undo') {
        if (-not $Id) { $Id = Read-Host 'Geri alınacak işlem kimliği' }
        $Id = ConvertTo-PcfPlanId $Id
        if (-not (Read-PCFixerConfirmation "İşlem $Id geri alınsın mı?")) { return }
    }
    elseif ($Operation -eq 'Recover') {
        if (-not (Read-PCFixerConfirmation 'Yarım kalan işlemler geri alınsın mı?')) { return }
    }
    Use-PcfTransactionStore -Action {
        param($Store)
        switch ($Operation) {
            'Status' { Get-PcfTransactions $Store; return }
            'Recover' {
                if (@(Get-PcfTransactions $Store | Where-Object { $_.State -eq 'Pending' -and $_.Steps.Kind -contains 'CompressWindowsLog' }).Count -gt 0) {
                    Initialize-PCFixerLogCompression -PrivateDirectory $Store.Root
                }
                Repair-PcfTransactions $Store
                return
            }
            'Undo' {
                $record = Get-PcfJournalRecord $Store $Id
                if (@($record.Steps | Where-Object { $_.Kind -eq 'CompressWindowsLog' }).Count -gt 0) {
                    Initialize-PCFixerLogCompression -PrivateDirectory $Store.Root
                }
                Undo-PcfTransaction $Store -Id $Id
                return
            }
        }
    }
}

function Invoke-PCFixerProtectedLogCleanup {
    param([object[]]$Candidates, [scriptblock]$Preflight)
    Assert-PCFixerWritableSession
    Use-PcfTransactionStore -Action {
        param($Store)
        Initialize-PCFixerLogCompression -PrivateDirectory $Store.Root
        $steps = @(foreach ($candidate in $Candidates) {
            try { New-PCFixerLogCompressionStep -Name $candidate.Name }
            catch { Write-Host ("Atlandı {0} | {1}" -f $candidate.Name, $_.Exception.Message) -ForegroundColor Yellow }
        })
        if ($steps.Count -eq 0) { Write-Host 'Güvenlik denetiminden geçen günlük bulunamadı.'; return }
        Write-Host 'Geri yükleme noktası ve işlem günlüğü doğrulanıyor.' -ForegroundColor Cyan
        Invoke-PcfTransaction $Store -Description 'Eski Windows CBS günlüklerinin NTFS sıkıştırması' -Steps $steps -Preflight $Preflight
    }
}

function Restore-PCFixerInterruptedSession {
    $root = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)) 'PCFixer'
    if (-not [IO.Directory]::Exists($root)) { return }
    Use-PcfTransactionStore -Action {
        param($Store)
        $pending = @(Get-PcfTransactions $Store | Where-Object { $_.State -eq 'Pending' })
        if ($pending.Count -eq 0) { return }
        Write-Host ("Kesintide yarım kalan {0} işlem geri alınıyor." -f $pending.Count) -ForegroundColor Yellow
        if (@($pending | Where-Object { $_.Steps.Kind -contains 'CompressWindowsLog' }).Count -gt 0) {
            Initialize-PCFixerLogCompression -PrivateDirectory $Store.Root
        }
        Repair-PcfTransactions $Store
    }
}

function Open-PCFixerWindowsView {
    param([ValidateSet('Gaming','Graphics','Startup','Storage','Network','Recovery','Drives')][string]$View)
    if ((Get-PCFixerCompatibility).IsAdministrator) {
        throw 'Windows ayar bağlantıları için PCFixer programını normal CMD oturumunda açın.'
    }
    if ($View -eq 'Drives') {
        Start-Process -FilePath (Join-Path ([Environment]::SystemDirectory) 'dfrgui.exe') -ErrorAction Stop
        return
    }
    $settings = @{
        Gaming = 'ms-settings:gaming-gamemode'; Graphics = 'ms-settings:display-advancedgraphics'
        Startup = 'ms-settings:startupapps'; Storage = 'ms-settings:storagesense'
        Network = 'ms-settings:network-status'; Recovery = 'ms-settings:recovery'
    }
    Start-Process -FilePath $settings[$View] -ErrorAction Stop
}
