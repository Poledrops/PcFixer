$script:PCFixerBatteryWearWarning = 30
$script:PCFixerBatteryWearInfo = 15

# Read-only. Serial numbers, device names and instance identifiers are not collected.
function Get-PCFixerBatteryAssessment {
    $battery = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_Battery -Property EstimatedChargeRemaining,BatteryStatus -OperationTimeoutSec 10 -ErrorAction Stop }
    if (-not $battery.Available) { return [pscustomobject]@{ SourceState = 'Unavailable'; Batteries = @(); Findings = @() } }
    if (@($battery.Items).Count -eq 0) { return [pscustomobject]@{ SourceState = 'NoBattery'; Batteries = @(); Findings = @() } }

    $design = Invoke-PCFixerReadQuery { Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -Property DesignedCapacity -OperationTimeoutSec 10 -ErrorAction Stop }
    $full = Invoke-PCFixerReadQuery { Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -Property FullChargedCapacity -OperationTimeoutSec 10 -ErrorAction Stop }
    $cycles = Invoke-PCFixerReadQuery { Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount -Property CycleCount -OperationTimeoutSec 10 -ErrorAction Stop }

    $designed = if ($design.Available -and @($design.Items).Count) { [double]@($design.Items)[0].DesignedCapacity } else { $null }
    $fullCharge = if ($full.Available -and @($full.Items).Count) { [double]@($full.Items)[0].FullChargedCapacity } else { $null }
    $cycleCount = if ($cycles.Available -and @($cycles.Items).Count) { [int]@($cycles.Items)[0].CycleCount } else { $null }
    $wear = $null
    $health = $null
    if ($designed -and $designed -gt 0 -and $fullCharge -and $fullCharge -gt 0) {
        $health = [Math]::Round([Math]::Min(100.0, 100.0 * $fullCharge / $designed), 1)
        $wear = [Math]::Round(100.0 - $health, 1)
    }
    $first = @($battery.Items)[0]
    $record = [pscustomobject]@{
        Count = @($battery.Items).Count
        ChargePercent = $first.EstimatedChargeRemaining
        DesignedCapacityMWh = $designed
        FullChargeCapacityMWh = $fullCharge
        HealthPercent = $health
        WearPercent = $wear
        CycleCount = $cycleCount
    }

    $findings = @()
    if ($null -eq $wear) {
        $findings += [pscustomobject]@{ Severity = 'Info'; Finding = 'Pil kapasitesi okunamadı. Aşınma hesaplanamıyor.' }
    }
    elseif ($wear -ge $script:PCFixerBatteryWearWarning) {
        $findings += [pscustomobject]@{ Severity = 'Warning'; Finding = ('Pil kapasitesi tasarım değerinin %{0} altında. Değişim düşünülebilir.' -f $wear) }
    }
    elseif ($wear -ge $script:PCFixerBatteryWearInfo) {
        $findings += [pscustomobject]@{ Severity = 'Info'; Finding = ('Pil kapasitesi tasarım değerinin %{0} altında. Normal yaşlanma aralığında.' -f $wear) }
    }

    [pscustomobject]@{
        SourceState = 'Available'
        Batteries = @($record)
        Findings = $findings
    }
}
