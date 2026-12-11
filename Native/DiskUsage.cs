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
        internal DiskUsageFolder Parent;
    }

    public sealed class DiskUsageScan
    {
        private const int ReportDepth = 3;
        private const int FolderLimit = 4096;
        private const int BufferSize = 64 * 1024;
        private const FileAttributes ExcludedAttributes = FileAttributes.ReparsePoint | FileAttributes.Offline;
        private readonly Stopwatch elapsed = Stopwatch.StartNew();
        private readonly int entryLimit;
        private readonly int timeLimitMs;
        private readonly List<DiskUsageFolder> folders = new List<DiskUsageFolder>();
        private readonly Dictionary<FileIdentity, Sighting> files = new Dictionary<FileIdentity, Sighting>();
        private bool legacyDirectoryInfo;

        public string VolumeId { get; private set; }
        public DiskUsageFolder[] Folders { get { return folders.ToArray(); } }
        public int Entries { get; private set; }
        public int ExcludedEntries { get; private set; }
        public int UnreadableEntries { get; private set; }
        public long RootFilesBytes { get; private set; }
        public long SharedFileBytes { get; private set; }
        public int SharedFileCount { get; private set; }
        public bool ScanLimitReached { get; private set; }
        public bool FolderLimitReached { get; private set; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetVolumeNameForVolumeMountPoint(string root, StringBuilder volume, int length);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
        private static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, IntPtr info, uint size);

        [StructLayout(LayoutKind.Sequential)]
        private struct CompressionInfo
        {
            public long CompressedSize;
            public ushort Format;
            public byte UnitShift, ChunkShift, ClusterShift, Reserved1, Reserved2, Reserved3;
        }

        [DllImport("kernel32.dll", ExactSpelling = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out CompressionInfo info, uint size);

        private static readonly uint compressionSize = (uint)Marshal.SizeOf(typeof(CompressionInfo));

        private struct FileIdentity : IEquatable<FileIdentity>
        {
            public ulong IdLow, IdHigh;
            public bool IsEmpty { get { return IdLow == 0 && IdHigh == 0; } }
            public bool Equals(FileIdentity other) { return IdLow == other.IdLow && IdHigh == other.IdHigh; }
            public override bool Equals(object other) { return other is FileIdentity && Equals((FileIdentity)other); }
            public override int GetHashCode() { return IdLow.GetHashCode() ^ IdHigh.GetHashCode(); }
        }

        private struct Sighting
        {
            public DiskUsageFolder Owner;
            public long Size;
            public bool Shared;
        }

        private struct Entry
        {
            public string Name;
            public FileAttributes Attributes;
            public long Allocation;
            public FileIdentity Identity;
            public bool IsDirectory { get { return (Attributes & FileAttributes.Directory) != 0; } }
        }

        private DiskUsageScan(int entryLimit, int timeLimitMs)
        {
            this.entryLimit = entryLimit;
            this.timeLimitMs = timeLimitMs;
        }

        public static DiskUsageScan Measure(string root, int entryLimit, int timeLimitMs)
        {
            var scan = new DiskUsageScan(entryLimit, timeLimitMs);
            string fullRoot = new DirectoryInfo(root).FullName;
            var volume = new StringBuilder(64);
            if (GetVolumeNameForVolumeMountPoint(Path.GetPathRoot(fullRoot), volume, volume.Capacity))
                scan.VolumeId = volume.ToString();
            scan.MeasureFolder(fullRoot, null, 0, true);
            return scan;
        }

        private DiskUsageFolder MeasureFolder(string path, DiskUsageFolder parent, int depth, bool checkAttributes)
        {
            var result = new DiskUsageFolder { Path = path, Depth = depth, Complete = true, Parent = parent };
            if (depth <= ReportDepth)
            {
                if (folders.Count < FolderLimit) folders.Add(result);
                else FolderLimitReached = true;
            }

            try
            {
                if (depth > 256) throw new PathTooLongException();
                if (checkAttributes && (File.GetAttributes(path) & ExcludedAttributes) != 0)
                {
                    ExcludedEntries++;
                    result.Complete = false;
                    return result;
                }

                IEnumerable<Entry> entries = ReadDirectory(path);
                // On the system drive, examine personal files before large OS and application trees.
                if (depth == 0)
                {
                    var list = new List<Entry>(entries);
                    int users = list.FindIndex(delegate(Entry item) {
                        return item.IsDirectory && string.Equals(item.Name, "Users", StringComparison.OrdinalIgnoreCase);
                    });
                    if (users > 0)
                    {
                        Entry first = list[users];
                        list.RemoveAt(users);
                        list.Insert(0, first);
                    }
                    entries = list;
                }

                foreach (Entry entry in entries)
                {
                    if (Entries >= entryLimit || elapsed.ElapsedMilliseconds >= timeLimitMs)
                    {
                        ScanLimitReached = true;
                        result.Complete = false;
                        break;
                    }
                    Entries++;
                    if ((entry.Attributes & ExcludedAttributes) != 0) ExcludedEntries++;
                    else if (entry.IsDirectory)
                    {
                        DiskUsageFolder child = MeasureFolder(Combine(path, entry.Name), result, depth + 1, false);
                        result.Complete &= child.Complete;
                        if (ScanLimitReached) break;
                    }
                    else MeasureFile(Combine(path, entry.Name), entry, result);
                }
            }
            catch (IOException) { MarkUnreadable(result); }
            catch (UnauthorizedAccessException) { MarkUnreadable(result); }

            return result;
        }

        // One directory handle returns allocation, attributes and file IDs for many entries at once.
        // Opening every file instead costs a random metadata read per file, which dominates on HDDs.
        // Entries are yielded as they are read, so the scan limits also bound a single huge directory.
        private IEnumerable<Entry> ReadDirectory(string path)
        {
            const uint ListDirectory = 1, ShareAll = 7, OpenExisting = 3, BackupSemantics = 0x02000000, OpenReparsePoint = 0x00200000;
            using (SafeFileHandle directory = CreateFileW(LongPath(path), ListDirectory, ShareAll, IntPtr.Zero, OpenExisting, BackupSemantics | OpenReparsePoint, IntPtr.Zero))
            {
                if (directory.IsInvalid) throw Failure(Marshal.GetLastWin32Error());
                IntPtr buffer = Marshal.AllocHGlobal(BufferSize);
                try
                {
                    bool first = true;
                    while (true)
                    {
                        // FileIdExtdDirectoryInfo carries 128-bit IDs (ReFS). FileIdBothDirectoryInfo is the fallback.
                        int kind = legacyDirectoryInfo ? (first ? 11 : 10) : (first ? 20 : 19);
                        if (!GetFileInformationByHandleEx(directory, kind, buffer, BufferSize))
                        {
                            int error = Marshal.GetLastWin32Error();
                            if (error == 18) break; // ERROR_NO_MORE_FILES
                            if (first && !legacyDirectoryInfo && (error == 1 || error == 50 || error == 87 || error == 124))
                            {
                                legacyDirectoryInfo = true;
                                continue;
                            }
                            throw Failure(error);
                        }
                        first = false;
                        int offset = 0;
                        while (true)
                        {
                            IntPtr item = IntPtr.Add(buffer, offset);
                            int nameOffset = legacyDirectoryInfo ? 104 : 88;
                            string name = Marshal.PtrToStringUni(IntPtr.Add(item, nameOffset), Marshal.ReadInt32(item, 60) / 2);
                            if (name != "." && name != "..")
                            {
                                var identity = new FileIdentity();
                                if (legacyDirectoryInfo) identity.IdLow = (ulong)Marshal.ReadInt64(item, 96);
                                else
                                {
                                    identity.IdLow = (ulong)Marshal.ReadInt64(item, 72);
                                    identity.IdHigh = (ulong)Marshal.ReadInt64(item, 80);
                                }
                                yield return new Entry {
                                    Name = name,
                                    Attributes = (FileAttributes)Marshal.ReadInt32(item, 56),
                                    Allocation = Marshal.ReadInt64(item, 48),
                                    Identity = identity
                                };
                            }
                            int next = Marshal.ReadInt32(item, 0);
                            if (next == 0) break;
                            offset += next;
                        }
                    }
                }
                finally { Marshal.FreeHGlobal(buffer); }
            }
        }

        private void MeasureFile(string path, Entry entry, DiskUsageFolder owner)
        {
            long size = entry.Allocation;
            if (size < 0) { MarkUnreadable(owner); return; }
            if ((entry.Attributes & (FileAttributes.Compressed | FileAttributes.SparseFile)) != 0)
            {
                // Directory entries report the allocation before compression. These files are rare, so open them.
                const uint ReadAttributes = 0x80, ShareAll = 7, OpenExisting = 3, OpenReparsePoint = 0x00200000;
                using (SafeFileHandle file = CreateFileW(LongPath(path), ReadAttributes, ShareAll, IntPtr.Zero, OpenExisting, OpenReparsePoint, IntPtr.Zero))
                {
                    CompressionInfo compressed;
                    if (file.IsInvalid || !GetFileInformationByHandleEx(file, 8, out compressed, compressionSize) || compressed.CompressedSize < 0)
                    {
                        MarkUnreadable(owner);
                        return;
                    }
                    size = compressed.CompressedSize;
                }
            }

            if (entry.Identity.IsEmpty)
            {
                Count(owner, size);
                return;
            }
            Sighting earlier;
            if (!files.TryGetValue(entry.Identity, out earlier))
            {
                files.Add(entry.Identity, new Sighting { Owner = owner, Size = size });
                Count(owner, size);
                return;
            }
            // A second name for the same file is a hard link. Shared allocation has no single owning folder,
            // so move it out of the first folder's totals and count it once at the scan level.
            if (!earlier.Shared)
            {
                Count(earlier.Owner, -earlier.Size);
                MarkShared(earlier.Owner);
                SharedFileBytes += earlier.Size;
                SharedFileCount++;
                earlier.Shared = true;
                files[entry.Identity] = earlier;
            }
            // Record affected folders so a change in link count cannot masquerade as growth.
            MarkShared(owner);
        }

        private void Count(DiskUsageFolder owner, long size)
        {
            if (owner.Depth == 0) RootFilesBytes += size;
            for (DiskUsageFolder folder = owner; folder != null; folder = folder.Parent) folder.Bytes += size;
        }

        private static void MarkShared(DiskUsageFolder owner)
        {
            for (DiskUsageFolder folder = owner; folder != null && !folder.HasSharedFiles; folder = folder.Parent)
                folder.HasSharedFiles = true;
        }

        private void MarkUnreadable(DiskUsageFolder folder)
        {
            UnreadableEntries++;
            folder.Complete = false;
        }

        private static string Combine(string directory, string name)
        {
            return directory.EndsWith("\\", StringComparison.Ordinal) ? directory + name : directory + "\\" + name;
        }

        private static string LongPath(string path)
        {
            return path.StartsWith("\\\\", StringComparison.Ordinal) ? path : "\\\\?\\" + path;
        }

        private static Exception Failure(int error)
        {
            if (error == 5) return new UnauthorizedAccessException();
            return new IOException(new System.ComponentModel.Win32Exception(error).Message);
        }
    }
}
