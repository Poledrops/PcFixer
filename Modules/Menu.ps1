function Get-PCFixerMenuGroups {
    @(
        [pscustomobject]@{
            Title = 'SİSTEM'
            Column = 'Left'
            Items = [ordered]@{
                '1' = @('Sistem profili', 'Profile')
                '2' = @('Bellek analizi', 'Memory')
                '3' = @('Başlangıç/hizmet', 'Startup')
                '4' = @('Ağ tanısı', 'Network')
                '5' = @('SSD / NVMe / HDD', 'Disk')
            }
        }
        [pscustomobject]@{
            Title = 'OYUN VE ÖLÇÜM'
            Column = 'Right'
            Items = [ordered]@{
                '6' = @('Canlı sayaçlar', 'Performance')
                '7' = @('Kare kaydı', 'Frames')
                '8' = @('A/B karşılaştır', 'Compare')
                '9' = @('CSV hedefleri', 'Targets')
                '10' = @('Güç planı dene', 'PowerTrial', $true)
                '27' = @('Oyun tanısı', 'Gaming')
                '28' = @('Oyun benchmarkı', 'GameBenchmark')
                '29' = @('Ekran yenileme', 'DisplayRefresh')
            }
        }
        [pscustomobject]@{
            Title = 'BAKIM'
            Column = 'Left'
            Items = [ordered]@{
                '11' = @('Temizlik önizleme', 'CleanupPreview')
                '12' = @('CBS sıkıştır', 'Cleanup', $true)
                '13' = @('Bileşen deposu', 'ComponentStore', $true)
                '14' = @('Birim analizi', 'DiskOptimization', $true)
                '15' = @('Disk denetimi', 'DiskCheck', $true)
                '16' = @('DISM / SFC', 'Integrity', $true)
            }
        }
        [pscustomobject]@{
            Title = 'KAYIT VE KURTARMA'
            Column = 'Right'
            Items = [ordered]@{
                '17' = @('İşlem günlüğü', 'Status', $true)
                '18' = @('Geri al', 'Undo', $true)
                '19' = @('Kesintiden dön', 'Recover', $true)
            }
        }
        [pscustomobject]@{
            Title = 'DERİN TANI'
            Column = 'Right'
            Items = [ordered]@{
                '20' = @('Güvenlik ve olay', 'Health')
                '21' = @('Disk ve kurtarma', 'StorageHealth')
                '22' = @('Süreç izleme', 'ProcessTrace')
                '23' = @('Birleşik denetim', 'FullAudit')
                '24' = @('Uygulama testi', 'Verify')
                '25' = @('Sürücü durumu', 'Drivers')
                '26' = @('Pil sağlığı', 'Battery')
            }
        }
    )
}

# Raven and ring redrawn as half-blocks from the supplied reference.
# The ring uses punctuation in the source so it can be rendered in a separate color.
function Get-PCFixerRavenLogo {
    param([int]$Width)

    if ($Width -ge 36) {
        return @(
            '           ....++++++....'
            '        .+---          ---+.'
            '     .+--                  --+.'
            '   .+-                    ▄██ -+.'
            '  .+-                 ▄▄████▄█ -+.'
            ' .+     ▄▄▄▄▄▄    ▄▄████████▀    +.'
            ' +- ▄███▄████▄   ▄██████████▀    -+'
            '.+   ▀▀▀███████████████████▀      +.'
            '++      ██████████████████        ++'
            '-+      ███████████████▀          +-'
            ' +.      ▀███████████▄           .+'
            ' -+         ▀██████████▄▄        +-'
            '  -+.        ▀█████▀███████▄▄▄ .+-'
            '    +.    ▄▄▄██▄█▀   ██████▄  .+'
            '      ++.▀▀▀▀▀▀▀▀▀         .++'
            '        --+...        ...+--'
            '            -----++-----'
        )
    }
    if ($Width -ge 30) {
        return @(
            '         ...++--++...'
            '     ..+-            -+..'
            '   .+-                 ▄-+.'
            '  .-               ▄▄███▄ -.'
            ' .-   ▄▄▄▄▄    ▄████████   -.'
            ' + ▄███▄███▄  ▄████████▀    +'
            '++    ▀███████████████▀     ++'
            '++     ████████████▀▀       ++'
            ' +     ▀██████████          +'
            ' -+       ▀████████▄▄      +-'
            '  -+       ██▀█▀▀███████  +-'
            '    -.  ████▄██   ▀▀▀▀▀ .-'
            '      -+..          ..+-'
            '         ----++++----'
        )
    }
    if ($Width -ge 24) {
        return @(
            '      ...------...'
            '    .--          --.'
            '  .-            ▄▄█▄-.'
            ' +   ▄▄▄▄   ▄██████▀  +'
            '.- ▀██▄██▄▄███████▀   -.'
            '+    ████████████▀     +'
            '-.   ▀████████▀       .-'
            ' +.     ▀██████▄▄▄   .+'
            '  -.    ▄▀██▀▀█████▀.-'
            '    -.▀▀▀▀▀▀     ..-'
            '       ---....---'
        )
    }
    @('      ▄     ▄█', ' ▄▄▄▄███▄▄████', '     ▀█████▀', '       ██▀██▄', '     ▀▀▀    ▀▀')
}

function Write-PCFixerRavenRow {
    param([string]$Row, [int]$Width)
    foreach ($part in [regex]::Matches($Row, '[▀▄█]+|[ .+\-]+')) {
        if ($part.Value[0] -in @('▀','▄','█')) {
            Write-Host $part.Value -NoNewline -ForegroundColor White
        }
        else {
            $ring = $part.Value.Replace('-', '▀').Replace('.', '▄').Replace('+', '█')
            Write-Host $ring -NoNewline -ForegroundColor DarkCyan
        }
    }
    if ($Row.Length -lt $Width) { Write-Host (' ' * ($Width - $Row.Length)) -NoNewline }
}

function Get-PCFixerMenuRows {
    param([object[]]$Groups)

    $first = $true
    foreach ($group in $Groups) {
        if (-not $first) { [pscustomobject]@{ Key = ''; Label = ''; Admin = $false } }
        $first = $false
        [pscustomobject]@{ Key = ''; Label = $group.Title; Admin = $false }
        foreach ($item in $group.Items.GetEnumerator()) {
            [pscustomobject]@{ Key = ('{0:00}' -f [int]$item.Key); Label = $item.Value[0]; Admin = ($item.Value.Count -eq 3) }
        }
    }
}

function Write-PCFixerMenuCell {
    param($Row, [int]$Width, [switch]$Pad)

    $used = 0
    if ($null -ne $Row -and $Row.Label) {
        $reserved = 0
        if ($Row.Key) {
            Write-Host ($Row.Key + '  ') -NoNewline -ForegroundColor Cyan
            $used = 4
            if ($Row.Admin) { $reserved = 2 }
        }
        $available = $Width - $used - $reserved
        $label = $Row.Label
        if ($label.Length -gt $available) { $label = $label.Substring(0, $available - 1) + '…' }
        $color = if ($Row.Key) { 'Gray' } else { 'Cyan' }
        Write-Host $label -NoNewline -ForegroundColor $color
        $used += $label.Length
        if ($Row.Admin) {
            Write-Host ' *' -NoNewline -ForegroundColor Yellow
            $used += 2
        }
    }
    if ($Pad -and $used -lt $Width) { Write-Host (' ' * ($Width - $used)) -NoNewline }
}

function Write-PCFixerDashboard {
    param($Compatibility, [object[]]$Groups, [int]$Width, [switch]$MainMenu)

    # Leave the last terminal column clear so cmd.exe does not wrap at the edge.
    if ($Width -le 0) {
        try { $Width = [Console]::WindowWidth - 1 }
        catch { $Width = 79 }
        if ($Width -le 0) { $Width = 79 }
    }
    $Width = [Math]::Max(16, [Math]::Min(112, $Width))
    $role = if ($Compatibility.IsAdministrator) { 'Yönetici oturumu' } else { 'Standart oturum' }
    Write-Host 'PCFixer' -NoNewline -ForegroundColor White
    if ($Width -ge 32) { Write-Host '   Sistem bakım ve tanı' -ForegroundColor Gray }
    else { Write-Host '' }
    $system = '{0} | {1}' -f $Compatibility.WindowsFamily, $Compatibility.BuildNumber
    if (($system.Length + $role.Length + 3) -le $Width) { Write-Host ("{0} | {1}" -f $system, $role) -ForegroundColor Gray }
    else {
        Write-Host $system -ForegroundColor Gray
        Write-Host $role -ForegroundColor Gray
    }
    Write-Host ('-' * $Width) -ForegroundColor DarkCyan

    $logoWidth = if ($Width -ge 95) { 36 } elseif ($Width -ge 77) { 30 } elseif ($Width -ge 67) { 24 } else { [Math]::Min(24, $Width) }
    $logo = @(Get-PCFixerRavenLogo -Width $logoWidth)
    $aside = $Width -ge 67
    $gutter = 3
    if (-not $aside) {
        $drawnWidth = ($logo | Measure-Object -Property Length -Maximum).Maximum
        $logoLeft = [int][Math]::Floor(($Width - $drawnWidth) / 2)
        foreach ($row in $logo) {
            Write-Host (' ' * $logoLeft) -NoNewline
            Write-PCFixerRavenRow -Row $row -Width 0
            Write-Host ''
        }
    }

    if ($MainMenu) {
        $scope = if ($Compatibility.IsAdministrator) { 'Uygun CBS günlükleri sıkıştırılabilir.' } else { 'Standart oturumda analiz ve önizleme.' }
        $choices = @(
            '1  Analiz, bakım ve optimizasyon'
            '2  Hızlı kontrol'
            '3  Çökme ve sistem olayları çizelgesi'
            '4  Sorunumu bul'
            'M  Ayrıntılı menü'
            'H  Komut yardımı'
            '0  Güvenli çıkış'
        )
        $entries = $choices + @(
            ''
            $scope
            'Bakımda 0, adım bitince durdurur.'
        )
        $rowCount = if ($aside) { [Math]::Max($logo.Count, $entries.Count) } else { $entries.Count }
        $bodyWidth = if ($aside) { $Width - $logoWidth - $gutter } else { $Width }
        $top = [int][Math]::Floor(($rowCount - $entries.Count) / 2)
        for ($index = 0; $index -lt $rowCount; $index++) {
            if ($aside) {
                $logoRow = if ($index -lt $logo.Count) { $logo[$index] } else { '' }
                Write-PCFixerRavenRow -Row $logoRow -Width ($logoWidth + $gutter)
            }
            $entryIndex = $index - $top
            $entry = if ($entryIndex -ge 0 -and $entryIndex -lt $entries.Count) { $entries[$entryIndex] } else { '' }
            $color = if ($entryIndex -ge 0 -and $entryIndex -lt $choices.Count) { 'Cyan' } else { 'Gray' }
            if ($entry.Length -le $bodyWidth) { Write-Host $entry -ForegroundColor $color }
            else {
                # Keep the key and label on the same logical entry even in a narrow console.
                $line = ''
                foreach ($word in ($entry -split ' +')) {
                    if ($line -and ($line.Length + $word.Length + 1) -gt $bodyWidth) {
                        Write-Host $line -ForegroundColor $color
                        $line = ''
                    }
                    $line = if ($line) { "$line $word" } else { $word }
                }
                Write-Host $line -ForegroundColor $color
            }
        }
        Write-Host ('-' * $Width) -ForegroundColor DarkCyan
        return
    }

    if ($Width -ge 45) {
        $left = @(Get-PCFixerMenuRows -Groups @($Groups | Where-Object Column -eq 'Left'))
        $right = @(Get-PCFixerMenuRows -Groups @($Groups | Where-Object Column -eq 'Right'))
        $rowCount = [Math]::Max($left.Count, $right.Count)
        $menuWidth = if ($aside) { $Width - $logoWidth - $gutter } else { $Width }
        $leftWidth = [int][Math]::Floor(($menuWidth - 2) / 2)
        $rightWidth = $menuWidth - $leftWidth - 2
        $logoTop = [int][Math]::Max(0, [Math]::Floor(($rowCount - $logo.Count) / 2))
        for ($index = 0; $index -lt $rowCount; $index++) {
            if ($aside) {
                $row = ''
                $logoIndex = $index - $logoTop
                if ($logoIndex -ge 0 -and $logoIndex -lt $logo.Count) { $row = $logo[$logoIndex] }
                Write-PCFixerRavenRow -Row $row -Width ($logoWidth + $gutter)
            }
            $leftRow = if ($index -lt $left.Count) { $left[$index] }
            $rightRow = if ($index -lt $right.Count) { $right[$index] }
            Write-PCFixerMenuCell -Row $leftRow -Width $leftWidth -Pad
            Write-Host '  ' -NoNewline
            Write-PCFixerMenuCell -Row $rightRow -Width $rightWidth
            Write-Host ''
        }
    }
    else {
        foreach ($row in (Get-PCFixerMenuRows -Groups $Groups)) {
            Write-PCFixerMenuCell -Row $row -Width $Width
            Write-Host ''
        }
    }

    Write-Host ('-' * $Width) -ForegroundColor DarkCyan
    if ($Width -ge 73) {
        Write-Host 'M  Ana menü    W  Ayarlar    H  Yardım    0  Çıkış    ' -NoNewline -ForegroundColor Gray
        Write-Host '* Yönetici CMD' -ForegroundColor Yellow
    }
    else {
        if ($Width -ge 43) { Write-Host 'W  Windows ayarları   H  Yardım   0  Çıkış' -ForegroundColor Gray }
        else {
            Write-Host 'W  Ayarlar' -ForegroundColor Gray
            Write-Host 'H  Yardım   0  Çıkış' -ForegroundColor Gray
        }
        Write-Host 'M  Ana menü' -ForegroundColor Gray
        Write-Host '* Yönetici CMD' -ForegroundColor Yellow
    }
}
