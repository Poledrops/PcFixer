$script:PCFixerBatteryWearWarning = 30
$script:PCFixerBatteryWearInfo = 15

# Instance names are used only to join provider rows in memory.
function Get-PCFixerBatteryAssessment {
    $battery = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_Battery -Property EstimatedChargeRemaining,BatteryStatus -OperationTimeoutSec 10 -ErrorAction Stop }
    if (-not $battery.Available) { return [pscustomobject]@{ SourceState = 'Unavailable'; Batteries = @(); Findings = @() } }
    if (@($battery.Items).Count -eq 0) { return [pscustomobject]@{ SourceState = 'NoBattery'; Batteries = @(); Findings = @() } }

    $design = Invoke-PCFixerReadQuery { Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -Property InstanceName,DesignedCapacity -OperationTimeoutSec 10 -ErrorAction Stop }
    $full = Invoke-PCFixerReadQuery { Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -Property InstanceName,FullChargedCapacity -OperationTimeoutSec 10 -ErrorAction Stop }
    $cycles = Invoke-PCFixerReadQuery { Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount -Property InstanceName,CycleCount -OperationTimeoutSec 10 -ErrorAction Stop }

    $groups = @{}
    foreach ($source in @(
        @{ Query = $design; Field = 'DesignedCapacity'; Name = 'DesignedCapacityMWh' }
        @{ Query = $full; Field = 'FullChargedCapacity'; Name = 'FullChargeCapacityMWh' }
        @{ Query = $cycles; Field = 'CycleCount'; Name = 'CycleCount' }
    )) {
        if (-not $source.Query.Available) { continue }
        $rows = @($source.Query.Items | Where-Object { $_.PSObject.Properties['InstanceName'] -and $_.InstanceName })
        foreach ($group in ($rows | Group-Object InstanceName)) {
            if (-not $groups.ContainsKey($group.Name)) { $groups[$group.Name] = @{} }
            if ($group.Count -eq 1) { $groups[$group.Name][$source.Name] = $group.Group[0].($source.Field) }
        }
    }
    $count = [Math]::Max(@($battery.Items).Count, $groups.Count)
    $keys = @($groups.Keys | Sort-Object)
    $records = @(for ($index = 0; $index -lt $count; $index++) {
        $values = if ($index -lt $keys.Count) { $groups[$keys[$index]] } else { @{} }
        $designed = $values['DesignedCapacityMWh']
        $fullCharge = $values['FullChargeCapacityMWh']
        $health = if ($designed -gt 0 -and $fullCharge -gt 0) { [Math]::Round([Math]::Min(100.0, 100.0 * $fullCharge / $designed), 1) }
        [pscustomobject]@{
            Count = $count
            ChargePercent = $(if ($count -eq 1) { @($battery.Items)[0].EstimatedChargeRemaining })
            DesignedCapacityMWh = $designed
            FullChargeCapacityMWh = $fullCharge
            HealthPercent = $health
            WearPercent = $(if ($null -ne $health) { [Math]::Round(100.0 - $health, 1) })
            CycleCount = $values['CycleCount']
        }
    })
    $findings = @(for ($index = 0; $index -lt $records.Count; $index++) {
        $wear = $records[$index].WearPercent
        $severity = 'Info'
        $finding = if ($null -eq $wear) { 'Pil kapasitesi aynı aygıt için doğrulanamadı. Aşınma hesaplanamıyor.' }
            elseif ($wear -ge $script:PCFixerBatteryWearWarning) {
                $severity = 'Warning'
                'Pil kapasitesi tasarım değerinin %{0} altında. Değişim düşünülebilir.' -f $wear
            }
            elseif ($wear -ge $script:PCFixerBatteryWearInfo) { 'Pil kapasitesi tasarım değerinin %{0} altında.' -f $wear }
        if ($finding) { [pscustomobject]@{ Battery = $index + 1; Severity = $severity; Finding = $finding } }
    })

    [pscustomobject]@{
        SourceState = 'Available'
        Batteries = $records
        Findings = $findings
    }
}
