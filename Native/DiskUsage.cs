using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

namespace PCFixer
{
    public sealed class DiskUsageFolder
    {
        public string Path { get; internal set; }
        public int Depth { get; internal set; }
        public long Bytes { get; internal set; }
        public bool Complete { get; internal set; }
        public bool HasSharedFiles { get; internal set; }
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
        private readonly HashSet<FileIdentity> sharedFiles = new HashSet<FileIdentity>();

        public string VolumeId { get; private set; }
        public DiskUsageFolder[] Folders { get { return folders.ToArray(); } }
        public int Entries { get; private set; }
        public int ExcludedEntries { get; private set; }
        public int UnreadableEntries { get; private set; }
        public long RootFilesBytes { get; private set; }
        public long SharedFileBytes { get; private set; }
        public int SharedFileCount { get { return sharedFiles.Count; } }
        public bool ScanLimitReached { get; private set; }
        public bool FolderLimitReached { get; private set; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetVolumeNameForVolumeMountPoint(string root, StringBuilder volume, int length);

        [StructLayout(LayoutKind.Sequential)]
        private struct StandardInfo
        {
            public long AllocationSize, EndOfFile;
            public uint Links;
            public byte DeletePending, Directory;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct CompressionInfo
        {
            public long CompressedSize;
            public ushort Format;
            public byte UnitShift, ChunkShift, ClusterShift, Reserved1, Reserved2, Reserved3;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct AttributeTagInfo
        {
            public FileAttributes Attributes;
            public uint ReparseTag;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct FileIdentity : IEquatable<FileIdentity>
        {
            public ulong Volume, IdLow, IdHigh;
            public bool Equals(FileIdentity other) { return Volume == other.Volume && IdLow == other.IdLow && IdHigh == other.IdHigh; }
            public override bool Equals(object other) { return other is FileIdentity && Equals((FileIdentity)other); }
            public override int GetHashCode() { return Volume.GetHashCode() ^ IdLow.GetHashCode() ^ IdHigh.GetHashCode(); }
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);

        [DllImport("kernel32.dll", ExactSpelling = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out StandardInfo info, uint size);

        [DllImport("kernel32.dll", ExactSpelling = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out CompressionInfo info, uint size);

        [DllImport("kernel32.dll", ExactSpelling = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out AttributeTagInfo info, uint size);

        [DllImport("kernel32.dll", ExactSpelling = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out FileIdentity info, uint size);

        private static readonly uint standardSize = (uint)Marshal.SizeOf(typeof(StandardInfo));
        private static readonly uint compressionSize = (uint)Marshal.SizeOf(typeof(CompressionInfo));
        private static readonly uint attributeSize = (uint)Marshal.SizeOf(typeof(AttributeTagInfo));
        private static readonly uint identitySize = (uint)Marshal.SizeOf(typeof(FileIdentity));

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
                    owner.HasSharedFiles |= child.HasSharedFiles;
                }
                else
                {
                    MeasureFile(entry.FullName, owner, depth);
                }
            }
            catch (IOException) { MarkUnreadable(owner); }
            catch (UnauthorizedAccessException) { MarkUnreadable(owner); }

            return !ScanLimitReached;
        }

        private void MeasureFile(string path, DiskUsageFolder owner, int depth)
        {
            const uint ReadAttributes = 0x80, ShareAll = 7, OpenExisting = 3, OpenReparsePoint = 0x00200000;
            using (SafeFileHandle file = CreateFileW(path, ReadAttributes, ShareAll, IntPtr.Zero, OpenExisting, OpenReparsePoint, IntPtr.Zero))
            {
                AttributeTagInfo attributes;
                StandardInfo standard;
                if (file.IsInvalid || !GetFileInformationByHandleEx(file, 9, out attributes, attributeSize))
                {
                    MarkUnreadable(owner);
                    return;
                }
                if ((attributes.Attributes & ExcludedAttributes) != 0) { ExcludedEntries++; return; }
                if (!GetFileInformationByHandleEx(file, 1, out standard, standardSize) ||
                    standard.DeletePending != 0 || standard.Directory != 0 || standard.Links == 0 || standard.AllocationSize < 0)
                {
                    MarkUnreadable(owner);
                    return;
                }
                long size = standard.AllocationSize;
                if ((attributes.Attributes & (FileAttributes.Compressed | FileAttributes.SparseFile)) != 0)
                {
                    CompressionInfo compressed;
                    if (!GetFileInformationByHandleEx(file, 8, out compressed, compressionSize) || compressed.CompressedSize < 0)
                    {
                        MarkUnreadable(owner);
                        return;
                    }
                    size = compressed.CompressedSize;
                }
                if (standard.Links > 1)
                {
                    // Record affected folders so a change in link count cannot masquerade as growth.
                    owner.HasSharedFiles = true;
                    // Shared allocation has no single owning folder. Count it once at the scan level.
                    FileIdentity identity;
                    if (!GetFileInformationByHandleEx(file, 18, out identity, identitySize) || (identity.IdLow == 0 && identity.IdHigh == 0))
                    {
                        MarkUnreadable(owner);
                        return;
                    }
                    if (sharedFiles.Add(identity)) SharedFileBytes += size;
                    return;
                }
                owner.Bytes += size;
                if (depth == 0) RootFilesBytes += size;
            }
        }

        private void MarkUnreadable(DiskUsageFolder folder)
        {
            UnreadableEntries++;
            folder.Complete = false;
        }
    }
}
