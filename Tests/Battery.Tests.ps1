#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\Assessment.ps1')
. (Join-Path $PSScriptRoot '..\Modules\Battery.ps1')

function Assert-BatteryTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$script:mode = 'worn'
function Invoke-PCFixerReadQuery {
    param([scriptblock]$Query)
    $text = $Query.ToString()
    if ($script:mode -eq 'fail') { return [pscustomobject]@{ Available = $false; Items = @() } }
    if ($text -match 'Win32_Battery') {
        if ($script:mode -eq 'none') { return [pscustomobject]@{ Available = $true; Items = @() } }
        if ($script:mode -eq 'dual') { return [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{},[pscustomobject]@{}) } }
        return [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{ EstimatedChargeRemaining = 80; BatteryStatus = 2; DeviceID = 'SECRET-ID' }) }
    }
    if ($script:mode -eq 'dual') {
        $rows = switch -Regex ($text) {
            'BatteryStaticData' { [pscustomobject]@{ InstanceName = 'SECRET-A'; DesignedCapacity = 80000 }; [pscustomobject]@{ InstanceName = 'SECRET-B'; DesignedCapacity = 40000 } }
            'BatteryFullChargedCapacity' { [pscustomobject]@{ InstanceName = 'SECRET-B'; FullChargedCapacity = 38000 }; [pscustomobject]@{ InstanceName = 'SECRET-A'; FullChargedCapacity = 76000 } }
            'BatteryCycleCount' { [pscustomobject]@{ InstanceName = 'SECRET-B'; CycleCount = 60 }; [pscustomobject]@{ InstanceName = 'SECRET-A'; CycleCount = 80 } }
        }
        return [pscustomobject]@{ Available = $true; Items = @($rows) }
    }
    if ($script:mode -eq 'nocap' -and $text -match 'BatteryFullChargedCapacity') { return [pscustomobject]@{ Available = $false; Items = @() } }
    $full = switch ($script:mode) { 'worn' { 30000 } 'mid' { 40000 } default { 49000 } }
    if ($text -match 'BatteryStaticData') { return [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{ InstanceName = 'SECRET-A'; DesignedCapacity = 50000; SerialNumber = 'SECRET-SN' }) } }
    if ($text -match 'BatteryFullChargedCapacity') { return [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{ InstanceName = 'SECRET-A'; FullChargedCapacity = $full }) } }
    [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{ InstanceName = 'SECRET-A'; CycleCount = 321 }) }
}

$r = Get-PCFixerBatteryAssessment
Assert-BatteryTest ($r.SourceState -eq 'Available' -and $r.Batteries[0].WearPercent -eq 40 -and $r.Batteries[0].HealthPercent -eq 60) 'Wear must be computed from designed and full-charge capacity.'
Assert-BatteryTest ($r.Batteries[0].CycleCount -eq 321) 'Cycle count must be reported.'
Assert-BatteryTest (@($r.Findings | Where-Object Severity -eq 'Warning').Count -eq 1) 'Heavy wear must warn.'
Assert-BatteryTest ((ConvertTo-Json -InputObject $r -Depth 6) -notmatch 'SECRET') 'Identifiers must not appear in the report.'

$script:mode = 'mid'
$r = Get-PCFixerBatteryAssessment
Assert-BatteryTest (@($r.Findings | Where-Object Severity -eq 'Info').Count -eq 1 -and @($r.Findings | Where-Object Severity -eq 'Warning').Count -eq 0) 'Moderate wear must be informational.'

$script:mode = 'good'
Assert-BatteryTest (@((Get-PCFixerBatteryAssessment).Findings).Count -eq 0) 'A healthy battery must have no findings.'

$script:mode = 'dual'
$r = Get-PCFixerBatteryAssessment
Assert-BatteryTest (($r.Batteries.WearPercent -join ',') -eq '5,5' -and ($r.Batteries.CycleCount -join ',') -eq '80,60' -and -not $r.Findings.Count) 'Different provider row order must not mix battery measurements.'
Assert-BatteryTest ((ConvertTo-Json -InputObject $r -Depth 6) -notmatch 'SECRET') 'Joined instance keys must stay private.'

$script:mode = 'nocap'
$r = Get-PCFixerBatteryAssessment
Assert-BatteryTest ($null -eq $r.Batteries[0].WearPercent -and @($r.Findings).Count -eq 1) 'Missing capacity must not invent wear.'

$script:mode = 'none'
Assert-BatteryTest ((Get-PCFixerBatteryAssessment).SourceState -eq 'NoBattery') 'Desktops must report NoBattery.'
$script:mode = 'fail'
Assert-BatteryTest ((Get-PCFixerBatteryAssessment).SourceState -eq 'Unavailable') 'Provider failure must be unavailable.'

Write-Host 'Battery tests passed (wear, cycles, thresholds, privacy, desktop and provider failure).'
