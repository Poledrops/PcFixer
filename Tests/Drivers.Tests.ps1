#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. (Join-Path $PSScriptRoot '..\Modules\Assessment.ps1')
. (Join-Path $PSScriptRoot '..\Modules\Drivers.ps1')

function Assert-DriverTest {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$script:available = $true
$now = [datetime]::new(2026, 12, 1, 0, 0, 0, [DateTimeKind]::Utc)
function Invoke-PCFixerReadQuery {
    param([scriptblock]$Query)
    if (-not $script:available) { return [pscustomobject]@{ Available = $false; Items = @() } }
    [pscustomobject]@{ Available = $true; Items = @(
        [pscustomobject]@{ DeviceClass = 'DISPLAY'; DeviceName = 'Eski GPU'; DriverProviderName = 'Vendor'; DriverVersion = '1.0'; DriverDate = [datetime]::new(2020, 1, 1); IsSigned = $true; DeviceID = 'PCI\SECRET' }
        [pscustomobject]@{ DeviceClass = 'NET'; DeviceName = 'Imzasiz Ag'; DriverProviderName = 'Vendor'; DriverVersion = '2.0'; DriverDate = [datetime]::new(2026, 6, 1); IsSigned = $false }
        [pscustomobject]@{ DeviceClass = 'MEDIA'; DeviceName = 'Yeni Ses'; DriverProviderName = 'Vendor'; DriverVersion = '3.0'; DriverDate = [datetime]::new(2026, 11, 1); IsSigned = $true }
        [pscustomobject]@{ DeviceClass = 'NET'; DeviceName = 'Yerlesik Ag'; DriverProviderName = 'Microsoft'; DriverVersion = '10.0'; DriverDate = [datetime]::new(2006, 6, 21); IsSigned = $true }
        [pscustomobject]@{ DeviceClass = 'KEYBOARD'; DeviceName = 'Klavye'; DriverProviderName = 'Microsoft'; DriverVersion = '10.0'; DriverDate = [datetime]::new(2010, 1, 1); IsSigned = $true }
        [pscustomobject]@{ DeviceClass = 'NET'; DeviceName = $null; DriverProviderName = 'x'; DriverVersion = '1'; DriverDate = $null; IsSigned = $null }
    ) }
}

$report = Get-PCFixerDriverAssessment -Now $now
Assert-DriverTest ($report.SourceState -eq 'Available') 'Source should be available.'
Assert-DriverTest (@($report.Drivers).Count -eq 4) 'Only selected classes with a device name belong in the report.'
Assert-DriverTest (@($report.Drivers | Where-Object Class -eq 'KEYBOARD').Count -eq 0) 'Unselected classes must be excluded.'
$old = @($report.Drivers | Where-Object Device -eq 'Eski GPU')[0]
Assert-DriverTest ($old.AgeDays -eq 2526 -and $old.Date -eq '2020-01-01') 'Driver age must be computed from the driver date.'
Assert-DriverTest (@($report.Findings | Where-Object { $_.Device -eq 'Eski GPU' -and $_.Severity -eq 'Info' }).Count -eq 1) 'Old drivers must produce an informational finding.'
Assert-DriverTest (@($report.Findings | Where-Object { $_.Device -eq 'Imzasiz Ag' -and $_.Severity -eq 'Warning' }).Count -eq 1) 'Unsigned drivers must produce a warning.'
Assert-DriverTest (@($report.Findings | Where-Object Device -eq 'Yeni Ses').Count -eq 0) 'Recent signed drivers must not produce findings.'
Assert-DriverTest (@($report.Findings | Where-Object Device -eq 'Yerlesik Ag').Count -eq 0) 'Inbox Microsoft drivers must not be flagged for age.'
Assert-DriverTest ((ConvertTo-Json -InputObject $report -Depth 6) -notmatch 'SECRET') 'Device identifiers must not appear in the report.'

$script:available = $false
$missing = Get-PCFixerDriverAssessment -Now $now
Assert-DriverTest ($missing.SourceState -eq 'Unavailable' -and @($missing.Drivers).Count -eq 0) 'Provider failure must be reported as unavailable.'

Write-Host 'Driver tests passed (class filter, age, unsigned detection, privacy and provider failure).'
