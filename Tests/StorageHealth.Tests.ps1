#requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot '..\Modules\StorageHealth.ps1')

function Assert-StorageHealthValue {
    param($Expected, $Actual, [string]$Context)
    if ($Expected -cne $Actual) { throw "$Context. Expected [$Expected], received [$Actual]." }
}

$script:confirmProviderScope = [Collections.Generic.List[string]]::new()
$script:inventoryDenied = $false
$script:bitLockerDenied = $false
$script:restoreDenied = $false
$script:restorePoints = @(
    [pscustomobject]@{ CreationTime = '20260101112233.000000+000'; Description = 'PRIVATE-RESTORE-DESCRIPTION' }
    [pscustomobject]@{ CreationTime = [DateTimeOffset]'2026-04-14T17:30:00+03:00' }
    [pscustomobject]@{ CreationTime = 'invalid' }
)
$script:devices = @(
    [pscustomobject]@{ DeviceId = '0'; Model = ('Test' + [char]27 + ' SSD'); HealthStatus = [uint16]1; SerialNumber = 'PRIVATE-DISK-SERIAL' }
    [pscustomobject]@{ DeviceId = 'PRIVATE-PROVIDER-ID'; Model = 'C:\PRIVATE-PATH'; HealthStatus = 'Healthy' }
)

function Get-PhysicalDisk {
    [CmdletBinding()]
    param()
    if ($script:inventoryDenied) { throw 'PRIVATE-ERROR' }
    $script:devices
}

function Get-StorageReliabilityCounter {
    [CmdletBinding()]
    param([object]$PhysicalDisk)
    $script:confirmProviderScope.Add("Counter:$($PhysicalDisk.DeviceId)")
    if ($PhysicalDisk.DeviceId -ne '0') { throw 'PRIVATE-ERROR' }
    [pscustomobject]@{
        Temperature = [uint16]65; TemperatureMax = [uint16]65; Wear = [byte]100
        PowerOnHours = $null; ReadErrorsUncorrected = [uint64]1; WriteErrorsUncorrected = [uint64]0
        ReadLatencyMax = [uint64]10001; WriteLatencyMax = [uint64]10000; FlushLatencyMax = 'NaN'
        ReadErrorsTotal = [uint64]::MaxValue; WriteErrorsCorrected = -1
        UniqueId = 'PRIVATE-COUNTER-ID'
    }
}

function Get-CimInstance {
    [CmdletBinding()]
    param([string]$Namespace, [string]$ClassName, [string[]]$Property, [string]$Filter, [int]$OperationTimeoutSec)
    $script:confirmProviderScope.Add("Cim:$Namespace/$ClassName/$($Property -join ',')/$Filter/$OperationTimeoutSec")
    if ($ClassName -eq 'Win32_EncryptableVolume') {
        if ($script:bitLockerDenied) { throw 'PRIVATE-ERROR' }
        [pscustomobject]@{ DriveLetter = 'c:'; DeviceID = 'PRIVATE-DEVICE-ID-C'; KeyProtector = 'PRIVATE-RECOVERY-KEY' }
        [pscustomobject]@{ DriveLetter = 'D:'; DeviceID = 'PRIVATE-DEVICE-ID-D' }
        [pscustomobject]@{ DriveLetter = 'E:'; DeviceID = 'PRIVATE-DEVICE-ID-E' }
        [pscustomobject]@{ DriveLetter = 'e:'; DeviceID = 'PRIVATE-DEVICE-ID-E2' }
        [pscustomobject]@{ DriveLetter = 'C:\PRIVATE-PATH'; DeviceID = 'PRIVATE-DEVICE-ID-GARBAGE' }
        [pscustomobject]@{ DriveLetter = $null; DeviceID = 'PRIVATE-DEVICE-ID-NO-MOUNT' }
    }
    elseif ($ClassName -eq 'SystemRestore') {
        if ($script:restoreDenied) { throw 'PRIVATE-ERROR' }
        $script:restorePoints
    }
}

function Invoke-CimMethod {
    [CmdletBinding()]
    param([object]$InputObject, [string]$MethodName, [hashtable]$Arguments, [int]$OperationTimeoutSec)
    $precision = if ($Arguments) { [string]$Arguments.PrecisionFactor } else { '' }
    $script:confirmProviderScope.Add("Method:$($InputObject.DriveLetter)/$MethodName/$precision/$OperationTimeoutSec")
    if ($InputObject.DriveLetter -eq 'C:') {
        if ($MethodName -eq 'GetProtectionStatus') { [pscustomobject]@{ ReturnValue = [uint32]0; ProtectionStatus = [uint32]0 } }
        else { [pscustomobject]@{ ReturnValue = [uint32]0; ConversionStatus = [uint32]4; EncryptionPercentage = [uint32]27 } }
    }
    elseif ($MethodName -eq 'GetConversionStatus') {
        [pscustomobject]@{ ReturnValue = [uint32]2150694912; ConversionStatus = [uint32]1; EncryptionPercentage = [uint32]100 }
    }
    else { [pscustomobject]@{ ProtectionStatus = [uint32]1 } }
}

$report = Get-PCFixerStorageHealth
$disk = $report.PhysicalDisks.Devices[0]
Assert-StorageHealthValue 'Available' $report.PhysicalDisks.InventoryState 'Inventory source is tracked'
Assert-StorageHealthValue 2 $report.PhysicalDisks.Devices.Count 'All discovered disks are represented'
Assert-StorageHealthValue 0 $disk.StorageDeviceIndex 'Storage provider index zero is retained'
Assert-StorageHealthValue 'Test SSD' $disk.Model 'Control characters are removed from model'
Assert-StorageHealthValue 'Warning' $disk.ReportedHealth 'Numerical Windows health status is mapped'
Assert-StorageHealthValue 'Partial' $disk.CounterState 'Counter gaps are visible'
Assert-StorageHealthValue 0 $disk.Counters.WriteErrorsUncorrected 'A real counter zero is retained'
Assert-StorageHealthValue $null $disk.Counters.PowerOnHours 'A missing counter stays unknown'
Assert-StorageHealthValue $null $disk.Counters.WriteErrorsCorrected 'Negative counter data is rejected'
Assert-StorageHealthValue $null $disk.Counters.FlushLatencyMaxMs 'Malformed counter data is rejected'
Assert-StorageHealthValue ([uint64]::MaxValue) $disk.Counters.ReadErrorsTotal 'Counter width is preserved'
Assert-StorageHealthValue 5 $disk.Observations.Count 'All documented observations are surfaced'
Assert-StorageHealthValue 'Unavailable' $report.PhysicalDisks.Devices[1].CounterState 'Per-device provider denial is isolated'
Assert-StorageHealthValue $null $report.PhysicalDisks.Devices[1].Model 'Path-shaped model data is hidden'
Assert-StorageHealthValue $null $report.PhysicalDisks.Devices[1].StorageDeviceIndex 'Provider strings cannot become identifiers'

Assert-StorageHealthValue 'Partial' $report.BitLocker.SourceState 'Locked and ambiguous volumes indicate partial coverage'
Assert-StorageHealthValue 3 $report.BitLocker.Volumes.Count 'Only drive-letter volumes are listed and duplicate letters are grouped'
Assert-StorageHealthValue 'C:' $report.BitLocker.Volumes[0].DriveLetter 'Drive letter is normalized'
Assert-StorageHealthValue 'Off' $report.BitLocker.Volumes[0].Protection 'Protected status zero is an explicit state'
Assert-StorageHealthValue 'EncryptionPaused' $report.BitLocker.Volumes[0].Conversion 'Binding uses documented conversion codes'
Assert-StorageHealthValue 27 $report.BitLocker.Volumes[0].EncryptionPercent 'Conversion percentage is passed through'
Assert-StorageHealthValue 'Unknown' $report.BitLocker.Volumes[1].Protection 'Missing success code cannot produce a protection claim'
Assert-StorageHealthValue 'Unknown' $report.BitLocker.Volumes[1].Conversion 'Locked-volume error cannot report encryption'
Assert-StorageHealthValue $null $report.BitLocker.Volumes[1].EncryptionPercent 'Provider failure masks numeric output'
Assert-StorageHealthValue 'Unknown' $report.BitLocker.Volumes[2].Protection 'Ambiguous volumes are not interrogated'
Assert-StorageHealthValue 4 @($script:confirmProviderScope | Where-Object { $_ -match '^Method:' }).Count 'Exactly two read methods are called per unambiguous volume'
Assert-StorageHealthValue 0 @($script:confirmProviderScope | Where-Object {
    $_ -match '^Method:' -and $_ -notmatch '^Method:[A-Z]:/(?:GetConversionStatus/0/5|GetProtectionStatus//5)$'
}).Count 'Method names, arguments and timeout are allowlisted'

Assert-StorageHealthValue 'Partial' $report.SystemRestore.SourceState 'Undated restore point is reflected'
Assert-StorageHealthValue 3 $report.SystemRestore.RestorePointCount 'Accessible restore points are counted'
Assert-StorageHealthValue '2026-04-14T14:30:00.0000000Z' $report.SystemRestore.LatestRestorePointUtc 'Latest valid creation time is UTC'
$serialized = ConvertTo-Json -InputObject $report -Depth 8
if ($serialized -match 'PRIVATE-') { throw 'Provider identifiers, path, recovery material or descriptions escaped allowlist.' }

$limited = Get-PCFixerStorageReliability -MaximumDevices 1
Assert-StorageHealthValue $true $limited.DeviceLimitReached 'Device report limit is disclosed'
Assert-StorageHealthValue 1 $limited.Devices.Count 'Device report limit is enforced'

$script:inventoryDenied = $true
$script:bitLockerDenied = $true
$script:restoreDenied = $true
$report = Get-PCFixerStorageHealth
Assert-StorageHealthValue 'Unavailable' $report.PhysicalDisks.InventoryState 'Denied inventory is distinguished from an empty inventory'
Assert-StorageHealthValue 'Unavailable' $report.BitLocker.SourceState 'Denied encryption provider does not imply protection is off'
Assert-StorageHealthValue $null $report.SystemRestore.RestorePointCount 'Denied restore query does not report zero points'

$script:inventoryDenied = $false
$script:devices = @()
$script:restoreDenied = $false
$script:restorePoints = @()
Assert-StorageHealthValue 'NoDevicesReported' (Get-PCFixerStorageReliability).InventoryState 'Empty desktop provider has explicit reporting state'
Assert-StorageHealthValue 0 (Get-PCFixerRestoreReadiness).RestorePointCount 'Successful empty restore query reports zero points'
Write-Host 'Storage health tests passed.'
