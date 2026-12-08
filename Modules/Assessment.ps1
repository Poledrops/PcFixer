function Invoke-PCFixerReadQuery {
    param([Parameter(Mandatory)][scriptblock]$Query)

    try {
        $items = @(& $Query)
        return [pscustomobject]@{ Available = $true; Items = $items }
    }
    catch {
        # Raw provider errors can include the machine name, accounts or device paths.
        return [pscustomobject]@{ Available = $false; Items = @() }
    }
}

function Get-PCFixerDisplayText {
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $clean = [regex]::Replace($Value, '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', '').Trim()
    if ($clean.Length -gt 160) { return $clean.Substring(0, 160) }
    return $clean
}

function Get-PCFixerCompatibility {
    $build = 0
    $majorVersion = 0
    $isClient = $false
    $isAdmin = $false
    $edition = $null
    $versionLabel = $null
    $systemDrive = $null

    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        try {
            $product = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\ProductOptions' -Name ProductType -ErrorAction Stop
            $version = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
            $isClient = $product.ProductType -eq 'WinNT'
            if ($version.PSObject.Properties['CurrentMajorVersionNumber']) { $majorVersion = [int]$version.CurrentMajorVersionNumber }
            [void][int]::TryParse([string]$version.CurrentBuildNumber, [ref]$build)
            $edition = Get-PCFixerDisplayText $version.EditionID
            if ($version.PSObject.Properties['DisplayVersion']) { $versionLabel = Get-PCFixerDisplayText $version.DisplayVersion }
        }
        catch { }

        try {
            $systemDirectory = [Environment]::SystemDirectory
            $systemDrive = [System.IO.Path]::GetPathRoot($systemDirectory).TrimEnd('\')
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            try {
                $principal = New-Object Security.Principal.WindowsPrincipal -ArgumentList $identity
                $isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            }
            finally { $identity.Dispose() }
        }
        catch { }
    }

    $family = 'Unknown'
    if ($majorVersion -eq 10 -and $isClient -and $build -ge 10240) {
        $family = 'Windows 10'
        if ($build -ge 22000) { $family = 'Windows 11' }
    }

    [pscustomobject]@{
        IsSupported = ($family -ne 'Unknown')
        IsAdministrator = $isAdmin
        IsNativeProcess = ([Environment]::Is64BitProcess -eq [Environment]::Is64BitOperatingSystem)
        WindowsFamily = $family
        WindowsEdition = $edition
        DisplayVersion = $versionLabel
        BuildNumber = $build
        SystemDrive = $systemDrive
        PowerShellVersion = [string]$PSVersionTable.PSVersion
    }
}

function Get-PCFixerPowerAssessment {
    $scheme = $null
    $schemeType = 'Unknown'
    $batteryPower = 'Unknown'

    try {
        $powercfg = [System.IO.Path]::Combine([Environment]::SystemDirectory, 'powercfg.exe')
        $result = & $powercfg /getactivescheme 2>$null
        $exitCode = $LASTEXITCODE
        $guidText = [regex]::Match(($result -join ' '), '\b[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\b').Value
        if ($exitCode -eq 0 -and $guidText) {
            $scheme = [guid]$guidText
            $schemeType = switch ($scheme.ToString()) {
                '381b4222-f694-41f0-9685-ff5bb260df2e' { 'Balanced' }
                '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' { 'HighPerformance' }
                'a1841308-3541-4fab-bc81-f71556f20b4a' { 'PowerSaver' }
                default { 'Custom' }
            }
        }
    }
    catch { }

    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $batteryPower = [string][System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus
    }
    catch { }

    [pscustomobject]@{ ActiveSchemeId = $scheme; ActiveSchemeType = $schemeType; PowerLineStatus = $batteryPower }
}

function Get-PCFixerHardware {
    $processor = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_Processor -Property Name,Manufacturer,NumberOfCores,NumberOfLogicalProcessors,MaxClockSpeed -OperationTimeoutSec 5 -ErrorAction Stop }
    $graphics = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_VideoController -Property Name,AdapterCompatibility,DriverVersion,DriverDate,ConfigManagerErrorCode -OperationTimeoutSec 5 -ErrorAction Stop }
    $system = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_ComputerSystem -Property Manufacturer,Model,PCSystemType,TotalPhysicalMemory,AutomaticManagedPagefile -OperationTimeoutSec 5 -ErrorAction Stop }
    $board = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_BaseBoard -Property Manufacturer,Product -OperationTimeoutSec 5 -ErrorAction Stop }
    $bios = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_BIOS -Property Manufacturer,SMBIOSBIOSVersion -OperationTimeoutSec 5 -ErrorAction Stop }
    $memory = Invoke-PCFixerReadQuery { Get-CimInstance -ClassName Win32_PhysicalMemory -Property Capacity,Speed,ConfiguredClockSpeed -OperationTimeoutSec 5 -ErrorAction Stop }
    $processorSource = 'CIM'
    $platformSource = 'CIM'

    if (-not $processor.Available) {
        $processor = Invoke-PCFixerReadQuery {
            $cpu = Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -Name ProcessorNameString,VendorIdentifier -ErrorAction Stop
            [pscustomobject]@{ Name = $cpu.ProcessorNameString; Manufacturer = $cpu.VendorIdentifier; NumberOfCores = $null; NumberOfLogicalProcessors = $null; MaxClockSpeed = $null }
        }
        $processorSource = 'RegistryFirstLogicalProcessor'
    }
    if (-not $system.Available -and -not $board.Available -and -not $bios.Available) {
        $platform = Invoke-PCFixerReadQuery {
            Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\BIOS' -ErrorAction Stop |
                Select-Object SystemManufacturer,SystemProductName,BaseBoardManufacturer,BaseBoardProduct,BIOSVendor,BIOSVersion
        }
        if ($platform.Available -and $platform.Items.Count -eq 1) {
            $platformSource = 'Registry'
            $system = [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{
                Manufacturer = $platform.Items[0].SystemManufacturer
                Model = $platform.Items[0].SystemProductName
                PCSystemType = $null
                TotalPhysicalMemory = $null
                AutomaticManagedPagefile = $null
            }) }
            $board = [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{ Manufacturer = $platform.Items[0].BaseBoardManufacturer; Product = $platform.Items[0].BaseBoardProduct }) }
            $bios = [pscustomobject]@{ Available = $true; Items = @([pscustomobject]@{ Manufacturer = $platform.Items[0].BIOSVendor; SMBIOSBIOSVersion = $platform.Items[0].BIOSVersion }) }
        }
    }

    $gpus = @(foreach ($adapter in $graphics.Items) {
        [pscustomobject]@{
            Name = Get-PCFixerDisplayText $adapter.Name
            Vendor = Get-PCFixerDisplayText $adapter.AdapterCompatibility
            DriverVersion = Get-PCFixerDisplayText $adapter.DriverVersion
            DriverDate = $adapter.DriverDate
            DeviceErrorCode = $adapter.ConfigManagerErrorCode
        }
    })
    $computer = $null
    $computerRole = 'Unknown'
    if ($system.Items.Count -gt 0) {
        $computer = $system.Items[0]
        $computerRole = switch ([int]$computer.PCSystemType) {
            1 { 'Desktop' }
            2 { 'Mobile' }
            3 { 'Workstation' }
            default { 'Unknown' }
        }
    }

    [pscustomobject]@{
        Sources = [pscustomobject]@{ Processor = $processor.Available; Graphics = $graphics.Available; Machine = $system.Available; Board = $board.Available; Bios = $bios.Available; Memory = $memory.Available }
        ProcessorSource = $processorSource
        PlatformSource = $platformSource
        Processors = @($processor.Items | ForEach-Object {
            [pscustomobject]@{
                Name = Get-PCFixerDisplayText $_.Name
                Vendor = Get-PCFixerDisplayText $_.Manufacturer
                Cores = $_.NumberOfCores
                LogicalProcessors = $_.NumberOfLogicalProcessors
                MaxReportedMHz = $_.MaxClockSpeed
            }
        })
        GraphicsAdapters = $gpus
        FormFactor = $computerRole
        SystemManufacturer = $(if ($computer) { Get-PCFixerDisplayText $computer.Manufacturer } else { $null })
        SystemModel = $(if ($computer) { Get-PCFixerDisplayText $computer.Model } else { $null })
        InstalledRamBytes = $(if ($computer) { $computer.TotalPhysicalMemory } else { $null })
        AutomaticPageFile = $(if ($computer) { $computer.AutomaticManagedPagefile } else { $null })
        Mainboards = @($board.Items | ForEach-Object { [pscustomobject]@{ Vendor = Get-PCFixerDisplayText $_.Manufacturer; Model = Get-PCFixerDisplayText $_.Product } })
        Firmware = @($bios.Items | ForEach-Object { [pscustomobject]@{ Vendor = Get-PCFixerDisplayText $_.Manufacturer; Version = Get-PCFixerDisplayText $_.SMBIOSBIOSVersion } })
        MemoryModules = @($memory.Items | ForEach-Object { [pscustomobject]@{ CapacityBytes = $_.Capacity; RatedSpeed = $_.Speed; ConfiguredSpeed = $_.ConfiguredClockSpeed } })
        Power = Get-PCFixerPowerAssessment
    }
}

function Get-PCFixerNativeMemoryStatus {
    try {
        if (-not ('PCFixer.MemoryDiagnostics' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace PCFixer
{
    public static class MemoryDiagnostics
    {
        [StructLayout(LayoutKind.Sequential)]
        public struct PerformanceInformation
        {
            public UInt32 Size;
            public UIntPtr CommitTotal;
            public UIntPtr CommitLimit;
            public UIntPtr CommitPeak;
            public UIntPtr PhysicalTotal;
            public UIntPtr PhysicalAvailable;
            public UIntPtr SystemCache;
            public UIntPtr KernelTotal;
            public UIntPtr KernelPaged;
            public UIntPtr KernelNonpaged;
            public UIntPtr PageSize;
            public UInt32 HandleCount;
            public UInt32 ProcessCount;
            public UInt32 ThreadCount;
        }

        [DllImport("kernel32.dll", ExactSpelling = true)]
        public static extern bool K32GetPerformanceInfo(out PerformanceInformation information, UInt32 size);
    }
}
'@
        }
        $metrics = New-Object 'PCFixer.MemoryDiagnostics+PerformanceInformation'
        $size = [Runtime.InteropServices.Marshal]::SizeOf($metrics)
        if ([PCFixer.MemoryDiagnostics]::K32GetPerformanceInfo([ref]$metrics, $size)) {
            $pageSize = $metrics.PageSize.ToUInt64()
            [pscustomobject]@{
                PhysicalTotal = $metrics.PhysicalTotal.ToUInt64() * $pageSize
                PhysicalAvailable = $metrics.PhysicalAvailable.ToUInt64() * $pageSize
                CommitTotal = $metrics.CommitTotal.ToUInt64() * $pageSize
                CommitLimit = $metrics.CommitLimit.ToUInt64() * $pageSize
            }
        }
    }
    catch { }
}

function Get-PCFixerMemoryAssessment {
    $operatingSystem = Invoke-PCFixerReadQuery { Get-CimInstance Win32_OperatingSystem -Property TotalVisibleMemorySize,FreePhysicalMemory -OperationTimeoutSec 5 -ErrorAction Stop }
    $memoryCounter = Invoke-PCFixerReadQuery { Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -Property AvailableBytes,CommittedBytes,CommitLimit,PagesInputPersec -OperationTimeoutSec 5 -ErrorAction Stop }
    $processCounter = Invoke-PCFixerReadQuery { Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Property Name,IDProcess,WorkingSetPrivate -OperationTimeoutSec 5 -ErrorAction Stop }
    $availableBytes = $null
    $totalBytes = $null
    $availablePercent = $null
    $committedBytes = $null
    $commitLimit = $null
    $commitPercent = $null
    $pageInputsPerSecond = $null
    $pressureHint = 'Unknown'

    if ($operatingSystem.Items.Count -eq 1) {
        $totalBytes = [uint64]$operatingSystem.Items[0].TotalVisibleMemorySize * 1KB
        $availableBytes = [uint64]$operatingSystem.Items[0].FreePhysicalMemory * 1KB
    }
    if ($memoryCounter.Items.Count -eq 1) {
        $counter = $memoryCounter.Items[0]
        if ($null -ne $counter.AvailableBytes) { $availableBytes = $counter.AvailableBytes }
        $committedBytes = $counter.CommittedBytes
        $commitLimit = $counter.CommitLimit
        $pageInputsPerSecond = $counter.PagesInputPersec
    }
    $memorySource = 'CIM'
    if ($null -eq $availableBytes -or $null -eq $totalBytes -or $null -eq $committedBytes -or $null -eq $commitLimit) {
        $native = Get-PCFixerNativeMemoryStatus
        if ($native) {
            $memorySource = 'GetPerformanceInfo'
            $availableBytes = $native.PhysicalAvailable
            $totalBytes = $native.PhysicalTotal
            $committedBytes = $native.CommitTotal
            $commitLimit = $native.CommitLimit
        }
    }
    if ($commitLimit -gt 0 -and $null -ne $committedBytes) { $commitPercent = [math]::Round(100.0 * $committedBytes / $commitLimit, 1) }
    if ($totalBytes -gt 0 -and $null -ne $availableBytes) { $availablePercent = [math]::Round(100.0 * $availableBytes / $totalBytes, 1) }
    if ($null -ne $availablePercent -or $null -ne $commitPercent) { $pressureHint = 'NoThresholdBreached' }
    if (($null -ne $availablePercent -and $availablePercent -lt 10) -or ($null -ne $commitPercent -and $commitPercent -ge 90)) { $pressureHint = 'InvestigateUnderLoad' }
    if ($null -eq $totalBytes -and $null -eq $availableBytes -and $null -eq $committedBytes) { $memorySource = 'Unavailable' }

    $processMetric = 'Unavailable'
    $processes = @()
    if ($processCounter.Available) {
        $processMetric = 'PrivateWorkingSet'
        $processes = @(foreach ($row in $processCounter.Items) {
            if ($row.IDProcess -gt 0 -and $row.Name -ne '_Total' -and $null -ne $row.WorkingSetPrivate) {
                $name = ([string]$row.Name) -replace '#[0-9]+$', ''
                [pscustomobject]@{ Name = Get-PCFixerDisplayText $name; MemoryBytes = [uint64]$row.WorkingSetPrivate }
            }
        })
    }
    if ($processes.Count -eq 0) {
        $snapshot = Invoke-PCFixerReadQuery {
            Get-Process -ErrorAction Stop | ForEach-Object {
                try {
                    if ($_.Id -gt 0) { [pscustomobject]@{ Name = Get-PCFixerDisplayText $_.ProcessName; MemoryBytes = [uint64]$_.WorkingSet64 } }
                }
                catch { }
            }
        }
        if ($snapshot.Available) { $processMetric = 'WorkingSet'; $processes = $snapshot.Items }
    }

    [pscustomobject]@{
        TimestampUtc = [DateTime]::UtcNow.ToString('o')
        Source = $memorySource
        VisibleBytes = $totalBytes
        AvailableBytes = $availableBytes
        AvailablePercent = $availablePercent
        CommittedBytes = $committedBytes
        CommitLimitBytes = $commitLimit
        CommittedPercent = $commitPercent
        PagesInputPerSecond = $pageInputsPerSecond
        PressureHint = $pressureHint
        ProcessMetric = $processMetric
        TopProcesses = @($processes | Sort-Object MemoryBytes -Descending | Select-Object -First 10)
    }
}

function ConvertTo-PCFixerStorageBus {
    param([AllowNull()][string]$Value)

    switch ($Value) {
        { $_ -in @('3', 'ATA') } { 'ATA' }
        { $_ -in @('7', 'USB') } { 'USB' }
        { $_ -in @('8', 'RAID') } { 'RAID' }
        { $_ -in @('10', 'SAS') } { 'SAS' }
        { $_ -in @('11', 'SATA') } { 'SATA' }
        { $_ -in @('17', 'NVMe') } { 'NVMe' }
        default { Get-PCFixerDisplayText $Value }
    }
}

function ConvertTo-PCFixerStorageMedia {
    param([AllowNull()][string]$Value)

    switch ($Value) {
        { $_ -in @('3', 'HDD') } { 'HDD' }
        { $_ -in @('4', 'SSD') } { 'SSD' }
        { $_ -in @('5', 'SCM') } { 'SCM' }
        default { 'Unknown' }
    }
}

function Get-PCFixerVolumeEligibility {
    param($Volume, $Disk, $PhysicalDisk)

    $fileSystem = [string]$Volume.FileSystem
    $bus = $null
    $media = 'Unknown'
    $reason = 'Windows yerel disk eşlemesini doğrulayamadı.'
    $canAnalyze = $false
    $canOptimize = $false
    $operation = 'None'

    if ($Disk) { $bus = ConvertTo-PCFixerStorageBus $Disk.BusType }
    if ($PhysicalDisk) { $media = ConvertTo-PCFixerStorageMedia $PhysicalDisk.MediaType }

    if ([string]$Volume.DriveType -notin @('Fixed', '3') -or $fileSystem -ne 'NTFS') {
        $reason = 'Yalnızca yerel sabit NTFS birimleri bakım için değerlendirilir.'
    }
    elseif ($Disk) {
        $diskStatus = @($Disk.OperationalStatus | ForEach-Object { [string]$_ })
        $volumeStatus = @($Volume.OperationalStatus | ForEach-Object { [string]$_ })
        if ($Volume.HealthStatus -ne 'Healthy' -or $Disk.HealthStatus -ne 'Healthy' -or
            $volumeStatus.Count -ne 1 -or $volumeStatus[0] -ne 'OK' -or
            $diskStatus.Count -ne 1 -or $diskStatus[0] -notin @('Online', 'OK') -or
            $Disk.IsReadOnly -ne $false -or $Disk.IsOffline -ne $false -or $Disk.IsClustered -ne $false) {
            $reason = 'Diskin veya birimin sağlık, erişim ya da çevrimiçi durumu doğrulanamadı.'
        }
        elseif ($bus -notin @('ATA', 'SATA', 'SAS', 'NVMe')) {
            $reason = 'Ağ, çıkarılabilir, sanal veya kesin tanımlanamayan depolama yolu.'
        }
        elseif ($PhysicalDisk -and ($PhysicalDisk.HealthStatus -ne 'Healthy' -or
            (@($PhysicalDisk.OperationalStatus | ForEach-Object { [string]$_ }) -join ',') -ne 'OK')) {
            $reason = 'Fiziksel diskin normal çalıştığı doğrulanamadı.'
        }
        else {
            $canAnalyze = $true
            $operation = 'Analyze'
            if ($media -eq 'HDD' -and $bus -ne 'NVMe') {
                $reason = 'HDD doğrulandı. Parçalanma salt okunur analiz ile ölçülebilir.'
            }
            elseif ($media -eq 'SSD') {
                $canOptimize = $true
                $operation = 'ReTrim'
                $reason = 'Sağlıklı SSD doğrulandı. Windows TRIM desteği ayrıca doğrulanmalı.'
            }
            else {
                $reason = 'Fiziksel ortam veya sağlığı doğrulanamadı. Salt okunur analiz uygun.'
            }
        }
    }

    [pscustomobject]@{
        DriveLetter = [string]$Volume.DriveLetter
        DiskNumber = $(if ($Disk) { $Disk.Number } else { $null })
        BusType = $bus
        MediaType = $media
        FileSystem = $fileSystem
        DriveType = [string]$Volume.DriveType
        HealthStatus = [string]$Volume.HealthStatus
        SizeBytes = $Volume.Size
        FreeBytes = $Volume.SizeRemaining
        CanAnalyze = $canAnalyze
        CanOptimize = $canOptimize
        SuggestedOperation = $operation
        Reason = $reason
    }
}

function Get-PCFixerFixedDriveSpace {
    $query = Invoke-PCFixerReadQuery { [IO.DriveInfo]::GetDrives() }
    $failed = 0
    $volumes = @(foreach ($drive in $query.Items) {
        if ($drive.DriveType -ne [IO.DriveType]::Fixed -or $drive.Name -notmatch '^[A-Z]:\\$') { continue }
        try {
            $size = $drive.TotalSize
            if ($size -le 0) { continue }
            $free = $drive.TotalFreeSpace
            [pscustomobject]@{
                DriveLetter = [string]$drive.Name[0]
                SizeBytes = $size
                FreeBytes = $free
                FreePercent = [Math]::Round(100.0 * $free / $size, 1)
            }
        }
        catch { $failed++ }
    })
    $availability = if (-not $query.Available -or ($failed -gt 0 -and $volumes.Count -eq 0)) { 'Unavailable' }
        elseif ($failed -gt 0) { 'Partial' }
        else { 'Available' }
    [pscustomobject]@{ Availability = $availability; Volumes = @($volumes | Sort-Object DriveLetter) }
}

function Get-PCFixerDiskAssessment {
    $volumeQuery = Invoke-PCFixerReadQuery { Get-Volume -ErrorAction Stop }
    $partitionQuery = Invoke-PCFixerReadQuery { Get-Partition -ErrorAction Stop }
    $diskQuery = Invoke-PCFixerReadQuery { Get-Disk -ErrorAction Stop }
    $physicalQuery = Invoke-PCFixerReadQuery { Get-PhysicalDisk -ErrorAction Stop }

    $volumes = @(foreach ($volume in $volumeQuery.Items) {
        if ([string]$volume.DriveLetter -notmatch '^[A-Z]$') { continue }
        $disk = $null
        $physical = $null
        $partitions = @($partitionQuery.Items | Where-Object { $_.DriveLetter -eq $volume.DriveLetter })
        if ($partitions.Count -eq 1) {
            $disks = @($diskQuery.Items | Where-Object { $_.Number -eq $partitions[0].DiskNumber })
            if ($disks.Count -eq 1) { $disk = $disks[0] }
        }
        if ($disk -and -not [string]::IsNullOrWhiteSpace([string]$disk.UniqueId) -and $disk.Size -gt 0) {
            $diskId = ([string]$disk.UniqueId).Trim()
            $physicalMatches = @($physicalQuery.Items | Where-Object { ([string]$_.UniqueId).Trim() -eq $diskId })
            if ($physicalMatches.Count -eq 1 -and $physicalMatches[0].Size -eq $disk.Size -and
                (ConvertTo-PCFixerStorageBus $physicalMatches[0].BusType) -eq (ConvertTo-PCFixerStorageBus $disk.BusType)) {
                $physical = $physicalMatches[0]
            }
        }
        Get-PCFixerVolumeEligibility -Volume $volume -Disk $disk -PhysicalDisk $physical
    })

    $fallback = $false
    if (-not $volumeQuery.Available) {
        $driveQuery = Invoke-PCFixerReadQuery { [System.IO.DriveInfo]::GetDrives() }
        $fallback = $driveQuery.Available
        $volumes = @(foreach ($drive in $driveQuery.Items) {
            try {
                if ($drive.DriveType -eq [System.IO.DriveType]::Fixed -and $drive.IsReady -and $drive.Name -match '^[A-Z]:\\$') {
                    $driveVolume = [pscustomobject]@{
                        DriveLetter = $drive.Name[0]; DriveType = 'Fixed'; FileSystem = $drive.DriveFormat
                        HealthStatus = 'Unknown'; Size = $drive.TotalSize; SizeRemaining = $drive.TotalFreeSpace
                    }
                    Get-PCFixerVolumeEligibility -Volume $driveVolume
                }
            }
            catch { }
        })
    }

    [pscustomobject]@{
        Sources = [pscustomobject]@{ Volume = $volumeQuery.Available; Partition = $partitionQuery.Available; Disk = $diskQuery.Available; PhysicalDisk = $physicalQuery.Available; DriveInfo = $fallback }
        Volumes = @($volumes | Sort-Object DriveLetter)
        PhysicalDevices = @($physicalQuery.Items | ForEach-Object {
            [pscustomobject]@{
                Model = Get-PCFixerDisplayText $_.FriendlyName
                BusType = ConvertTo-PCFixerStorageBus $_.BusType
                MediaType = ConvertTo-PCFixerStorageMedia $_.MediaType
                FirmwareVersion = Get-PCFixerDisplayText $_.FirmwareVersion
                SizeBytes = $_.Size
                HealthStatus = [string]$_.HealthStatus
            }
        })
    }
}

function Test-PCFixerPrivateIPv4 {
    param([System.Net.IPAddress]$Address)

    if ($null -eq $Address -or $Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }
    $bytes = $Address.GetAddressBytes()
    return ($bytes[0] -eq 10 -or ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) -or
        ($bytes[0] -eq 192 -and $bytes[1] -eq 168))
}

function Test-PCFixerSameSubnet {
    param([System.Net.IPAddress]$LocalAddress, [System.Net.IPAddress]$Mask, [System.Net.IPAddress]$TargetAddress)

    $ipv4Family = [System.Net.Sockets.AddressFamily]::InterNetwork
    if ($null -eq $LocalAddress -or $null -eq $Mask -or $null -eq $TargetAddress -or
        $LocalAddress.AddressFamily -ne $ipv4Family -or $Mask.AddressFamily -ne $ipv4Family -or $TargetAddress.AddressFamily -ne $ipv4Family) { return $false }
    $localBytes = $LocalAddress.GetAddressBytes()
    $maskBytes = $Mask.GetAddressBytes()
    $targetBytes = $TargetAddress.GetAddressBytes()
    if (($maskBytes[0] -bor $maskBytes[1] -bor $maskBytes[2] -bor $maskBytes[3]) -eq 0) { return $false }

    for ($index = 0; $index -lt 4; $index++) {
        if (($localBytes[$index] -band $maskBytes[$index]) -ne ($targetBytes[$index] -band $maskBytes[$index])) { return $false }
    }
    return $true
}

function Get-PCFixerGatewayProbe {
    param([Parameter(Mandatory)][System.Net.IPAddress]$Address)

    $samples = [System.Collections.Generic.List[long]]::new()
    $requestCount = 4
    $ping = [System.Net.NetworkInformation.Ping]::new()
    try {
        for ($sample = 0; $sample -lt $requestCount; $sample++) {
            try {
                $reply = $ping.Send($Address, 350)
                if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { $samples.Add($reply.RoundtripTime) }
            }
            catch { }
        }
    }
    finally { $ping.Dispose() }

    [pscustomobject]@{
        Sent = $requestCount
        Received = $samples.Count
        AverageMs = $(if ($samples.Count -gt 0) { [math]::Round(($samples | Measure-Object -Average).Average, 1) } else { $null })
        MaximumMs = $(if ($samples.Count -gt 0) { ($samples | Measure-Object -Maximum).Maximum } else { $null })
    }
}

function Get-PCFixerNetworkAssessment {
    [CmdletBinding()]
    param([switch]$ProbeGateway)

    $interfaces = Invoke-PCFixerReadQuery { [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() }
    $localProbeLimit = 2
    $probesCompleted = 0

    $adapters = @(foreach ($adapter in $interfaces.Items) {
        if ($adapter.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Loopback) { continue }
        try {
            $properties = $adapter.GetIPProperties()
            $ipv4Config = $null
            try { $ipv4Config = $properties.GetIPv4Properties() } catch { }
            $ipv4 = @($properties.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork })
            $apipa = @($ipv4 | Where-Object { $_.Address.GetAddressBytes()[0] -eq 169 -and $_.Address.GetAddressBytes()[1] -eq 254 }).Count -gt 0
            $gateways = @($properties.GatewayAddresses | Where-Object { $_.Address -and -not $_.Address.Equals([System.Net.IPAddress]::Any) -and -not $_.Address.Equals([System.Net.IPAddress]::IPv6Any) })
            $probe = $null
            $isUp = $adapter.OperationalStatus -eq [System.Net.NetworkInformation.OperationalStatus]::Up

            if ($ProbeGateway -and $isUp -and $probesCompleted -lt $localProbeLimit) {
                foreach ($gateway in $gateways) {
                    if (-not (Test-PCFixerPrivateIPv4 $gateway.Address)) { continue }
                    $onLink = @($ipv4 | Where-Object { Test-PCFixerSameSubnet -LocalAddress $_.Address -Mask $_.IPv4Mask -TargetAddress $gateway.Address }).Count -gt 0
                    if ($onLink) {
                        $probe = Get-PCFixerGatewayProbe -Address $gateway.Address
                        $probesCompleted++
                        break
                    }
                }
            }

            $stats = $null
            try { $stats = $adapter.GetIPStatistics() } catch { }
            $errors = $null
            if ($stats) {
                $errors = [pscustomobject]@{
                    IncomingErrors = $stats.IncomingPacketsWithErrors
                    OutgoingErrors = $stats.OutgoingPacketsWithErrors
                    IncomingDiscarded = $stats.IncomingPacketsDiscarded
                    OutgoingDiscarded = $stats.OutgoingPacketsDiscarded
                }
            }
            [pscustomobject]@{
                InterfaceIndex = $(if ($ipv4Config) { $ipv4Config.Index } else { $null })
                Type = [string]$adapter.NetworkInterfaceType
                State = [string]$adapter.OperationalStatus
                LinkBitsPerSecond = $(if ($adapter.Speed -gt 0) { $adapter.Speed } else { $null })
                IPv4Dhcp = $(if ($ipv4Config) { $ipv4Config.IsDhcpEnabled } else { $null })
                HasLinkLocalIPv4 = $apipa
                GatewayCount = $gateways.Count
                DnsServerCount = $properties.DnsAddresses.Count
                InterfacePacketCounters = $errors
                GatewayProbe = $probe
            }
        }
        catch { }
    })

    [pscustomobject]@{
        Available = $interfaces.Available
        ActiveAdapterCount = @($adapters | Where-Object { $_.State -eq 'Up' }).Count
        Adapters = $adapters
        GatewayProbeRequested = [bool]$ProbeGateway
        GatewayProbesCompleted = $probesCompleted
        ProbeMeaning = 'ICMP ölçümü yerel ağ geçidini kapsar. Yanıtsız ağ geçitlerinde ICMP filtrelenmiş olabilir.'
    }
}

function Get-PCFixerStartupAssessment {
    $startup = Invoke-PCFixerReadQuery { Get-CimInstance Win32_StartupCommand -Property Name -OperationTimeoutSec 5 -ErrorAction Stop }
    $services = Invoke-PCFixerReadQuery { Get-CimInstance Win32_Service -Property Name,State,StartMode -OperationTimeoutSec 5 -ErrorAction Stop }
    $coreServiceNames = @('WinDefend', 'mpssvc', 'wuauserv', 'BITS', 'RpcSs', 'EventLog', 'Dhcp', 'Dnscache')
    $serviceSource = 'CIM'
    if (-not $services.Available) {
        $services = Invoke-PCFixerReadQuery {
            Get-Service -ErrorAction Stop | ForEach-Object {
                $startMode = $null
                try {
                    $startMode = [string]$_.StartType
                    if ($startMode -eq 'Automatic') { $startMode = 'Auto' }
                }
                catch { }
                [pscustomobject]@{ Name = $_.Name; State = [string]$_.Status; StartMode = $startMode }
            }
        }
        $serviceSource = 'ServiceController'
    }
    $autoStartCount = $null
    if ($services.Available -and @($services.Items | Where-Object { [string]::IsNullOrWhiteSpace($_.StartMode) }).Count -eq 0) {
        $autoStartCount = @($services.Items | Where-Object { $_.StartMode -eq 'Auto' }).Count
    }

    [pscustomobject]@{
        StartupInventoryAvailable = $startup.Available
        StartupEntryCount = $(if ($startup.Available) { $startup.Items.Count } else { $null })
        StartupInventoryScope = 'CIM başlangıç kayıtları. Etkinlik durumunu, tüm görevleri ve ölçülmüş açılış etkisini kapsamaz.'
        ServicesAvailable = $services.Available
        ServiceSource = $serviceSource
        AutoStartServiceCount = $autoStartCount
        RunningServiceCount = $(if ($services.Available) { @($services.Items | Where-Object { $_.State -eq 'Running' }).Count } else { $null })
        CoreServices = @($services.Items | Where-Object { $_.Name -in $coreServiceNames } | ForEach-Object {
            [pscustomobject]@{ Service = $_.Name; State = $_.State; StartMode = $_.StartMode }
        })
    }
}

function Get-PCFixerRecommendations {
    param($Compatibility, $Hardware, $Memory, $Disk, $Network, $Startup)

    if ($Hardware.GraphicsAdapters.Count -gt 1) {
        [pscustomobject]@{
            Section = 'GPU'
            Evidence = ('{0} görüntü bağdaştırıcısı bildirildi.' -f $Hardware.GraphicsAdapters.Count)
            Review = 'Windows Grafik ayarlarında, oyun için fiziksel GPU seçenekleri varsa kullanılan GPU tercihini karşılaştırmalı ölçümle değerlendirin.'
        }
    }
    if (@($Hardware.GraphicsAdapters | Where-Object { ($null -ne $_.DeviceErrorCode -and $_.DeviceErrorCode -ne 0) -or $_.Name -like '*Basic Display*' }).Count -gt 0) {
        [pscustomobject]@{ Section = 'GPU'; Evidence = 'Görüntü sürücüsü için aygıt hatası veya temel bağdaştırıcı bildirildi.'; Review = 'Aygıt Yöneticisi ve Windows Update sürücü durumunu inceleyin.' }
    }
    if ($Compatibility.WindowsFamily -eq 'Windows 11' -and $Hardware.GraphicsAdapters.Count -gt 0) {
        [pscustomobject]@{ Section = 'GPU'; Evidence = 'Windows 11 üzerinde grafik bağdaştırıcısı saptandı.'; Review = 'Uyumlu pencere veya kenarlıksız DirectX 10/11 oyunlarında pencereli oyun iyileştirmelerini oyun başına A/B ölçümüyle değerlendirin.' }
    }
    if ($Hardware.Power.ActiveSchemeType -eq 'PowerSaver') {
        [pscustomobject]@{ Section = 'CPU'; Evidence = 'Güç tasarrufu planı etkin.'; Review = 'Şebeke gücünde aynı oyun sahnesini mevcut plan ve Dengeli plan ile ölçerek kare sürelerini kıyaslayın.' }
    }
    if ($Hardware.FormFactor -eq 'Mobile' -and $Hardware.Power.PowerLineStatus -ne 'Online') {
        [pscustomobject]@{ Section = 'CPU/GPU'; Evidence = 'Mobil sistemde şebeke gücü doğrulanmadı.'; Review = 'A/B ölçümlerine başlamadan önce iki koşulda da aynı güç kaynağını kullanın.' }
    }
    if ($Memory.PressureHint -eq 'InvestigateUnderLoad') {
        [pscustomobject]@{ Section = 'RAM'; Evidence = 'Kullanılabilir RAM oranı %10 eşiğinin altında veya anlık bellek taahhüdü en az %90.'; Review = 'Aynı oyun yükünde tekrar ölçün ve Görev Yöneticisi üzerinden yalnızca tanıdığınız, kullanmadığınız uygulamaları normal şekilde kapatmanın etkisini sınayın.' }
    }
    $modules = @(if ($Hardware.PSObject.Properties['MemoryModules']) { $Hardware.MemoryModules })
    $slower = @($modules | Where-Object { $_.RatedSpeed -gt 0 -and $_.ConfiguredSpeed -gt 0 -and $_.ConfiguredSpeed -lt $_.RatedSpeed -and 2 * $_.ConfiguredSpeed -ne $_.RatedSpeed })
    if ($slower.Count) {
        [pscustomobject]@{ Section = 'RAM'; Evidence = ('Bellek {0} MT/s hızında çalışıyor. Modülün bildirdiği hız {1} MT/s.' -f $slower[0].ConfiguredSpeed, $slower[0].RatedSpeed); Review = 'Anakart ve işlemcinin desteklediği hızı doğrulayın. Destekleniyorsa BIOS XMP veya EXPO profilini bellek testi ve oyun ölçümüyle sınayın. Kararsızlıkta varsayılan ayara dönün.' }
    }
    if ($modules.Count -eq 1 -and $Hardware.FormFactor -eq 'Desktop') {
        [pscustomobject]@{ Section = 'RAM'; Evidence = 'Tek bellek modülü bildirildi.'; Review = 'Anakart kılavuzundan kanal yapısını kontrol edin. Çift kanal, işlemciye bağlı oyunlarda kare sürelerini iyileştirebilir.' }
    }
    if ($null -ne $Hardware.AutomaticPageFile -and -not $Hardware.AutomaticPageFile -and $Memory.CommittedPercent -ge 90) {
        [pscustomobject]@{ Section = 'RAM'; Evidence = 'Sayfalama dosyası elle yapılandırılmış ve anlık bellek taahhüdü yüksek.'; Review = 'Windows sanal bellek yapılandırmasını ve sistem biriminin boş alanını inceleyin.' }
    }
    foreach ($volume in $Disk.Volumes) {
        if ($volume.HealthStatus -in @('Unhealthy', 'Warning')) {
            [pscustomobject]@{ Section = 'Disk'; Evidence = ('{0}: birimi sağlık uyarısı bildiriyor.' -f $volume.DriveLetter); Review = 'Bakımı erteleyin ve Windows depolama durumu ile mevcut yedeklerinizi doğrulayın.' }
        }
        elseif ($volume.MediaType -eq 'HDD' -and $volume.CanAnalyze) {
            [pscustomobject]@{ Section = 'Disk'; Evidence = ('{0}: sürücüsünde HDD doğrulandı.' -f $volume.DriveLetter); Review = 'Windows parçalanma analizini kullanın. Bakım kararını ölçülen parçalanma ve iş yüküne dayandırın.' }
        }
        elseif ($volume.SuggestedOperation -eq 'ReTrim') {
            [pscustomobject]@{ Section = 'Disk'; Evidence = ('{0}: sürücüsünde {1} SSD doğrulandı.' -f $volume.DriveLetter, $volume.BusType); Review = 'Windows Sürücüleri İyileştir arayüzünde planlanan bakım ve ortam desteğini kontrol edin.' }
        }
    }
    $activeInterfaces = @($Network.Adapters | Where-Object { $_.State -eq 'Up' })
    if (@($activeInterfaces | Where-Object { $_.IPv4Dhcp -eq $true -and $_.HasLinkLocalIPv4 }).Count -gt 0) {
        [pscustomobject]@{ Section = 'Ağ'; Evidence = 'Etkin bir DHCP arabiriminde bağlantı yerel IPv4 adresi var.'; Review = 'Ağ bağdaştırıcısını, kablosuz bağlantıyı veya yönlendiricinin DHCP durumunu Windows ağ sorun gidericisiyle inceleyin.' }
    }
    if ($activeInterfaces.Count -gt 0 -and @($activeInterfaces | Where-Object { $_.GatewayCount -gt 0 }).Count -eq 0) {
        [pscustomobject]@{ Section = 'Ağ'; Evidence = 'Etkin arabirimlerde yapılandırılmış ağ geçidi bildirilmedi.'; Review = 'Harici ağ erişimi bekleniyorsa Windows ağ ayarlarında bağlantı yapılandırmasını inceleyin.' }
    }
    if ($Startup.StartupEntryCount -gt 0) {
        [pscustomobject]@{ Section = 'Başlangıç'; Evidence = ('{0} başlangıç kaydı bulundu.' -f $Startup.StartupEntryCount); Review = 'Görev Yöneticisi Başlangıç Uygulamaları bölümünde ölçülen açılış etkisini inceleyin.' }
    }
    if (@($Startup.CoreServices | Where-Object { $_.StartMode -eq 'Disabled' }).Count -gt 0) {
        [pscustomobject]@{ Section = 'Windows'; Evidence = 'İzlenen hizmetlerden biri devre dışı olarak bildirildi.'; Review = 'Windows güvenlik, güncelleme veya yönetim ilkesini doğrulayın.' }
    }
}

function Get-PCFixerProfile {
    [CmdletBinding()]
    param([scriptblock]$Progress, [switch]$ProbeGateway)

    if ($Progress) { $null = & $Progress 5 'Windows uyumluluğu' }
    $compatibility = Get-PCFixerCompatibility
    if ($Progress) { $null = & $Progress 17 'Donanım ve güç' }
    $hardware = Get-PCFixerHardware
    if ($Progress) { $null = & $Progress 36 'Bellek ve işlemler' }
    $memory = Get-PCFixerMemoryAssessment
    if ($Progress) { $null = & $Progress 52 'Depolama' }
    $disk = Get-PCFixerDiskAssessment
    if ($Progress) { $null = & $Progress 68 'Ağ' }
    $network = Get-PCFixerNetworkAssessment -ProbeGateway:$ProbeGateway
    if ($Progress) { $null = & $Progress 85 'Başlangıç ve hizmetler' }
    $startup = Get-PCFixerStartupAssessment
    $recommendations = @(Get-PCFixerRecommendations -Compatibility $compatibility -Hardware $hardware -Memory $memory -Disk $disk -Network $network -Startup $startup)
    if ($Progress) { $null = & $Progress 100 'Donanım profili hazır' }

    [pscustomobject]@{
        TimestampUtc = [DateTime]::UtcNow.ToString('o')
        Compatibility = $compatibility
        Hardware = $hardware
        Memory = $memory
        Disk = $disk
        Network = $network
        Startup = $startup
        Recommendations = $recommendations
    }
}
