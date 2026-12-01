function Get-PCFixerStorageHealthField {
    param([AllowNull()]$InputObject, [string]$Name)

    if ($null -ne $InputObject -and $InputObject.PSObject.Properties[$Name]) {
        $InputObject.PSObject.Properties[$Name].Value
    }
}

function ConvertTo-PCFixerStorageUnsigned {
    param([AllowNull()]$Value)

    $parsed = [uint64]0
    if ($null -ne $Value -and [uint64]::TryParse([string]$Value, [Globalization.NumberStyles]::None,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
        $parsed
    }
}

function Get-PCFixerStorageReliability {
    [CmdletBinding()]
    param([ValidateRange(1, 64)][int]$MaximumDevices = 32)

    $counterFields = @{
        TemperatureC = 'Temperature'
        TemperatureLimitC = 'TemperatureMax'
        WearPercent = 'Wear'
        PowerOnHours = 'PowerOnHours'
        ReadErrorsTotal = 'ReadErrorsTotal'
        ReadErrorsCorrected = 'ReadErrorsCorrected'
        ReadErrorsUncorrected = 'ReadErrorsUncorrected'
        WriteErrorsTotal = 'WriteErrorsTotal'
        WriteErrorsCorrected = 'WriteErrorsCorrected'
        WriteErrorsUncorrected = 'WriteErrorsUncorrected'
        ReadLatencyMaxMs = 'ReadLatencyMax'
        WriteLatencyMaxMs = 'WriteLatencyMax'
        FlushLatencyMaxMs = 'FlushLatencyMax'
        StartStopCycleCount = 'StartStopCycleCount'
        StartStopCycleCountMax = 'StartStopCycleCountMax'
        LoadUnloadCycleCount = 'LoadUnloadCycleCount'
        LoadUnloadCycleCountMax = 'LoadUnloadCycleCountMax'
    }

    $inventory = @()
    $inventoryState = 'Unavailable'
    try {
        $inventory = @(Get-PhysicalDisk -ErrorAction Stop -WarningAction SilentlyContinue |
                Select-Object -First ($MaximumDevices + 1))
        $inventoryState = if ($inventory.Count -eq 0) { 'NoDevicesReported' } else { 'Available' }
    }
    catch { }

    $modelFields = @($counterFields.Keys | Sort-Object)
    $limitReached = $inventory.Count -gt $MaximumDevices
    $ordinal = 0
    $devices = @(foreach ($disk in ($inventory | Select-Object -First $MaximumDevices)) {
        $ordinal++
        $model = [string](Get-PCFixerStorageHealthField $disk 'Model')
        $model = [regex]::Replace($model, '[\p{Cc}\p{Cf}]', '').Trim()
        if (-not $model -or $model.Length -gt 128 -or $model -match '[/\\]|[A-Za-z]:') { $model = $null }

        $deviceIndex = ConvertTo-PCFixerStorageUnsigned (Get-PCFixerStorageHealthField $disk 'DeviceId')
        $reportedHealth = switch ([string](Get-PCFixerStorageHealthField $disk 'HealthStatus')) {
            { $_ -in @('0','Healthy') } { 'Healthy' }
            { $_ -in @('1','Warning') } { 'Warning' }
            { $_ -in @('2','Unhealthy') } { 'Unhealthy' }
            default { 'Unknown' }
        }

        $source = $null
        try {
            $observed = @(Get-StorageReliabilityCounter -PhysicalDisk $disk -ErrorAction Stop -WarningAction SilentlyContinue)
            if ($observed.Count -eq 1) { $source = $observed[0] }
        }
        catch { }

        $counters = [ordered]@{}
        foreach ($field in $modelFields) {
            $counters[$field] = ConvertTo-PCFixerStorageUnsigned (Get-PCFixerStorageHealthField $source $counterFields[$field])
        }
        $missing = @($modelFields | Where-Object { $null -eq $counters[$_] })
        $counterState = if ($missing.Count -eq $modelFields.Count) { 'Unavailable' }
            elseif ($missing.Count -gt 0) { 'Partial' }
            else { 'Available' }
        $observations = @(
            if ($reportedHealth -in @('Warning','Unhealthy')) { 'ProviderHealthWarning' }
            if ($counters['ReadErrorsUncorrected'] -gt 0 -or $counters['WriteErrorsUncorrected'] -gt 0) {
                'UncorrectedErrorsReported'
            }
            if ($counters['WearPercent'] -ge 100) { 'EstimatedWearLimitReached' }
            if ($counters['TemperatureLimitC'] -gt 0 -and $null -ne $counters['TemperatureC'] -and
                $counters['TemperatureC'] -ge $counters['TemperatureLimitC']) { 'AtOrAboveReportedTemperatureLimit' }
            if ($counters['ReadLatencyMaxMs'] -gt 10000 -or $counters['WriteLatencyMaxMs'] -gt 10000 -or
                $counters['FlushLatencyMaxMs'] -gt 10000) { 'HistoricalMaxLatencyOver10Seconds' }
        )

        [pscustomobject]@{
            Entry = $ordinal
            StorageDeviceIndex = $deviceIndex
            Model = $model
            ReportedHealth = $reportedHealth
            CounterState = $counterState
            Counters = [pscustomobject]$counters
            MissingCounters = $missing
            Observations = $observations
        }
    })
    [pscustomobject]@{ InventoryState = $inventoryState; DeviceLimitReached = $limitReached; Devices = $devices }
}

function Get-PCFixerBitLockerMethodResult {
    param($Volume, [ValidateSet('GetProtectionStatus','GetConversionStatus')][string]$Method)

    $arguments = @{
        InputObject = $Volume; MethodName = $Method; OperationTimeoutSec = 5
        ErrorAction = 'Stop'; WarningAction = 'SilentlyContinue'
    }
    if ($Method -eq 'GetConversionStatus') { $arguments.Arguments = @{ PrecisionFactor = [uint32]0 } }
    try {
        $result = Invoke-CimMethod @arguments
        $code = ConvertTo-PCFixerStorageUnsigned (Get-PCFixerStorageHealthField $result 'ReturnValue')
        if ($null -ne $code -and $code -eq 0) { $result }
    }
    catch { }
}

function Get-PCFixerBitLockerStatus {
    $query = @{
        Namespace = 'root\CIMV2\Security\MicrosoftVolumeEncryption'; ClassName = 'Win32_EncryptableVolume'
        Property = @('DriveLetter', 'DeviceID'); Filter = 'DriveLetter IS NOT NULL'; OperationTimeoutSec = 5
        ErrorAction = 'Stop'; WarningAction = 'SilentlyContinue'
    }
    try {
        $volumes = @(Get-CimInstance @query)
    }
    catch { return [pscustomobject]@{ SourceState = 'Unavailable'; Volumes = @() } }

    $groups = @($volumes | Where-Object { [string](Get-PCFixerStorageHealthField $_ 'DriveLetter') -match '\A[A-Z]:\z' } |
            Group-Object DriveLetter | Sort-Object Name)
    $rows = @(foreach ($group in $groups) {
        $protection = 'Unknown'
        $conversion = 'Unknown'
        $percentage = $null
        if ($group.Count -eq 1) {
            $volume = $group.Group[0]
            $protectionResult = Get-PCFixerBitLockerMethodResult -Volume $volume -Method GetProtectionStatus
            $conversionResult = Get-PCFixerBitLockerMethodResult -Volume $volume -Method GetConversionStatus
            $protection = switch ([string](Get-PCFixerStorageHealthField $protectionResult 'ProtectionStatus')) {
                '0' { 'Off' }
                '1' { 'On' }
                default { 'Unknown' }
            }
            $conversion = switch ([string](Get-PCFixerStorageHealthField $conversionResult 'ConversionStatus')) {
                '0' { 'FullyDecrypted' }
                '1' { 'FullyEncrypted' }
                '2' { 'EncryptionInProgress' }
                '3' { 'DecryptionInProgress' }
                '4' { 'EncryptionPaused' }
                '5' { 'DecryptionPaused' }
                default { 'Unknown' }
            }
            $providerPercentage = ConvertTo-PCFixerStorageUnsigned (Get-PCFixerStorageHealthField $conversionResult 'EncryptionPercentage')
            if ($null -ne $providerPercentage -and $providerPercentage -le 100 -and $conversion -ne 'Unknown') {
                $percentage = $providerPercentage
            }
        }
        [pscustomobject]@{
            DriveLetter = $group.Name.ToUpperInvariant()
            Protection = $protection
            Conversion = $conversion
            EncryptionPercent = $percentage
        }
    })
    $state = if ($rows.Count -eq 0) { 'NoVolumesReported' }
        elseif (@($rows | Where-Object { $_.Protection -eq 'Unknown' -or $_.Conversion -eq 'Unknown' }).Count -gt 0) { 'Partial' }
        else { 'Available' }
    [pscustomobject]@{ SourceState = $state; Volumes = $rows }
}

function Get-PCFixerRestoreReadiness {
    $query = @{
        Namespace = 'root\default'; ClassName = 'SystemRestore'; Property = 'CreationTime'; OperationTimeoutSec = 5
        ErrorAction = 'Stop'; WarningAction = 'SilentlyContinue'
    }
    try {
        $points = @(Get-CimInstance @query)
    }
    catch {
        return [pscustomobject]@{ SourceState = 'Unavailable'; RestorePointCount = $null; LatestRestorePointUtc = $null }
    }

    $latest = $null
    $undated = 0
    foreach ($point in $points) {
        $created = Get-PCFixerStorageHealthField $point 'CreationTime'
        try {
            if ($created -is [datetimeoffset]) { $when = $created.UtcDateTime }
            elseif ($created -is [datetime]) { $when = $created.ToUniversalTime() }
            else { $when = [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$created).ToUniversalTime() }
            if ($null -eq $latest -or $when -gt $latest) { $latest = $when }
        }
        catch { $undated++ }
    }
    [pscustomobject]@{
        SourceState = $(if ($undated -gt 0) { 'Partial' } else { 'Available' })
        RestorePointCount = $points.Count
        LatestRestorePointUtc = $(if ($null -ne $latest) { $latest.ToString('o') } else { $null })
    }
}

function Get-PCFixerStorageHealth {
    [CmdletBinding()]
    param()

    [pscustomobject]@{
        PhysicalDisks = Get-PCFixerStorageReliability
        BitLocker = Get-PCFixerBitLockerStatus
        SystemRestore = Get-PCFixerRestoreReadiness
    }
}
