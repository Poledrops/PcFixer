using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;

namespace PCFixer
{
    public static class JournalFiles
    {
        private const uint MoveFileWriteThrough = 0x00000008;

        public static void PublishIntent(string prefix)
        {
            if (String.IsNullOrEmpty(prefix) || !Path.IsPathRooted(prefix) ||
                !Regex.IsMatch(Path.GetFileName(prefix), @"\Atxn-[0-9a-f-]{36}\z", RegexOptions.CultureInvariant))
                throw new ArgumentException("The journal intent prefix is invalid.", "prefix");
            if (!MoveFileEx(prefix + ".staging", prefix + ".intent.json", MoveFileWriteThrough))
                throw new Win32Exception(Marshal.GetLastWin32Error());
        }

        [DllImport("kernel32.dll", EntryPoint = "MoveFileExW", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool MoveFileEx(string existing, string destination, uint flags);
    }

    public static class CbsLogCompression
    {
        private const uint FileReadAttributes = 0x80;
        private const uint FileListDirectory = 1;
        private const uint ReadControl = 0x20000;
        private const uint GenericReadWrite = 0xC0000000;
        private const uint OpenExisting = 3;
        private const uint OpenDirectory = 0x02000000;
        private const uint OpenReparsePoint = 0x00200000;
        private const uint FileShareReadWrite = 3;
        private const uint GetCompression = 0x0009003C;
        private const uint SetCompression = 0x0009C040;
        private const int ErrorFileNotFound = 2;
        private const long MinimumLength = 1024L * 1024;
        private const long MaximumLength = 256L * 1024 * 1024;
        private const long MinimumSavings = 64L * 1024;
        private const FileAttributes Excluded = FileAttributes.ReparsePoint | FileAttributes.Encrypted |
            FileAttributes.Offline | FileAttributes.SparseFile | FileAttributes.Device | FileAttributes.System;

        private static readonly HashSet<string> TrustedSids = new HashSet<string>(StringComparer.Ordinal)
        {
            "S-1-5-18", // Local System
            "S-1-5-32-544", // Administrators
            "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464" // TrustedInstaller
        };

        private const FileSystemRights MutationRights = FileSystemRights.WriteData |
            FileSystemRights.AppendData | FileSystemRights.WriteExtendedAttributes |
            FileSystemRights.WriteAttributes | FileSystemRights.Delete |
            FileSystemRights.DeleteSubdirectoriesAndFiles | FileSystemRights.ChangePermissions |
            FileSystemRights.TakeOwnership;

        public sealed class Snapshot
        {
            public string Identity { get; internal set; }
            public long Length { get; internal set; }
            public long LastWriteTicks { get; internal set; }
            public long Allocation { get; internal set; }
            public bool Compressed { get; internal set; }
        }

        public static Snapshot Inspect(string path)
        {
            return OnLog(path, false, false, delegate(SafeFileHandle handle) { return ReadSnapshot(handle); });
        }

        public static Snapshot Change(string path, string identity, long length, long lastWriteTicks,
            long allocation, bool undo, Action beforeWrite)
        {
            if (!undo && beforeWrite == null)
                throw new ArgumentNullException("beforeWrite");

            return OnLog(path, true, undo, delegate(SafeFileHandle handle)
            {
                Snapshot before = ReadSnapshot(handle);
                if (before.Identity != identity || before.Length != length || before.LastWriteTicks != lastWriteTicks)
                    throw new IOException("The log no longer matches the transaction journal.");

                if (undo && !before.Compressed)
                    return before;

                if (!undo && (before.Compressed || before.Allocation != allocation))
                    throw new IOException("The original allocation or compression state has changed.");

                if (!undo)
                    beforeWrite();
                ushort format = undo ? (ushort)0 : (ushort)1;
                WriteCompression(handle, format);
                Snapshot after = ReadSnapshot(handle);
                if (after.Identity != identity || after.Length != length || after.LastWriteTicks != lastWriteTicks ||
                    after.Compressed == undo)
                    throw new IOException("The result could not be verified against the log metadata.");

                if (!undo && (after.Allocation <= 0 ||
                    allocation - after.Allocation < Math.Max(MinimumSavings, allocation / 10)))
                {
                    WriteCompression(handle, 0);
                    throw new IOException("Measured space savings were below the required threshold.");
                }
                return after;
            });
        }

        private static Snapshot OnLog(string path, bool write, bool allowRetired, Func<SafeFileHandle, Snapshot> action)
        {
            string windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string logs = Path.Combine(windows, "Logs");
            string cbs = Path.Combine(logs, "CBS");
            string name = Path.GetFileName(path);
            if (String.IsNullOrEmpty(windows) || String.IsNullOrEmpty(name) ||
                !Regex.IsMatch(name, @"\ACbsPersist_[0-9]{14}\.log\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant) ||
                !String.Equals(path, Path.Combine(cbs, name), StringComparison.OrdinalIgnoreCase))
                throw new IOException("Only canonical rotated Windows CBS logs are supported.");

            DateTime logDate;
            if (!DateTime.TryParseExact(name.Substring(11, 14), "yyyyMMddHHmmss", CultureInfo.InvariantCulture,
                DateTimeStyles.None, out logDate) || logDate > DateTime.Today.AddDays(-30))
                throw new IOException("The rotation date is invalid or the log is too recent.");

            string root = Path.GetPathRoot(windows);
            if (!String.Equals(Path.GetDirectoryName(windows), root, StringComparison.OrdinalIgnoreCase))
                throw new IOException("A Windows installation directly below the drive root is required.");
            var volume = new DriveInfo(root);
            if (volume.DriveType != DriveType.Fixed || !String.Equals(volume.DriveFormat, "NTFS", StringComparison.OrdinalIgnoreCase))
                throw new IOException("A local fixed NTFS volume is required.");

            // Hold all path directories open without FILE_SHARE_DELETE until the target is closed.
            using (SafeFileHandle rootHandle = OpenCheckedDirectory(root, false))
            using (SafeFileHandle windowsHandle = OpenCheckedDirectory(windows, true))
            using (SafeFileHandle logsHandle = OpenCheckedDirectory(logs, true))
            using (SafeFileHandle cbsHandle = OpenCheckedDirectory(cbs, true))
            {
                SafeFileHandle file;
                try
                {
                    file = Open(path, write ? GenericReadWrite | ReadControl : FileReadAttributes | ReadControl,
                        write ? 0 : FileShareReadWrite, OpenReparsePoint);
                }
                catch (Win32Exception error)
                {
                    if (allowRetired && error.NativeErrorCode == ErrorFileNotFound)
                        return null;
                    throw;
                }
                using (file)
                {
                    ByHandleFileInformation info = GetInfo(file);
                    if (((FileAttributes)info.Attributes & (Excluded | FileAttributes.Directory)) != 0 || info.NumberOfLinks != 1)
                        throw new IOException("Unsupported file attributes or multiple hard links.");
                    AssertTrustedAcl(file);
                    AssertOnlyDefaultStream(file);
                    return action(file);
                }
            }
        }

        private static void AssertOnlyDefaultStream(SafeFileHandle handle)
        {
            const int size = 1024;
            IntPtr buffer = Marshal.AllocHGlobal(size);
            try
            {
                if (!GetFileStreamInfo(handle, 7, buffer, size))
                    throw Win32Error();
                int next = Marshal.ReadInt32(buffer, 0);
                int nameBytes = Marshal.ReadInt32(buffer, 4);
                if (next != 0 || nameBytes != 14 ||
                    !String.Equals(Marshal.PtrToStringUni(IntPtr.Add(buffer, 24), nameBytes / 2), "::$DATA",
                        StringComparison.Ordinal))
                    throw new IOException("The log has an unsupported alternate data stream.");
            }
            finally { Marshal.FreeHGlobal(buffer); }
        }

        private static SafeFileHandle OpenCheckedDirectory(string path, bool requireAcl)
        {
            uint access = FileListDirectory | FileReadAttributes;
            if (requireAcl)
                access |= ReadControl;
            SafeFileHandle handle = Open(path, access, FileShareReadWrite, OpenDirectory | OpenReparsePoint);
            try
            {
                FileAttributes attributes = (FileAttributes)GetInfo(handle).Attributes;
                if ((attributes & FileAttributes.Directory) == 0 || (attributes & FileAttributes.ReparsePoint) != 0)
                    throw new IOException("A Windows log ancestor is a reparse point or is unavailable.");
                if (requireAcl)
                    AssertTrustedAcl(handle);
                return handle;
            }
            catch
            {
                handle.Dispose();
                throw;
            }
        }

        private static void AssertTrustedAcl(SafeFileHandle handle)
        {
            IntPtr pointer;
            uint status = GetSecurityInfo(handle, 1, 5, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, out pointer);
            if (status != 0)
                throw new Win32Exception((int)status);
            RawSecurityDescriptor descriptor;
            try
            {
                int length = checked((int)GetSecurityDescriptorLength(pointer));
                var bytes = new byte[length];
                Marshal.Copy(pointer, bytes, 0, length);
                descriptor = new RawSecurityDescriptor(bytes, 0);
            }
            finally { LocalFree(pointer); }

            if (descriptor.Owner == null || !TrustedSids.Contains(descriptor.Owner.Value))
                throw new IOException("Windows log ownership could not be verified.");

            // A null DACL grants access to everyone.
            if (descriptor.DiscretionaryAcl == null)
                throw new IOException("Windows log access control could not be verified.");

            foreach (GenericAce entry in descriptor.DiscretionaryAcl)
            {
                var ace = entry as QualifiedAce;
                if (ace == null)
                    throw new IOException("The Windows log path contains an unknown access control entry.");
                if (ace.AceQualifier != AceQualifier.AccessAllowed || (ace.AceFlags & AceFlags.InheritOnly) != 0)
                    continue;
                uint access = unchecked((uint)ace.AccessMask);
                if ((access & (0x50000000u | (uint)MutationRights)) != 0 && !TrustedSids.Contains(ace.SecurityIdentifier.Value))
                    throw new IOException("An untrusted account can modify the Windows log path.");
            }
        }

        private static Snapshot ReadSnapshot(SafeFileHandle handle)
        {
            ByHandleFileInformation info = GetInfo(handle);
            StandardInfo standard;
            CompressionInfo compression;
            if (!GetStandardInfo(handle, 1, out standard, (uint)Marshal.SizeOf(typeof(StandardInfo))) ||
                !GetCompressionInfo(handle, 8, out compression, (uint)Marshal.SizeOf(typeof(CompressionInfo))))
                throw Win32Error();

            long write = ((long)info.WriteTimeHigh << 32) | info.WriteTimeLow;
            if (standard.DeletePending != 0 || standard.Directory != 0 ||
                standard.EndOfFile < MinimumLength || standard.EndOfFile > MaximumLength ||
                DateTime.FromFileTimeUtc(write) > DateTime.UtcNow.AddDays(-30))
                throw new IOException("The file is recent, in use, or outside the safe size range.");

            bool compressed = ((FileAttributes)info.Attributes & FileAttributes.Compressed) != 0;
            return new Snapshot
            {
                Identity = String.Format(CultureInfo.InvariantCulture, "{0:X8}:{1:X8}{2:X8}",
                    info.VolumeSerial, info.IndexHigh, info.IndexLow),
                Length = standard.EndOfFile,
                LastWriteTicks = write,
                Allocation = compressed ? compression.CompressedFileSize : standard.AllocationSize,
                Compressed = compressed
            };
        }

        private static void WriteCompression(SafeFileHandle handle, ushort format)
        {
            uint bytes;
            if (!DeviceIoControlSet(handle, SetCompression, ref format, 2, IntPtr.Zero, 0, out bytes, IntPtr.Zero))
                throw Win32Error();
            if (!FlushFileBuffers(handle))
                throw Win32Error();
            ushort actual;
            if (!DeviceIoControlGet(handle, GetCompression, IntPtr.Zero, 0, out actual, 2, out bytes, IntPtr.Zero))
                throw Win32Error();
            if (bytes != 2 || (actual == 0) != (format == 0))
                throw new IOException("NTFS did not report the requested compression state.");
        }

        private static SafeFileHandle Open(string path, uint access, uint share, uint flags)
        {
            SafeFileHandle handle = CreateFile(path, access, share, IntPtr.Zero, OpenExisting, flags, IntPtr.Zero);
            if (handle.IsInvalid)
            {
                var error = Win32Error();
                handle.Dispose();
                throw error;
            }
            return handle;
        }

        private static ByHandleFileInformation GetInfo(SafeFileHandle handle)
        {
            ByHandleFileInformation result;
            if (!GetFileInformationByHandle(handle, out result))
                throw Win32Error();
            return result;
        }

        private static Win32Exception Win32Error()
        {
            return new Win32Exception(Marshal.GetLastWin32Error());
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct ByHandleFileInformation
        {
            public uint Attributes, CreationLow, CreationHigh, AccessLow, AccessHigh, WriteTimeLow, WriteTimeHigh,
                VolumeSerial, SizeHigh, SizeLow, NumberOfLinks, IndexHigh, IndexLow;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct StandardInfo
        {
            public long AllocationSize, EndOfFile;
            public uint NumberOfLinks;
            public byte DeletePending, Directory;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct CompressionInfo
        {
            public long CompressedFileSize;
            public ushort CompressionFormat;
            public byte CompressionUnitShift, ChunkShift, ClusterShift, Reserved0, Reserved1, Reserved2;
        }

        [DllImport("kernel32.dll", EntryPoint = "CreateFileW", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security,
            uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out ByHandleFileInformation info);
        [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx", SetLastError = true)]
        private static extern bool GetStandardInfo(SafeFileHandle handle, int kind, out StandardInfo info, uint size);
        [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx", SetLastError = true)]
        private static extern bool GetCompressionInfo(SafeFileHandle handle, int kind, out CompressionInfo info, uint size);
        [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx", SetLastError = true)]
        private static extern bool GetFileStreamInfo(SafeFileHandle handle, int kind, IntPtr info, int size);
        [DllImport("kernel32.dll", EntryPoint = "DeviceIoControl", SetLastError = true)]
        private static extern bool DeviceIoControlSet(SafeFileHandle handle, uint code, ref ushort input, uint inSize,
            IntPtr output, uint outSize, out uint size, IntPtr overlapped);
        [DllImport("kernel32.dll", EntryPoint = "DeviceIoControl", SetLastError = true)]
        private static extern bool DeviceIoControlGet(SafeFileHandle handle, uint code, IntPtr input, uint inSize,
            out ushort output, uint outSize, out uint size, IntPtr overlapped);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool FlushFileBuffers(SafeFileHandle handle);
        [DllImport("advapi32.dll")]
        private static extern uint GetSecurityInfo(SafeFileHandle handle, int objectType, uint securityInformation,
            IntPtr owner, IntPtr group, IntPtr acl, IntPtr sacl, out IntPtr descriptor);
        [DllImport("advapi32.dll")]
        private static extern uint GetSecurityDescriptorLength(IntPtr descriptor);
        [DllImport("kernel32.dll")]
        private static extern IntPtr LocalFree(IntPtr pointer);
    }
}
