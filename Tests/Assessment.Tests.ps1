[CmdletBinding()]
param([switch]$ModuleAlreadyLoaded)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $ModuleAlreadyLoaded) { . (Join-Path $PSScriptRoot '..\Modules\Assessment.ps1') }

function Assert-AssessmentValue {
    param($Expected, $Actual, [string]$Description)

    if ($Expected -cne $Actual) {
        throw "$Description. Expected [$Expected], received [$Actual]."
    }
}

function New-AssessmentVolume {
    [pscustomobject]@{
        DriveLetter = 'C'; DriveType = 'Fixed'; FileSystem = 'NTFS'; HealthStatus = 'Healthy'
        OperationalStatus = 'OK'; Size = 1TB; SizeRemaining = 300GB; FileSystemLabel = 'PRIVATE LABEL'
    }
}

function New-AssessmentDisk {
    [pscustomobject]@{
        Number = 4; BusType = 'NVMe'; HealthStatus = 'Healthy'; OperationalStatus = 'Online'
        IsClustered = $false; IsOffline = $false; IsReadOnly = $false; Size = 1TB; UniqueId = 'PRIVATE DISK ID'
    }
}

function New-AssessmentPhysicalDisk {
    [pscustomobject]@{
        MediaType = 'SSD'; BusType = 'NVMe'; HealthStatus = 'Healthy'; OperationalStatus = @('OK')
        Size = 1TB; UniqueId = 'PRIVATE DISK ID'; FriendlyName = 'Test drive'; FirmwareVersion = '1.0'; SerialNumber = 'PRIVATE SERIAL'
    }
}

$volume = New-AssessmentVolume
$disk = New-AssessmentDisk
$physical = New-AssessmentPhysicalDisk
$eligible = Get-PCFixerVolumeEligibility -Volume $volume -Disk $disk -PhysicalDisk $physical
Assert-AssessmentValue 'ReTrim' $eligible.SuggestedOperation 'Verified healthy NVMe SSD is identified'
Assert-AssessmentValue $true $eligible.CanOptimize 'Verified healthy NVMe SSD exposes eligibility'
Assert-AssessmentValue $true $eligible.CanAnalyze 'Verified healthy NVMe SSD permits read-only analysis'

$physical.MediaType = 'HDD'
$disk.BusType = 'SATA'
$physical.BusType = 'SATA'
$eligible = Get-PCFixerVolumeEligibility $volume $disk $physical
Assert-AssessmentValue 'Analyze' $eligible.SuggestedOperation 'SATA HDD only exposes read-only analysis'
Assert-AssessmentValue $false $eligible.CanOptimize 'HDD does not expose an automatic defrag'

$eligible = Get-PCFixerVolumeEligibility $volume $disk $null
Assert-AssessmentValue 'Analyze' $eligible.SuggestedOperation 'Missing physical mapping permits only analysis of a healthy direct disk'
Assert-AssessmentValue 'Unknown' $eligible.MediaType 'Missing physical mapping is never identified as SSD'

$disk.BusType = 'USB'
$eligible = Get-PCFixerVolumeEligibility $volume $disk $physical
Assert-AssessmentValue 'None' $eligible.SuggestedOperation 'USB storage is skipped'

$disk = New-AssessmentDisk
$physical = New-AssessmentPhysicalDisk
$physical.HealthStatus = 'Warning'
$eligible = Get-PCFixerVolumeEligibility $volume $disk $physical
Assert-AssessmentValue $false $eligible.CanAnalyze 'Known physical warning blocks maintenance'
Assert-AssessmentValue $false $eligible.CanOptimize 'Known physical warning blocks optimization'

$disk.IsOffline = $true
$physical = New-AssessmentPhysicalDisk
$eligible = Get-PCFixerVolumeEligibility $volume $disk $physical
Assert-AssessmentValue 'None' $eligible.SuggestedOperation 'Offline disk is skipped'

$volume.FileSystem = 'ReFS'
$disk = New-AssessmentDisk
$eligible = Get-PCFixerVolumeEligibility $volume $disk $physical
Assert-AssessmentValue 'None' $eligible.SuggestedOperation 'Unsupported file system is skipped'

$volume = New-AssessmentVolume
$volume.OperationalStatus = @('OK', 'Degraded')
$eligible = Get-PCFixerVolumeEligibility $volume $disk $physical
Assert-AssessmentValue 'None' $eligible.SuggestedOperation 'Mixed volume health status is skipped'

Assert-AssessmentValue $true (Test-PCFixerPrivateIPv4 ([ipaddress]'172.31.0.1')) 'Private IPv4 is allowed for an opt-in local probe'
Assert-AssessmentValue $false (Test-PCFixerPrivateIPv4 ([ipaddress]'172.32.0.1')) 'Public IPv4 is excluded'
Assert-AssessmentValue $false (Test-PCFixerPrivateIPv4 ([ipaddress]'fe80::1')) 'IPv6 is excluded from scoped gateway probes'
Assert-AssessmentValue $true (Test-PCFixerSameSubnet ([ipaddress]'192.168.5.2') ([ipaddress]'255.255.255.0') ([ipaddress]'192.168.5.1')) 'Same subnet passed'
Assert-AssessmentValue $false (Test-PCFixerSameSubnet ([ipaddress]'192.168.5.2') ([ipaddress]'255.255.255.0') ([ipaddress]'192.168.6.1')) 'Other private subnet is excluded'
Assert-AssessmentValue $false (Test-PCFixerSameSubnet ([ipaddress]'192.168.5.2') ([ipaddress]'0.0.0.0') ([ipaddress]'192.168.6.1')) 'Unknown subnet mask is excluded'
Assert-AssessmentValue 'Name[31m' (Get-PCFixerDisplayText ("Name{0}[31m" -f [char]27)) 'Terminal controls in provider strings are stripped'

& {
    function Get-Volume { [CmdletBinding()]param() New-AssessmentVolume }
    function Get-Partition { [CmdletBinding()]param() [pscustomobject]@{ DriveLetter = 'C'; DiskNumber = 4 } }
    function Get-Disk { [CmdletBinding()]param() New-AssessmentDisk }
    function Get-PhysicalDisk {
        [CmdletBinding()]
        param()
        New-AssessmentPhysicalDisk
        if ($duplicatePhysical) { New-AssessmentPhysicalDisk }
    }

    $duplicatePhysical = $false
    $assessment = Get-PCFixerDiskAssessment
    Assert-AssessmentValue 1 $assessment.Volumes.Count 'Disk provider returns a single mapped volume'
    Assert-AssessmentValue 'ReTrim' $assessment.Volumes[0].SuggestedOperation 'Volume maps to a stable physical identifier'
    $report = $assessment | ConvertTo-Json -Depth 4
    Assert-AssessmentValue $false ($report -match 'PRIVATE') 'Volume label, disk identity and serial number are excluded from the report'

    $duplicatePhysical = $true
    $assessment = Get-PCFixerDiskAssessment
    Assert-AssessmentValue 'Unknown' $assessment.Volumes[0].MediaType 'Ambiguous physical identity is fail-closed'
    Assert-AssessmentValue $false $assessment.Volumes[0].CanOptimize 'Ambiguous physical identity cannot optimize'
}

& {
    function Get-CimInstance {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$ClassName, [string[]]$Property, [int]$OperationTimeoutSec)
        switch ($ClassName) {
            'Win32_OperatingSystem' { [pscustomobject]@{ TotalVisibleMemorySize = 16GB / 1KB; FreePhysicalMemory = 800MB / 1KB } }
            'Win32_PerfFormattedData_PerfOS_Memory' { [pscustomobject]@{ AvailableBytes = 800MB; CommittedBytes = 19GB; CommitLimit = 20GB; PagesInputPersec = 250 } }
            'Win32_PerfFormattedData_PerfProc_Process' {
                [pscustomobject]@{ Name = '_Total'; IDProcess = 0; WorkingSetPrivate = 6GB }
                [pscustomobject]@{ Name = 'App'; IDProcess = 7; WorkingSetPrivate = 1GB }
                [pscustomobject]@{ Name = 'Other#2'; IDProcess = 28; WorkingSetPrivate = 2GB }
            }
            'Win32_StartupCommand' { [pscustomobject]@{ Name = 'PRIVATE STARTUP'; Command = 'PRIVATE COMMAND'; User = 'PRIVATE USER' } }
            'Win32_Service' {
                [pscustomobject]@{ Name = 'WinDefend'; State = 'Running'; StartMode = 'Auto' }
                [pscustomobject]@{ Name = 'wuauserv'; State = 'Stopped'; StartMode = 'Manual' }
                [pscustomobject]@{ Name = 'PRIVATE SERVICE'; State = 'Running'; StartMode = 'Auto' }
            }
            default { throw 'Provider unavailable' }
        }
    }

    $memory = Get-PCFixerMemoryAssessment
    Assert-AssessmentValue 'InvestigateUnderLoad' $memory.PressureHint 'Real memory thresholds trigger an investigation'
    Assert-AssessmentValue 95 $memory.CommittedPercent 'Commit usage is calculated from current committed allocation and limit'
    Assert-AssessmentValue 'PrivateWorkingSet' $memory.ProcessMetric 'Private resident memory source is reported'
    Assert-AssessmentValue 2 $memory.TopProcesses.Count 'Aggregate counter is excluded'
    Assert-AssessmentValue 'Other' $memory.TopProcesses[0].Name 'Largest process instance is ranked first'

    $startup = Get-PCFixerStartupAssessment
    Assert-AssessmentValue 1 $startup.StartupEntryCount 'Startup provider is counted'
    Assert-AssessmentValue 2 $startup.AutoStartServiceCount 'Service modes are tallied'
    Assert-AssessmentValue 2 $startup.CoreServices.Count 'Only reviewed services are named'
    Assert-AssessmentValue $false (($startup | ConvertTo-Json -Depth 4) -match 'PRIVATE') 'Startup command, user and other service names stay out of the report'
}

function Get-AssessmentRamEvidence {
    param([object[]]$Modules, [string]$FormFactor)
    $hardware = [pscustomobject]@{ GraphicsAdapters = @(); Power = [pscustomobject]@{ ActiveSchemeType = 'Balanced'; PowerLineStatus = 'Online' }
        FormFactor = $FormFactor; AutomaticPageFile = $true; MemoryModules = $Modules }
    @(Get-PCFixerRecommendations -Compatibility ([pscustomobject]@{ WindowsFamily = 'Windows 10' }) -Hardware $hardware `
        -Memory ([pscustomobject]@{ PressureHint = 'NoThresholdBreached'; CommittedPercent = 20 }) -Disk ([pscustomobject]@{ Volumes = @() }) `
        -Network ([pscustomobject]@{ Adapters = @() }) -Startup ([pscustomobject]@{ StartupEntryCount = 0; CoreServices = @() }) |
        Where-Object Section -eq 'RAM')
}
$rated = [pscustomobject]@{ RatedSpeed = 6000; ConfiguredSpeed = 6000 }
$slow = [pscustomobject]@{ RatedSpeed = 6000; ConfiguredSpeed = 4800 }
$unknownSpeed = [pscustomobject]@{ RatedSpeed = $null; ConfiguredSpeed = 4800 }
Assert-AssessmentValue 0 @(Get-AssessmentRamEvidence @($rated, $rated) 'Desktop').Count 'Memory at its rated speed is not flagged'
Assert-AssessmentValue 1 @(Get-AssessmentRamEvidence @($slow, $slow) 'Desktop').Count 'Memory below its rated speed is reported once'
Assert-AssessmentValue 0 @(Get-AssessmentRamEvidence @($unknownSpeed, $unknownSpeed) 'Desktop').Count 'Unknown rated speed is not guessed'
$halved = [pscustomobject]@{ RatedSpeed = 3200; ConfiguredSpeed = 1600 }
Assert-AssessmentValue 0 @(Get-AssessmentRamEvidence @($halved, $halved) 'Desktop').Count 'A clock reported as half the transfer rate is not flagged'
Assert-AssessmentValue 1 @(Get-AssessmentRamEvidence @($rated) 'Desktop').Count 'A single desktop module prompts a channel check'
Assert-AssessmentValue 0 @(Get-AssessmentRamEvidence @($rated) 'Mobile').Count 'Mobile memory layouts are not inferred from the module count'

$network = Get-PCFixerNetworkAssessment
Assert-AssessmentValue $false $network.GatewayProbeRequested 'Network analysis defaults to no packets'
Assert-AssessmentValue 0 $network.GatewayProbesCompleted 'No gateway probes occur by default'
$progressEntries = [System.Collections.Generic.List[int]]::new()
$snapshot = Get-PCFixerProfile -Progress { param($percent, $stage) $progressEntries.Add($percent); 'ignore progress output' }
Assert-AssessmentValue 1 @($snapshot).Count 'Profile emits one structured result'
Assert-AssessmentValue 100 $progressEntries[$progressEntries.Count - 1] 'Profile reports completion'
Assert-AssessmentValue ($progressEntries -join ',') (($progressEntries | Sort-Object -Unique) -join ',') 'Profile progress advances monotonically'

Write-Output 'Assessment tests passed.'
