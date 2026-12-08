#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\Modules\Health.ps1')

function Assert-HealthValue {
    param($Expected, $Actual, [string]$Description)
    if ($Expected -cne $Actual) {
        throw "$Description. Expected [$Expected], received [$Actual]."
    }
}

$script:mpStatus = [pscustomobject]@{
    AMRunningMode = 'SxS Passive Mode'
    AMServiceEnabled = $true
    AntivirusEnabled = $true
    RealTimeProtectionEnabled = $false
    IsTamperProtected = $true
    DefenderSignaturesOutOfDate = $false
    AntivirusSignatureLastUpdated = [datetime]::UtcNow.AddHours(-1)
    AntivirusSignatureVersion = '1.2.3.4'
    ComputerID = 'PRIVATE-PC-ID'
}
$script:mpUnavailable = $false
$script:updatePending = $true
$script:updateError = $false
$script:policyCalls = [Collections.Generic.List[string]]::new()
$script:firewallUnavailable = $false
$script:firewallDuplicate = $false
$script:eventQueries = [Collections.Generic.List[string]]::new()
$script:timelineQueries = [Collections.Generic.List[string]]::new()
$script:timelineLimit = 5
$script:oldestUtc = [datetime]::UtcNow.AddDays(-12)
$script:wheaCount = 401
$script:diskPartial = $true
$script:bugCheckDenied = $true

function Get-MpComputerStatus {
    [CmdletBinding()] param()
    if ($script:mpUnavailable) { throw 'PRIVATE TEST BACKEND ERROR' }
    $script:mpStatus
}

function Get-NetFirewallProfile {
    [CmdletBinding()] param([string]$PolicyStore)
    $script:policyCalls.Add($PolicyStore)
    if ($script:firewallUnavailable) { throw 'PRIVATE TEST BACKEND ERROR' }
    [pscustomobject]@{ Name = 'Domain'; Enabled = 'NotConfigured'; DefaultInboundAction = 'NotConfigured'; DefaultOutboundAction = 'NotConfigured' }
    [pscustomobject]@{ Name = 'Private'; Enabled = $true; DefaultInboundAction = 'Block'; DefaultOutboundAction = 'Allow'; DisabledInterfaceAliases = 'PRIVATE INTERFACE' }
    [pscustomobject]@{ Name = 'Public'; Enabled = 'False'; DefaultInboundAction = 'Block'; DefaultOutboundAction = 'Allow' }
    if ($script:firewallDuplicate) {
        [pscustomobject]@{ Name = 'Public'; Enabled = 'True'; DefaultInboundAction = 'Block'; DefaultOutboundAction = 'Allow' }
    }
}

function Read-PCFixerUpdateRestartFlag {
    if ($script:updateError) { throw 'PRIVATE TEST BACKEND ERROR' }
    $script:updatePending
}

function Get-WinEvent {
    [CmdletBinding()] param([string]$LogName, [string]$FilterXPath, [switch]$Oldest, [int]$MaxEvents)
    Assert-HealthValue 'System' $LogName 'The event query must remain in the System log'
    if ($Oldest) {
        Assert-HealthValue 1 $MaxEvents 'Oldest retained record query is bounded'
        [pscustomobject]@{ TimeCreated = $script:oldestUtc; Message = 'PRIVATE EVENT MESSAGE' }
        return
    }
    $timeline = $FilterXPath.Contains('TimeCreated[@SystemTime >=')
    if ($timeline) {
        Assert-HealthValue ($script:timelineLimit + 1) $MaxEvents 'Timeline queries are bounded by the display limit plus one'
        $script:timelineQueries.Add($FilterXPath)
    }
    else {
        Assert-HealthValue 401 $MaxEvents 'Event query is bounded by signal plus one truncation check'
        Assert-HealthValue $true ($FilterXPath -match 'timediff\(@SystemTime\) <= 604800000') 'Event query uses the selected bounded time window'
        $script:eventQueries.Add($FilterXPath)
    }
    if ($FilterXPath -match 'Microsoft-Windows-WHEA-Logger' -and $script:wheaCount -gt 0) {
        for ($index = 0; $index -lt [Math]::Min($script:wheaCount, $MaxEvents); $index++) {
            [pscustomobject]@{ TimeCreated = [datetime]::UtcNow.AddHours(-2).AddMinutes(-$index); Id = 17; ProviderName = 'Microsoft-Windows-WHEA-Logger'; Message = 'PRIVATE EVENT MESSAGE' }
        }
        return
    }
    if ($FilterXPath -match "@Name='disk'" -and $script:diskPartial) {
        [pscustomobject]@{ TimeCreated = [datetime]::UtcNow.AddHours(-1); Id = 153; ProviderName = 'disk'; Message = 'PRIVATE EVENT MESSAGE' }
        throw 'PRIVATE TEST BACKEND ERROR'
    }
    if ($FilterXPath -match 'WER-SystemErrorReporting' -and $script:bugCheckDenied) {
        throw 'PRIVATE TEST BACKEND ERROR'
    }
    $noMatches = [Management.Automation.ErrorRecord]::new(
        [InvalidOperationException]::new('No synthetic matches.'), 'NoMatchingEventsFound',
        [Management.Automation.ErrorCategory]::ObjectNotFound, $null)
    $PSCmdlet.ThrowTerminatingError($noMatches)
}

$audit = Get-PCFixerHealthAudit
Assert-HealthValue 'Available' $audit.Defender.Availability 'Recognized Defender output is supported'
Assert-HealthValue 'SxS Passive Mode' $audit.Defender.RunningMode 'Defender passive mode is retained'
Assert-HealthValue 0 @($audit.Findings | Where-Object Section -eq 'Defender').Count 'Passive mode does not imply all protection is disabled'
Assert-HealthValue 'Partial' $audit.Firewall.Availability 'Undefined effective firewall state is identified'
Assert-HealthValue 'ActiveStore' $script:policyCalls[0] 'Firewall is queried from effective policy store'
Assert-HealthValue $null $audit.Firewall.Profiles[0].Enabled 'NotConfigured value is not coerced to true or false'
Assert-HealthValue $false $audit.Firewall.Profiles[2].Enabled 'Disabled effective Public firewall state survives projection'
Assert-HealthValue 'Required' $audit.WindowsUpdate.State 'WUA flags update reboot required'
Assert-HealthValue 'UpdateInstallOrUninstall' $audit.WindowsUpdate.Scope 'Separate non-WUA reboot causes are outside this flag'
Assert-HealthValue 'Partial' $audit.Reliability.Availability 'Unavailable and truncated sources yield partial reliability'
Assert-HealthValue 'OldestRecordPrecedesWindow' $audit.Reliability.RetentionCoverage 'The retained log reaches the selected window'
Assert-HealthValue 7 $audit.Reliability.Signals.Count 'Each supported signal has its own slice'
Assert-HealthValue 7 $script:eventQueries.Count 'Each signal uses one bounded query'
$whea = $audit.Reliability.Signals | Where-Object Signal -eq 'HardwareWhea'
$disk = $audit.Reliability.Signals | Where-Object Signal -eq 'DiskIo'
$kernel = $audit.Reliability.Signals | Where-Object Signal -eq 'KernelPower41'
$bug = $audit.Reliability.Signals | Where-Object Signal -eq 'BugCheck1001'
Assert-HealthValue 400 $whea.ObservedCount 'Truncated signal reports only its bounded observed count'
Assert-HealthValue $true $whea.Truncated 'Truncated count is clearly labelled'
Assert-HealthValue 'Partial' $disk.Availability 'Rows before provider failure remain marked partial'
Assert-HealthValue 1 $disk.ObservedCount 'Known partial evidence is retained'
Assert-HealthValue 'Available' $kernel.Availability 'Known no matches is a successful empty scan'
Assert-HealthValue 0 $kernel.ObservedCount 'Known no matches is exactly zero in the retained log'
Assert-HealthValue 'Unavailable' $bug.Availability 'Denied query has no asserted count'
Assert-HealthValue $null $bug.ObservedCount 'A denied query is distinguished from no matches'
Assert-HealthValue $true ($script:eventQueries[-1] -match "Provider\[@Name='Microsoft-Windows-WER-SystemErrorReporting'\] and EventID=1001") '1001 is matched only to its intended provider'
$ntfsQuery = @($script:eventQueries | Where-Object { $_ -match 'Microsoft-Windows-Ntfs' })
Assert-HealthValue 1 $ntfsQuery.Count 'NTFS has one bounded query'
Assert-HealthValue $true ($ntfsQuery[0].Contains("Data[@Name='CorruptionActionState']!='0'")) 'Healthy-volume NTFS 98 records are not counted as findings'
# The real Event Log service must accept the query. No matches is a valid answer.
try { $null = Microsoft.PowerShell.Diagnostics\Get-WinEvent -LogName System -FilterXPath $ntfsQuery[0] -MaxEvents 1 -ErrorAction Stop }
catch { Assert-HealthValue 'NoMatchingEventsFound' (($_.FullyQualifiedErrorId -split ',')[0]) 'Windows accepts the NTFS event query' }
Assert-HealthValue $false ((ConvertTo-Json $audit -Depth 10) -cmatch 'PRIVATE') 'The report drops backend errors, IDs, event payload and interface aliases'

$timeline = Get-PCFixerIncidentTimeline -Limit $script:timelineLimit
Assert-HealthValue 'Partial' $timeline.Availability 'The timeline keeps known rows when a signal query fails'
Assert-HealthValue $true $timeline.Truncated 'A busy log indicates that older matching rows are hidden'
Assert-HealthValue 5 $timeline.Events.Count 'The timeline enforces the global output limit'
Assert-HealthValue 'DiskIo' $timeline.Events[0].Signal 'The newest event is first even when queried after other events'
Assert-HealthValue 153 $timeline.Events[0].EventId 'The event identifier survives projection'
Assert-HealthValue 'disk' $timeline.Events[0].Provider 'The event provider survives projection'
Assert-HealthValue $false ((ConvertTo-Json $timeline -Depth 6) -cmatch 'PRIVATE') 'The timeline excludes private messages and backend errors'

$incidentLocal = (Get-Date).AddDays(-2).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
$focused = Get-PCFixerIncidentTimeline -Days 1 -IncidentTime $incidentLocal -Limit $script:timelineLimit
$focusedStart = [datetimeoffset]::Parse($focused.StartUtc)
$focusedEnd = [datetimeoffset]::Parse($focused.EndUtc)
$focusedMiddle = [datetimeoffset]::Parse($focused.IncidentUtc)
Assert-HealthValue 15 ($focusedMiddle - $focusedStart).TotalMinutes 'Focused timeline starts fifteen minutes before the selected local time'
Assert-HealthValue 15 ($focusedEnd - $focusedMiddle).TotalMinutes 'Focused timeline ends fifteen minutes after the selected local time'
Assert-HealthValue $true ($script:timelineQueries[-1].Contains($focused.StartUtc) -and $script:timelineQueries[-1].Contains($focused.EndUtc)) 'Incident bounds are applied directly in the event query'
$invalidTimeRejected = $false
try { $null = Get-PCFixerIncidentTimeline -IncidentTime '2026-02-30 20:15' }
catch { $invalidTimeRejected = $true }
Assert-HealthValue $true $invalidTimeRejected 'Invalid local dates are rejected'

$script:mpStatus.AMRunningMode = 'Normal'
$script:mpStatus.DefenderSignaturesOutOfDate = $true
$script:firewallDuplicate = $true
$script:updatePending = $false
$script:wheaCount = 0
$script:diskPartial = $false
$script:bugCheckDenied = $false
$second = Get-PCFixerHealthAudit
Assert-HealthValue 2 @($second.Findings | Where-Object Section -eq 'Defender').Count 'Normal mode exposes observed real-time and signature findings'
Assert-HealthValue $null $second.Firewall.Profiles[2].Enabled 'Duplicate profile data is not treated as determinate'
Assert-HealthValue 'NotReported' $second.WindowsUpdate.State 'No WUA-required restart does not become a global all-clear'
Assert-HealthValue 'Available' $second.Reliability.Availability 'Fully readable retained slices with no matches remain available'

$script:oldestUtc = [datetime]::UtcNow.AddDays(-3)
$short = Get-PCFixerReliabilityAudit
Assert-HealthValue 'Partial' $short.Availability 'Short retention has partial coverage'
Assert-HealthValue 'OldestRecordInsideWindow' $short.RetentionCoverage 'Short retention is visible'

$script:mpUnavailable = $true
$script:firewallUnavailable = $true
$script:updateError = $true
$unknown = Get-PCFixerHealthAudit
Assert-HealthValue 'Unavailable' $unknown.Defender.Availability 'Inaccessible Defender data degrades safely'
Assert-HealthValue $null $unknown.Defender.RealTimeProtectionEnabled 'Inaccessible Defender startup status is unknown'
Assert-HealthValue 'Unavailable' $unknown.Firewall.Availability 'Inaccessible firewall data degrades safely'
Assert-HealthValue 'Unknown' $unknown.WindowsUpdate.State 'Inaccessible WUA data is never reported as clear'

$invalidDaysRejected = $false
try { $null = Get-PCFixerHealthAudit -Days 31 }
catch { $invalidDaysRejected = $true }
Assert-HealthValue $true $invalidDaysRejected 'Reliability query days must remain bounded'

Write-Host 'Health tests passed (provider scope, effective policy, pending restart, retention, bounded events and privacy).'
