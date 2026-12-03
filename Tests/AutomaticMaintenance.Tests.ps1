#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\AutomaticMaintenance.ps1')
. (Join-Path $PSScriptRoot '..\Modules\Maintenance.ps1')

function Assert-MaintenanceTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$script:adminSession = $false
$script:restartAtAudit = 'NotReported'
$script:restartAtApply = 'NotReported'
$script:cancelAfterProfile = $false
$script:cancelDuringIntegrity = $false
$script:diskExitCode = 0
$script:sfcOutput = 'Windows Resource Protection did not find any integrity violations.'
$script:displayState = 'AtHighestTestedRate'
$script:cancelDisplay = $false
$script:warningDisk = $false
$script:timeoutIntegrity = $false
$script:lateTimeout = ''
$script:events = [Collections.Generic.List[string]]::new()

function Write-PCFixerProgress { param($Percent, $Stage) }
function Get-PCFixerCompatibility {
    [pscustomobject]@{ IsSupported = $true; IsNativeProcess = $true; IsAdministrator = $script:adminSession; SystemDrive = 'C:' }
}
function Get-PCFixerProfile {
    param([switch]$ProbeGateway)
    $script:events.Add('Profile')
    [pscustomobject]@{
        Disk = [pscustomobject]@{ Volumes = @(
            [pscustomobject]@{ DriveLetter = 'C'; CanAnalyze = (-not $script:warningDisk); DriveType='Fixed'; FileSystem='NTFS'; Reason = 'Warning disk' }
            if ($script:lateTimeout -eq 'Disk:D') {
                [pscustomobject]@{ DriveLetter = 'D'; CanAnalyze = $true; DriveType = 'Fixed'; FileSystem = 'NTFS' }
                [pscustomobject]@{ DriveLetter = 'E'; CanAnalyze = $true; DriveType = 'Fixed'; FileSystem = 'NTFS' }
            }
            [pscustomobject]@{ DriveLetter = 'X'; CanAnalyze = $false; DriveType='Removable'; FileSystem='NTFS'; Reason = 'Removable disk' }
        ) }
        Recommendations = @()
    }
}
function Get-PCFixerHealthAudit {
    param($Days)
    $script:events.Add('Health')
    [pscustomobject]@{ WindowsUpdate = [pscustomobject]@{ State = $script:restartAtAudit }; Findings = @() }
}
function Get-PCFixerStorageHealth {
    [pscustomobject]@{
        PhysicalDisks = [pscustomobject]@{ InventoryState = 'Available' }
        BitLocker = [pscustomobject]@{ SourceState = 'Available' }
        SystemRestore = [pscustomobject]@{ SourceState = 'Available' }
    }
}
function Get-PCFixerDriverAssessment {
    [pscustomobject]@{ SourceState = 'Available'; Drivers = @(1, 2); Findings = @([pscustomobject]@{ Severity = 'Info'; Device = 'GPU' }) }
}
function Get-PCFixerBatteryAssessment {
    [pscustomobject]@{ SourceState = 'NoBattery'; Batteries = @(); Findings = @() }
}
function Restore-PCFixerInterruptedSession { $script:events.Add('Recover') }
function Get-PCFixerSystemPerformance {
    param($Samples, $IntervalSeconds)
    [pscustomobject]@{ Samples = @(1..$Samples); UnavailableCounters = @() }
}
function Get-PCFixerGamingAudit {
    param($Compatibility, $Profile, $Performance, $EventDays)
    [pscustomobject]@{ Summary = @(); Events = @(); DisplayRefresh = @(Get-PCFixerDisplayRefresh) }
}
function Get-PCFixerDisplayRefresh {
    [pscustomobject]@{ Primary = $true; State = $script:displayState; ActiveHz = 60; MaxTestedHz = 120 }
}
function Invoke-PCFixerDisplayRefresh {
    param([scriptblock]$OnStop)
    $script:events.Add('DisplayTrial')
    if ($script:cancelDisplay) {
        $null = & $OnStop
        return [pscustomobject]@{ State = 'RolledBack'; Detail = 'Restored' }
    }
    $script:displayState = 'AtHighestTestedRate'
    [pscustomobject]@{ State = 'Kept'; Detail = 'Saved' }
}
function Invoke-PCFixerSystemCheck {
    param([string]$Check, [string]$DriveLetter, [scriptblock]$StopRequested, [switch]$QuietProgress)
    $stage = '{0}:{1}' -f $Check, $DriveLetter
    $script:events.Add($stage)
    if ($stage -eq $script:lateTimeout) {
        [pscustomobject]@{ State = 'TimedOut'; Volume = ($DriveLetter + ':') }
        return
    }
    if ($Check -eq 'Integrity' -and $script:cancelDuringIntegrity) { $null = & $StopRequested; return }
    switch ($Check) {
        'Integrity' {
            if ($script:timeoutIntegrity) { [pscustomobject]@{ Tool = 'dism.exe'; State = 'TimedOut' }; return }
            Get-PCFixerNativeCheckResult dism.exe '/ScanHealth' 'DISM' 0 'No component store corruption detected.'
            Get-PCFixerNativeCheckResult sfc.exe '/verifyonly' 'SFC' 0 $script:sfcOutput
        }
        'ComponentStore' { Get-PCFixerNativeCheckResult dism.exe '/AnalyzeComponentStore' 'DISM deposu' 0 'Component Store Cleanup Recommended : No' }
        'Disk' { Get-PCFixerNativeCheckResult chkdsk.exe "${DriveLetter}:" 'CHKDSK' $script:diskExitCode }
        'DiskOptimization' { Get-PCFixerNativeCheckResult defrag.exe "${DriveLetter}: /A" 'Defrag' 0 }
    }
}
function Get-PCFixerCleanupPreview {
    $script:events.Add('Preview')
    [pscustomobject]@{ Available = $true; Count = 1; Candidates = @([pscustomobject]@{ Name = 'CbsPersist_20250101000000.log' }) }
}
function Get-PCFixerPendingRestart {
    [pscustomobject]@{ State = $script:restartAtApply }
}
function Invoke-PCFixerProtectedLogCleanup {
    param([object[]]$Candidates, [scriptblock]$Preflight)
    $script:events.Add('Preflight')
    & $Preflight
    if ($Candidates.Count -ne 1) { throw 'Unexpected log count.' }
    $script:events.Add('Apply')
    [pscustomobject]@{ Id = 'fixture' }
}

$normal = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest (-not $normal.Failed -and ($script:events -join ',') -eq 'Profile,Health,Preview') 'Standard sessions must only read and preview.'
Assert-MaintenanceTest (@($normal.Results | Where-Object Durum -eq 'Önizleme').Count -eq 1) 'Standard session should report the cleanup candidate.'
Assert-MaintenanceTest ($null -ne $normal.Context.Gaming) 'Main maintenance must include the gaming audit.'

$script:adminSession = $true
$script:events.Clear()
$admin = Invoke-PCFixerAutomaticMaintenance
$expectedOrder = 'Profile,Health,Recover,Integrity:,ComponentStore:,Disk:C,DiskOptimization:C,Preview,Preflight,Apply'
Assert-MaintenanceTest (-not $admin.Failed -and (($script:events -join ',') -ceq $expectedOrder)) 'Administrator flow must check first, then apply once and avoid ineligible drives.'
Assert-MaintenanceTest ($admin.NativeChecks.Count -eq 6 -and @($admin.NativeChecks | Where-Object { $_.Tool -eq 'chkdsk.exe' -and $_.Volume -eq 'C:' -and $_.State -eq 'Clear' }).Count -eq 1) 'Maintenance must retain every native result with the correct scope.'
$script:warningDisk = $true
$script:events.Clear()
$diagnosed = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest ($script:events -contains 'Disk:C' -and $script:events -notcontains 'DiskOptimization:C' -and $script:events -notcontains 'Apply') 'Fixed NTFS volumes with warnings must get a read-only CHKDSK while optimization and protected writes remain blocked.'
$script:warningDisk = $false
$script:timeoutIntegrity = $true
$script:events.Clear()
$expired = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest ($expired.Failed -and $script:events -notcontains 'ComponentStore:' -and $script:events -notcontains 'Disk:C' -and $script:events -notcontains 'Apply') 'A timed-out native check must prevent further native scans and protected writes.'
$script:timeoutIntegrity = $false
function Invoke-PCFixerPowerTrial { param($Manifest, $OnStop) $script:events.Add('PowerTrial'); [pscustomobject]@{ Id='fixture-power' } }
$script:events.Clear()
$power = Invoke-PCFixerAutomaticMaintenance -PowerTrialManifest 'fixture.json'
Assert-MaintenanceTest (-not $power.Failed -and $script:events -contains 'PowerTrial' -and $script:events -notcontains 'Apply') 'Explicit power trial must get priority over CBS compression for the restore point.'
foreach ($timeout in @('Disk:D', 'DiskOptimization:C')) {
    $script:lateTimeout = $timeout
    foreach ($manifest in @('', 'fixture.json')) {
        $script:events.Clear()
        $expired = Invoke-PCFixerAutomaticMaintenance -PowerTrialManifest $manifest
        Assert-MaintenanceTest ($expired.Failed -and $script:events -contains 'Disk:C' -and $script:events -contains $timeout -and
            $script:events -notcontains 'Disk:E' -and $script:events -notcontains 'Preview' -and
            $script:events -notcontains 'Apply' -and $script:events -notcontains 'PowerTrial') 'A timeout after the system disk passed must block subsequent scans and both maintenance write paths.'
    }
}
$script:lateTimeout = ''
$repairable = Get-PCFixerNativeCheckResult dism.exe '/CheckHealth' 'DISM' 0 'The component store is repairable.'
Assert-MaintenanceTest ($repairable.State -eq 'Finding' -and $repairable.NextStep) 'DISM may report corruption with a zero exit code.'
$turkish = Get-PCFixerNativeCheckResult sfc.exe '/verifyonly' 'SFC' 0 'Windows Kaynak Koruması herhangi bir bütünlük ihlali bulmadı.'
Assert-MaintenanceTest ($turkish.State -eq 'Clear') 'Turkish SFC output should be recognized.'
$script:sfcOutput = 'Verification 100% complete.'
$script:events.Clear()
$unknownSfc = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest (-not $unknownSfc.Failed -and $unknownSfc.NativeChecks[1].State -eq 'Unknown' -and $script:events -notcontains 'Apply') 'An unrecognized SFC result must be recorded and must block cleanup.'
$script:sfcOutput = 'Windows Resource Protection found integrity violations.'
$script:events.Clear()
$corruptSfc = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest ($corruptSfc.NativeChecks[1].State -eq 'Finding' -and $script:events -notcontains 'Apply') 'An SFC corruption finding must block cleanup.'
$script:sfcOutput = 'Windows Resource Protection did not find any integrity violations.'

foreach ($status in @('Required','Unknown')) {
    $script:events.Clear()
    $script:restartAtAudit = $status
    $paused = Invoke-PCFixerAutomaticMaintenance
    Assert-MaintenanceTest (-not $paused.Failed -and $script:events -notcontains 'Preflight') 'Incomplete update status must block automatic cleanup.'
}
$script:restartAtAudit = 'NotReported'
$script:restartAtApply = 'Required'
$script:events.Clear()
$late = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest ($late.Failed -and $script:events -contains 'Preflight' -and $script:events -notcontains 'Apply') 'Update status must be rechecked at the protected write boundary.'
$script:restartAtApply = 'NotReported'
$script:diskExitCode = 3
$script:events.Clear()
$badDisk = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest ($badDisk.Failed -and $script:events -notcontains 'Preflight' -and $script:events -notcontains 'DiskOptimization:C') 'Failed disk checks must block maintenance on that volume.'
$script:diskExitCode = 1
$script:events.Clear()
$diskFinding = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest (-not $diskFinding.Failed -and ($diskFinding.NativeChecks | Where-Object Tool -eq 'chkdsk.exe').State -eq 'Finding' -and $script:events -notcontains 'Apply' -and $script:events -notcontains 'DiskOptimization:C') 'A disk finding must be reported and block dependent actions.'
$script:diskExitCode = 0

$script:events.Clear()
$cancelled = Invoke-PCFixerAutomaticMaintenance -StopRequested { $script:events -contains 'Profile' }
Assert-MaintenanceTest ($cancelled.Cancelled -and ($script:events -join ',') -eq 'Profile') 'Cancellation must not begin the next stage.'
$script:events.Clear()
$script:cancelDuringIntegrity = $true
$cancelledDuringScan = Invoke-PCFixerAutomaticMaintenance -StopRequested { $script:events -contains 'Integrity:' }
Assert-MaintenanceTest ($cancelledDuringScan.Cancelled -and $script:events -notcontains 'ComponentStore:' -and $script:events -notcontains 'Apply') 'Cancellation during a native stage must stop later work.'

$script:adminSession = $false
$script:displayState = 'UpgradeAvailable'
$script:events.Clear()
$null = Invoke-PCFixerAutomaticMaintenance
Assert-MaintenanceTest ($script:events -notcontains 'DisplayTrial') 'Unattended maintenance must only report an eligible refresh rate.'
$appliedDisplay = Invoke-PCFixerAutomaticMaintenance -TryDisplayRefresh
Assert-MaintenanceTest ($script:events -contains 'DisplayTrial' -and $appliedDisplay.Context.Gaming.DisplayRefresh[0].State -eq 'AtHighestTestedRate') 'The interactive entry must run the display trial and refresh its report.'
$script:displayState = 'UpgradeAvailable'
$script:cancelDisplay = $true
$script:events.Clear()
$stoppedDisplay = Invoke-PCFixerAutomaticMaintenance -TryDisplayRefresh
Assert-MaintenanceTest ($stoppedDisplay.Cancelled -and $script:events -notcontains 'Preview') 'Zero during the refresh-rate trial must stop later maintenance after recovery.'

Write-Host 'Automatic maintenance tests passed (permissions, safe sequence, write preflight, disk failures and cancellation).'
