#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$project = Split-Path -Parent $PSScriptRoot
. (Join-Path $project 'Modules\Assessment.ps1')
. (Join-Path $project 'Modules\DiskUsage.ps1')
. (Join-Path $project 'Modules\Troubleshoot.ps1')
Add-Type -Path (Join-Path $project 'Native\DiskUsage.cs')

function Assert-Troubleshoot {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$fixture = Join-Path $PSScriptRoot ('disk-fixture-' + [guid]::NewGuid().ToString('N'))
$fixture = [IO.Path]::GetFullPath($fixture)
if ([IO.Path]::GetDirectoryName($fixture) -ne $PSScriptRoot) { throw 'The fixture must be a direct child of the test directory.' }
$tree = Join-Path $fixture 'drive'
$downloads = Join-Path $tree 'profile\Downloads'
$newFolder = Join-Path $tree 'profile\NewFiles'
$junction = Join-Path $tree 'mount'
$outside = Join-Path $fixture 'outside'
$snapshotPath = Join-Path $fixture 'snapshot.json'
$null = [IO.Directory]::CreateDirectory($downloads)
$null = [IO.Directory]::CreateDirectory($outside)

try {
    [IO.File]::WriteAllBytes((Join-Path $tree 'root.bin'), [byte[]]::new(64KB))
    $file = Join-Path $downloads 'sample.bin'
    [IO.File]::WriteAllBytes($file, [byte[]]::new(64KB))
    [IO.File]::WriteAllBytes((Join-Path $outside 'external.bin'), [byte[]]::new(4096))
    $expectedExcluded = 1
    try { $null = New-Item -ItemType Junction -Path $junction -Target $outside }
    catch [ComponentModel.Win32Exception] {
        if ($_.Exception.NativeErrorCode -ne 5) { throw }
        $expectedExcluded = 0
        if ([IO.Directory]::Exists($junction)) { [IO.Directory]::Delete($junction) }
        Write-Host 'Junction check skipped because this session cannot create reparse points.'
    }

    $scan = [PCFixer.DiskUsageScan]::Measure($tree, 100, 5000)
    $folders = @(Get-PCFixerDiskUsageIndex -Folders $scan.Folders)
    $root = $folders | Where-Object Depth -eq 0
    $measuredDownload = $folders | Where-Object Path -eq $downloads
    Assert-Troubleshoot ($root.Bytes -eq ($scan.RootFilesBytes + $measuredDownload.Bytes) -and $root.Complete -and $scan.ExcludedEntries -eq $expectedExcluded) 'Folder totals must exclude junction targets.'
    Assert-Troubleshoot ($scan.RootFilesBytes -ge 64KB -and $measuredDownload.Bytes -ge 64KB -and $folders.Count -eq 3) 'Root files must be measured as allocated bytes and junctions must stay outside the index.'
    $hardLink = Join-Path $tree 'shared.bin'
    try { $null = New-Item -ItemType HardLink -Path $hardLink -Target $file }
    catch [ComponentModel.Win32Exception] {
        if ($_.Exception.NativeErrorCode -ne 5) { throw }
        Write-Host 'Hard-link check skipped because this session cannot create hard links.'
    }
    if ([IO.File]::Exists($hardLink)) {
        $shared = [PCFixer.DiskUsageScan]::Measure($tree, 100, 5000)
        Assert-Troubleshoot ($shared.SharedFileCount -eq 1 -and $shared.SharedFileBytes -eq $measuredDownload.Bytes -and
            $shared.Folders[0].Bytes -eq $shared.RootFilesBytes) 'A shared file must be measured once and kept out of individual folder totals.'
        $sharedIndex = @(Get-PCFixerDiskUsageIndex -Folders $shared.Folders)
        Assert-Troubleshoot (@($sharedIndex | Where-Object HasSharedFiles).Count -eq 3) 'Shared files must mark their folders and ancestors.'
        [IO.File]::Delete($hardLink)
        $unlinked = [PCFixer.DiskUsageScan]::Measure($tree, 100, 5000)
        $afterUnlink = @(Get-PCFixerDiskUsageIndex -Folders $unlinked.Folders)
        $unlinkGrowth = Compare-PCFixerDiskUsage -Previous ([pscustomobject]@{ Folders = $sharedIndex; FolderLimitReached = $false }) -Current $afterUnlink
        Assert-Troubleshoot ($unlinkGrowth.GrowingFolders.Count -eq 0 -and $unlinkGrowth.SharedFoldersSkipped -eq 2) 'Unlinking a name must not create folder growth.'
    }
    $testDrive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($fixture))
    if ($testDrive.DriveType -eq 'Fixed' -and $testDrive.DriveFormat -eq 'NTFS') {
        $sparseFolder = Join-Path $fixture 'sparse'
        $null = [IO.Directory]::CreateDirectory($sparseFolder)
        $sparseFile = Join-Path $sparseFolder 'sample.bin'
        [IO.File]::WriteAllBytes($sparseFile, [byte[]]::new(0))
        $fsutil = Join-Path ([Environment]::SystemDirectory) 'fsutil.exe'
        $null = & $fsutil sparse setflag $sparseFile
        Assert-Troubleshoot ($LASTEXITCODE -eq 0) 'The temporary NTFS file must support sparse allocation.'
        $writer = [IO.File]::OpenWrite($sparseFile)
        try {
            $writer.SetLength(16MB)
            $writer.Position = 8MB
            $writer.WriteByte(42)
            $writer.Flush($true)
        }
        finally { $writer.Dispose() }
        $sparse = [PCFixer.DiskUsageScan]::Measure($sparseFolder,100,5000)
        Assert-Troubleshoot ($sparse.Folders[0].Complete -and $sparse.RootFilesBytes -gt 0 -and $sparse.RootFilesBytes -lt 16MB) 'Sparse files must contribute their allocated size instead of their logical length.'
    }
    $snapshot = [pscustomobject]@{
        Version = 3; VolumeId = 'fixture-volume'; CapturedUtc = [datetimeoffset]::UtcNow.AddSeconds(-1).ToString('o')
        FreeBytes = 10000L; FolderLimitReached = $false; Folders = @($folders | Select-Object Key,Bytes,Complete,HasSharedFiles)
    }
    Save-PCFixerDiskUsageSnapshot -Path $snapshotPath -Snapshot $snapshot
    $previous = Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume'
    Assert-Troubleshoot ($previous.Folders.Count -eq 3) 'The snapshot must round-trip.'
    Assert-Troubleshoot (-not [IO.File]::ReadAllText($snapshotPath).Contains('Downloads')) 'The stored snapshot must omit raw folder paths.'
    Assert-Troubleshoot ($null -eq (Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'another-volume')) 'Reused drive letters must not compare different volumes.'

    [IO.File]::WriteAllBytes($file, [byte[]]::new(4MB))
    $null = [IO.Directory]::CreateDirectory($newFolder)
    [IO.File]::WriteAllBytes((Join-Path $newFolder 'new.bin'), [byte[]]::new(64KB))
    $scan = [PCFixer.DiskUsageScan]::Measure($tree, 100, 5000)
    $current = @(Get-PCFixerDiskUsageIndex -Folders $scan.Folders)
    $comparison = Compare-PCFixerDiskUsage -Previous $previous -Current $current
    $grew = $comparison.GrowingFolders | Where-Object Path -eq $downloads
    $created = $comparison.GrowingFolders | Where-Object Path -eq $newFolder
    Assert-Troubleshoot ($grew.ChangeBytes -eq ($grew.Bytes - $measuredDownload.Bytes) -and $grew.ChangeBytes -gt 0 -and
        $created.ChangeBytes -eq $created.Bytes -and $created.Bytes -ge 64KB) 'Existing and newly created folders must report their measured growth.'

    # Exercise the same comparison even on hosts where creating an NTFS hard link is denied.
    $synthetic = $previous.PSObject.Copy()
    $synthetic.Folders = @(foreach ($entry in $previous.Folders) {
        $copy = $entry.PSObject.Copy()
        if ($copy.Key -eq $measuredDownload.Key) {
            $copy.HasSharedFiles = $true
            $copy.Bytes = 0L
        }
        $copy
    })
    $transition = Compare-PCFixerDiskUsage -Previous $synthetic -Current $current
    Assert-Troubleshoot ($transition.SharedFoldersSkipped -eq 1 -and
        @($transition.GrowingFolders | Where-Object Path -eq $downloads).Count -eq 0 -and
        @($transition.GrowingFolders | Where-Object Path -eq $newFolder).Count -eq 1) 'Shared allocation changes must not hide unrelated growth.'
    $currentDownload = $current | Where-Object Path -eq $downloads
    $currentDownload.HasSharedFiles = $true
    $transition = Compare-PCFixerDiskUsage -Previous $previous -Current $current
    Assert-Troubleshoot ($transition.SharedFoldersSkipped -eq 1 -and
        @($transition.GrowingFolders | Where-Object Path -eq $downloads).Count -eq 0) 'A folder becoming shared must also be excluded.'
    $currentDownload.HasSharedFiles = $false

    $previous.Folders | Where-Object Key -eq ($folders | Where-Object Depth -eq 1).Key | ForEach-Object { $_.Complete = $false }
    $comparison = Compare-PCFixerDiskUsage -Previous $previous -Current $current
    Assert-Troubleshoot ($comparison.GrowingFolders.Count -eq 1) 'A partial parent must not imply growth or a new child.'
    $limited = [PCFixer.DiskUsageScan]::Measure($tree, 1, 5000)
    Assert-Troubleshoot ($limited.ScanLimitReached -and -not $limited.Folders[0].Complete) 'Interrupted scans must mark incomplete totals.'

    $snapshot.FreeBytes = 8000L
    Save-PCFixerDiskUsageSnapshot -Path $snapshotPath -Snapshot $snapshot
    $replaced = Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume'
    Assert-Troubleshoot ($replaced.FreeBytes -eq 8000) 'The next scan must atomically replace the snapshot.'
    $legacy = $snapshot.PSObject.Copy()
    $legacy.Folders = @($folders | Select-Object Key,Bytes,Complete)
    foreach ($version in 1, 2) {
        $legacy.Version = $version
        Save-PCFixerDiskUsageSnapshot -Path $snapshotPath -Snapshot $legacy
        $oldSnapshot = Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume'
        Assert-Troubleshoot ($oldSnapshot.FreeBytes -eq 8000 -and $oldSnapshot.Version -eq $version) 'Legacy snapshots must preserve volume free-space comparisons.'
    }
    $legacy.Version = 3
    Save-PCFixerDiskUsageSnapshot -Path $snapshotPath -Snapshot $legacy
    Assert-Troubleshoot ($null -eq (Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume')) 'The current snapshot must include the hard-link flag for each folder.'
    [IO.File]::WriteAllText($snapshotPath, '{broken')
    Assert-Troubleshoot ($null -eq (Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume')) 'Malformed snapshots must be ignored.'

    function New-TestBootEvent {
        param([string]$Id, [string]$Data)
        $record = [pscustomobject]@{ TimeCreated = [datetime]::Now; Xml = '<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event"><System><EventID>' + $Id + '</EventID></System><EventData>' + $Data + '</EventData></Event>' }
        $record | Add-Member ScriptMethod ToXml { $this.Xml }
        $record | Add-Member ScriptMethod Dispose { }
        $record
    }
    function Get-WinEvent {
        param($LogName, $FilterXPath, $MaxEvents)
        if ($FilterXPath -match 'EventID=101') {
            New-TestBootEvent 101 '<Data Name="Name">C:\Users\someone\agent.exe</Data><Data Name="FriendlyName"></Data><Data Name="DegradationTime">900</Data>'
            New-TestBootEvent 101 '<Data Name="Name">C:\Users\someone\agent.exe</Data><Data Name="FriendlyName"></Data><Data Name="DegradationTime">2500</Data>'
            New-TestBootEvent 103 '<Data Name="Name">svc</Data><Data Name="FriendlyName">Test Service</Data><Data Name="DegradationTime">4000</Data>'
            New-TestBootEvent 102 '<Data Name="Name">bad.sys</Data><Data Name="DegradationTime">0</Data>'
        }
        else { New-TestBootEvent 100 '<Data Name="BootTime">23100</Data>' }
    }
    $boot = Get-PCFixerRecentBootTimes -Days 7
    Assert-Troubleshoot ($boot.Available -and $boot.Recent.Count -eq 1 -and $boot.Recent[0].BootMilliseconds -eq 23100) 'The startup diagnosis must read the named boot duration from the Windows event XML.'
    $slow = Get-PCFixerBootDegradations -Days 7
    Assert-Troubleshoot ($slow.State -eq 'Available' -and $slow.Items.Count -eq 2 -and $slow.Items[0].Name -eq 'Test Service' -and
        $slow.Items[1].Name -eq 'agent.exe' -and $slow.Items[1].Occurrences -eq 2 -and $slow.Items[1].MaximumDelayMilliseconds -eq 2500) 'Slow boot components must be grouped, ordered by measured delay and stripped of paths.'
    function Get-WinEvent { param($LogName, $FilterXPath, $MaxEvents) throw [UnauthorizedAccessException]::new() }
    $denied = Get-PCFixerRecentBootTimes -Days 7
    Assert-Troubleshoot (-not $denied.Available -and $denied.State -eq 'RequiresAdministrator') 'Denied log access must not be reported as an empty log.'

    function Get-PCFixerIncidentTimeline {
        param($Days, $IncidentTime)
        [pscustomobject]@{ Availability = 'Available'; Events = @([pscustomobject]@{ Signal = 'KernelPower41' }) }
    }
    $shutdown = Get-PCFixerTroubleshootReport -Symptom UnexpectedShutdown -Days 7
    Assert-Troubleshoot ($shutdown.NextStep -match 'Nedeni belirsiz') 'A Kernel-Power record alone must not be attributed to a specific cause.'
}
finally {
    if ([IO.Directory]::Exists($junction)) { [IO.Directory]::Delete($junction) }
    [IO.Directory]::Delete($fixture, $true)
}

'Troubleshoot tests passed.'
