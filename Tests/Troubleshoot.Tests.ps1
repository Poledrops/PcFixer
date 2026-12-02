#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$project = Split-Path -Parent $PSScriptRoot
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
    [IO.File]::WriteAllBytes((Join-Path $tree 'root.bin'), [byte[]]::new(100))
    $file = Join-Path $downloads 'sample.bin'
    [IO.File]::WriteAllBytes($file, [byte[]]::new(1024))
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
    Assert-Troubleshoot ($root.Bytes -eq 1124 -and $root.Complete -and $scan.ExcludedEntries -eq $expectedExcluded) 'Folder totals must exclude junction targets.'
    Assert-Troubleshoot ($scan.RootFilesBytes -eq 100 -and $folders.Count -eq 3) 'Root files must be counted once and junctions must stay out of the index.'
    $snapshot = [pscustomobject]@{
        Version = 1; VolumeId = 'fixture-volume'; CapturedUtc = [datetimeoffset]::UtcNow.AddSeconds(-1).ToString('o')
        FreeBytes = 10000L; FolderLimitReached = $false; Folders = @($folders | Select-Object Key,Bytes,Complete)
    }
    Save-PCFixerDiskUsageSnapshot -Path $snapshotPath -Snapshot $snapshot
    $previous = Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume'
    Assert-Troubleshoot ($previous.Folders.Count -eq 3) 'The snapshot must round-trip.'
    Assert-Troubleshoot (-not [IO.File]::ReadAllText($snapshotPath).Contains('Downloads')) 'The stored snapshot must omit raw folder paths.'
    Assert-Troubleshoot ($null -eq (Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'another-volume')) 'Reused drive letters must not compare different volumes.'

    [IO.File]::WriteAllBytes($file, [byte[]]::new(2048))
    $null = [IO.Directory]::CreateDirectory($newFolder)
    [IO.File]::WriteAllBytes((Join-Path $newFolder 'new.bin'), [byte[]]::new(256))
    $scan = [PCFixer.DiskUsageScan]::Measure($tree, 100, 5000)
    $current = @(Get-PCFixerDiskUsageIndex -Folders $scan.Folders)
    $comparison = Compare-PCFixerDiskUsage -Previous $previous -Current $current
    $grew = $comparison.GrowingFolders | Where-Object Path -eq $downloads
    $created = $comparison.GrowingFolders | Where-Object Path -eq $newFolder
    Assert-Troubleshoot ($grew.ChangeBytes -eq 1024 -and $created.ChangeBytes -eq 256) 'Existing and newly created folders must report their measured growth.'

    $previous.Folders | Where-Object Key -eq ($folders | Where-Object Depth -eq 1).Key | ForEach-Object { $_.Complete = $false }
    $comparison = Compare-PCFixerDiskUsage -Previous $previous -Current $current
    Assert-Troubleshoot ($comparison.GrowingFolders.Count -eq 1) 'A partial parent must not imply growth or a new child.'
    $limited = [PCFixer.DiskUsageScan]::Measure($tree, 1, 5000)
    Assert-Troubleshoot ($limited.ScanLimitReached -and -not $limited.Folders[0].Complete) 'Interrupted scans must mark incomplete totals.'

    $snapshot.FreeBytes = 8000L
    Save-PCFixerDiskUsageSnapshot -Path $snapshotPath -Snapshot $snapshot
    $replaced = Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume'
    Assert-Troubleshoot ($replaced.FreeBytes -eq 8000) 'The next scan must atomically replace the snapshot.'
    [IO.File]::WriteAllText($snapshotPath, '{broken')
    Assert-Troubleshoot ($null -eq (Read-PCFixerDiskUsageSnapshot -Path $snapshotPath -VolumeId 'fixture-volume')) 'Malformed snapshots must be ignored.'

    function Get-WinEvent {
        param($FilterHashtable, $MaxEvents)
        $record = [pscustomobject]@{ TimeCreated = [datetime]::Now }
        $record | Add-Member ScriptMethod ToXml { '<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event"><EventData><Data Name="BootTime">23100</Data></EventData></Event>' }
        $record | Add-Member ScriptMethod Dispose { }
        $record
    }
    $boot = Get-PCFixerRecentBootTimes -Days 7
    Assert-Troubleshoot ($boot.Available -and $boot.Recent.Count -eq 1 -and $boot.Recent[0].BootMilliseconds -eq 23100) 'The startup diagnosis must read the named boot duration from the Windows event XML.'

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
