function Get-PCFixerHealthProperty {
    param($InputObject, [string]$Name)
    if ($null -ne $InputObject -and $null -ne $InputObject.PSObject.Properties[$Name]) {
        $InputObject.PSObject.Properties[$Name].Value
    }
}

function ConvertTo-PCFixerHealthBoolean {
    param($Value)
    if ($Value -is [bool]) { return $Value }
    if ($null -ne $Value -and [string]$Value -eq 'True') { return $true }
    if ($null -ne $Value -and [string]$Value -eq 'False') { return $false }
    return $null
}

function Get-PCFixerDefenderAudit {
    $status = $null
    try {
        $items = @(Get-MpComputerStatus -ErrorAction Stop)
        if ($items.Count -eq 1) { $status = $items[0] }
    }
    catch { }

    $mode = switch ([string](Get-PCFixerHealthProperty $status 'AMRunningMode')) {
        'Normal' { 'Normal' }
        'Passive' { 'Passive' }
        'Passive Mode' { 'Passive' }
        'EDR Block Mode' { 'EDR Block Mode' }
        'SxS Passive Mode' { 'SxS Passive Mode' }
        default { 'Unknown' }
    }
    $antivirus = ConvertTo-PCFixerHealthBoolean (Get-PCFixerHealthProperty $status 'AntivirusEnabled')
    $realTime = ConvertTo-PCFixerHealthBoolean (Get-PCFixerHealthProperty $status 'RealTimeProtectionEnabled')
    $tamper = ConvertTo-PCFixerHealthBoolean (Get-PCFixerHealthProperty $status 'IsTamperProtected')
    $service = ConvertTo-PCFixerHealthBoolean (Get-PCFixerHealthProperty $status 'AMServiceEnabled')
    $outdated = ConvertTo-PCFixerHealthBoolean (Get-PCFixerHealthProperty $status 'DefenderSignaturesOutOfDate')
    $signatureDate = Get-PCFixerHealthProperty $status 'AntivirusSignatureLastUpdated'
    $signatureUtc = $null
    if ($signatureDate -is [datetime] -and $signatureDate.Year -gt 1601) {
        $signatureUtc = $signatureDate.ToUniversalTime().ToString('o')
    }
    $signatureVersion = [string](Get-PCFixerHealthProperty $status 'AntivirusSignatureVersion')
    if ($signatureVersion -notmatch '\A[0-9]{1,10}(?:\.[0-9]{1,10}){1,4}\z') { $signatureVersion = $null }

    $availability = 'Available'
    if ($null -eq $status) { $availability = 'Unavailable' }
    elseif ($mode -eq 'Unknown' -or $null -eq $antivirus -or $null -eq $realTime -or $null -eq $tamper -or
        $null -eq $service -or $null -eq $outdated -or $null -eq $signatureUtc) { $availability = 'Partial' }

    [pscustomobject]@{
        Availability = $availability
        RunningMode = $mode
        ServiceEnabled = $service
        AntivirusEnabled = $antivirus
        RealTimeProtectionEnabled = $realTime
        TamperProtectionEnabled = $tamper
        SignaturesOutOfDate = $outdated
        SignatureUpdatedUtc = $signatureUtc
        SignatureVersion = $signatureVersion
    }
}

function Get-PCFixerFirewallAudit {
    $reported = @()
    $accessible = $false
    try {
        $reported = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
        $accessible = $true
    }
    catch { }

    $profiles = @(foreach ($name in @('Domain','Private','Public')) {
        $matching = @($reported | Where-Object { (Get-PCFixerHealthProperty $_ 'Name') -eq $name })
        $profile = if ($matching.Count -eq 1) { $matching[0] }
        $enabled = ConvertTo-PCFixerHealthBoolean (Get-PCFixerHealthProperty $profile 'Enabled')
        $inbound = [string](Get-PCFixerHealthProperty $profile 'DefaultInboundAction')
        $outbound = [string](Get-PCFixerHealthProperty $profile 'DefaultOutboundAction')
        [pscustomobject]@{
            Name = $name
            Enabled = $enabled
            DefaultInboundAction = $(if ($inbound -in @('Allow','Block','NotConfigured')) { $inbound })
            DefaultOutboundAction = $(if ($outbound -in @('Allow','Block','NotConfigured')) { $outbound })
        }
    })
    $availability = 'Available'
    if (-not $accessible) { $availability = 'Unavailable' }
    elseif (@($profiles | Where-Object {
        $null -eq $_.Enabled -or $null -eq $_.DefaultInboundAction -or $null -eq $_.DefaultOutboundAction
    }).Count -gt 0) { $availability = 'Partial' }

    [pscustomobject]@{ Availability = $availability; PolicyStore = 'ActiveStore'; Profiles = $profiles }
}

function Read-PCFixerUpdateRestartFlag {
    $systemInfo = $null
    try {
        $systemInfo = New-Object -ComObject 'Microsoft.Update.SystemInfo' -ErrorAction Stop
        $systemInfo.RebootRequired
    }
    finally {
        if ($null -ne $systemInfo -and [Runtime.InteropServices.Marshal]::IsComObject($systemInfo)) {
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($systemInfo)
        }
    }
}

function Get-PCFixerPendingRestart {
    $required = $null
    try { $required = ConvertTo-PCFixerHealthBoolean (Read-PCFixerUpdateRestartFlag) }
    catch { }
    $state = if ($null -eq $required) { 'Unknown' } elseif ($required) { 'Required' } else { 'NotReported' }
    [pscustomobject]@{
        State = $state
        Source = 'Windows Update Agent'
        WindowsUpdateRebootRequired = $required
        Scope = 'UpdateInstallOrUninstall'
    }
}

function Read-PCFixerSystemEventMetadata {
    param([string]$Filter, [switch]$Oldest, [int]$MaxEvents)
    $selection = @{ LogName = 'System'; MaxEvents = $MaxEvents }
    if ($Filter) { $selection.FilterXPath = $Filter }
    if ($Oldest) { $selection.Oldest = $true }
    Get-WinEvent @selection -ErrorAction Stop | ForEach-Object {
        try {
            [pscustomobject]@{
                TimeCreated = $_.TimeCreated
                Provider = Get-PCFixerHealthProperty $_ 'ProviderName'
                EventId = Get-PCFixerHealthProperty $_ 'Id'
            }
        }
        finally {
            if ($_ -is [IDisposable]) { $_.Dispose() }
        }
    }
}

function Get-PCFixerEventSlice {
    param([string]$Filter, [switch]$Oldest, [int]$Limit, [switch]$IncludeEvents)
    $count = 0
    $latest = $null
    $truncated = $false
    $source = 'Available'
    $events = [Collections.Generic.List[object]]::new()
    try {
        $maxEvents = if ($Oldest) { $Limit } else { $Limit + 1 }
        Read-PCFixerSystemEventMetadata -Filter $Filter -Oldest:$Oldest -MaxEvents $maxEvents | ForEach-Object {
            if ($count -lt $Limit) {
                $count++
                if ($_.TimeCreated -is [datetime]) {
                    $timeUtc = $_.TimeCreated.ToUniversalTime()
                    if ($null -eq $latest -or $timeUtc -gt $latest) { $latest = $timeUtc }
                    if ($IncludeEvents) {
                        $events.Add([pscustomobject]@{ TimeUtc = $timeUtc; Provider = $_.Provider; EventId = $_.EventId })
                    }
                }
            }
            else { $truncated = $true }
        }
    }
    catch {
        $noMatches = (($_.FullyQualifiedErrorId -split ',')[0] -eq 'NoMatchingEventsFound')
        if (-not $noMatches -or $count -gt 0) {
            $source = if ($count -gt 0) { 'Partial' } else { 'Unavailable' }
        }
    }
    if ($truncated) { $source = 'Partial' }
    [pscustomobject]@{
        Availability = $source
        ObservedCount = $(if ($source -ne 'Unavailable') { $count })
        Truncated = $truncated
        LatestUtc = $latest
        Events = $events.ToArray()
    }
}

function Get-PCFixerSystemEventFilters {
    # Each condition pairs an event source with IDs meaningful for that source.
    [ordered]@{
        HardwareWhea = "Provider[@Name='Microsoft-Windows-WHEA-Logger'] and (Level=1 or Level=2 or Level=3)"
        DiskIo = "Provider[@Name='disk'] and (EventID=7 or EventID=11 or EventID=51 or EventID=153 or EventID=157)"
        StorageTimeout = "(Provider[@Name='storahci'] or Provider[@Name='stornvme'] or Provider[@Name='storport'] or Provider[@Name='Microsoft-Windows-Storage-Storport']) and EventID=129"
        FileSystemNtfs = "(Provider[@Name='Ntfs'] or Provider[@Name='Microsoft-Windows-Ntfs']) and (EventID=55 or EventID=98)"
        KernelPower41 = "Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=41"
        UnexpectedShutdown6008 = "Provider[@Name='EventLog'] and EventID=6008"
        BugCheck1001 = "Provider[@Name='Microsoft-Windows-WER-SystemErrorReporting'] and EventID=1001"
    }
}

function New-PCFixerSystemEventQuery {
    param([string]$Signal, [string]$TimeCondition, [string]$SourceCondition)
    $query = "*[System[$TimeCondition and ($SourceCondition)]]"
    # NTFS 98 also reports healthy volumes (CorruptionActionState 0). Those are not findings.
    if ($Signal -eq 'FileSystemNtfs') {
        $query += " and (*[System[EventID=55]] or *[EventData[Data[@Name='CorruptionActionState']!='0']])"
    }
    $query
}

function Get-PCFixerEventRetention {
    param([datetime]$StartUtc)
    $retained = Get-PCFixerEventSlice -Oldest -Limit 1
    $coverage = 'Unknown'
    if ($null -ne $retained.LatestUtc) {
        $coverage = if ($retained.LatestUtc -le $StartUtc) { 'OldestRecordPrecedesWindow' } else { 'OldestRecordInsideWindow' }
    }
    [pscustomobject]@{
        Coverage = $coverage
        OldestUtc = $(if ($null -ne $retained.LatestUtc) { $retained.LatestUtc.ToString('o') } else { $null })
    }
}

function Get-PCFixerReliabilityAudit {
    param([ValidateRange(1,30)][int]$Days = 7)
    $now = [DateTime]::UtcNow
    $milliseconds = [long]$Days * 86400000
    $limit = 400
    $signals = Get-PCFixerSystemEventFilters
    $retention = Get-PCFixerEventRetention -StartUtc $now.AddDays(-$Days)
    $results = @(foreach ($entry in $signals.GetEnumerator()) {
        $filter = New-PCFixerSystemEventQuery -Signal $entry.Key -SourceCondition $entry.Value `
            -TimeCondition "TimeCreated[timediff(@SystemTime) <= $milliseconds and timediff(@SystemTime) >= 0]"
        $slice = Get-PCFixerEventSlice -Filter $filter -Limit $limit
        [pscustomobject]@{
            Signal = $entry.Key
            ObservedCount = $slice.ObservedCount
            Availability = $slice.Availability
            Truncated = $slice.Truncated
            LatestUtc = $(if ($null -ne $slice.LatestUtc) { $slice.LatestUtc.ToString('o') })
        }
    })
    $available = @($results | Where-Object { $_.Availability -eq 'Available' }).Count
    $unavailable = @($results | Where-Object { $_.Availability -eq 'Unavailable' }).Count
    $source = if ($unavailable -eq $results.Count) { 'Unavailable' }
        elseif ($available -ne $results.Count -or $retention.Coverage -ne 'OldestRecordPrecedesWindow') { 'Partial' }
        else { 'Available' }
    [pscustomobject]@{
        Availability = $source
        RequestedStartUtc = $now.AddDays(-$Days).ToString('o')
        OldestRetainedRecordUtc = $retention.OldestUtc
        RetentionCoverage = $retention.Coverage
        PerSignalLimit = $limit
        Signals = $results
    }
}

function Get-PCFixerIncidentTimeline {
    param([ValidateRange(1,30)][int]$Days = 7, [string]$IncidentTime, [ValidateRange(1,100)][int]$Limit = 100)

    $now = [datetime]::UtcNow
    $start = $now.AddDays(-$Days)
    $end = $now
    $incidentUtc = $null
    if ($IncidentTime) {
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $localTime = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($IncidentTime, 'yyyy-MM-dd HH:mm', $culture, [Globalization.DateTimeStyles]::None, [ref]$localTime) -or $localTime.Year -lt 1601) {
            throw 'Yerel tarih ve saati YYYY-AA-GG SS:DD biçiminde girin.'
        }
        $zone = [TimeZoneInfo]::Local
        if ($zone.IsInvalidTime($localTime) -or $zone.IsAmbiguousTime($localTime)) {
            throw 'Bu yerel saat, saat dilimi geçişi nedeniyle belirlenemiyor. Yakın bir saat seçin.'
        }
        $incidentUtc = [TimeZoneInfo]::ConvertTimeToUtc($localTime, $zone)
        if ($incidentUtc -gt $now) { throw 'Olay saati gelecekte olamaz.' }
        $start = $incidentUtc.AddMinutes(-15)
        if ($incidentUtc.AddMinutes(15) -lt $end) { $end = $incidentUtc.AddMinutes(15) }
    }

    $retention = Get-PCFixerEventRetention -StartUtc $start
    $startText = $start.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    $endText = $end.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    $filters = Get-PCFixerSystemEventFilters
    $events = [Collections.Generic.List[object]]::new()
    $truncated = $false
    $unavailable = 0
    $partial = $false
    foreach ($entry in $filters.GetEnumerator()) {
        $filter = New-PCFixerSystemEventQuery -Signal $entry.Key -SourceCondition $entry.Value `
            -TimeCondition "TimeCreated[@SystemTime >= '$startText' and @SystemTime <= '$endText']"
        $slice = Get-PCFixerEventSlice -Filter $filter -Limit $Limit -IncludeEvents
        if ($slice.Truncated) { $truncated = $true }
        if ($slice.Availability -eq 'Unavailable') { $unavailable++ }
        if ($slice.Availability -ne 'Available' -and -not $slice.Truncated) { $partial = $true }
        foreach ($event in $slice.Events) {
            $events.Add([pscustomobject]@{
                TimeUtc = $event.TimeUtc.ToString('o')
                Signal = $entry.Key
                Provider = $event.Provider
                EventId = $event.EventId
            })
        }
    }
    $availability = if ($unavailable -eq $filters.Count) { 'Unavailable' }
        elseif ($partial -or $retention.Coverage -ne 'OldestRecordPrecedesWindow') { 'Partial' }
        else { 'Available' }

    [pscustomobject]@{
        Availability = $availability
        StartUtc = $startText
        EndUtc = $endText
        IncidentUtc = $(if ($null -ne $incidentUtc) { $incidentUtc.ToString('o') } else { $null })
        OldestRetainedRecordUtc = $retention.OldestUtc
        RetentionCoverage = $retention.Coverage
        Truncated = $truncated -or $events.Count -gt $Limit
        Events = @($events | Sort-Object TimeUtc -Descending | Select-Object -First $Limit)
    }
}

function Get-PCFixerHealthFindings {
    param($Defender, $Firewall, $WindowsUpdate, $Reliability)
    if ($Defender.RunningMode -eq 'Normal' -and $false -eq $Defender.RealTimeProtectionEnabled) {
        [pscustomobject]@{ Section = 'Defender'; Evidence = 'Normal modda gerçek zamanlı koruma kapalı görünüyor.'; Review = 'Windows Güvenliği durumunu inceleyin.' }
    }
    if ($Defender.RunningMode -eq 'Normal' -and $true -eq $Defender.SignaturesOutOfDate) {
        [pscustomobject]@{ Section = 'Defender'; Evidence = 'Microsoft Defender imzaları güncel görünmüyor.'; Review = 'Windows Güvenliği koruma güncelleştirmelerini inceleyin.' }
    }
    $off = @($Firewall.Profiles | Where-Object { $false -eq $_.Enabled })
    if ($off.Count -gt 0) {
        [pscustomobject]@{ Section = 'Güvenlik Duvarı'; Evidence = ('Etkin ilke deposunda kapalı profiller {0}.' -f ($off.Name -join ', ')); Review = 'Windows Güvenliği içinde kullanılan ağ profilini ve ilkeyi doğrulayın.' }
    }
    if ($WindowsUpdate.State -eq 'Required') {
        [pscustomobject]@{ Section = 'Windows Update'; Evidence = 'Bir güncelleştirme yeniden başlatma bekliyor.'; Review = 'Windows Update durum ekranını inceleyin.' }
    }
    $eventFindings = @{
        HardwareWhea = @('Donanım', 'Seçili WHEA donanım olayları', 'Olay Görüntüleyicisi Sistem günlüğünde donanım tanısını inceleyin.')
        DiskIo = @('Disk', 'Seçili disk G/Ç olayları', 'Depolama sağlığını ve birimlerle ilişkisini inceleyin.')
        StorageTimeout = @('Disk', 'Seçili disk denetleyicisi zaman aşımı olayları', 'Depolama sürücüsü ve bağlantı durumunu inceleyin.')
        FileSystemNtfs = @('Disk', 'Seçili NTFS olayları', 'Depolama sağlığını ve salt okunur birim denetimini inceleyin.')
        KernelPower41 = @('Kararlılık', 'Beklenmedik yeniden başlatma olayları (41)', 'Olay Görüntüleyicisinde aynı zaman aralığındaki olayları karşılaştırın.')
        UnexpectedShutdown6008 = @('Kararlılık', 'Beklenmedik kapanma kayıtları (6008)', 'Kayıtların 41 olaylarıyla aynı kapanmaya ait olup olmadığını kontrol edin.')
        BugCheck1001 = @('Kararlılık', 'Sistem hata denetimi olayları (1001)', 'Olay Görüntüleyicisinde sistem hata denetimi zamanını inceleyin.')
    }
    foreach ($signal in $Reliability.Signals) {
        if ($null -eq $signal.ObservedCount -or $signal.ObservedCount -le 0) { continue }
        $detail = $eventFindings[$signal.Signal]
        $countLabel = if ($signal.Availability -eq 'Available') { "$($signal.ObservedCount)" } else { "en az $($signal.ObservedCount)" }
        [pscustomobject]@{ Section = $detail[0]; Evidence = ('{0} · {1}' -f $detail[1], $countLabel); Review = $detail[2] }
    }
}

function Get-PCFixerHealthAudit {
    [CmdletBinding()]
    param([ValidateRange(1,30)][int]$Days = 7)
    $defender = Get-PCFixerDefenderAudit
    $firewall = Get-PCFixerFirewallAudit
    $windowsUpdate = Get-PCFixerPendingRestart
    $reliability = Get-PCFixerReliabilityAudit -Days $Days
    [pscustomobject]@{
        TimestampUtc = [DateTime]::UtcNow.ToString('o')
        Days = $Days
        Defender = $defender
        Firewall = $firewall
        WindowsUpdate = $windowsUpdate
        Reliability = $reliability
        Findings = @(Get-PCFixerHealthFindings -Defender $defender -Firewall $firewall -WindowsUpdate $windowsUpdate -Reliability $reliability)
    }
}

function Get-PCFixerQuickCheck {
    param([ValidateRange(1,30)][int]$Days = 7)

    [pscustomobject]@{
        Disk = Get-PCFixerFixedDriveSpace
        Defender = Get-PCFixerDefenderAudit
        Firewall = Get-PCFixerFirewallAudit
        WindowsUpdate = Get-PCFixerPendingRestart
        Timeline = Get-PCFixerIncidentTimeline -Days $Days -Limit 5
    }
}
