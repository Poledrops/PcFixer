function Get-PCFixerGamingCounterSample {
    param([Collections.Generic.HashSet[string]]$Unavailable, [int]$TargetProcessId)

    $cpuClass = 'Win32_PerfFormattedData_PerfOS_Processor'
    $cpu = @(Get-PCFixerCounterData $cpuClass @('Name','PercentProcessorTime','PercentDPCTime','PercentInterruptTime','InterruptsPersec') -Unavailable $Unavailable)
    $cores = @($cpu | Where-Object { $_.Name -match '\A\d+(,\d+)?\z' } |
        Select-Object Name,PercentProcessorTime,PercentDPCTime,PercentInterruptTime,InterruptsPersec)
    $busiest = $cores | Where-Object { $null -ne $_.PercentProcessorTime } |
        Sort-Object PercentProcessorTime -Descending | Select-Object -First 1
    $total = $cpu | Where-Object Name -eq '_Total' | Select-Object -First 1

    $processClass = 'Win32_PerfFormattedData_PerfProc_Process'
    $active = @(Get-PCFixerCounterData $processClass @('Name','IDProcess','PercentProcessorTime','IODataBytesPersec','WorkingSetPrivate') -Filter 'IDProcess > 0' -Unavailable $Unavailable)
    $logical = [Math]::Max(1, [Environment]::ProcessorCount)
    $target = $null
    $background = @(foreach ($row in $active) {
        if ($row.Name -in @('_Total','Idle') -or $row.IDProcess -eq $PID) { continue }
        $item = [pscustomobject]@{
            Name = $row.Name
            ProcessId = $row.IDProcess
            CpuMachinePercent = $(if ($null -ne $row.PercentProcessorTime -and $row.PercentProcessorTime -le 100 * $logical) {
                [Math]::Round([double]$row.PercentProcessorTime / $logical, 2)
            })
            IoBytesPerSecond = $row.IODataBytesPersec
            PrivateWorkingSetBytes = $row.WorkingSetPrivate
        }
        if ($row.IDProcess -eq $TargetProcessId) { $target = $item }
        else { $item }
    })

    $gpuClass = 'Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory'
    $adapterMemory = @(Get-PCFixerCounterData $gpuClass @('Name','DedicatedUsage','SharedUsage') -Unavailable $Unavailable |
        Where-Object Name -match '\Aluid_0x[0-9a-f]+_0x[0-9a-f]+_phys_\d+\z' |
        Select-Object Name,DedicatedUsage,SharedUsage)
    $diskClass = 'Win32_PerfFormattedData_PerfDisk_PhysicalDisk'
    $disks = @(Get-PCFixerCounterData $diskClass @('Name','DiskBytesPersec','DiskTransfersPersec','CurrentDiskQueueLength','PercentIdleTime') -Unavailable $Unavailable |
        Where-Object Name -ne '_Total' | Select-Object Name,DiskBytesPersec,DiskTransfersPersec,CurrentDiskQueueLength,PercentIdleTime)
    $targetGpu = if ($TargetProcessId) { Get-PCFixerProcessGpu $TargetProcessId }

    [pscustomobject]@{
        LogicalProcessors = $cores
        BusiestLogicalProcessorPercent = $(if ($busiest) { $busiest.PercentProcessorTime })
        DpcCpuPercent = $(if ($total) { $total.PercentDPCTime })
        IsrCpuPercent = $(if ($total) { $total.PercentInterruptTime })
        InterruptsPerSecond = $(if ($total) { $total.InterruptsPersec })
        OtherCpuProcesses = @($background | Where-Object CpuMachinePercent -gt 0 | Sort-Object CpuMachinePercent -Descending | Select-Object -First 5)
        OtherIoProcesses = @($background | Where-Object IoBytesPerSecond -gt 0 | Sort-Object IoBytesPerSecond -Descending | Select-Object -First 5)
        AdapterMemory = $adapterMemory
        PhysicalDisks = $disks
        GameProcess = $target
        GameGpu = $targetGpu
    }
}

function Get-PCFixerGamingPreference {
    param([Microsoft.Win32.RegistryHive]$Hive, [string]$SubKey, [string]$Name)
    $key = $null
    $base = $null
    try {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($Hive, [Microsoft.Win32.RegistryView]::Default)
        $key = $base.OpenSubKey($SubKey, $false)
        if ($null -eq $key -or $key.GetValueNames() -notcontains $Name) {
            return [pscustomobject]@{ State = 'NoExplicitValue'; RegistryValue = $null }
        }
        if ($key.GetValueKind($Name) -eq [Microsoft.Win32.RegistryValueKind]::DWord) {
            return [pscustomobject]@{ State = 'ObservedValue'; RegistryValue = $key.GetValue($Name) }
        }
        [pscustomobject]@{ State = 'UnexpectedType'; RegistryValue = $null }
    }
    catch { [pscustomobject]@{ State = 'Unavailable'; RegistryValue = $null } }
    finally {
        if ($key) { $key.Dispose() }
        if ($base) { $base.Dispose() }
    }
}

function ConvertFrom-PCFixerDirectXSettings {
    param([AllowNull()][AllowEmptyString()][string]$Value)

    # Windows Settings stores the global graphics switches as "Name=0;Name=1;".
    $result = [ordered]@{ SwapEffectUpgradeEnable = $null; VRROptimizeEnable = $null; AutoHDREnable = $null }
    foreach ($entry in ([string]$Value -split ';')) {
        if ($entry -match '\A(SwapEffectUpgradeEnable|VRROptimizeEnable|AutoHDREnable)=([01])\z') {
            $result[$Matches[1]] = $Matches[2] -eq '1'
        }
    }
    [pscustomobject]$result
}

function Get-PCFixerDirectXPreference {
    $key = $null
    $value = $null
    $state = 'NoExplicitValue'
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\DirectX\UserGpuPreferences', $false)
        if ($key -and $key.GetValueNames() -contains 'DirectXUserGlobalSettings') {
            if ($key.GetValueKind('DirectXUserGlobalSettings') -eq [Microsoft.Win32.RegistryValueKind]::String) {
                $value = [string]$key.GetValue('DirectXUserGlobalSettings')
                $state = 'ObservedValue'
            }
            else { $state = 'UnexpectedType' }
        }
    }
    catch { $state = 'Unavailable' }
    finally { if ($key) { $key.Dispose() } }
    $settings = ConvertFrom-PCFixerDirectXSettings $value
    [pscustomobject]@{
        State = $state
        WindowedGameOptimizations = $settings.SwapEffectUpgradeEnable
        VariableRefreshOptimization = $settings.VRROptimizeEnable
        AutoHdr = $settings.AutoHDREnable
    }
}

function Get-PCFixerVirtualizationSecurity {
    $query = Invoke-PCFixerReadQuery {
        Get-CimInstance -Namespace root/Microsoft/Windows/DeviceGuard -ClassName Win32_DeviceGuard -OperationTimeoutSec 5 -ErrorAction Stop
    }
    $vbsRunning = $null
    $memoryIntegrity = $null
    if ($query.Available -and $query.Items.Count -eq 1) {
        $vbsRunning = $query.Items[0].VirtualizationBasedSecurityStatus -eq 2
        $memoryIntegrity = @($query.Items[0].SecurityServicesRunning) -contains 2
    }
    [pscustomobject]@{
        State = $(if ($null -ne $vbsRunning) { 'Observed' } else { 'Unavailable' })
        VbsRunning = $vbsRunning
        MemoryIntegrityRunning = $memoryIntegrity
    }
}

function Get-PCFixerPowerMode {
    param([int]$WindowsBuild, [string]$PowerLineStatus)

    if ($WindowsBuild -lt 22000) { return 'Unavailable' }
    try {
        if (-not ('PCFixer.GamingGraphics' -as [type])) {
            Add-Type -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'Native\GamingGraphics.cs') -ErrorAction Stop
        }
        $mode = [PCFixer.GamingGraphics]::ProbePowerMode($PowerLineStatus -eq 'Offline')
        switch ([string]$mode) {
            '961cc777-2547-4f9d-8174-7d86181b8a7a' { 'BestEfficiency' }
            '00000000-0000-0000-0000-000000000000' { 'Balanced' }
            'ded574b5-45a0-4f42-8737-46345c09c238' { 'BestPerformance' }
            default { 'Unavailable' }
        }
    }
    catch { 'Unavailable' }
}

function Get-PCFixerGamingFindings {
    param([int]$WindowsBuild, $GameMode, $BackgroundRecording, $DirectX, [string]$PowerMode)

    if ($GameMode -and $GameMode.State -eq 'ObservedValue' -and $GameMode.RegistryValue -eq 0) {
        [pscustomobject]@{ Section = 'Oyun'; Evidence = 'Oyun Modu bu kullanıcı için kapalı.'
            Review = 'Ayarlar > Oyun > Oyun Modu bölümünden açıp aynı oyun sahnesini önce ve sonra ölçün. Aynı anahtarla geri kapatılır.' }
    }
    if ($BackgroundRecording -and $BackgroundRecording.State -eq 'ObservedValue' -and $BackgroundRecording.RegistryValue -eq 1) {
        [pscustomobject]@{ Section = 'Oyun'; Evidence = 'Arka planda oyun kaydı açık. Kayıt tuşuna basılmasa da görüntü kodlanır.'
            Review = 'Geçmiş anları kaydetmeye ihtiyacınız yoksa Ayarlar > Oyun > Yakalamalar bölümünden kapatıp kare sürelerini karşılaştırın. Etki donanıma göre değişir.' }
    }
    if ($WindowsBuild -ge 22000 -and $DirectX -and $DirectX.WindowedGameOptimizations -eq $false) {
        [pscustomobject]@{ Section = 'GPU'; Evidence = 'Pencereli oyun iyileştirmeleri kapalı.'
            Review = 'DirectX 10/11 oyununu pencereli veya kenarlıksız oynuyorsanız Ayarlar > Sistem > Ekran > Grafik bölümünden açıp gecikmeyi ve kare sürelerini ölçün.' }
    }
    if ($PowerMode -eq 'BestEfficiency') {
        [pscustomobject]@{ Section = 'CPU/GPU'; Evidence = 'Windows güç modu en iyi güç verimliliğine ayarlı.'
            Review = 'Ayarlar > Sistem > Güç bölümünde Dengeli veya En iyi performans modunu aynı oyun sahnesiyle karşılaştırın.' }
    }
}

function Get-PCFixerPresentModeFindings {
    param($Frame, [int]$WindowsBuild, [AllowNull()]$WindowedOptimizations)

    if (-not $Frame.PSObject.Properties['PresentModes']) { return }
    $total = 0
    $copied = 0
    foreach ($mode in @($Frame.PresentModes | Where-Object { $null -ne $_ })) {
        $total += $mode.Count
        # PresentMon names for the copy (blt) presentation paths.
        if ($mode.Mode -in @('Composed: Copy with GPU GDI','Composed: Copy with CPU GDI')) { $copied += $mode.Count }
    }
    if ($total -eq 0 -or $copied * 2 -le $total) { return }
    $review = if ($WindowsBuild -ge 22000 -and $WindowedOptimizations -eq $true) {
        'Pencereli oyun iyileştirmeleri zaten açık. Oyunun grafik API sürümünü ve uygulamaya özel Grafik seçeneğini kontrol edin veya tam ekran seçeneğiyle aynı sahneyi yeniden kaydedin.'
    } elseif ($WindowsBuild -ge 22000) {
        'Oyun DirectX 10/11 ise Ayarlar > Sistem > Ekran > Grafik bölümünde Pencereli oyun iyileştirmelerini açıp aynı sahneyi yeniden kaydedin.'
    } else { 'Oyunun tam ekran seçeneğini açıp aynı sahneyi yeniden kaydedin.' }
    [pscustomobject]@{ Section = 'Görüntüleme'
        Evidence = ('Karelerin %{0:N0} kadarı kopyalamalı (blt) pencere yoluyla sunuldu.' -f (100.0 * $copied / $total))
        Review = $review }
}

function Get-PCFixerGamingEvents {
    param([ValidateRange(1,30)][int]$Days = 7, [datetime]$Since = [datetime]::Now.AddDays(-$Days), [datetime]$Until)
    $events = @(
        @{ Kind = 'ApplicationCrash'; Log = 'Application'; Provider = 'Application Error'; Id = 1000 }
        @{ Kind = 'ApplicationHang'; Log = 'Application'; Provider = 'Application Hang'; Id = 1002 }
        @{ Kind = 'DisplayDriverReset'; Log = 'System'; Provider = 'Display'; Id = 4101 }
        @{ Kind = 'CpuFirmwareFrequencyLimit'; Log = 'System'; Provider = 'Microsoft-Windows-Kernel-Processor-Power'; Id = 37 }
    )
    foreach ($event in $events) {
        $query = @{ LogName = $event.Log; ProviderName = $event.Provider; Id = $event.Id; StartTime = $Since }
        if ($Until -ne [datetime]::MinValue) { $query.EndTime = $Until }
        $observed = @()
        $availability = 'Available'
        try { $observed = @(Get-WinEvent -FilterHashtable $query -MaxEvents 101 -ErrorAction Stop) }
        catch {
            if (($_.FullyQualifiedErrorId -split ',')[0] -ne 'NoMatchingEventsFound') { $availability = 'Unavailable' }
        }
        if ($observed.Count -gt 100) { $availability = 'Partial' }
        [pscustomobject]@{
            Signal = $event.Kind
            Availability = $availability
            Count = $(if ($availability -ne 'Unavailable') { [Math]::Min(100, $observed.Count) } else { $null })
            LatestUtc = $(if ($observed.Count -and $observed[0].TimeCreated) { $observed[0].TimeCreated.ToUniversalTime().ToString('o') } else { $null })
        }
    }
}

function Get-PCFixerNvidiaThermal {
    $path = Join-Path ([Environment]::SystemDirectory) 'nvidia-smi.exe'
    if (-not [IO.File]::Exists($path)) { return }
    $process = $null
    try {
        $start = [Diagnostics.ProcessStartInfo]::new()
        $start.FileName = $path
        $start.Arguments = '--query-gpu=name,temperature.gpu,clocks_event_reasons.sw_thermal_slowdown,clocks_event_reasons.hw_thermal_slowdown,memory.used,memory.total,clocks.current.graphics,clocks.current.memory,power.draw,power.limit,clocks_event_reasons.sw_power_cap,clocks_event_reasons.hw_power_brake_slowdown --format=csv,noheader,nounits'
        $start.WorkingDirectory = [Environment]::SystemDirectory
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($start)
        $output = $process.StandardOutput.ReadToEndAsync()
        $errorText = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(2500)) {
            if (-not $process.HasExited) { $process.Kill() }
            return
        }
        if ($process.ExitCode -ne 0 -or -not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($output,$errorText), 500)) { return }
        foreach ($line in ($output.Result -split '\r?\n')) {
            $fields = $line -split ',\s*'
            if ($fields.Count -ne 12) { continue }
            $parsed = @{}
            foreach ($index in @(1,4,5,6,7,8,9)) {
                $number = 0.0
                if ([double]::TryParse($fields[$index], [Globalization.NumberStyles]::AllowDecimalPoint,
                    [Globalization.CultureInfo]::InvariantCulture, [ref]$number)) { $parsed[$index] = $number }
            }
            [pscustomobject]@{
                Name = Get-PCFixerDisplayText $fields[0]
                TemperatureCelsius = $parsed[1]
                SoftwareThermalLimit = $(if ($fields[2] -in @('Active','Not Active')) { $fields[2] -eq 'Active' })
                HardwareThermalLimit = $(if ($fields[3] -in @('Active','Not Active')) { $fields[3] -eq 'Active' })
                UsedMiB = $parsed[4]
                TotalMiB = $parsed[5]
                GraphicsClockMHz = $parsed[6]
                MemoryClockMHz = $parsed[7]
                PowerDrawWatts = $parsed[8]
                PowerLimitWatts = $parsed[9]
                SoftwarePowerCap = $(if ($fields[10] -in @('Active','Not Active')) { $fields[10] -eq 'Active' })
                HardwarePowerBrake = $(if ($fields[11] -in @('Active','Not Active')) { $fields[11] -eq 'Active' })
            }
        }
    }
    catch { }
    finally { if ($process) { $process.Dispose() } }
}

function Get-PCFixerGamingThermal {
    $zones = Invoke-PCFixerReadQuery {
        Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -Property CurrentTemperature,Active -OperationTimeoutSec 3 -ErrorAction Stop
    }
    $temperatures = @(foreach ($zone in $zones.Items) {
        if ($zone.Active -and $zone.CurrentTemperature -ge 2000 -and $zone.CurrentTemperature -le 4500) {
            [Math]::Round($zone.CurrentTemperature / 10.0 - 273.15, 1)
        }
    })
    $nvidia = @(Get-PCFixerNvidiaThermal)
    [pscustomobject]@{
        AcpiZoneTemperaturesCelsius = $temperatures
        CpuPackageTemperatureCelsius = $null
        NvidiaGpu = $nvidia
        State = $(if ($temperatures.Count -or $nvidia.Count) { 'Partial' } else { 'Unavailable' })
    }
}

function Get-PCFixerGamingSummary {
    param([object[]]$Samples)

    $fields = [ordered]@{
        CpuPercent = { $_.CpuPercent }
        BusiestLogicalProcessorPercent = { $_.Gaming.BusiestLogicalProcessorPercent }
        GpuBusiestEnginePercent = { $_.BusiestGpuEnginePercent }
        AvailableRamMiB = { $_.AvailableRamMiB }
        CommittedBytes = { $_.CommittedBytes }
        PagesReadFromDiskPerSecond = { $_.PagesReadFromDiskPerSecond }
        DiskBytesPerSecond = { $_.DiskBytesPerSecond }
        DiskQueueLength = { $_.DiskQueueLength }
        DpcCpuPercent = { $_.Gaming.DpcCpuPercent }
        IsrCpuPercent = { $_.Gaming.IsrCpuPercent }
        GameCpuMachinePercent = { if ($_.Gaming.GameProcess) { $_.Gaming.GameProcess.CpuMachinePercent } }
        GamePrivateWorkingSetBytes = { if ($_.Gaming.GameProcess) { $_.Gaming.GameProcess.PrivateWorkingSetBytes } }
        GameIoBytesPerSecond = { if ($_.Gaming.GameProcess) { $_.Gaming.GameProcess.IoBytesPerSecond } }
        GameBusiestGpuEnginePercent = { if ($_.Gaming.GameGpu) { $_.Gaming.GameGpu.BusiestEnginePercent } }
        GameLargestAdapterDedicatedBytes = { if ($_.Gaming.GameGpu) { $_.Gaming.GameGpu.LargestAdapterDedicatedBytes } }
        GameLargestAdapterSharedBytes = { if ($_.Gaming.GameGpu) { $_.Gaming.GameGpu.LargestAdapterSharedBytes } }
    }
    foreach ($field in $fields.GetEnumerator()) {
        $values = @($Samples | ForEach-Object $field.Value | Where-Object { $null -ne $_ })
        $stats = if ($values.Count) { $values | Measure-Object -Minimum -Maximum -Average }
        [pscustomobject]@{
            Metric = $field.Key
            Samples = $values.Count
            Average = $(if ($stats) { [Math]::Round($stats.Average, 3) })
            Minimum = $(if ($stats) { $stats.Minimum })
            Maximum = $(if ($stats) { $stats.Maximum })
        }
    }
}

function Get-PCFixerGamingGraphics {
    param([bool]$IsAdministrator, [int]$WindowsBuild)
    $vulkan = [pscustomobject]@{ State = if ($IsAdministrator) { 'RequiresStandardSession' } else { 'Unavailable' } }
    $direct3d = $null
    $overlays = @()
    $hardwareScheduling = @()
    $tearingSupported = $null
    try {
        if (-not ('PCFixer.GamingGraphics' -as [type])) {
            Add-Type -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'Native\GamingGraphics.cs') -ErrorAction Stop
        }
        try { $direct3d = [PCFixer.GamingGraphics]::ProbeDirect3D(-not $IsAdministrator) } catch { }
        try { $overlays = @([PCFixer.GamingGraphics]::ProbeOverlays()) } catch { }
        try { $tearingSupported = [PCFixer.GamingGraphics]::ProbeTearingSupport() } catch { }
        if ($WindowsBuild -ge 26100) {
            try { $hardwareScheduling = @([PCFixer.GamingGraphics]::ProbeHardwareScheduling()) } catch { }
        }
        # The loader may load registered user-mode driver libraries and implicit layers.
        if (-not $IsAdministrator) { $vulkan = [PCFixer.GamingGraphics]::ProbeVulkan() }
    }
    catch { }
    [pscustomobject]@{
        Direct3DDefaultAdapter = $direct3d
        Vulkan = $vulkan
        DxgiOverlayOutputs = $overlays
        HagsPreference = Get-PCFixerGamingPreference -Hive LocalMachine -SubKey 'SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name 'HwSchMode'
        HagsAdapters = $hardwareScheduling
        HagsEffectiveState = $(if (@($hardwareScheduling | Where-Object { $null -ne $_.Enabled }).Count) { 'ReportedByWddm' } else { 'CheckWindowsGraphicsSettings' })
        DxgiTearingSupported = $tearingSupported
        VrrEffectiveState = 'VerifyOnActiveDisplay'
        ResizableBarEffectiveState = 'VerifyInGpuDriver'
        ShaderCachePolicy = 'Preserve'
    }
}

function Get-PCFixerGamingAudit {
    param($Compatibility, $Profile, $Performance, [ValidateRange(1,30)][int]$EventDays = 7, $Reliability, [string]$DpcPath)

    $pageFiles = Invoke-PCFixerReadQuery {
        Get-CimInstance -ClassName Win32_PageFileUsage -Property AllocatedBaseSize,CurrentUsage,PeakUsage,TempPageFile -OperationTimeoutSec 3 -ErrorAction Stop |
            Select-Object AllocatedBaseSize,CurrentUsage,PeakUsage,TempPageFile
    }
    $devices = Invoke-PCFixerReadQuery {
        Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -Property Name,PNPClass,ConfigManagerErrorCode -OperationTimeoutSec 5 -ErrorAction Stop |
            ForEach-Object { [pscustomobject]@{
                Name = Get-PCFixerDisplayText $_.Name
                Class = Get-PCFixerDisplayText $_.PNPClass
                ErrorCode = $_.ConfigManagerErrorCode
            } }
    }
    if (-not $Reliability) { $Reliability = Get-PCFixerReliabilityAudit -Days $EventDays }
    $gameMode = Get-PCFixerGamingPreference -Hive CurrentUser -SubKey 'Software\Microsoft\GameBar' -Name 'AutoGameModeEnabled'
    $recording = Get-PCFixerGamingPreference -Hive CurrentUser -SubKey 'Software\Microsoft\Windows\CurrentVersion\GameDVR' -Name 'HistoricalCaptureEnabled'
    $directX = Get-PCFixerDirectXPreference
    $security = Get-PCFixerVirtualizationSecurity
    $powerMode = Get-PCFixerPowerMode -WindowsBuild $Compatibility.BuildNumber -PowerLineStatus $Profile.Hardware.Power.PowerLineStatus
    [pscustomobject]@{
        Graphics = Get-PCFixerGamingGraphics -IsAdministrator $Compatibility.IsAdministrator -WindowsBuild $Compatibility.BuildNumber
        DisplayRefresh = @(Get-PCFixerDisplayRefresh)
        GameModePreference = $gameMode
        BackgroundRecordingPreference = $recording
        DirectXPreference = $directX
        # Elevated sessions may run under another account, whose preferences differ from the player's.
        UserPreferenceScope = $(if ($Compatibility.IsAdministrator) { 'ElevatedAccount' } else { 'CurrentUser' })
        VirtualizationSecurity = $security
        PowerMode = $powerMode
        OptimizationFindings = @(Get-PCFixerGamingFindings -WindowsBuild $Compatibility.BuildNumber -GameMode $gameMode -BackgroundRecording $recording -DirectX $directX -PowerMode $powerMode)
        Power = $Profile.Hardware.Power
        PageFile = [pscustomobject]@{ AutomaticallyManaged = $Profile.Hardware.AutomaticPageFile; SourceAvailable = $pageFiles.Available; UsageMiB = $pageFiles.Items }
        Thermal = Get-PCFixerGamingThermal
        DeviceProblems = [pscustomobject]@{ SourceAvailable = $devices.Available; Items = $devices.Items }
        Events = @(Get-PCFixerGamingEvents -Days $EventDays)
        Reliability = $Reliability
        Summary = @(Get-PCFixerGamingSummary -Samples $Performance.Samples)
        OtherCpuProcesses = @($Performance.Samples | ForEach-Object { $_.Gaming.OtherCpuProcesses } | Group-Object ProcessId |
            ForEach-Object { $_.Group | Sort-Object CpuMachinePercent -Descending | Select-Object -First 1 } |
            Sort-Object CpuMachinePercent -Descending | Select-Object -First 5)
        OtherIoProcesses = @($Performance.Samples | ForEach-Object { $_.Gaming.OtherIoProcesses } | Group-Object ProcessId |
            ForEach-Object { $_.Group | Sort-Object IoBytesPerSecond -Descending | Select-Object -First 1 } |
            Sort-Object IoBytesPerSecond -Descending | Select-Object -First 5)
        UnavailableCounters = $Performance.UnavailableCounters
        FrameMeasurementState = 'GameCaptureRequired'
        InputDeviceLatencyState = 'ExternalMeasurementRequired'
        DpcIsrDurationState = $(if ($DpcPath) { 'ObservedFromWpaExport' } else { 'WpaTraceRequired' })
        DpcIsrRoutines = $(if ($DpcPath) { @(Measure-PCFixerDpcExport $DpcPath) })
    }
}

function Write-PCFixerGamingAudit {
    param($Gaming)
    Write-Host 'Oyun ve sistem performansı' -ForegroundColor Cyan
    $Gaming.Summary | Where-Object Samples -gt 0 | Format-Table -AutoSize | Out-Host
    Write-Host 'En fazla CPU kullanan işlemler' -ForegroundColor Cyan
    $Gaming.OtherCpuProcesses | Format-Table Name,ProcessId,CpuMachinePercent -AutoSize | Out-Host
    Write-Host 'En fazla G/Ç yapan işlemler' -ForegroundColor Cyan
    $Gaming.OtherIoProcesses | Format-Table Name,ProcessId,IoBytesPerSecond -AutoSize | Out-Host
    Write-PCFixerReport ($Gaming | Select-Object -ExcludeProperty Summary,OtherCpuProcesses,OtherIoProcesses,DisplayRefresh,OptimizationFindings -Property *)
    Write-PCFixerReport $Gaming.Graphics.Direct3DDefaultAdapter
    Write-PCFixerReport $Gaming.Graphics.Vulkan
    Write-PCFixerReport @($Gaming.Graphics.DxgiOverlayOutputs)
    Write-PCFixerReport @($Gaming.Graphics.HagsAdapters)
    Write-PCFixerReport @($Gaming.Thermal.NvidiaGpu)
    if ($Gaming.PSObject.Properties['DisplayRefresh']) { Write-PCFixerDisplayScreens $Gaming.DisplayRefresh }
    if ($Gaming.PSObject.Properties['OptimizationFindings'] -and @($Gaming.OptimizationFindings).Count) {
        Write-Host 'Ölçerek denenebilecek ayarlar' -ForegroundColor Cyan
        $Gaming.OptimizationFindings | Format-List Section,Evidence,Review | Out-Host
    }
    Write-Host 'FPS ve oyuna özgü gecikme için GameBenchmark kullanın. DPC/ISR sayaçları CPU zamanını gösterir.'
}

function Measure-PCFixerDpcExport {
    param([string]$Path)
    $file = Resolve-PCFixerLocalDataFile -Path $Path -Extension '.csv'
    if ([IO.FileInfo]::new($file).Length -gt 32MB) { throw 'WPA CSV dosyası 32 MiB sınırını aşıyor.' }
    $groups = @{}
    $count = 0
    Import-Csv -LiteralPath $file -Encoding UTF8 | ForEach-Object {
        $count++
        if ($count -gt 500000) { throw 'WPA CSV dosyası 500.000 olay sınırını aşıyor.' }
        $duration = 0.0
        if ($_.Type -notin @('DPC','ISR','Interrupt') -or $_.Module -notmatch '\A[A-Za-z0-9_.-]{1,160}\z' -or
            -not [double]::TryParse($_.DurationMs, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$duration) -or
            [double]::IsNaN($duration) -or [double]::IsInfinity($duration) -or $duration -lt 0 -or $duration -gt 3600000) {
            throw 'WPA CSV için Type, Module ve noktalı ondalık DurationMs alanları gerekir. Her satır tek bir olayı göstermelidir.'
        }
        $kind = if ($_.Type -eq 'DPC') { 'DPC' } else { 'ISR' }
        $key = "$kind/$($_.Module)"
        if (-not $groups.ContainsKey($key)) {
            if ($groups.Count -ge 1024) { throw 'WPA CSV dosyası 1024 grup sınırını aşıyor.' }
            $groups[$key] = [pscustomobject]@{ Type = $kind; Module = $_.Module; Durations = [Collections.Generic.List[double]]::new() }
        }
        $groups[$key].Durations.Add($duration)
    }
    if ($count -eq 0) { throw 'WPA CSV dosyasında DPC veya ISR olayı yok.' }
    $summaries = foreach ($item in $groups.Values) {
        $item.Durations.Sort()
        [pscustomobject]@{
            Type = $item.Type
            Module = $item.Module
            Count = $item.Durations.Count
            TotalMs = ($item.Durations | Measure-Object -Sum).Sum
            P95Ms = $item.Durations[[int][Math]::Ceiling($item.Durations.Count * 0.95) - 1]
            MaximumMs = $item.Durations[$item.Durations.Count - 1]
        }
    }
    $summaries | Sort-Object MaximumMs -Descending
}

function Read-PCFixerGameMeasurements {
    param([string]$Path)
    $document = Read-PCFixerLocalJson -Path $Path
    $allowed = @('GameLaunch','LevelLoad','MouseLatency','KeyboardLatency','ControllerLatency')
    $rows = @($document.Measurements | Where-Object { $null -ne $_ })
    if ($rows.Count -lt 1 -or $rows.Count -gt $allowed.Count) { throw 'Measurements alanı bir ile beş ölçüm grubu içermelidir.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($row in $rows) {
        $values = @($row.SamplesMs)
        if ($row.Kind -notin $allowed -or -not $seen.Add($row.Kind) -or
            $row.Method -isnot [string] -or $row.Method -notmatch '\A[^\p{Cc}\p{Cf}]{1,120}\z' -or
            [string]::IsNullOrWhiteSpace($row.Method) -or $values.Count -lt 2 -or $values.Count -gt 200) {
            throw 'Ölçüm türü, yöntem ve 2–200 milisaniye örneği gerekir.'
        }
        foreach ($value in $values) {
            if ($value -isnot [ValueType] -or $value -is [bool] -or -not ($value -gt 0 -and $value -le 3600000)) {
                throw 'Haricî ölçüm örnekleri pozitif milisaniye sayıları olmalıdır.'
            }
        }
        $ordered = @($values | Sort-Object)
        [pscustomobject]@{
            Kind = $allowed | Where-Object { $_ -eq $row.Kind }
            Method = $row.Method.Trim()
            SampleCount = $values.Count
            MedianMs = ($ordered[[int][Math]::Floor(($ordered.Count - 1) / 2.0)] + $ordered[[int][Math]::Ceiling(($ordered.Count - 1) / 2.0)]) / 2.0
            P95Ms = $ordered[[int][Math]::Ceiling($ordered.Count * 0.95) - 1]
        }
    }
}

function Get-PCFixerLongFrameContext {
    param($Frame, [object[]]$Samples)

    $frequency = [double][Diagnostics.Stopwatch]::Frequency
    foreach ($spike in $Frame.LongFrames) {
        $startQpc = $spike.Qpc - ($spike.FrameTimeMs * $frequency / 1000.0)
        if ($Frame.PSObject.Properties['FrameClock']) {
            $position = [Array]::BinarySearch($Frame.FrameClock, [long]$spike.Qpc)
            if ($position -eq 0) { $startQpc = $Frame.FirstPresentQpc }
            elseif ($position -gt 0) { $startQpc = $Frame.FrameClock[$position - 1] }
        }
        $matches = @(for ($index = 0; $index -lt $Samples.Count; $index++) {
            $sample = $Samples[$index]
            if ($sample.PSObject.Properties['StutterCounters']) {
                $matched = @($sample.StutterCounters.PSObject.Properties.Value | Where-Object {
                    $_ -and $_.StartQpc -ge $Frame.FirstPresentQpc -and $_.EndQpc -le $Frame.LastPresentQpc -and
                        $_.EndQpc -gt $startQpc -and ($_.StartQpc -lt $spike.Qpc -or
                            ($_.StartQpc -eq $spike.Qpc -and $_.EndQpc -eq $spike.Qpc))
                })
                if ($matched.Count) { $index }
            }
            elseif ($sample.StartQpc -lt $spike.Qpc -and $sample.EndQpc -gt $startQpc) { $index }
        })
        $nearby = $null
        $relation = 'NoNearbySample'
        if ($matches.Count) {
            $relation = 'OverlapsFrame'
            $nearby = $Samples[$matches[-1]]
        }
        else {
            $nearby = $Samples | Where-Object {
                $times = if ($_.PSObject.Properties['StutterCounters']) {
                    $_.StutterCounters.PSObject.Properties.Value | Where-Object { $_ -and $_.StartQpc -ge $Frame.FirstPresentQpc } | ForEach-Object EndQpc
                } else { $_.EndQpc }
                @($times | Where-Object { $null -ne $_ -and $_ -le $startQpc -and ($startQpc - $_) -le 2 * $frequency }).Count -gt 0
            } | Select-Object -Last 1
            if ($nearby) { $relation = 'PrecedesFrame' }
        }
        [pscustomobject]@{
            OffsetSeconds = [Math]::Round(($spike.Qpc - $Frame.FirstPresentQpc) / $frequency, 3)
            FrameTimeMs = $spike.FrameTimeMs
            SampleRelation = $relation
            NearbySample = $nearby
            SampleIndices = $matches
        }
    }
}

function Get-PCFixerGameResourceSignals {
    param([object[]]$Samples)
    $observations = [ordered]@{
        GameGpuEngineAtLeast95Percent = { $_.Gaming.GameGpu -and $_.Gaming.GameGpu.BusiestEnginePercent -ge 95 }
        LogicalCpuAtLeast95Percent = { $_.Gaming.BusiestLogicalProcessorPercent -ge 95 }
        NvidiaGpuMemoryAtLeast95Percent = { @($_.NvidiaThermal | Where-Object { $_.TotalMiB -gt 0 -and $_.UsedMiB -ge 0.95 * $_.TotalMiB }).Count -gt 0 }
        NvidiaThermalLimit = { @($_.NvidiaThermal | Where-Object { $_.SoftwareThermalLimit -or $_.HardwareThermalLimit }).Count -gt 0 }
        NvidiaHardwarePowerBrake = { @($_.NvidiaThermal | Where-Object HardwarePowerBrake -eq $true).Count -gt 0 }
        NvidiaSoftwarePowerCap = { @($_.NvidiaThermal | Where-Object SoftwarePowerCap -eq $true).Count -gt 0 }
        MemoryCommitAtLeast90Percent = { $_.CommitLimitBytes -gt 0 -and $_.CommittedBytes -ge 0.90 * $_.CommitLimitBytes }
        LowAvailableRamWithPagingReads = { $null -ne $_.AvailableRamMiB -and $_.AvailableRamMiB -lt 1024 -and $_.PagesReadFromDiskPerSecond -gt 0 }
        DiskActiveWithQueue = {
            @($_.Gaming.PhysicalDisks | Where-Object { $null -ne $_.PercentIdleTime -and $_.PercentIdleTime -le 5 -and $_.CurrentDiskQueueLength -ge 2 }).Count -gt 0
        }
    }
    foreach ($item in $observations.GetEnumerator()) {
        $scope = $Samples
        if ($item.Key -like 'Nvidia*') { $scope = @($Samples | Where-Object { $_.PSObject.Properties['NvidiaThermal'] -and $_.NvidiaThermal }) }
        $hits = @($scope | Where-Object $item.Value).Count
        if ($hits) { [pscustomobject]@{ Signal = $item.Key; MatchingSamples = $hits; TotalSamples = $scope.Count } }
    }
}

function Get-PCFixerGameStutterDiagnosis {
    param($Frame, [object[]]$Samples, [object[]]$LongFrameContext)

    $threshold = $Frame.Pacing.RelativeHitchThresholdMs
    $frequency = [double][Diagnostics.Stopwatch]::Frequency
    $hitches = @($LongFrameContext | Where-Object FrameTimeMs -ge $threshold | Sort-Object OffsetSeconds)
    $overlap = [Collections.Generic.HashSet[int]]::new()
    $frames = @(foreach ($hitch in $hitches) {
        foreach ($index in $hitch.SampleIndices) { $null = $overlap.Add($index) }
        $lastSample = if ($hitch.SampleIndices.Count) { $Samples[$hitch.SampleIndices[-1]] }
        [pscustomobject]@{
            OffsetSeconds = $hitch.OffsetSeconds; FrameTimeMs = [Math]::Round($hitch.FrameTimeMs, 2); SampleRelation = $hitch.SampleRelation
            SampleIndices = $hitch.SampleIndices
            SampleEndSeconds = $(if ($lastSample) { [Math]::Round(($lastSample.EndQpc - $Frame.FirstPresentQpc) / $frequency, 4) })
        }
    })

    $timeline = @(for ($index = 0; $index -lt $Samples.Count; $index++) {
        $sample = $Samples[$index]
        $gameGpu = $sample.Gaming.GameGpu
        $values = [ordered]@{
            StartSeconds = [Math]::Round(($sample.StartQpc - $Frame.FirstPresentQpc) / $frequency, 4)
            EndSeconds = [Math]::Round(($sample.EndQpc - $Frame.FirstPresentQpc) / $frequency, 4)
            LinkedToLongFrame = $overlap.Contains($index)
            CpuPeakPercent = $sample.Gaming.BusiestLogicalProcessorPercent
            GameGpuPercent = $(if ($gameGpu) { $gameGpu.BusiestEnginePercent } else { $null })
            AvailableRamMiB = $sample.AvailableRamMiB
            DiskQueueLength = $sample.DiskQueueLength
            DiskMiBPerSecond = $(if ($null -ne $sample.DiskBytesPerSecond) { [Math]::Round($sample.DiskBytesPerSecond / 1MB, 2) } else { $null })
        }
        $starts = [ordered]@{}
        $ends = [ordered]@{}
        if ($sample.PSObject.Properties['StutterCounters']) {
            foreach ($metric in $sample.StutterCounters.PSObject.Properties) {
                $window = $metric.Value
                $starts[$metric.Name] = $ends[$metric.Name] = $null
                if ($window -and $window.StartQpc -ge $Frame.FirstPresentQpc -and
                    $window.EndQpc -gt $Frame.FirstPresentQpc -and $window.EndQpc -le $Frame.LastPresentQpc) {
                    $values[$metric.Name] = [Math]::Round([double]$window.Value, 2)
                    $starts[$metric.Name] = [Math]::Round(($window.StartQpc - $Frame.FirstPresentQpc) / $frequency, 4)
                    $ends[$metric.Name] = [Math]::Round(($window.EndQpc - $Frame.FirstPresentQpc) / $frequency, 4)
                }
            }
        }
        $values['CounterStartSeconds'] = [pscustomobject]$starts
        $values['CounterSeconds'] = [pscustomobject]$ends
        [pscustomobject]$values
    })

    $resources = @(
        @{ Metric = 'CpuPeakPercent'; Label = 'En yoğun mantıksal işlemci (%)'; LoadDirection = 1; Change = 10; Limit = 95
            Tip = 'Aynı rotayı kalabalık veya görüş mesafesi ayarını bir kademe düşürerek tekrar ölçün.' }
        @{ Metric = 'GameGpuPercent'; Label = 'Oyunun en yoğun GPU motoru (%)'; LoadDirection = 1; Change = 10; Limit = 95
            Tip = 'Aynı rotayı render çözünürlüğünü bir kademe düşürerek tekrar ölçün.' }
        @{ Metric = 'AvailableRamMiB'; Label = 'Kullanılabilir RAM (MiB)'; LoadDirection = -1; Change = 512; Limit = 1024
            Tip = 'Bellek kullanan bir arka plan uygulamasını kapatıp aynı rotayı tekrar ölçün.' }
        @{ Metric = 'DiskQueueLength'; Label = 'Toplam disk kuyruğu'; LoadDirection = 1; Change = 1; Limit = 2
            Tip = 'Aynı bölgeyi ikinci kez yükleyip disk kuyruğunu ve kare sürelerini karşılaştırın.' }
    )
    $findings = @(foreach ($resource in $resources) {
        $key = $resource.Metric
        $withHitch = [Collections.Generic.List[double]]::new()
        $other = [Collections.Generic.List[double]]::new()
        $seen = [Collections.Generic.HashSet[long]]::new()
        $withoutTime = 0
        for ($index = 0; $index -lt $Samples.Count; $index++) {
            $sample = $Samples[$index]
            $value = $timeline[$index].$key
            if ($null -eq $value) { continue }
            $linked = $overlap.Contains($index)
            if ($sample.PSObject.Properties['StutterCounters']) {
                $window = $sample.StutterCounters.$key
                if (-not $window -or $window.StartQpc -lt $Frame.FirstPresentQpc -or
                    $window.EndQpc -le $Frame.FirstPresentQpc -or $window.EndQpc -gt $Frame.LastPresentQpc) { $withoutTime++; continue }
                if (-not $seen.Add($window.EndQpc)) { continue }
                $value = $window.Value
                $first = [Array]::BinarySearch($Frame.FrameClock, [long]$window.StartQpc)
                if ($first -lt 0) { $first = -bnot $first }
                # A window starting at a present can affect the following frame. A point at that present belongs to the frame ending there.
                elseif ($window.StartQpc -lt $window.EndQpc) { $first++ }
                $last = [Array]::BinarySearch($Frame.FrameClock, [long]$window.EndQpc)
                if ($last -lt 0) { $last = -bnot $last }
                $linked = [Array]::IndexOf($Frame.HitchMask, $true, $first, ($last - $first + 1)) -ge 0
            }
            elseif (-not $linked -and $Frame.Pacing.RelativeHitchCount -gt $hitches.Count) { $withoutTime++; continue }
            if ($linked) { $withHitch.Add($value) }
            else { $other.Add($value) }
        }
        $near = if ($withHitch.Count) { ($withHitch | Measure-Object -Average).Average }
        $baseline = if ($other.Count) { ($other | Measure-Object -Average).Average }
        $direction = $resource.LoadDirection
        $increased = $null -ne $near -and $null -ne $baseline -and ($near - $baseline) * $direction -ge $resource.Change
        $high = $null -ne $near -and ($near - $resource.Limit) * $direction -ge 0
        $state = if (-not ($withHitch.Count + $other.Count) -and $withoutTime) { 'Sayaç zamanı doğrulanamadı' }
            elseif (-not ($withHitch.Count + $other.Count)) { 'Sayaç okunamadı' }
            elseif (-not $withHitch.Count) { 'Takılmayla eşleşen veri yok' }
            elseif ($increased) { 'Takılmayla kesişen ölçümlerde yük daha yüksek' }
            elseif ($high) { 'Takılmayla kesişen ölçümlerde yüksek yük' }
            elseif (-not $other.Count) { 'Karşılaştırma örneği yok' }
            else { 'Belirgin yük artışı gözlenmedi' }
        [pscustomobject]@{
            Resource = $resource.Label; State = $state
            DuringHitch = $(if ($null -ne $near) { [Math]::Round($near, 2) } else { $null })
            OtherSamples = $(if ($null -ne $baseline) { [Math]::Round($baseline, 2) } else { $null })
            HitchSampleCount = $withHitch.Count; OtherSampleCount = $other.Count; UnmatchedTimestampCount = $withoutTime
            NextStep = $(if ($increased -or $high) { $resource.Tip } else { $null })
        }
    })
    [pscustomobject]@{
        ThresholdMs = [Math]::Round($threshold, 2); HitchCount = $Frame.Pacing.RelativeHitchCount
        LinkedSamples = $overlap.Count; LongFrames = $frames; Timeline = $timeline; Resources = $findings
        TimingDetail = 'Anlık ölçümler kendi zamanıyla, CPU/GPU kullanımı ve aktarım hızı iki ham sayaç örneği arasındaki ölçüm aralığıyla eşleşir. Ortalama yükün hangi karede yoğunlaştığı belirlenemez.'
        NextStep = 'Takılmanın yaşandığı sahneyi aynı ayarlarla yeniden ölçün. Ardından tek bir ayarı değiştirip kare sürelerini karşılaştırın.'
    }
}

function Start-PCFixerFrameCapture {
    param([string]$Executable, [string]$Path, [int]$TargetId, [int]$Seconds, [int]$DelaySeconds)

    # Use a unique ETW session and a temporary output so a concurrent run cannot overwrite a capture.
    $session = 'PCFixer-' + [guid]::NewGuid().ToString('N')
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Executable
    $start.Arguments = '--process_id {0} --v1_metrics --qpc_time --timed {1} --delay {2} --terminate_after_timed --terminate_on_proc_exit --no_console_stats --session_name {3} --output_file "{4}"' -f $TargetId,$Seconds,$DelaySeconds,$session,$Path
    $start.WorkingDirectory = [Environment]::SystemDirectory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $child = [Diagnostics.Process]::Start($start)
    try {
        [pscustomobject]@{ Process = $child; Session = $session; Output = $child.StandardOutput.ReadToEndAsync(); Errors = $child.StandardError.ReadToEndAsync() }
    }
    catch {
        try { if (-not $child.HasExited) { $child.Kill() } }
        finally { $child.Dispose() }
        throw
    }
}

function Stop-PCFixerExpiredFrameCapture {
    param($Capture)

    if ($Capture.Process.HasExited) { return }
    try { $Capture.Process.Kill() }
    catch [InvalidOperationException] { if (-not $Capture.Process.HasExited) { throw } }
    if (-not $Capture.Process.WaitForExit(2000)) { return }

    # An interrupted collector can leave an ETW session alive. Stop only the name generated for this capture.
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path ([Environment]::SystemDirectory) 'logman.exe'
    $start.Arguments = "stop $($Capture.Session) -ets"
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $cleanup = $null
    try {
        $cleanup = [Diagnostics.Process]::Start($start)
        $null = $cleanup.StandardOutput.ReadToEndAsync()
        $null = $cleanup.StandardError.ReadToEndAsync()
        if (-not $cleanup.WaitForExit(2000) -and -not $cleanup.HasExited) { $cleanup.Kill() }
    } catch { }
    finally { if ($cleanup) { $cleanup.Dispose() } }
}

function Invoke-PCFixerGamingBenchmark {
    param([int]$TargetId, [string]$FramePath, [string]$SwapChain, [int]$Seconds, [scriptblock]$Progress, [string]$MeasurementsPath,
        [string]$PresentMonPath, [ValidateRange(0,30)][int]$CaptureDelaySeconds = 5, [switch]$DiagnoseStutter)

    $capture = $null
    $temporary = $null
    $process = Get-Process -Id $TargetId -ErrorAction Stop
    try {
        $application = $process.ProcessName + '.exe'
        $startTime = $process.StartTime.ToUniversalTime()
        $source = Resolve-PCFixerLocalDataFile -Path $FramePath -Extension '.csv' -AllowMissingLeaf
        if ([IO.File]::Exists($source)) { throw 'Oyun benchmarkı için henüz oluşturulmamış bir CSV yolu seçin.' }
        $stopCapture = $null
        $sampleSeconds = $Seconds
        if ($PresentMonPath) {
            if ((Get-PCFixerCompatibility).IsAdministrator) {
                throw 'PresentMon yürütülebilir dosyasını PCFixer ile başlatmak için standart CMD kullanın.'
            }
            $executable = Resolve-PCFixerLocalDataFile -Path $PresentMonPath -Extension '.exe'
            if ([IO.Path]::GetFileName($executable) -notmatch '\APresentMon[-\w.]*\.exe\z') {
                throw 'PresentMon konsol uygulamasının yürütülebilir dosyasını seçin.'
            }
            $temporary = [IO.Path]::Combine([IO.Path]::GetDirectoryName($source), 'PCFixer-' + [guid]::NewGuid().ToString('N') + '.csv')
            $sampleSeconds = [Math]::Min(300, $Seconds + $CaptureDelaySeconds + 8)
            $stopCapture = { $capture.Process.HasExited }
        }
        $startThermal = Get-PCFixerGamingThermal
        $initialPower = Get-PCFixerPowerAssessment
        $startQpc = [Diagnostics.Stopwatch]::GetTimestamp()
        if ($PresentMonPath) {
            $capture = Start-PCFixerFrameCapture $executable $temporary $TargetId $Seconds $CaptureDelaySeconds
            if ($Progress) { $null = & $Progress 0 "Kayıt $CaptureDelaySeconds saniye sonra başlayacak. Oyuna dönün." }
        } elseif ($Progress) {
            $null = & $Progress 0 'Sayaçlar başlıyor. PresentMon kaydını ve oyun senaryosunu çalıştırın.'
        }
        $live = Get-PCFixerSystemPerformance -Gaming -TargetProcessId $TargetId -DurationSeconds $sampleSeconds -Progress $Progress -StopRequested $stopCapture -StutterCounters:$DiagnoseStutter
        if ($capture) {
            $remainingMs = [Math]::Max(0, [int](($Seconds + $CaptureDelaySeconds + 8) * 1000 -
                1000 * ([Diagnostics.Stopwatch]::GetTimestamp() - $startQpc) / [double][Diagnostics.Stopwatch]::Frequency))
            if (-not $capture.Process.WaitForExit($remainingMs)) { throw 'PresentMon süre sınırı içinde tamamlanmadı.' }
            $tasks = [Threading.Tasks.Task[]]@($capture.Errors,$capture.Output)
            if (-not [Threading.Tasks.Task]::WaitAll($tasks, 1000)) { throw 'PresentMon çıktısı tamamlanmadı.' }
            if ($capture.Process.ExitCode -ne 0 -or -not [IO.File]::Exists($temporary)) {
                $detail = Get-PCFixerDisplayText (($capture.Errors.Result + ' ' + $capture.Output.Result).Trim())
                if (-not $detail) { $detail = 'Konsol tanı iletisi alınamadı. Windows ETW erişimini ve PresentMon sürümünü doğrulayın.' }
                throw "PresentMon CSV oluşturamadı (çıkış $($capture.Process.ExitCode)). $detail"
            }
            [IO.File]::Move($temporary, $source)
        }
        $endQpc = [Diagnostics.Stopwatch]::GetTimestamp()
        $finalPower = Get-PCFixerPowerAssessment
        $process.Refresh()
        if ($process.HasExited -or $process.StartTime.ToUniversalTime() -ne $startTime) { throw 'Oyun işlemi ölçüm tamamlanmadan kapandı veya değişti.' }
        if ($Progress) { $null = & $Progress 99 'Kare ve sayaç zaman çizelgeleri eşleştiriliyor.' }
        $selector = @{ Path = $source; Format = 'PresentMon'; Metric = 'Presented'; Application = $application; ProcessId = $TargetId }
        if ($SwapChain) { $selector.SwapChain = $SwapChain }
        $frames = Measure-PCFixerFrameCsv @selector -IncludeFrameClock:$DiagnoseStutter
        if ($frames.TimestampColumn -ne 'TimeInQPC' -or $frames.FirstPresentQpc -lt $startQpc -or $frames.LastPresentQpc -gt $endQpc) {
            throw 'Yerel TimeInQPC kayıt penceresi sayaç oturumunun içine sığmalıdır. PresentMon için --v1_metrics --qpc_time kullanın.'
        }
        $samples = @($live.Samples | Where-Object { $_.StartQpc -ge $frames.FirstPresentQpc -and $_.EndQpc -le $frames.LastPresentQpc })
        if ($samples.Count -lt 2) { throw 'Kare kaydıyla eşleşen en az iki tamamlanmış sayaç örneği gerekir.' }
        $endThermal = Get-PCFixerGamingThermal
        $windowsBuild = (Get-PCFixerCompatibility).BuildNumber
        $benchmark = [pscustomobject]@{
            Schema = 'PCFixer.GameBenchmark.1'
            WindowsBuild = $windowsBuild
            StartedUtc = $live.StartedUtc.ToString('o')
            FinishedUtc = $live.FinishedUtc.ToString('o')
            StartPower = $initialPower
            EndPower = $finalPower
            Frame = $frames
            CaptureMode = $(if ($capture) { 'PCFixerPresentMon' } else { 'ExternalPresentMon' })
            SampleCount = $samples.Count
            Summary = @(Get-PCFixerGamingSummary $samples)
            ResourceSignals = @(Get-PCFixerGameResourceSignals $samples)
            UnavailableCounters = $live.UnavailableCounters
            ThermalBefore = $startThermal
            ThermalAfter = $endThermal
            ThermalDuring = @($samples | Where-Object { $_.PSObject.Properties['NvidiaThermal'] } |
                ForEach-Object { if ($_.NvidiaThermal.Count) { [pscustomobject]@{ Qpc = $_.EndQpc; Gpu = $_.NvidiaThermal } } })
            StabilityEvents = @(Get-PCFixerGamingEvents -Since $live.StartedUtc -Until $live.FinishedUtc)
            LongFrameContext = @(Get-PCFixerLongFrameContext $frames $samples)
            ExternalMeasurements = @(if ($MeasurementsPath) { Read-PCFixerGameMeasurements $MeasurementsPath })
            PresentationFindings = @(Get-PCFixerPresentModeFindings -Frame $frames -WindowsBuild $windowsBuild -WindowedOptimizations (Get-PCFixerDirectXPreference).WindowedGameOptimizations)
        }
        if ($DiagnoseStutter) {
            $stutterSamples = @($live.Samples | Where-Object { $_.EndQpc -ge $frames.FirstPresentQpc -and $_.StartQpc -le $frames.LastPresentQpc })
            $stutter = Get-PCFixerGameStutterDiagnosis -Frame $frames -Samples $stutterSamples -LongFrameContext @(Get-PCFixerLongFrameContext $frames $stutterSamples)
            $frames.PSObject.Properties.Remove('FrameClock')
            $frames.PSObject.Properties.Remove('HitchMask')
            $benchmark | Add-Member -NotePropertyName Stutter -NotePropertyValue $stutter
        }
        $benchmark
        if ($Progress) { $null = & $Progress 100 'Oyun raporu hazır.' }
    }
    finally {
        try {
            if ($capture) {
                try { Stop-PCFixerExpiredFrameCapture $capture }
                finally { $capture.Process.Dispose() }
            }
        } finally {
            $process.Dispose()
            if ($temporary -and [IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
        }
    }
}

function Export-PCFixerGamingJson {
    param($Report, [string]$Path)
    $destination = Resolve-PCFixerLocalDataFile -Path $Path -Extension '.json' -AllowMissingLeaf
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $Report -Depth 12))
    $stream = [IO.File]::Open($destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length) }
    finally { $stream.Dispose() }
}

function Read-PCFixerGamingTelemetry {
    param(
        [string]$Path, [string]$WindowsBuild, [string]$RequiredPowerPlan,
        [datetime]$NotBefore = [datetime]::MinValue, [datetime]$NotAfter = [datetime]::MaxValue
    )
    $local = Resolve-PCFixerLocalDataFile -Path $Path -Extension '.json'
    $info = [IO.FileInfo]::new($local)
    if ($info.CreationTimeUtc -lt $NotBefore -or $info.LastWriteTimeUtc -gt $NotAfter) {
        throw 'Sonraki sayaç raporu etkin deneme sırasında ve kabulden önce yazılmış olmalıdır.'
    }
    $report = Read-PCFixerLocalJson -Path $local -MaximumBytes 4MB
    $target = $report.Frame
    if ($report.Schema -cne 'PCFixer.GameBenchmark.1' -or [string]$report.WindowsBuild -cne $WindowsBuild -or
        $report.SampleCount -isnot [int] -or $report.SampleCount -lt 2 -or $report.SampleCount -gt 300 -or
        $target.Application -isnot [string] -or [string]::IsNullOrWhiteSpace($target.Application) -or
        $target.Application.Length -gt 260 -or $target.Application -match '[\p{Cc}\p{Cf}]' -or
        $target.ProcessId -isnot [int] -or $target.ProcessId -lt 1 -or $target.SwapChain -isnot [string] -or
        $target.FileSha256 -cnotmatch '\A[0-9A-F]{64}\z' -or $target.IntervalSha256 -cnotmatch '\A[0-9A-F]{64}\z') {
        throw 'GameBenchmark raporu geçersiz veya bildirimin Windows derlemesiyle eşleşmiyor.'
    }
    $target.SwapChain = ConvertTo-PCFixerSwapChain $target.SwapChain
    if ($RequiredPowerPlan -and ($report.StartPower.ActiveSchemeId -ne $RequiredPowerPlan -or $report.EndPower.ActiveSchemeId -ne $RequiredPowerPlan -or
        $report.StartPower.PowerLineStatus -ne 'Online' -or $report.EndPower.PowerLineStatus -ne 'Online')) {
        throw 'GameBenchmark kaydının başında ve sonunda beklenen güç planı ve priz gücü doğrulanamadı.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $report.Summary) {
        if ($row.Metric -isnot [string] -or -not $seen.Add($row.Metric) -or $row.Samples -isnot [int] -or
            $row.Samples -lt 0 -or $row.Samples -gt $report.SampleCount -or
            ($row.Samples -gt 0 -and ($row.Average -isnot [ValueType] -or $row.Average -is [bool] -or
                [double]::IsNaN($row.Average) -or [double]::IsInfinity($row.Average) -or $row.Average -lt 0))) {
            throw 'GameBenchmark sayaç raporunda geçersiz ölçüm bulundu.'
        }
    }
    $report
}

function Get-PCFixerBenchmarkThermalState {
    param([object[]]$Runs)
    $observed = $false
    foreach ($run in $Runs) {
        foreach ($sample in $run.ThermalDuring) {
            foreach ($gpu in $sample.Gpu) {
                if ($gpu.SoftwareThermalLimit -eq $true -or $gpu.HardwareThermalLimit -eq $true) { return 'LimitObserved' }
                if ($gpu.SoftwareThermalLimit -eq $false -and $gpu.HardwareThermalLimit -eq $false) { $observed = $true }
            }
        }
    }
    if ($observed) { return 'NoLimitInSamples' }
    'Unavailable'
}

function Compare-PCFixerGameExternalMeasurements {
    param([object[]]$Before, [object[]]$After)
    $oldRows = @($Before | ForEach-Object { if ($_.PSObject.Properties['ExternalMeasurements']) { $_.ExternalMeasurements } })
    $newRows = @($After | ForEach-Object { if ($_.PSObject.Properties['ExternalMeasurements']) { $_.ExternalMeasurements } })
    foreach ($kind in @($oldRows + $newRows | Select-Object -ExpandProperty Kind -Unique)) {
        $old = @($oldRows | Where-Object Kind -eq $kind)
        $new = @($newRows | Where-Object Kind -eq $kind)
        $method = ($old + $new | Select-Object -First 1).Method
        if ($old.Count -ne $Before.Count -or $new.Count -ne $After.Count -or @($old + $new | Where-Object { $_.Method -cne $method }).Count) {
            [pscustomobject]@{ Kind = $kind; State = 'Unmatched'; Regression = $false }
            continue
        }
        $oldSummary = Get-PCFixerFrameGroupSummary $old -Properties @('MedianMs','P95Ms')
        $newSummary = Get-PCFixerFrameGroupSummary $new -Properties @('MedianMs','P95Ms')
        $floor = if ($kind -in @('GameLaunch','LevelLoad')) { 50.0 } else { 1.0 }
        [pscustomobject]@{
            Kind = $kind
            State = 'Measured'
            Method = $method
            BeforeMedianMs = $oldSummary.MedianMs
            AfterMedianMs = $newSummary.MedianMs
            BeforeP95Ms = $oldSummary.P95Ms
            AfterP95Ms = $newSummary.P95Ms
            Regression = ($newSummary.MedianMs - $oldSummary.MedianMs -gt [Math]::Max($floor, $oldSummary.MedianMs * 0.05) -or
                $newSummary.P95Ms - $oldSummary.P95Ms -gt [Math]::Max($floor, $oldSummary.P95Ms * 0.05))
        }
    }
}

function Add-PCFixerGamingTelemetryComparison {
    param($Comparison, [object[]]$Before, [object[]]$After)
    $metrics = @($Before | ForEach-Object { $_.Summary } | Select-Object -ExpandProperty Metric -Unique)
    $rows = @(foreach ($metric in $metrics) {
        $baseline = @($Before | ForEach-Object { $_.Summary | Where-Object { $_.Metric -ceq $metric -and $_.Samples -ge 2 } })
        $candidate = @($After | ForEach-Object { $_.Summary | Where-Object { $_.Metric -ceq $metric -and $_.Samples -ge 2 } })
        if ($baseline.Count -ne $Before.Count -or $candidate.Count -ne $After.Count) { continue }
        $beforeValue = (Get-PCFixerFrameGroupSummary -Measurements $baseline -Properties @('Average')).Average
        $afterValue = (Get-PCFixerFrameGroupSummary -Measurements $candidate -Properties @('Average')).Average
        [pscustomobject]@{ Metric = $metric; Before = $beforeValue; After = $afterValue; Delta = $afterValue - $beforeValue }
    })
    $beforeThermal = Get-PCFixerBenchmarkThermalState $Before
    $afterThermal = Get-PCFixerBenchmarkThermalState $After
    $hardwarePowerBrake = @($After | ForEach-Object { $_.ThermalDuring } | ForEach-Object { $_.Gpu } |
        Where-Object { $_.PSObject.Properties['HardwarePowerBrake'] -and $_.HardwarePowerBrake -eq $true }).Count -gt 0
    $driverReset = @($After | ForEach-Object { if ($_.PSObject.Properties['StabilityEvents']) { $_.StabilityEvents } } |
        Where-Object { $_.Signal -eq 'DisplayDriverReset' -and $_.Count -is [int] -and $_.Count -gt 0 }).Count -gt 0
    $external = @(Compare-PCFixerGameExternalMeasurements $Before $After)
    $required = @('CpuPercent','GpuBusiestEnginePercent','AvailableRamMiB','DiskBytesPerSecond')
    $missing = @($required | Where-Object { $_ -notin @($rows | Select-Object -ExpandProperty Metric) })
    $Comparison | Add-Member -NotePropertyName Telemetry -NotePropertyValue ([pscustomobject]@{
        Metrics = $rows; ThermalBefore = $beforeThermal; ThermalAfter = $afterThermal; MissingRequiredMetrics = $missing
        ExternalMeasurements = $external
        HardwarePowerBrakeObserved = $hardwarePowerBrake
        DisplayDriverResetObserved = $driverReset
    })
    if ($Comparison.EvidencePassed -and ($afterThermal -eq 'LimitObserved' -or $missing.Count)) {
        $Comparison.EvidencePassed = $false
        $Comparison.EvidenceReason = if ($afterThermal -eq 'LimitObserved') {
            'Sonraki oyun ölçümünde GPU sıcaklık kısıtlaması görüldü.'
        } else { 'En az bir tekrarda CPU, GPU, RAM veya disk sayaç verisi yetersiz.' }
    }
    if ($Comparison.EvidencePassed -and @($external | Where-Object { $_.Regression -or $_.State -eq 'Unmatched' }).Count) {
        $Comparison.EvidencePassed = $false
        $Comparison.EvidenceReason = 'Açılış, yükleme veya giriş ölçümlerinde gerileme ya da eşleşmeyen yöntem bulundu.'
    }
    if ($Comparison.EvidencePassed -and ($hardwarePowerBrake -or $driverReset)) {
        $Comparison.EvidencePassed = $false
        $Comparison.EvidenceReason = 'Sonraki ölçümde GPU donanım güç freni veya ekran sürücüsü sıfırlaması görüldü.'
    }
}
