using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

namespace PCFixer
{
    public sealed class DiskUsageFolder
    {
        public string Path { get; internal set; }
        public int Depth { get; internal set; }
        public long Bytes { get; internal set; }
        public bool Complete { get; internal set; }
    }

    public sealed class DiskUsageScan
    {
        private const int ReportDepth = 3;
        private const int FolderLimit = 4096;
        private const FileAttributes ExcludedAttributes = FileAttributes.ReparsePoint | FileAttributes.Offline;
        private readonly Stopwatch elapsed = Stopwatch.StartNew();
        private readonly int entryLimit;
        private readonly int timeLimitMs;
        private readonly List<DiskUsageFolder> folders = new List<DiskUsageFolder>();

        public string VolumeId { get; private set; }
        public DiskUsageFolder[] Folders { get { return folders.ToArray(); } }
        public int Entries { get; private set; }
        public int ExcludedEntries { get; private set; }
        public int UnreadableEntries { get; private set; }
        public long RootFilesBytes { get; private set; }
        public bool ScanLimitReached { get; private set; }
        public bool FolderLimitReached { get; private set; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetVolumeNameForVolumeMountPoint(string root, StringBuilder volume, int length);

        private DiskUsageScan(int entryLimit, int timeLimitMs)
        {
            this.entryLimit = entryLimit;
            this.timeLimitMs = timeLimitMs;
        }

        public static DiskUsageScan Measure(string root, int entryLimit, int timeLimitMs)
        {
            var scan = new DiskUsageScan(entryLimit, timeLimitMs);
            var volume = new StringBuilder(64);
            if (GetVolumeNameForVolumeMountPoint(Path.GetPathRoot(root), volume, volume.Capacity))
                scan.VolumeId = volume.ToString();
            scan.MeasureFolder(new DirectoryInfo(root), 0);
            return scan;
        }

        private DiskUsageFolder MeasureFolder(DirectoryInfo directory, int depth)
        {
            var result = new DiskUsageFolder { Path = directory.FullName, Depth = depth, Complete = true };
            if (depth <= ReportDepth)
            {
                if (folders.Count < FolderLimit) folders.Add(result);
                else FolderLimitReached = true;
            }

            try
            {
                if (depth > 256) throw new PathTooLongException();
                if ((directory.Attributes & ExcludedAttributes) != 0)
                {
                    ExcludedEntries++;
                    result.Complete = false;
                    return result;
                }

                // On the system drive, examine personal files before large OS and application trees.
                DirectoryInfo users = depth == 0 ? new DirectoryInfo(Path.Combine(directory.FullName, "Users")) : null;
                bool usersScanned = users != null && users.Exists;
                if (usersScanned && !MeasureEntry(users, result, depth)) return result;

                foreach (FileSystemInfo entry in directory.EnumerateFileSystemInfos())
                {
                    if (usersScanned && string.Equals(entry.FullName, users.FullName, StringComparison.OrdinalIgnoreCase))
                        continue;
                    if (!MeasureEntry(entry, result, depth)) break;
                }
            }
            catch (IOException) { MarkUnreadable(result); }
            catch (UnauthorizedAccessException) { MarkUnreadable(result); }

            return result;
        }

        private bool MeasureEntry(FileSystemInfo entry, DiskUsageFolder owner, int depth)
        {
            if (Entries >= entryLimit || elapsed.ElapsedMilliseconds >= timeLimitMs)
            {
                ScanLimitReached = true;
                owner.Complete = false;
                return false;
            }

            Entries++;
            try
            {
                if ((entry.Attributes & ExcludedAttributes) != 0) ExcludedEntries++;
                else if (entry is DirectoryInfo)
                {
                    DiskUsageFolder child = MeasureFolder((DirectoryInfo)entry, depth + 1);
                    owner.Bytes += child.Bytes;
                    owner.Complete &= child.Complete;
                }
                else
                {
                    long size = ((FileInfo)entry).Length;
                    owner.Bytes += size;
                    if (depth == 0) RootFilesBytes += size;
                }
            }
            catch (IOException) { MarkUnreadable(owner); }
            catch (UnauthorizedAccessException) { MarkUnreadable(owner); }

            return !ScanLimitReached;
        }

        private void MarkUnreadable(DiskUsageFolder folder)
        {
            UnreadableEntries++;
            folder.Complete = false;
        }
    }
}
