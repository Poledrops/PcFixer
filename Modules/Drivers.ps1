$script:PCFixerDriverClasses = @('DISPLAY','NET','MEDIA','BLUETOOTH','SCSIADAPTER','HDC')
$script:PCFixerDriverStaleDays = 730

function ConvertTo-PCFixerDriverRecord {
    param($Row, [datetime]$Now)

    $date = $null
    if ($Row.DriverDate -is [datetime]) { $date = $Row.DriverDate.Date }
    $age = if ($null -ne $date -and $date -le $Now.Date) { [int]($Now.Date - $date).TotalDays } else { $null }
    [pscustomobject]@{
        Class = Get-PCFixerDisplayText ([string]$Row.DeviceClass)
        Device = Get-PCFixerDisplayText ([string]$Row.DeviceName)
        Provider = Get-PCFixerDisplayText ([string]$Row.DriverProviderName)
        Version = Get-PCFixerDisplayText ([string]$Row.DriverVersion)
        Date = if ($null -ne $date) { $date.ToString('yyyy-MM-dd') } else { $null }
        AgeDays = $age
        IsSigned = if ($null -eq $Row.IsSigned) { $null } else { [bool]$Row.IsSigned }
    }
}

# Read-only. Device instance IDs, hardware IDs, INF names and file paths are not collected.
function Get-PCFixerDriverAssessment {
    param([datetime]$Now = [datetime]::UtcNow)

    $query = Invoke-PCFixerReadQuery {
        Get-CimInstance -ClassName Win32_PnPSignedDriver -Property DeviceClass,DeviceName,DriverProviderName,DriverVersion,DriverDate,IsSigned -OperationTimeoutSec 20 -ErrorAction Stop
    }
    if (-not $query.Available) {
        return [pscustomobject]@{ SourceState = 'Unavailable'; Drivers = @(); Findings = @() }
    }

    $drivers = @($query.Items |
        Where-Object { $_.DeviceName -and $_.DeviceClass -in $script:PCFixerDriverClasses } |
        ForEach-Object { ConvertTo-PCFixerDriverRecord -Row $_ -Now $Now } |
        Sort-Object Class, Device)

    $findings = @(foreach ($driver in $drivers) {
        if ($driver.IsSigned -eq $false) {
            [pscustomobject]@{ Severity = 'Warning'; Class = $driver.Class; Device = $driver.Device
                Finding = 'Sürücü imzasız olarak bildiriliyor.' }
        }
        # Windows' inbox drivers carry a fixed 2006 date and are serviced through Windows Update.
        if ($driver.Provider -ne 'Microsoft' -and $null -ne $driver.AgeDays -and $driver.AgeDays -gt $script:PCFixerDriverStaleDays) {
            [pscustomobject]@{ Severity = 'Info'; Class = $driver.Class; Device = $driver.Device
                Finding = ('Sürücü tarihi {0} gün önce. Yaş tek başına hata değildir. Aygıt üreticisinin güncel sürümünü Windows Update veya üretici sitesinden inceleyin.' -f $driver.AgeDays) }
        }
    })

    [pscustomobject]@{
        SourceState = $(if ($drivers.Count) { 'Available' } else { 'NoMatchingDrivers' })
        Drivers = $drivers
        Findings = $findings
    }
}
