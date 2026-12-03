function Get-PCFixerDiskUsageIndex {
    param([object[]]$Folders)

    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($folder in $Folders) {
            $path = [string]$folder.Path
            $key = [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($path)))
            $parent = [IO.Path]::GetDirectoryName($path)
            $parentKey = if ($parent) { [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($parent))) }
            [pscustomobject]@{
                Key = $key; ParentKey = $parentKey; Path = $path; Depth = $folder.Depth
                Bytes = $folder.Bytes; Complete = $folder.Complete; HasSharedFiles = $folder.HasSharedFiles
            }
        }
    }
    finally { $sha.Dispose() }
}

function Compare-PCFixerDiskUsage {
    param($Previous, [object[]]$Current)

    $known = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    if ($Previous) {
        foreach ($folder in $Previous.Folders) { $known[[string]$folder.Key] = $folder }
    }
    $comparable = 0
    $sharedSkipped = 0
    $growth = @(foreach ($folder in $Current) {
        if ($folder.Depth -eq 0 -or -not $folder.Complete) { continue }
        $old = $null
        $previousSize = 0L
        if ($known.ContainsKey($folder.Key)) {
            $old = $known[$folder.Key]
            if (-not $old.Complete) { continue }
            $previousSize = [long]$old.Bytes
        }
        elseif (-not $Previous -or $Previous.FolderLimitReached -or -not $known.ContainsKey($folder.ParentKey) -or
            -not $known[$folder.ParentKey].Complete) { continue }

        if ($folder.HasSharedFiles -or ($old -and $old.HasSharedFiles)) {
            $sharedSkipped++
            continue
        }
        $comparable++
        if ($folder.Bytes -gt $previousSize) {
            [pscustomobject]@{ Path = $folder.Path; ChangeBytes = $folder.Bytes - $previousSize; Bytes = $folder.Bytes; Depth = $folder.Depth }
        }
    })
    [pscustomobject]@{
        ComparableFolders = $comparable
        SharedFoldersSkipped = $sharedSkipped
        GrowingFolders = @($growth | Sort-Object -Property @{ Expression = 'ChangeBytes'; Descending = $true }, @{ Expression = 'Depth'; Descending = $true }, Path | Select-Object -First 10)
    }
}

function Read-PCFixerDiskUsageSnapshot {
    param([string]$Path, [string]$VolumeId)

    if (-not $VolumeId -or -not [IO.File]::Exists($Path)) { return }
    try {
        if ([IO.FileInfo]::new($Path).Length -gt 2MB) { return }
        $data = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)) -ErrorAction Stop
        if ($data.Version -notin @(1, 2, 3) -or $data.VolumeId -ne $VolumeId -or $data.FolderLimitReached -isnot [bool] -or
            $data.FreeBytes -isnot [ValueType] -or $data.FreeBytes -lt 0 -or @($data.Folders).Count -gt 4096) { return }
        $when = [datetimeoffset]::MinValue
        if (-not [datetimeoffset]::TryParse([string]$data.CapturedUtc, [ref]$when) -or $when -gt [datetimeoffset]::UtcNow) { return }
        foreach ($folder in $data.Folders) {
            if ($folder.Key -cnotmatch '\A[A-Za-z0-9+/]{43}=\z' -or $folder.Complete -isnot [bool] -or
                $folder.Bytes -isnot [ValueType] -or $folder.Bytes -lt 0 -or
                ($data.Version -eq 3 -and $folder.HasSharedFiles -isnot [bool])) { return }
            $null = [long]$folder.Bytes
        }
        $data
    }
    catch { Write-Verbose ('Önceki disk taraması okunamadı. {0}' -f $_.Exception.Message) }
}

function Save-PCFixerDiskUsageSnapshot {
    param([string]$Path, $Snapshot)

    $temporary = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    $json = ConvertTo-Json -InputObject $Snapshot -Depth 5 -Compress
    $stream = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        }
        finally { $stream.Dispose() }
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $Path) }
    }
    finally { [IO.File]::Delete($temporary) }
}

function Get-PCFixerDiskUsage {
    param([ValidatePattern('\A(?-i:[A-Za-z])\z')][string]$Letter = ([IO.Path]::GetPathRoot([Environment]::SystemDirectory).Substring(0, 1)))

    $Letter = $Letter.ToUpperInvariant()
    $root = '{0}:\' -f $Letter
    $disk = [IO.DriveInfo]::new($root)
    if ($disk.DriveType -ne [IO.DriveType]::Fixed -or -not $disk.IsReady) { throw 'Erişilebilir bir yerel sabit sürücü seçin.' }
    if (-not ('PCFixer.DiskUsageScan' -as [type])) {
        Add-Type -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'Native\DiskUsage.cs') -ErrorAction Stop
    }
    $scan = [PCFixer.DiskUsageScan]::Measure($root, 800000, 15000)
    $captured = [datetimeoffset]::UtcNow.ToString('o')
    $free = $disk.TotalFreeSpace
    $index = @(Get-PCFixerDiskUsageIndex -Folders $scan.Folders)
    $previous = $null
    $saved = $false
    if ($scan.VolumeId -and ($scan.Entries -gt 0 -or $index[0].Complete)) {
        $lockTaken = $false
        $mutex = $null
        try {
            $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $mutex = [Threading.Mutex]::new($false, ('Local\PCFixer.DiskUsage.{0}.{1}' -f $sid, $Letter))
            try { $lockTaken = $mutex.WaitOne(3000) }
            catch [Threading.AbandonedMutexException] { $lockTaken = $true }
            if ($lockTaken) {
                $directory = [IO.Path]::GetDirectoryName((Get-PCFixerHistoryPath))
                $null = Resolve-PCFixerLocalDataFile -Path ($directory + '.json') -Extension '.json' -AllowMissingLeaf
                $null = [IO.Directory]::CreateDirectory($directory)
                $path = Resolve-PCFixerLocalDataFile -Path (Join-Path $directory ('disk-usage-{0}.json' -f $Letter)) -Extension '.json' -AllowMissingLeaf
                $previous = Read-PCFixerDiskUsageSnapshot -Path $path -VolumeId $scan.VolumeId
                if (-not $previous -or [datetimeoffset]$previous.CapturedUtc -lt [datetimeoffset]$captured) {
                    $snapshot = [pscustomobject]@{
                        Version = 3; CapturedUtc = $captured; VolumeId = $scan.VolumeId; FreeBytes = $free
                        FolderLimitReached = $scan.FolderLimitReached
                        Folders = @($index | Select-Object Key,Bytes,Complete,HasSharedFiles)
                    }
                    Save-PCFixerDiskUsageSnapshot -Path $path -Snapshot $snapshot
                    $saved = $true
                }
                else { $previous = $null }
            }
        }
        catch { Write-Verbose ('Disk taraması kaydedilemedi. {0}' -f $_.Exception.Message) }
        finally {
            if ($lockTaken) { $mutex.ReleaseMutex() }
            if ($mutex) { $mutex.Dispose() }
        }
    }

    $folderGrowthComparable = [bool]($previous -and $previous.Version -eq 3)
    $comparison = Compare-PCFixerDiskUsage -Previous $(if ($folderGrowthComparable) { $previous }) -Current $index
    $largest = @($index | Where-Object { $_.Depth -gt 0 -and $_.Bytes -gt 0 } |
        Sort-Object -Property @{ Expression = 'Bytes'; Descending = $true }, @{ Expression = 'Depth'; Descending = $true }, Path |
        Select-Object -First 10 Path,Bytes,Complete)
    [pscustomobject]@{
        Drive = $Letter; CapturedUtc = $captured; FreeBytes = $free; TotalBytes = $disk.TotalSize
        PreviousCapturedUtc = $(if ($previous) { $previous.CapturedUtc })
        FreeChangeBytes = $(if ($previous) { $free - [long]$previous.FreeBytes })
        SnapshotSaved = $saved; Entries = $scan.Entries; RootFilesBytes = $scan.RootFilesBytes; ExcludedEntries = $scan.ExcludedEntries
        SizeMetric = 'AllocatedDefaultStreamBytes'; SharedFileBytes = $scan.SharedFileBytes; SharedFileCount = $scan.SharedFileCount
        FolderGrowthComparable = $folderGrowthComparable
        SharedFoldersSkipped = $comparison.SharedFoldersSkipped
        UnreadableEntries = $scan.UnreadableEntries; ScanLimitReached = $scan.ScanLimitReached; FolderLimitReached = $scan.FolderLimitReached
        LargestFolders = $largest; ComparableFolders = $comparison.ComparableFolders; GrowingFolders = $comparison.GrowingFolders
    }
}
