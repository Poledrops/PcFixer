$script:PCFixerTr = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')

function Get-PCFixerProp {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    $property.Value
}

# A missing property must read as an empty list, not as a one-element array holding $null.
function Get-PCFixerList {
    param($Object, [string]$Name)
    @(Get-PCFixerProp $Object $Name | Where-Object { $null -ne $_ })
}

function ConvertTo-PCFixerHtmlText {
    param($Value)
    # Only markup-significant characters are escaped so Turkish letters stay as plain UTF-8.
    ([string]$Value).Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("'", '&#39;')
}

function Format-PCFixerGigabytes {
    param($Bytes)
    if ($null -eq $Bytes) { return '-' }
    ([double]$Bytes / 1GB).ToString('N1', $script:PCFixerTr) + ' GB'
}

function Format-PCFixerNumber {
    param($Value, [string]$Format = 'N0')
    if ($null -eq $Value) { return '-' }
    ([double]$Value).ToString($Format, $script:PCFixerTr)
}

$script:PCFixerDriverClassNames = @{ BLUETOOTH = 'Bluetooth'; DISPLAY = 'Ekran'; HDC = 'Depolama (IDE/SATA)'; MEDIA = 'Ses'; NET = 'Ağ'; SCSIADAPTER = 'Depolama (SCSI)' }
$script:PCFixerFirewallNames = @{ Domain = 'Etki alanı'; Private = 'Özel'; Public = 'Genel' }
$script:PCFixerActionNames = @{ Block = 'Engelle'; Allow = 'İzin ver' }

function Get-PCFixerStatusColor {
    param([string]$Status)
    switch ($Status) {
        'Tamamlandı' { '#1a7f4b' }
        'Atlandı' { '#8793a3' }
        'Önizleme' { '#1f6feb' }
        'Hata' { '#c62f2f' }
        'Bulgu' { '#c27d0e' }
        'Eksik ölçüm' { '#1f6feb' }
        'Durduruldu' { '#c27d0e' }
        default { '#8793a3' }
    }
}

# ---- Değerlendirme -------------------------------------------------------------------------

function Get-PCFixerAssessmentItems {
    param($Report)

    $context = Get-PCFixerProp $Report 'Context'
    $health = Get-PCFixerProp $context 'Health'
    $profile = Get-PCFixerProp $context 'Profile'
    $drivers = Get-PCFixerProp $context 'Drivers'
    $items = [Collections.Generic.List[object]]::new()
    function Add-Item([string]$Level, [string]$Area, [string]$Text, [string]$NextStep) {
        $items.Add([pscustomobject]@{ Level = $Level; Area = $Area; Text = $Text; NextStep = $NextStep })
    }

    $defender = Get-PCFixerProp $health 'Defender'
    $mode = Get-PCFixerProp $defender 'RunningMode'
    $antivirus = Get-PCFixerProp $defender 'AntivirusEnabled'
    $realTime = Get-PCFixerProp $defender 'RealTimeProtectionEnabled'
    if ($mode -in @('Passive', 'SxS Passive Mode', 'EDR Block Mode')) {
        Add-Item 'missing' 'Etkin antivirüs' 'Defender pasif veya EDR modunda. Etkin antivirüs doğrulanamadı.'
    }
    elseif ($mode -eq 'Normal' -and ($false -eq $antivirus -or $false -eq $realTime)) {
        Add-Item 'crit' 'Microsoft Defender' 'Antivirüs veya gerçek zamanlı koruma kapalı görünüyor.' 'Windows Güvenliği > Virüs ve tehdit koruması ekranında etkin antivirüsü ve koruma durumunu kontrol edin.'
    }
    elseif ($true -eq $antivirus -and $true -eq $realTime) {
        if (Get-PCFixerProp $defender 'SignaturesOutOfDate') { Add-Item 'warn' 'Microsoft Defender' 'Gerçek zamanlı koruma açık ancak imzalar güncel değil.' 'Windows Güvenliği > Virüs ve tehdit koruması > Koruma güncelleştirmeleri ekranını açın.' }
        elseif ($false -eq (Get-PCFixerProp $defender 'SignaturesOutOfDate')) { Add-Item 'ok' 'Microsoft Defender' 'Antivirüs ve gerçek zamanlı koruma açık, imzalar güncel.' }
        else { Add-Item 'missing' 'Defender imzaları' 'Koruma açık. İmza güncelliği okunamadı.' }
    }
    else { Add-Item 'missing' 'Microsoft Defender' 'Koruma durumu bu oturumda tam okunamadı.' }

    $firewall = Get-PCFixerProp $health 'Firewall'
    $profiles = @(Get-PCFixerList $firewall 'Profiles')
    $disabledProfiles = @($profiles | Where-Object { $false -eq (Get-PCFixerProp $_ 'Enabled') })
    if ($disabledProfiles.Count) {
        $names = @($disabledProfiles | ForEach-Object { $script:PCFixerFirewallNames[[string](Get-PCFixerProp $_ 'Name')] } | Where-Object { $_ }) -join ', '
        $evidence = if ($names) { "Kapalı profiller $names." } else { 'En az bir güvenlik duvarı profili kapalı.' }
        Add-Item 'crit' 'Güvenlik duvarı' $evidence 'Windows Güvenliği > Güvenlik duvarı ve ağ koruması ekranında bağlı ağın profilini kontrol edin.'
    }
    if ((Get-PCFixerProp $firewall 'Availability') -ne 'Available' -or $profiles.Count -eq 0) {
        Add-Item 'missing' 'Güvenlik duvarı' 'Profil bilgileri eksik veya okunamadı.'
    }
    elseif (-not $disabledProfiles.Count) { Add-Item 'ok' 'Güvenlik duvarı' 'Okunan profiller etkin.' }

    switch (Get-PCFixerProp (Get-PCFixerProp $health 'WindowsUpdate') 'State') {
        'NotReported' { Add-Item 'ok' 'Windows Update' 'Yeniden başlatma beklemiyor.' }
        'Required' { Add-Item 'warn' 'Windows Update' 'Windows Update bir yeniden başlatma gerektiğini bildirdi.' 'Açık çalışmalarınızı kaydedin ve uygun olduğunda Windows Update üzerinden yeniden başlatın.' }
        default { Add-Item 'missing' 'Windows Update' 'Yeniden başlatma durumu okunamadı.' }
    }

    $storage = Get-PCFixerProp $context 'Storage'
    $diskInventory = Get-PCFixerProp $storage 'PhysicalDisks'
    $physicalDisks = @(Get-PCFixerList $diskInventory 'Devices')
    $unhealthyDisks = @($physicalDisks | Where-Object ReportedHealth -eq 'Unhealthy')
    $diskWarnings = @($physicalDisks | Where-Object ReportedHealth -eq 'Warning')
    $reviewDisks = 'Önemli dosyalarınızın yedeğini doğrulayın. Ayrıntılı menüde 21 ile Disk ve kurtarma raporunu açın.'
    if ($unhealthyDisks.Count) { Add-Item 'crit' 'Fiziksel disk sağlığı' ('Windows {0} fiziksel diskin sağlıksız olduğunu bildirdi.' -f $unhealthyDisks.Count) $reviewDisks }
    if ($diskWarnings.Count) { Add-Item 'warn' 'Fiziksel disk sağlığı' ('Windows {0} fiziksel disk için sağlık uyarısı bildirdi.' -f $diskWarnings.Count) $reviewDisks }
    $uncorrected = @($physicalDisks | Where-Object {
        @(Get-PCFixerList $_ 'Observations') -contains 'UncorrectedErrorsReported'
    })
    if ($uncorrected.Count) {
        Add-Item 'warn' 'Düzeltilemeyen disk hataları' ('Windows, {0} fiziksel diskin sayaçlarında düzeltilemeyen okuma veya yazma hatası bildirdi.' -f $uncorrected.Count) $reviewDisks
    }
    $unknownDisks = @($physicalDisks | Where-Object { (Get-PCFixerProp $_ 'ReportedHealth') -notin @('Healthy', 'Warning', 'Unhealthy') })
    if ((Get-PCFixerProp $diskInventory 'InventoryState') -ne 'Available' -or (Get-PCFixerProp $diskInventory 'DeviceLimitReached') -or -not $physicalDisks.Count -or $unknownDisks.Count) {
        Add-Item 'missing' 'Fiziksel disk sağlığı' 'Disk envanteri veya aygıt sağlık bilgisi eksik.'
    }

    $volumes = @(Get-PCFixerList (Get-PCFixerProp $profile 'Disk') 'Volumes')
    if (-not $volumes.Count) { Add-Item 'missing' 'Disk boş alanı' 'Yerel birimlerin boş alanı okunamadı.' }
    foreach ($volume in $volumes) {
        $size = Get-PCFixerProp $volume 'SizeBytes'
        $free = Get-PCFixerProp $volume 'FreeBytes'
        $name = '{0}: sürücüsü' -f (Get-PCFixerProp $volume 'DriveLetter')
        if (-not $size -or $null -eq $free) { Add-Item 'missing' $name 'Birim kapasitesi veya boş alan okunamadı.'; continue }
        $freePercent = 100.0 * $free / $size
        $text = '{0} boş alan (%{1}).' -f (Format-PCFixerGigabytes $free), (Format-PCFixerNumber $freePercent 'N1')
        $reviewSpace = 'Ayarlar > Sistem > Depolama ekranında bu sürücüde en çok alanı kullanan kategoriyi inceleyin.'
        if ($freePercent -lt 10) { Add-Item 'crit' $name ($text + ' Boş alan %10 eşiğinin altında.') $reviewSpace }
        elseif ($freePercent -lt 20) { Add-Item 'warn' $name ($text + ' Boş alan %20 eşiğinin altında.') $reviewSpace }
        else { Add-Item 'ok' $name $text }
    }

    $memory = Get-PCFixerProp $profile 'Memory'
    $available = Get-PCFixerProp $memory 'AvailablePercent'
    $committed = Get-PCFixerProp $memory 'CommittedPercent'
    if ($null -ne $available -or $null -ne $committed) {
        $text = 'Kullanılabilir bellek %{0}, işlenen (commit) bellek %{1}.' -f (Format-PCFixerNumber $available 'N0'), (Format-PCFixerNumber $committed 'N0')
        if (($null -ne $available -and $available -lt 10) -or ($null -ne $committed -and $committed -gt 85)) { Add-Item 'warn' 'Bellek' ($text + ' Bellek baskısı yüksek.') 'Görev Yöneticisi > İşlemler ekranında Bellek sütununa göre sıralayıp en çok bellek kullanan uygulamaları inceleyin.' }
        elseif ($null -ne $available -and $null -ne $committed) { Add-Item 'ok' 'Bellek' $text }
    }
    if ($null -eq $available -or $null -eq $committed) { Add-Item 'missing' 'Bellek' 'Kullanılabilir bellek veya commit oranı okunamadı.' }

    $reliability = Get-PCFixerProp $health 'Reliability'
    $signals = @(Get-PCFixerList $reliability 'Signals')
    $critical = @($signals | Where-Object { (Get-PCFixerProp $_ 'Signal') -ne 'FileSystemNtfs' -and (Get-PCFixerProp $_ 'ObservedCount') -gt 0 })
    $ntfs = @($signals | Where-Object { (Get-PCFixerProp $_ 'Signal') -eq 'FileSystemNtfs' -and (Get-PCFixerProp $_ 'ObservedCount') -gt 0 })
    if ($critical.Count -gt 0) {
        $observed = ($critical | Measure-Object -Property ObservedCount -Sum).Sum
        Add-Item 'warn' 'Sistem kararlılığı' ("{0} olay türünde {1} kayıt okundu." -f $critical.Count, $observed) 'Ana menüde 3 ile Çökme ve sistem olayları çizelgesini açın ve sorunun yaşandığı saati inceleyin.'
    }
    if ($ntfs.Count -gt 0) {
        $observed = ($ntfs | Measure-Object -Property ObservedCount -Sum).Sum
        Add-Item 'warn' 'NTFS dosya sistemi' ('Günlükte {0} NTFS (55 veya 98) olayı okundu.' -f $observed) 'Önemli dosyaların yedeğini doğrulayın. Olay Görüntüleyicisi ekranında etkilenen birimi ve olay saatini kontrol edin.'
    }
    if ($signals.Count -eq 0 -or (Get-PCFixerProp $reliability 'Availability') -ne 'Available') { Add-Item 'missing' 'Sistem olay günlüğü' 'Olay günlüğü kapsamı eksik veya okunamadı.' }
    elseif (-not $critical.Count -and -not $ntfs.Count) { Add-Item 'ok' 'Sistem kararlılığı' 'Seçili donanım, disk, güç ve çökme olaylarından kayıt yok.' }

    $unsigned = @(@(Get-PCFixerList $drivers 'Findings') | Where-Object { (Get-PCFixerProp $_ 'Severity') -eq 'Warning' })
    $stale = @(@(Get-PCFixerList $drivers 'Findings') | Where-Object { (Get-PCFixerProp $_ 'Severity') -eq 'Info' })
    if ((Get-PCFixerProp $drivers 'SourceState') -ne 'Available') { Add-Item 'missing' 'Sürücüler' 'Sürücü envanteri okunamadı.' }
    elseif ($unsigned.Count -gt 0) { Add-Item 'warn' 'Sürücüler' ('{0} imzasız sürücü bildirildi.' -f $unsigned.Count) 'Sürücü durumu bölümünde adı geçen aygıtı bulun ve üreticisinin resmî sürücü paketini kontrol edin.' }
    elseif ($stale.Count -gt 0) { Add-Item 'info' 'Sürücüler' ('{0} sürücü 2 yıldan eski. Yaş tek başına hata değildir.' -f $stale.Count) }
    else { Add-Item 'ok' 'Sürücüler' 'İmzasız veya eski sürücü bulunmadı.' }

    $battery = Get-PCFixerProp $context 'Battery'
    $batteryState = Get-PCFixerProp $battery 'SourceState'
    $cells = @(Get-PCFixerList $battery 'Batteries')
    if ($batteryState -eq 'Unavailable' -or ($batteryState -eq 'Available' -and -not $cells.Count)) {
        Add-Item 'missing' 'Pil' 'Pil bilgisi okunamadı.'
    }
    $cellNumber = 0
    foreach ($cell in $cells) {
        $cellNumber++
        $area = if ($cells.Count -gt 1) { "Pil $cellNumber" } else { 'Pil' }
        $wear = Get-PCFixerProp $cell 'WearPercent'
        if ($null -eq $wear) { Add-Item 'missing' $area 'Pil kapasitesi okunamadı veya aynı pile ait ölçümler doğrulanamadı.' }
        elseif ($wear -ge 30) { Add-Item 'warn' $area ('Tam şarj kapasitesi tasarım değerinin %{0} altında.' -f (Format-PCFixerNumber $wear 'N0')) 'Prizden ayrıldığında kullanım süresi de azaldıysa üreticinin pil tanı aracını çalıştırın.' }
        else { Add-Item 'ok' $area ('Pil sağlığı %{0}.' -f (Format-PCFixerNumber (Get-PCFixerProp $cell 'HealthPercent') 'N0')) }
    }

    foreach ($check in @(Get-PCFixerList $Report 'NativeChecks')) {
        $name = (@($check.Stage, $check.Volume) | Where-Object { $_ }) -join ' · '
        if ($check.State -eq 'Finding') { Add-Item 'warn' $name $check.Detail $check.NextStep }
        elseif ($check.State -in @('Unknown', 'Error', 'TimedOut', 'Skipped')) { Add-Item 'missing' $name $check.Detail $check.NextStep }
    }
    if ($Report.PSObject.Properties['NativeChecks']) {
        $coreChecks = @('Windows bütünlüğü', 'Bileşen deposu', 'Disk denetimi')
        foreach ($step in @(Get-PCFixerList $Report 'Results' | Where-Object { $_.Adım -in $coreChecks -and $_.Durum -in @('Atlandı','Durduruldu','Eksik ölçüm') })) {
            Add-Item 'missing' $step.Adım $step.Ayrıntı
        }
        $performance = Get-PCFixerProp $context 'Performance'
        if (-not @(Get-PCFixerList $performance 'Samples').Count -or @(Get-PCFixerList $performance 'UnavailableCounters').Count) {
            Add-Item 'missing' 'Performans sayaçları' 'Bazı kaynak sayaçları eksik veya okunamadı.'
        }
    }
    $failed = @(@(Get-PCFixerList $Report 'Results') | Where-Object { (Get-PCFixerProp $_ 'Durum') -eq 'Hata' })
    if ($failed.Count -gt 0) { Add-Item 'crit' 'Bakım adımları' ('{0} adım hata verdi ({1}).' -f $failed.Count, ((@($failed | ForEach-Object { Get-PCFixerProp $_ 'Adım' })) -join ', ')) 'Bakım adımları tablosunda hata veren satırın Ayrıntı alanını inceleyin.' }
    $items.ToArray()
}

function Get-PCFixerMaintenancePriorities {
    param([object[]]$Items)

    $ranked = @($Items | Where-Object Level -eq 'crit') + @($Items | Where-Object Level -eq 'warn')
    $ranked | Select-Object -First 3
}

function Get-PCFixerOverallVerdict {
    param([object[]]$Items)
    $missingAreas = @($Items | Where-Object Level -eq 'missing' | Select-Object -ExpandProperty Area -Unique)
    $coverage = if ($missingAreas.Count) { 'Eksik ölçüm alanları {0}.' -f ($missingAreas -join ', ') } else { '' }
    if (@($Items | Where-Object Level -eq 'crit').Count) {
        return [pscustomobject]@{ Level = 'crit'; Title = 'Acil inceleme gerekiyor'; Text = "Kritik bulgu var. $coverage".Trim(); MissingAreas = $missingAreas }
    }
    if (@($Items | Where-Object Level -eq 'warn').Count) {
        return [pscustomobject]@{ Level = 'warn'; Title = 'Dikkat gerektiren bulgular var'; Text = "İşaretlenen uyarıları inceleyin. $coverage".Trim(); MissingAreas = $missingAreas }
    }
    if ($missingAreas.Count -or -not $Items.Count) {
        return [pscustomobject]@{ Level = 'incomplete'; Title = 'Eksik ölçüm'; Text = $coverage; MissingAreas = $missingAreas }
    }
    [pscustomobject]@{ Level = 'ok'; Title = 'Sistem sağlıklı görünüyor'; Text = 'Denetlenen alanlarda uyarı veya kritik bulgu yok.'; MissingAreas = $missingAreas }
}

# ---- Grafikler -----------------------------------------------------------------------------

function New-PCFixerStatusBarSvg {
    param([object[]]$Results)

    $rows = @($Results)
    if ($rows.Count -eq 0) { return '' }
    $order = @('Tamamlandı', 'Önizleme', 'Atlandı', 'Bulgu', 'Eksik ölçüm', 'Geri alındı', 'Durduruldu', 'Hata')
    $width = 680.0
    $x = 0.0
    $svg = [Text.StringBuilder]::new()
    [void]$svg.Append('<svg viewBox="0 0 680 86" role="img" aria-label="Adım durumu dağılımı" xmlns="http://www.w3.org/2000/svg">')
    $legendIndex = 0
    foreach ($status in $order) {
        $count = @($rows | Where-Object { (Get-PCFixerProp $_ 'Durum') -eq $status }).Count
        if ($count -eq 0) { continue }
        $segment = $width * $count / $rows.Count
        $color = Get-PCFixerStatusColor $status
        [void]$svg.AppendFormat([Globalization.CultureInfo]::InvariantCulture, '<rect x="{0:0.##}" y="0" width="{1:0.##}" height="26" fill="{2}"/>', $x, $segment, $color)
        if ($segment -ge 22) {
            [void]$svg.AppendFormat([Globalization.CultureInfo]::InvariantCulture, '<text x="{0:0.##}" y="18" text-anchor="middle" fill="#fff" font-size="13" font-weight="700">{1}</text>', ($x + $segment / 2), $count)
        }
        $x += $segment
        $legendX = 170 * ($legendIndex % 4)
        $legendY = 44 + 23 * [Math]::Floor($legendIndex / 4)
        [void]$svg.AppendFormat([Globalization.CultureInfo]::InvariantCulture, '<rect x="{0}" y="{1}" width="12" height="12" rx="2" fill="{2}"/><text x="{3}" y="{4}" font-size="13" fill="#2b3544">{5} ({6})</text>', $legendX, $legendY, $color, ($legendX + 18), ($legendY + 11), (ConvertTo-PCFixerHtmlText $status), $count)
        $legendIndex++
    }
    [void]$svg.Append('</svg>')
    $svg.ToString()
}

function New-PCFixerColumnChartSvg {
    param([object[]]$Values, [string]$Unit, [double]$Max, [string]$Color = '#1f6feb', [string]$Format = 'N0')

    $observed = @($Values | Where-Object { $null -ne $_ })
    if (-not $observed.Count) { return '<p class="muted">Sayaç verisi yok.</p>' }
    if ($Max -le 0) { $Max = [Math]::Max(1.0, ($observed | Measure-Object -Maximum).Maximum) }
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $slot = 300.0 / $Values.Count
    $barWidth = [Math]::Min(44.0, $slot * 0.6)
    $svg = [Text.StringBuilder]::new()
    [void]$svg.Append('<svg viewBox="0 0 320 150" xmlns="http://www.w3.org/2000/svg" role="img">')
    [void]$svg.Append('<line x1="10" y1="118" x2="310" y2="118" stroke="#c9d1db" stroke-width="1"/>')
    for ($i = 0; $i -lt $Values.Count; $i++) {
        $left = 10 + $slot * $i + ($slot - $barWidth) / 2
        $height = 0.0
        $label = '—'
        if ($null -ne $Values[$i]) {
            $number = [double]$Values[$i]
            $height = [Math]::Min(96.0, 96.0 * $number / $Max)
            $label = $number.ToString($Format, $script:PCFixerTr)
            [void]$svg.AppendFormat($ci, '<rect x="{0:0.##}" y="{1:0.##}" width="{2:0.##}" height="{3:0.##}" rx="3" fill="{4}"/>', $left, (118 - $height), $barWidth, [Math]::Max(1.0, $height), $Color)
        }
        [void]$svg.AppendFormat($ci, '<text x="{0:0.##}" y="{1:0.##}" text-anchor="middle" font-size="11" fill="#2b3544">{2}</text>', ($left + $barWidth / 2), (112 - $height), $label)
        [void]$svg.AppendFormat($ci, '<text x="{0:0.##}" y="134" text-anchor="middle" font-size="11" fill="#5b6675">Ö{1}</text>', ($left + $barWidth / 2), ($i + 1))
    }
    [void]$svg.AppendFormat($ci, '<text x="310" y="147" text-anchor="end" font-size="10" fill="#5b6675">{0}</text>', (ConvertTo-PCFixerHtmlText $Unit))
    [void]$svg.Append('</svg>')
    $svg.ToString()
}

function New-PCFixerHistoryPlot {
    param($History, [object[]]$Series, [string]$Metric, [double]$Maximum, [string]$Unit, [string]$Title)

    $culture = [Globalization.CultureInfo]::InvariantCulture
    $svg = [Text.StringBuilder]::new()
    [void]$svg.AppendFormat('<svg viewBox="0 0 640 164" xmlns="http://www.w3.org/2000/svg" role="img" aria-label="{0}" style="display:block;width:100%;height:auto">', (ConvertTo-PCFixerHtmlText $Title))
    [void]$svg.Append('<rect width="640" height="164" fill="#fff" rx="6"/>')
    for ($tick = 0; $tick -le 4; $tick++) {
        $y = 130 - 28 * $tick
        $label = ('{0:0}{1}' -f ($Maximum * $tick / 4), $Unit)
        [void]$svg.AppendFormat('<line x1="54" y1="{0}" x2="603" y2="{0}" stroke="#d5dce5"/><text x="47" y="{1}" text-anchor="end" font-size="12" fill="#415163">{2}</text>', $y, ($y + 4), $label)
    }
    foreach ($offset in @(0, 7, 14, 21, 29)) {
        $x = 54 + ($offset * 549.0 / 29)
        $date = $History.StartDate.AddDays($offset).ToString('dd.MM', $culture)
        [void]$svg.AppendFormat($culture, '<line x1="{0:0.##}" y1="18" x2="{0:0.##}" y2="130" stroke="#edf0f4"/><text x="{0:0.##}" y="151" text-anchor="middle" font-size="12" fill="#415163">{1}</text>', $x, $date)
    }

    foreach ($entry in $Series) {
        $path = [Text.StringBuilder]::new()
        $markers = [Text.StringBuilder]::new()
        $next = 'M'
        foreach ($day in $History.Days) {
            $value = if ($Metric -eq 'Volumes') { $day.Volumes[$entry.Key] } else { $day.($entry.Key) }
            if ($null -eq $value) { $next = 'M'; continue }
            $x = 54 + ($day.Offset * 549.0 / 29)
            $y = 130 - (112.0 * $value / $Maximum)
            $detail = '{0} · {1} · {2}{3}' -f $entry.Label, $History.StartDate.AddDays($day.Offset).ToString('dd.MM.yyyy', $culture), (Format-PCFixerNumber $value '0.#'), $Unit
            [void]$path.AppendFormat($culture, '{0}{1:0.##} {2:0.##} ', $next, $x, $y)
            [void]$markers.AppendFormat($culture, '<circle cx="{0:0.##}" cy="{1:0.##}" r="{2:0.#}" fill="{3}" stroke="{3}" stroke-width="1.5"><title>{4}</title></circle>', $x, $y, $entry.Radius, $entry.Color, (ConvertTo-PCFixerHtmlText $detail))
            $next = 'L'
        }
        [void]$svg.AppendFormat('<path d="{0}" stroke="{1}" stroke-width="2.5" fill="none"/>{2}', $path, $entry.Color, $markers)
    }
    [void]$svg.Append('</svg><div style="display:flex;flex-wrap:wrap;gap:4px 12px">')
    foreach ($entry in $Series) {
        [void]$svg.AppendFormat('<span style="white-space:nowrap"><span style="display:inline-block;width:10px;height:10px;border-radius:50%;background:{0};margin-right:4px"></span>{1}</span>', $entry.Color, (ConvertTo-PCFixerHtmlText $entry.Label))
    }
    [void]$svg.Append('</div>')
    $svg.ToString()
}

function New-PCFixerHistoryTrendHtml {
    param($History)

    $heading = '<h2>Son 30 günün bakım trendi</h2>'
    if (-not $History.Days.Count) { return ('<section class="keep">' + $heading + '<p class="muted">Bu aralıkta kayıtlı bakım yok.</p></section>') }

    $culture = [Globalization.CultureInfo]::InvariantCulture
    $start = $History.StartDate.ToString('dd.MM.yyyy', $culture)
    $end = $History.StartDate.AddDays(29).ToString('dd.MM.yyyy', $culture)
    $drives = @($History.Days | ForEach-Object { $_.Volumes.Keys } | Sort-Object -Unique)
    $colors = @('#1f5fa8', '#137c64', '#8c48a6', '#b45c17', '#a22e65', '#506449', '#176e82', '#644d24')
    $volumes = @(for ($index = 0; $index -lt $drives.Count; $index++) {
        $color = if ($index -lt $colors.Count) { $colors[$index] } else { 'hsl({0}, 74%, 38%)' -f (($index * 137) % 360) }
        @{ Key = $drives[$index]; Label = ($drives[$index] + ':'); Color = $color; Radius = 3.5 }
    })
    $alerts = @(
        @{ Key = 'Criticals'; Label = 'Kritik'; Color = '#b42a30'; Radius = 4.6 }
        @{ Key = 'Warnings'; Label = 'Uyarı'; Color = '#9b5d00'; Radius = 2.7 }
    )
    $counts = @($History.Days | ForEach-Object { $_.Warnings; $_.Criticals } | Where-Object { $null -ne $_ })
    $diskPlot = if ($volumes.Count) { New-PCFixerHistoryPlot -History $History -Series $volumes -Metric 'Volumes' -Maximum 100 -Unit '%' -Title 'Sürücü başına boş alan yüzdesi' }
        else { '<p class="muted">Disk alanı ölçümü yok.</p>' }
    $alertPlot = if ($counts.Count) {
        $alertMax = 4 * [Math]::Max(1, [Math]::Ceiling(($counts | Measure-Object -Maximum).Maximum / 4))
        New-PCFixerHistoryPlot -History $History -Series $alerts -Metric 'Alerts' -Maximum $alertMax -Title 'Günlük uyarı ve kritik bulgu sayısı'
    }
    else { '<p class="muted">Uyarı veya kritik bulgu sayısı kaydedilmemiş.</p>' }

    @"
<section class="keep">
$heading
<p class="muted">$start – $end · $($History.Days.Count) gün kayıtlı. Noktalar her günün son bakımını gösterir.</p>
<h3>Disk boş alanı</h3>$diskPlot
<h3>Uyarı ve kritik bulgu sayısı</h3>$alertPlot
</section>
"@
}

function New-PCFixerProgressBar {
    param([double]$Percent, [string]$Color, [string]$Label)
    $width = [Math]::Max(0, [Math]::Min(100, $Percent)).ToString('0.#', [Globalization.CultureInfo]::InvariantCulture)
    '<div class="bar"><span style="width:{0}%;background:{1}"></span></div><div class="barlabel">{2}</div>' -f $width, $Color, (ConvertTo-PCFixerHtmlText $Label)
}

# ---- Bölümler ------------------------------------------------------------------------------

function ConvertTo-PCFixerPdfTable {
    param([string[]]$Headers, [object[]]$Rows, [string]$Empty = 'Kayıt yok.', [int[]]$NoWrap = @())

    if (@($Rows).Count -eq 0) { return ('<p class="muted">{0}</p>' -f (ConvertTo-PCFixerHtmlText $Empty)) }
    $html = [Text.StringBuilder]::new()
    [void]$html.Append('<table><thead><tr>')
    foreach ($header in $Headers) { [void]$html.AppendFormat('<th>{0}</th>', (ConvertTo-PCFixerHtmlText $header)) }
    [void]$html.Append('</tr></thead><tbody>')
    foreach ($row in $Rows) {
        [void]$html.Append('<tr>')
        $column = 0
        foreach ($cell in @($row)) {
            $style = if ($NoWrap -contains $column) { ' style="white-space:nowrap"' } else { '' }
            if ($cell -is [pscustomobject] -and $null -ne $cell.PSObject.Properties['Html']) { [void]$html.AppendFormat('<td{0}>{1}</td>', $style, $cell.Html) }
            else { [void]$html.AppendFormat('<td{0}>{1}</td>', $style, (ConvertTo-PCFixerHtmlText $cell)) }
            $column++
        }
        [void]$html.Append('</tr>')
    }
    [void]$html.Append('</tbody></table>')
    $html.ToString()
}

function New-PCFixerPdfHtml {
    param($Report, [datetime]$Now = [datetime]::Now)

    $context = Get-PCFixerProp $Report 'Context'
    $profile = Get-PCFixerProp $context 'Profile'
    $health = Get-PCFixerProp $context 'Health'
    $performance = Get-PCFixerProp $context 'Performance'
    $drivers = Get-PCFixerProp $context 'Drivers'
    $compat = Get-PCFixerProp $context 'Compatibility'
    $results = @(Get-PCFixerList $Report 'Results')
    $items = @(Get-PCFixerAssessmentItems -Report $Report)
    $priorities = @(Get-PCFixerMaintenancePriorities -Items $items)
    $verdict = Get-PCFixerOverallVerdict -Items $items
    $e = { param($v) ConvertTo-PCFixerHtmlText $v }
    $html = [Text.StringBuilder]::new()

    $windows = ('{0} {1} (derleme {2})' -f (Get-PCFixerProp $compat 'WindowsFamily'), (Get-PCFixerProp $compat 'DisplayVersion'), (Get-PCFixerProp $compat 'BuildNumber')).Replace('  ', ' ').Trim()
    $session = if (Get-PCFixerProp $compat 'IsAdministrator') { 'Yönetici oturumu' } else { 'Standart oturum (salt okunur)' }
    $stateText = if (Get-PCFixerProp $Report 'Cancelled') { 'Durduruldu' } elseif (Get-PCFixerProp $Report 'Failed') { 'Hata ile tamamlandı' } else { 'Tamamlandı' }

    [void]$html.Append(@'
<!doctype html>
<html lang="tr"><head><meta charset="utf-8"><title>PCFixer Bakım Raporu</title>
<style>
@page { size: A4; margin: 15mm 14mm 18mm 14mm;
  @bottom-left { content: "PCFixer Bakım Raporu"; font: 8.5pt "Segoe UI", Arial, sans-serif; color: #5b6675; }
  @bottom-right { content: "Sayfa " counter(page) " / " counter(pages); font: 8.5pt "Segoe UI", Arial, sans-serif; color: #5b6675; } }
:root { --navy:#0b2545; --accent:#13808b; --ink:#1d2733; --muted:#5b6675; --line:#d5dce5; --soft:#f3f6fa;
  --ok:#1a7f4b; --warn:#c27d0e; --crit:#c62f2f; --info:#1f6feb; }
* { box-sizing: border-box; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
body { margin:0; font: 10pt/1.5 "Segoe UI", Arial, sans-serif; color: var(--ink); }
.band { background: var(--navy); color:#fff; padding: 18px 22px; border-radius: 6px; border-left: 8px solid var(--accent); }
.band h1 { margin:0; font-size: 21pt; letter-spacing: .2px; }
.band p { margin: 4px 0 0; color: #c8d4e6; font-size: 9.5pt; }
.meta { display:flex; flex-wrap:wrap; gap: 6px 22px; margin: 10px 2px 0; color: var(--muted); font-size: 9pt; }
.meta b { color: var(--ink); }
h2 { margin: 20px 0 8px; padding-bottom: 4px; font-size: 13pt; color: var(--navy); border-bottom: 2px solid var(--accent); break-after: avoid; }
h3 { margin: 12px 0 4px; font-size: 10.5pt; color: var(--navy); break-after: avoid; }
.verdict { margin-top: 14px; padding: 12px 16px; border-radius: 6px; border: 1px solid var(--line); border-left-width: 8px; background: var(--soft); break-inside: avoid; }
.verdict.ok { border-left-color: var(--ok); } .verdict.warn { border-left-color: var(--warn); } .verdict.crit { border-left-color: var(--crit); } .verdict.incomplete { border-left-color: var(--info); }
.verdict strong { font-size: 13pt; display:block; } .verdict span { color: var(--muted); }
.cards { display:grid; grid-template-columns: repeat(4, 1fr); gap: 8px; margin-top: 12px; }
.card { border:1px solid var(--line); border-radius: 6px; padding: 8px 10px; break-inside: avoid; background:#fff; }
.card .n { font-size: 19pt; font-weight: 700; line-height: 1.1; } .card .l { font-size: 8.5pt; color: var(--muted); }
.card.ok .n { color: var(--ok); } .card.warn .n { color: var(--warn); } .card.crit .n { color: var(--crit); } .card.info .n { color: var(--info); }
table { width:100%; border-collapse: collapse; font-size: 9pt; margin-top: 4px; }
thead { display: table-header-group; }
th { text-align:left; background: var(--navy); color:#fff; padding: 5px 8px; font-weight:600; }
td { padding: 5px 8px; border-bottom: 1px solid var(--line); vertical-align: top; overflow-wrap: anywhere; }
tr { break-inside: avoid; } tbody tr:nth-child(even) td { background: var(--soft); }
.pill { display:inline-block; padding: 1px 8px; border-radius: 10px; color:#fff; font-size: 8.5pt; font-weight:600; white-space: nowrap; }
.assess { list-style:none; margin:0; padding:0; } .assess li { display:flex; gap:10px; padding: 6px 0; border-bottom: 1px solid var(--line); break-inside: avoid; }
.assess .dot { flex:0 0 auto; width: 74px; text-align:center; }
.assess .area { font-weight:600; } .assess .txt { color: var(--ink); }
.grid2 { display:grid; grid-template-columns: 1fr 1fr; gap: 14px; } .grid2 > div { break-inside: avoid; }
.chart { border:1px solid var(--line); border-radius:6px; padding: 8px 10px; break-inside: avoid; }
.keep { break-inside: avoid; }
.chart svg { width:100%; height:auto; display:block; }
.bar { height: 12px; background: #e6ebf2; border-radius: 6px; overflow:hidden; } .bar span { display:block; height:100%; }
.barlabel { font-size: 8.5pt; color: var(--muted); margin: 2px 0 8px; }
.kv { width:100%; } .kv td:first-child { width: 34%; color: var(--muted); }
.muted { color: var(--muted); font-size: 9pt; } .note { margin-top: 18px; padding: 8px 12px; background: var(--soft); border-radius: 6px; font-size: 8.5pt; color: var(--muted); break-inside: avoid; }
</style></head><body>
'@)

    [void]$html.AppendFormat('<div class="band"><h1>PCFixer Bakım Raporu</h1><p>Windows sistem bakımı, güvenlik ve performans değerlendirmesi</p></div>')
    [void]$html.AppendFormat('<div class="meta"><span><b>Tarih:</b> {0}</span><span><b>Sistem:</b> {1}</span><span><b>Oturum:</b> {2}</span><span><b>Durum:</b> {3}</span></div>',
        (& $e ($Now.ToString('dd MMMM yyyy HH:mm', $script:PCFixerTr))), (& $e $windows), (& $e $session), (& $e $stateText))

    $levelWord = @{ ok = 'Sağlıklı'; warn = 'Uyarı'; crit = 'Kritik'; info = 'Bilgi'; missing = 'Eksik' }
    $levelColor = @{ ok = '#1a7f4b'; warn = '#c27d0e'; crit = '#c62f2f'; info = '#1f6feb'; missing = '#1f6feb' }
    [void]$html.AppendFormat('<div class="verdict {0}"><strong>{1}</strong><span>{2}</span></div>', $verdict.Level, (& $e $verdict.Title), (& $e $verdict.Text))

    $done = @($results | Where-Object { (Get-PCFixerProp $_ 'Durum') -eq 'Tamamlandı' }).Count
    $skipped = @($results | Where-Object { (Get-PCFixerProp $_ 'Durum') -in @('Atlandı', 'Önizleme') }).Count
    $errors = @($results | Where-Object { (Get-PCFixerProp $_ 'Durum') -eq 'Hata' }).Count
    $warnCount = @($items | Where-Object { $_.Level -in @('warn', 'crit') }).Count
    [void]$html.Append('<div class="cards">')
    [void]$html.AppendFormat('<div class="card ok"><div class="n">{0}</div><div class="l">Tamamlanan adım</div></div>', $done)
    [void]$html.AppendFormat('<div class="card info"><div class="n">{0}</div><div class="l">Atlanan / önizleme</div></div>', $skipped)
    [void]$html.AppendFormat('<div class="card {1}"><div class="n">{0}</div><div class="l">Hatalı adım</div></div>', $errors, $(if ($errors) { 'crit' } else { 'ok' }))
    [void]$html.AppendFormat('<div class="card {1}"><div class="n">{0}</div><div class="l">Uyarı ve kritik bulgu</div></div>', $warnCount, $(if ($warnCount) { 'warn' } else { 'ok' }))
    [void]$html.Append('</div>')

    [void]$html.Append('<section class="keep"><h2>Şimdi ne yapmalıyım?</h2>')
    if ($priorities.Count) {
        [void]$html.Append('<ul class="assess">')
        foreach ($item in $priorities) {
            [void]$html.AppendFormat('<li><div class="dot"><span class="pill" style="background:{0}">{1}</span></div><div><strong class="area">{2}</strong><div>{3}</div><div><b>Sıradaki adım</b> {4}</div></div></li>',
                $levelColor[$item.Level], $levelWord[$item.Level], (& $e $item.Area), (& $e $item.Text), (& $e $item.NextStep))
        }
        [void]$html.Append('</ul>')
    }
    else { [void]$html.Append('<p class="muted">Tamamlanan kontrollerde öncelikli bulgu yok.</p>') }
    [void]$html.Append('</section>')

    [void]$html.Append('<h2>1. Genel değerlendirme</h2><ul class="assess">')
    foreach ($item in ($items | Sort-Object @{ Expression = { @{ crit = 0; warn = 1; missing = 2; info = 3; ok = 4 }[$_.Level] } })) {
        [void]$html.AppendFormat('<li><div class="dot"><span class="pill" style="background:{0}">{1}</span></div><div><div class="area">{2}</div><div class="txt">{3}</div></div></li>',
            $levelColor[$item.Level], $levelWord[$item.Level], (& $e $item.Area), (& $e $item.Text))
    }
    [void]$html.Append('</ul>')

    [void]$html.Append('<h2>2. Bakım adımları</h2>')
    [void]$html.AppendFormat('<div class="chart">{0}</div>', (New-PCFixerStatusBarSvg -Results $results))
    $stepRows = foreach ($result in $results) {
        $status = [string](Get-PCFixerProp $result 'Durum')
        , @((Get-PCFixerProp $result 'Adım'), [pscustomobject]@{ Html = ('<span class="pill" style="background:{0}">{1}</span>' -f (Get-PCFixerStatusColor $status), (& $e $status)) }, (Get-PCFixerProp $result 'Ayrıntı'))
    }
    [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Adım', 'Durum', 'Ayrıntı') -Rows @($stepRows)))
    $nativeRows = @(foreach ($check in @(Get-PCFixerList $Report 'NativeChecks')) {
        $elapsed = Get-PCFixerProp $check 'ElapsedSeconds'
        $status = if ($null -ne $elapsed) { '{0} ({1} sn)' -f $check.Status,(Format-PCFixerNumber $elapsed 'N1') } else { $check.Status }
        , @($check.Stage, $check.Tool, $check.Volume, $check.ExitCode, $status, $check.Detail, $check.NextStep)
    })
    if ($nativeRows.Count) {
        [void]$html.Append('<h3>Windows araçları</h3>')
        [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Denetim', 'Araç', 'Birim', 'Kod', 'Durum', 'Bulgu', 'Sıradaki adım') -Rows $nativeRows))
    }

    # Sistem özeti
    $hardware = Get-PCFixerProp $profile 'Hardware'
    $cpu = @(Get-PCFixerList $hardware 'Processors')[0]
    $gpus = @(Get-PCFixerList $hardware 'GraphicsAdapters')
    [void]$html.Append('<h2>3. Sistem özeti</h2><div class="grid2"><div>')
    $summaryRows = @(
        , @('Bilgisayar', ('{0} {1}' -f (Get-PCFixerProp $hardware 'SystemManufacturer'), (Get-PCFixerProp $hardware 'SystemModel')).Trim())
        , @('Biçim', (Get-PCFixerProp $hardware 'FormFactor'))
        , @('İşlemci', ('{0} ({1} çekirdek / {2} iş parçacığı)' -f (Get-PCFixerProp $cpu 'Name'), (Get-PCFixerProp $cpu 'Cores'), (Get-PCFixerProp $cpu 'LogicalProcessors')))
        , @('Bellek', (Format-PCFixerGigabytes (Get-PCFixerProp $hardware 'InstalledRamBytes')))
        , @('Ekran kartı', ((@($gpus | ForEach-Object { '{0} (sürücü {1})' -f (Get-PCFixerProp $_ 'Name'), (Get-PCFixerProp $_ 'DriverVersion') })) -join '; '))
    )
    $kv = [Text.StringBuilder]::new()
    [void]$kv.Append('<table class="kv"><tbody>')
    foreach ($row in $summaryRows) { [void]$kv.AppendFormat('<tr><td>{0}</td><td>{1}</td></tr>', (& $e $row[0]), (& $e $row[1])) }
    [void]$kv.Append('</tbody></table>')
    [void]$html.Append($kv.ToString())
    [void]$html.Append('</div><div>')
    $memory = Get-PCFixerProp $profile 'Memory'
    if ($null -ne $memory -and $null -ne (Get-PCFixerProp $memory 'AvailablePercent')) {
        $usedPercent = 100 - [double](Get-PCFixerProp $memory 'AvailablePercent')
        $color = if ($usedPercent -gt 90) { '#c62f2f' } elseif ($usedPercent -gt 75) { '#c27d0e' } else { '#1a7f4b' }
        [void]$html.Append('<h3>Bellek kullanımı</h3>')
        [void]$html.Append((New-PCFixerProgressBar $usedPercent $color ('%{0} kullanımda | boş {1} / toplam {2}' -f (Format-PCFixerNumber $usedPercent 'N0'), (Format-PCFixerGigabytes (Get-PCFixerProp $memory 'AvailableBytes')), (Format-PCFixerGigabytes (Get-PCFixerProp $memory 'VisibleBytes')))))
        $commit = Get-PCFixerProp $memory 'CommittedPercent'
        if ($null -ne $commit) {
            $commitColor = if ($commit -gt 85) { '#c62f2f' } elseif ($commit -gt 70) { '#c27d0e' } else { '#1a7f4b' }
            [void]$html.Append((New-PCFixerProgressBar ([double]$commit) $commitColor ('İşlenen (commit) bellek %{0}' -f (Format-PCFixerNumber $commit 'N0'))))
        }
    }
    [void]$html.Append('<h3>Disk doluluğu</h3>')
    foreach ($volume in @(Get-PCFixerList (Get-PCFixerProp $profile 'Disk') 'Volumes')) {
        $size = Get-PCFixerProp $volume 'SizeBytes'
        $free = Get-PCFixerProp $volume 'FreeBytes'
        if (-not $size -or $null -eq $free) { continue }
        $usedPercent = 100.0 * ($size - $free) / $size
        $color = if ($usedPercent -gt 90) { '#c62f2f' } elseif ($usedPercent -gt 80) { '#c27d0e' } else { '#1a7f4b' }
        $label = '{0}: {1} {2} | %{3} dolu | boş {4} / {5}' -f (Get-PCFixerProp $volume 'DriveLetter'), (Get-PCFixerProp $volume 'BusType'), (Get-PCFixerProp $volume 'MediaType'), (Format-PCFixerNumber $usedPercent 'N0'), (Format-PCFixerGigabytes $free), (Format-PCFixerGigabytes $size)
        [void]$html.Append((New-PCFixerProgressBar $usedPercent $color $label))
    }
    [void]$html.Append('</div></div>')

    # Performans
    $samples = @(Get-PCFixerList $performance 'Samples')
    if ($samples.Count -gt 0) {
        [void]$html.Append('<section class="keep"><h2>4. Performans ölçümü</h2>')
        [void]$html.AppendFormat('<p class="muted">{0} örnek, yaklaşık {1} saniye. Değerler anlık sayaç örnekleridir. Süregelen bir sorunu değil ölçüm anını gösterir.</p>', $samples.Count, (Format-PCFixerNumber (Get-PCFixerProp $performance 'ObservationSeconds') 'N0'))
        $cpuValues = @($samples | ForEach-Object { Get-PCFixerProp $_ 'CpuPercent' })
        $diskValues = @($samples | ForEach-Object { $value = Get-PCFixerProp $_ 'DiskBytesPerSecond'; if ($null -ne $value) { $value / 1MB } else { $null } })
        $ramMaxGb = if ($null -ne (Get-PCFixerProp $memory 'VisibleBytes')) { [double](Get-PCFixerProp $memory 'VisibleBytes') / 1GB } else { 0 }
        $ramValues = @($samples | ForEach-Object { $value = Get-PCFixerProp $_ 'AvailableRamMiB'; if ($null -ne $value) { $value / 1024 } else { $null } })
        [void]$html.Append('<div class="grid2"><div class="chart"><h3>İşlemci kullanımı (%)</h3>')
        [void]$html.Append((New-PCFixerColumnChartSvg -Values $cpuValues -Unit '%' -Max 100 -Color '#1f6feb'))
        [void]$html.Append('</div><div class="chart"><h3>Disk aktarım hızı (MB/sn)</h3>')
        [void]$html.Append((New-PCFixerColumnChartSvg -Values $diskValues -Unit 'MB/sn' -Max 0 -Color '#13808b'))
        [void]$html.Append('</div></div><div class="grid2" style="margin-top:10px"><div class="chart"><h3>Kullanılabilir bellek (GB)</h3>')
        [void]$html.Append((New-PCFixerColumnChartSvg -Values $ramValues -Unit 'GB' -Max $ramMaxGb -Color '#6f42c1' -Format 'N1'))
        [void]$html.Append('</div><div class="chart"><h3>Ortalamalar</h3>')
        $avgCpu = ($cpuValues | Where-Object { $null -ne $_ } | Measure-Object -Average).Average
        $avgDisk = ($diskValues | Where-Object { $null -ne $_ } | Measure-Object -Average).Average
        $peakQueue = ($samples | ForEach-Object { Get-PCFixerProp $_ 'DiskQueueLength' } | Where-Object { $null -ne $_ } | Measure-Object -Maximum).Maximum
        [void]$html.AppendFormat('<table class="kv"><tbody><tr><td>Ortalama işlemci</td><td>%{0}</td></tr><tr><td>Ortalama disk hızı</td><td>{1} MB/sn</td></tr><tr><td>En yüksek disk kuyruğu</td><td>{2}</td></tr></tbody></table>',
            (Format-PCFixerNumber $avgCpu 'N0'), (Format-PCFixerNumber $avgDisk 'N1'), (Format-PCFixerNumber $peakQueue 'N0'))
        [void]$html.Append('</div></div></section>')
    }

    # Güvenlik
    [void]$html.Append('<h2>5. Güvenlik ve kararlılık</h2>')
    $defender = Get-PCFixerProp $health 'Defender'
    $translate = { param($map, $key) if ($null -ne $key -and $map.ContainsKey([string]$key)) { $map[[string]$key] } else { $key } }
    $yes = { param($v) if ($v -eq $true) { 'Evet' } elseif ($v -eq $false) { 'Hayır' } else { '-' } }
    $securityRows = @(
        , @('Defender çalışma modu', (Get-PCFixerProp $defender 'RunningMode'))
        , @('Gerçek zamanlı koruma', (& $yes (Get-PCFixerProp $defender 'RealTimeProtectionEnabled')))
        , @('Kurcalama koruması', (& $yes (Get-PCFixerProp $defender 'TamperProtectionEnabled')))
        , @('İmza sürümü', (Get-PCFixerProp $defender 'SignatureVersion'))
        , @('İmzalar güncel', $(
            $outdated = Get-PCFixerProp $defender 'SignaturesOutOfDate'
            if ($null -eq $outdated) { '-' } else { & $yes (-not $outdated) }))
    )
    foreach ($profileRow in @(Get-PCFixerList (Get-PCFixerProp $health 'Firewall') 'Profiles')) {
        $enabled = Get-PCFixerProp $profileRow 'Enabled'
        $enabledText = if ($enabled -eq $true) { 'Etkin' } elseif ($enabled -eq $false) { 'Kapalı' } else { '-' }
        $inbound = & $translate $script:PCFixerActionNames (Get-PCFixerProp $profileRow 'DefaultInboundAction')
        if ($null -eq $inbound -or $inbound -eq '') { $inbound = '-' }
        $securityRows += , @(('Güvenlik duvarı: {0}' -f (& $translate $script:PCFixerFirewallNames (Get-PCFixerProp $profileRow 'Name'))), ('{0} | varsayılan gelen: {1}' -f $enabledText, $inbound))
    }
    [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Denetim', 'Değer') -Rows $securityRows))

    $signals = @(Get-PCFixerList (Get-PCFixerProp $health 'Reliability') 'Signals')
    if ($signals.Count -gt 0) {
        $signalNames = @{ HardwareWhea = 'Donanım hatası (WHEA)'; DiskIo = 'Disk G/Ç hatası'; StorageTimeout = 'Depolama zaman aşımı'; FileSystemNtfs = 'NTFS dosya sistemi olayı'; KernelPower41 = 'Beklenmedik güç kaybı (41)'; UnexpectedShutdown6008 = 'Kesintili kapanma (6008)'; BugCheck1001 = 'Mavi ekran (1001)' }
        $maxCount = [Math]::Max(1, ($signals | ForEach-Object { [int](Get-PCFixerProp $_ 'ObservedCount') } | Measure-Object -Maximum).Maximum)
        [void]$html.AppendFormat('<h3>Olay günlüğü sinyalleri (son {0} gün)</h3><div class="chart">', (Get-PCFixerProp $health 'Days'))
        foreach ($signal in $signals) {
            $count = [int](Get-PCFixerProp $signal 'ObservedCount')
            $name = [string](Get-PCFixerProp $signal 'Signal')
            $label = if ($signalNames.ContainsKey($name)) { $signalNames[$name] } else { $name }
            $color = if ($count -eq 0) { '#1a7f4b' } elseif ($name -eq 'FileSystemNtfs') { '#1f6feb' } else { '#c62f2f' }
            [void]$html.Append((New-PCFixerProgressBar (100.0 * $count / $maxCount) $color ('{0}: {1} olay' -f $label, $count)))
        }
        [void]$html.Append('</div>')
    }

    $findingRows = @(@(Get-PCFixerList $Report 'Findings') | Where-Object { $null -ne $_ } | ForEach-Object { , @((Get-PCFixerProp $_ 'Section'), (Get-PCFixerProp $_ 'Evidence'), (Get-PCFixerProp $_ 'Review')) })
    [void]$html.Append('<h3>Güvenlik ve sistem bulguları</h3>')
    [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Alan', 'Kanıt', 'İnceleme önerisi') -NoWrap @(0) -Rows $findingRows -Empty 'Bulgu yok.'))

    # Sürücüler
    [void]$html.Append('<h2>6. Sürücü durumu</h2>')
    $driverList = @(Get-PCFixerList $drivers 'Drivers')
    $driverRows = @($driverList | ForEach-Object { , @((& $translate $script:PCFixerDriverClassNames (Get-PCFixerProp $_ 'Class')), (Get-PCFixerProp $_ 'Device'), (Get-PCFixerProp $_ 'Provider'), (Get-PCFixerProp $_ 'Version'), (Get-PCFixerProp $_ 'Date'), $(if ((Get-PCFixerProp $_ 'IsSigned') -eq $false) { 'İmzasız' } else { 'İmzalı' })) })
    [void]$html.AppendFormat('<p class="muted">{0} sürücü incelendi. Microsoft yerleşik sürücülerinin tarihi yaş bulgusuna dahil edilmez.</p>', $driverList.Count)
    [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Sınıf', 'Aygıt', 'Sağlayıcı', 'Sürüm', 'Tarih', 'İmza') -NoWrap @(0, 3, 4, 5) -Rows $driverRows -Empty 'Sürücü envanteri okunamadı.'))
    $driverFindingRows = @(@(Get-PCFixerList $Report 'DriverFindings') | Where-Object { $null -ne $_ } | ForEach-Object { , @($(if ((Get-PCFixerProp $_ 'Severity') -eq 'Warning') { 'Uyarı' } else { 'Bilgi' }), (Get-PCFixerProp $_ 'Device'), (Get-PCFixerProp $_ 'Finding')) })
    if ($driverFindingRows.Count) {
        [void]$html.Append('<h3>Sürücü bulguları</h3>')
        [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Önem', 'Aygıt', 'Bulgu') -NoWrap @(0) -Rows $driverFindingRows))
    }

    $batteryInfo = Get-PCFixerProp $context 'Battery'
    if ((Get-PCFixerProp $batteryInfo 'SourceState') -eq 'Available') {
        $batteryIndex = 0
        $batteryRows = @(@(Get-PCFixerList $batteryInfo 'Batteries') | ForEach-Object { $batteryIndex++; , @(
            $batteryIndex,
            $(if ($null -ne (Get-PCFixerProp $_ 'ChargePercent')) { '%' + (Get-PCFixerProp $_ 'ChargePercent') } else { '-' }),
            $(if ($null -ne (Get-PCFixerProp $_ 'HealthPercent')) { '%' + (Format-PCFixerNumber (Get-PCFixerProp $_ 'HealthPercent') 'N0') } else { '-' }),
            $(if ($null -ne (Get-PCFixerProp $_ 'WearPercent')) { '%' + (Format-PCFixerNumber (Get-PCFixerProp $_ 'WearPercent') 'N0') } else { '-' }),
            $(if ($null -ne (Get-PCFixerProp $_ 'CycleCount')) { [string](Get-PCFixerProp $_ 'CycleCount') } else { '-' })) })
        [void]$html.Append('<h3>Pil durumu</h3>')
        [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Pil', 'Şarj', 'Sağlık', 'Aşınma', 'Döngü') -NoWrap @(0, 1, 2, 3, 4) -Rows $batteryRows))
    }

    $gaming = Get-PCFixerProp $context 'Gaming'
    if ($gaming) {
        $screens = @(Get-PCFixerList $gaming 'DisplayRefresh')
        if ($screens.Count) {
            [void]$html.Append('<h3>Ekran yenileme hızı</h3>')
            $screenRows = @($screens | ForEach-Object {
                , @($_.Monitor, ('{0}x{1}' -f $_.Width,$_.Height), ('{0:N2}' -f $_.ActiveHz), $_.MaxTestedHz, $_.State)
            })
            [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Monitör', 'Çözünürlük', 'Etkin Hz', 'Sınanan en yüksek Hz', 'Durum') -Rows $screenRows))
        }
        [void]$html.Append('<h3>Oyun ve sistem sayaçları</h3>')
        $gamingRows = @(Get-PCFixerList $gaming 'Summary' | Where-Object Samples -gt 0 |
            ForEach-Object { , @($_.Metric, $_.Samples, $_.Average, $_.Maximum) })
        [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Sayaç', 'Örnek', 'Ortalama', 'En yüksek') -Rows $gamingRows -Empty 'Oyun sayaçları okunamadı.'))
        $gamingEvents = @(Get-PCFixerList $gaming 'Events' | ForEach-Object { , @($_.Signal, $_.Availability, $_.Count, $_.LatestUtc) })
        [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Olay', 'Durum', 'Adet', 'Son kayıt (UTC)') -Rows $gamingEvents -Empty 'Oyun kararlılığı olayları okunamadı.'))
        [void]$html.Append('<p class="muted">FPS ve kare gecikmesi için oyun sırasında GameBenchmark çalıştırın.</p>')
    }

    # Öneriler
    $recommendationRows = @(@(Get-PCFixerList $Report 'Recommendations') | Where-Object { $null -ne $_ } | ForEach-Object { , @((Get-PCFixerProp $_ 'Section'), (Get-PCFixerProp $_ 'Evidence'), (Get-PCFixerProp $_ 'Review')) })
    [void]$html.Append('<h2>7. Öneriler</h2>')
    [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Alan', 'Kanıt', 'İnceleme önerisi') -NoWrap @(0) -Rows $recommendationRows -Empty 'Öneri yok.'))

    $trendRows = @(@(Get-PCFixerList $Report 'Trend') | ForEach-Object { , @((Get-PCFixerProp $_ 'Alan'), (Get-PCFixerProp $_ 'Değişim'), (Get-PCFixerProp $_ 'Ayrıntı')) })
    if ($trendRows.Count) {
        [void]$html.Append('<h2>8. Önceki bakıma göre değişim</h2>')
        [void]$html.Append((ConvertTo-PCFixerPdfTable -Headers @('Alan', 'Değişim', 'Ayrıntı') -NoWrap @(0, 1) -Rows $trendRows))
    }
    $historyTrend = Get-PCFixerProp $Report 'HistoryTrend'
    if ($null -ne $historyTrend) { [void]$html.Append((New-PCFixerHistoryTrendHtml $historyTrend)) }

    [void]$html.Append('<div class="note"><b>Kapsam ve sınırlar.</b> Bu rapor PCFixer tarafından yerel olarak üretildi. Hiçbir veri dışarı gönderilmedi. Raporda bilgisayar adı, hesap adı, seri numarası veya aygıt kimliği yer almaz. Standart oturumda DISM, SFC, CHKDSK ve CBS temizliği çalışmaz. Değerlendirme, Windows&#39;un bildirdiği sayaç ve durumlara dayanır, bir güvenlik denetiminin yerini tutmaz.</div>')
    [void]$html.Append('</body></html>')
    $html.ToString()
}

# ---- PDF üretimi (Microsoft Edge başsız mod) -----------------------------------------------

function Get-PCFixerEdgePath {
    foreach ($root in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
        if (-not $root) { continue }
        $candidate = Join-Path $root 'Microsoft\Edge\Application\msedge.exe'
        if ([IO.File]::Exists($candidate)) { return $candidate }
    }
    $null
}

function ConvertTo-PCFixerPdfFile {
    param([Parameter(Mandatory)][string]$Html, [Parameter(Mandatory)][string]$PdfPath, [int]$TimeoutSeconds = 90)

    $edge = Get-PCFixerEdgePath
    if (-not $edge) { throw 'PDF için Microsoft Edge bulunamadı. HTML rapor için -ReportPath kullanın.' }
    $work = Join-Path ([IO.Path]::GetTempPath()) ('pcfixer-pdf-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($work)
    try {
        $htmlPath = Join-Path $work 'rapor.html'
        [IO.File]::WriteAllText($htmlPath, $Html, [Text.UTF8Encoding]::new($false))
        $temporaryPdf = Join-Path $work 'rapor.pdf'
        $arguments = @(
            '--headless=new', '--disable-gpu', '--no-first-run', '--disable-extensions', '--no-pdf-header-footer',
            ('--user-data-dir="{0}"' -f (Join-Path $work 'profile')),
            ('--print-to-pdf="{0}"' -f $temporaryPdf),
            ('"{0}"' -f ([Uri]::new($htmlPath).AbsoluteUri))
        ) -join ' '
        $process = Start-Process -FilePath $edge -ArgumentList $arguments -WindowStyle Hidden -PassThru
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            try { $process.Kill() } catch { }
            throw 'PDF üretimi zaman aşımına uğradı.'
        }
        $deadline = [datetime]::UtcNow.AddSeconds(15)
        while (-not [IO.File]::Exists($temporaryPdf) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 200 }
        if (-not [IO.File]::Exists($temporaryPdf) -or ([IO.FileInfo]::new($temporaryPdf)).Length -lt 1024) { throw 'PDF dosyası oluşturulamadı.' }
        $header = [byte[]]::new(5)
        $stream = [IO.File]::OpenRead($temporaryPdf)
        try { [void]$stream.Read($header, 0, 5) } finally { $stream.Dispose() }
        if ([Text.Encoding]::ASCII.GetString($header) -ne '%PDF-') { throw 'Üretilen dosya geçerli bir PDF değil.' }
        $staging = Join-Path ([IO.Path]::GetDirectoryName($PdfPath)) ('.pcfixer-' + [guid]::NewGuid().ToString('N') + '.pdf.tmp')
        try {
            [IO.File]::Copy($temporaryPdf, $staging, $false)
            [IO.File]::Move($staging, $PdfPath)
        }
        finally { [IO.File]::Delete($staging) }
    }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    $PdfPath
}

function Get-PCFixerDefaultPdfPath {
    param([datetime]$Now = [datetime]::Now)
    $desktop = [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
    if (-not $desktop -or -not [IO.Directory]::Exists($desktop)) { throw 'Masaüstü klasörü bulunamadı. -ReportPath ile bir yol verin.' }
    $stem = 'PCFixer-Bakim-Raporu-' + $Now.ToString('yyyyMMdd-HHmmss')
    $path = Join-Path $desktop ($stem + '.pdf')
    $counter = 2
    while ([IO.File]::Exists($path)) { $path = Join-Path $desktop ('{0}-{1}.pdf' -f $stem, $counter); $counter++ }
    $path
}

function Export-PCFixerPdfReport {
    param([Parameter(Mandatory)]$Report, [string]$Path)

    if ($Path) {
        if ([IO.Path]::GetExtension($Path).ToLowerInvariant() -ne '.pdf') { throw 'PDF raporu için yol .pdf ile bitmelidir.' }
        $target = [IO.Path]::GetFullPath($Path)
        if (-not [IO.Directory]::Exists([IO.Path]::GetDirectoryName($target))) { throw 'Rapor klasörü bulunamadı. Önce klasörü oluşturun.' }
        if ([IO.File]::Exists($target)) { throw 'Rapor dosyası zaten var. Üzerine yazılmaz, yeni bir ad seçin.' }
    }
    else { $target = Get-PCFixerDefaultPdfPath }
    ConvertTo-PCFixerPdfFile -Html (New-PCFixerPdfHtml -Report $Report) -PdfPath $target
}

# Bakım sonrası çıktıları kaydeder: -ReportPath (.pdf/.html/.json) ve varsayılan masaüstü PDF'i.
function Save-PCFixerMaintenanceOutputs {
    param($Report, [string]$ReportPath, [switch]$NoPdf)

    $pdfRequested = $ReportPath -and [IO.Path]::GetExtension($ReportPath).ToLowerInvariant() -eq '.pdf'
    $outputs = [Collections.Generic.List[object]]::new()
    if ($pdfRequested -or -not $NoPdf) {
        $output = [pscustomobject]@{ Format = 'PDF'; Required = [bool]$pdfRequested; State = 'Saved'; Detail = '' }
        try {
            $pdf = if ($pdfRequested) { Export-PCFixerPdfReport -Report $Report -Path $ReportPath } else { Export-PCFixerPdfReport -Report $Report }
            Write-Host ('PDF raporu kaydedildi: {0}' -f $pdf) -ForegroundColor Cyan
        }
        catch {
            $output.State = 'Failed'
            $output.Detail = $_.Exception.Message
            Write-Host ('PDF raporu oluşturulamadı: {0}' -f $output.Detail) -ForegroundColor Yellow
        }
        $outputs.Add($output)
    }
    if ($ReportPath -and -not $pdfRequested) {
        $format = [IO.Path]::GetExtension($ReportPath).TrimStart('.').ToUpperInvariant()
        $output = [pscustomobject]@{ Format = $format; Required = $true; State = 'Saved'; Detail = '' }
        $outputs.Add($output)
        $Report | Add-Member -NotePropertyName ReportOutputs -NotePropertyValue $outputs.ToArray() -Force
        try {
            $saved = Export-PCFixerMaintenanceReport -Report $Report -Path $ReportPath
            Write-Host ('Rapor kaydedildi: {0}' -f $saved) -ForegroundColor Cyan
        }
        catch {
            $output.State = 'Failed'
            $output.Detail = $_.Exception.Message
            Write-Host ('Rapor oluşturulamadı: {0}' -f $output.Detail) -ForegroundColor Yellow
        }
    }
    $Report | Add-Member -NotePropertyName ReportOutputs -NotePropertyValue $outputs.ToArray() -Force
}
