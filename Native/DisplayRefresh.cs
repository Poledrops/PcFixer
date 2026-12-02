using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

namespace PCFixer
{
    public static class DisplayRefresh
    {
        private const int CurrentSettings = -1, RegistrySettings = -2;
        private const uint FrequencyField = 0x00400000, DisplayModeFields = 0x007c0000, TestOnly = 2, SaveForUser = 1, NoReset = 0x10000000;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        internal struct Mode
        {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
            public ushort SpecVersion, DriverVersion, Size, DriverExtra;
            public uint Fields;
            public int X, Y;
            public uint Orientation, FixedOutput;
            public short Color, Duplex, YResolution, TTOption, Collate;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string FormName;
            public ushort LogPixels;
            public uint BitsPerPixel, Width, Height, DisplayFlags, Frequency;
            public uint IcmMethod, IcmIntent, MediaType, DitherType, Reserved1, Reserved2, PanningWidth, PanningHeight;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct Device
        {
            public uint Size;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
            public uint Flags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceId;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Luid
        {
            public uint LowPart;
            public int HighPart;
            public override string ToString() { return HighPart.ToString("X8") + LowPart.ToString("X8"); }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PathInfo
        {
            public Luid SourceAdapter;
            public uint SourceId, SourceModeIndex, SourceStatus;
            public Luid TargetAdapter;
            public uint TargetId, TargetModeIndex;
            public int Technology, Rotation, Scaling;
            public uint RefreshNumerator, RefreshDenominator, ScanLineOrdering;
            public int TargetAvailable;
            public uint TargetStatus, Flags;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct DeviceInfoHeader
        {
            public uint Type, Size;
            public Luid Adapter;
            public uint Id;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct SourceName
        {
            public DeviceInfoHeader Header;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct TargetName
        {
            public DeviceInfoHeader Header;
            public uint Flags;
            public int Technology;
            public ushort EdidManufacturer, EdidProduct;
            public uint ConnectorInstance;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string Friendly;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string MonitorPath;
        }

        [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern bool EnumDisplayDevicesW(string device, uint index, ref Device info, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern bool EnumDisplaySettingsExW(string device, int index, ref Mode mode, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int ChangeDisplaySettingsExW(string device, ref Mode mode, IntPtr window, uint flags, IntPtr parameter);
        [DllImport("user32.dll", ExactSpelling = true)]
        private static extern int GetSystemMetrics(int index);
        [DllImport("user32.dll", ExactSpelling = true)]
        private static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
        [DllImport("user32.dll", ExactSpelling = true)]
        private static extern int QueryDisplayConfig(uint flags, ref uint paths, [Out] PathInfo[] pathInfo, ref uint modes, IntPtr modeInfo, IntPtr topology);
        [DllImport("user32.dll", ExactSpelling = true, EntryPoint = "DisplayConfigGetDeviceInfo")]
        private static extern int GetSourceName(ref SourceName packet);
        [DllImport("user32.dll", ExactSpelling = true, EntryPoint = "DisplayConfigGetDeviceInfo")]
        private static extern int GetTargetName(ref TargetName packet);

        private sealed class Route
        {
            public string Source, Monitor, Identity, SignalSize;
            public double? ActiveHz;
            public bool Dynamic, Available;
        }

        public sealed class ScreenInfo
        {
            public string Device { get; internal set; }
            public string Monitor { get; internal set; }
            public bool Primary { get; internal set; }
            public uint Width { get; internal set; }
            public uint Height { get; internal set; }
            public double ActiveHz { get; internal set; }
            public uint? MaxTestedHz { get; internal set; }
            public string State { get; internal set; }
        }

        public sealed class Trial
        {
            internal string Device, Topology, RouteIdentity, SignalSize;
            internal Mode Original, Saved, Candidate;
            internal bool Attempted, SaveAttempted;
            public ScreenInfo Screen { get; internal set; }
        }

        private static List<Route> ReadRoutes()
        {
            // QDC_ONLY_ACTIVE_PATHS with virtual refresh rates when Windows supports them.
            uint flags = 0x42;
            for (int retry = 0; retry < 4; retry++)
            {
                uint pathCount, modeCount;
                int result = GetDisplayConfigBufferSizes(flags, out pathCount, out modeCount);
                if (result == 87 && flags != 2) { flags = 2; continue; }
                if (result != 0 || pathCount > 128 || modeCount > 512) return null;
                if (pathCount == 0) return new List<Route>();
                PathInfo[] paths = new PathInfo[pathCount];
                string[] signalSizes = new string[pathCount];
                // DISPLAYCONFIG_MODE_INFO has a 16-byte header and a 48-byte union.
                IntPtr modes = Marshal.AllocHGlobal((int)modeCount * 64);
                try
                {
                    result = QueryDisplayConfig(flags, ref pathCount, paths, ref modeCount, modes, IntPtr.Zero);
                    if (result == 0)
                    {
                        for (int index = 0; index < pathCount; index++)
                        {
                            uint modeIndex = paths[index].TargetModeIndex;
                            if (modeIndex >= modeCount) continue;
                            int offset = (int)modeIndex * 64;
                            // DISPLAYCONFIG_MODE_INFO_TYPE_TARGET and targetVideoSignalInfo.activeSize.
                            if (Marshal.ReadInt32(modes, offset) != 2) continue;
                            int width = Marshal.ReadInt32(modes, offset + 40);
                            int height = Marshal.ReadInt32(modes, offset + 44);
                            if (width > 0 && height > 0) signalSizes[index] = width + "x" + height;
                        }
                    }
                }
                finally { Marshal.FreeHGlobal(modes); }
                if (result == 122) continue;
                if (result == 87 && flags != 2) { flags = 2; continue; }
                if (result != 0) return null;

                List<Route> routes = new List<Route>();
                for (int index = 0; index < pathCount; index++)
                {
                    PathInfo path = paths[index];
                    SourceName source = new SourceName {
                        Header = new DeviceInfoHeader { Type = 1, Size = (uint)Marshal.SizeOf(typeof(SourceName)), Adapter = path.SourceAdapter, Id = path.SourceId }
                    };
                    if (GetSourceName(ref source) != 0 || String.IsNullOrEmpty(source.Name)) return null;
                    TargetName target = new TargetName {
                        Header = new DeviceInfoHeader { Type = 2, Size = (uint)Marshal.SizeOf(typeof(TargetName)), Adapter = path.TargetAdapter, Id = path.TargetId }
                    };
                    bool targetRead = GetTargetName(ref target) == 0;
                    routes.Add(new Route {
                        Source = source.Name, Monitor = targetRead ? target.Friendly : null,
                        Identity = source.Name + "/" + path.SourceAdapter + "/" + path.SourceId + "/" + path.TargetAdapter + "/" +
                            path.TargetId + "/" + path.Technology + "/" + path.Rotation + "/" + path.Scaling + "/" +
                            (path.Flags & 0x10) + "/" + (targetRead ? target.MonitorPath : ""),
                        ActiveHz = path.RefreshDenominator == 0 ? (double?)null : (double)path.RefreshNumerator / path.RefreshDenominator,
                        Dynamic = (path.Flags & 0x10) != 0,
                        SignalSize = signalSizes[index],
                        Available = path.TargetAvailable != 0 && targetRead && !String.IsNullOrEmpty(target.MonitorPath)
                    });
                }
                return routes;
            }
            return null;
        }

        private static bool ReadMode(string device, int index, out Mode mode)
        {
            mode = new Mode { Size = (ushort)Marshal.SizeOf(typeof(Mode)) };
            return EnumDisplaySettingsExW(device, index, ref mode, 0);
        }

        private static bool SameGeometry(Mode first, Mode second)
        {
            return first.Width == second.Width && first.Height == second.Height && first.Orientation == second.Orientation &&
                first.BitsPerPixel == second.BitsPerPixel && first.DisplayFlags == second.DisplayFlags && first.FixedOutput == second.FixedOutput;
        }

        private static bool SameMode(Mode first, Mode second)
        {
            return SameGeometry(first, second) && first.X == second.X && first.Y == second.Y && first.Frequency == second.Frequency;
        }

        private static int SetFrequency(string device, Mode mode, uint flags)
        {
            // Win32 validates these fields together. All four geometry values match the current mode.
            mode.Fields &= DisplayModeFields;
            return ChangeDisplaySettingsExW(device, ref mode, IntPtr.Zero, flags, IntPtr.Zero);
        }

        private static IEnumerable<Mode> EnumerateModes(string device)
        {
            Mode mode;
            for (int index = 0; index < 4096 && ReadMode(device, index, out mode); index++)
                yield return mode;
        }

        private static IEnumerable<Mode> CompatibleModesDescending(Mode current, IEnumerable<Mode> modes)
        {
            SortedDictionary<uint, Mode> rates = new SortedDictionary<uint, Mode>();
            foreach (Mode mode in modes)
            {
                if ((mode.Fields & FrequencyField) != 0 && mode.Frequency > 1 && SameGeometry(current, mode) && !rates.ContainsKey(mode.Frequency))
                    rates.Add(mode.Frequency, mode);
            }
            List<uint> keys = new List<uint>(rates.Keys);
            for (int index = keys.Count - 1; index >= 0; index--)
                yield return rates[keys[index]];
        }

        private static bool FindHighest(string device, Mode current, out Mode best)
        {
            foreach (Mode candidate in CompatibleModesDescending(current, EnumerateModes(device)))
            {
                if (SetFrequency(device, candidate, TestOnly) == 0)
                {
                    best = candidate;
                    best.X = current.X;
                    best.Y = current.Y;
                    return true;
                }
            }
            best = current;
            return false;
        }

        private static string Topology(List<Route> routes)
        {
            if (routes == null) return null;
            List<string> ids = routes.ConvertAll(delegate(Route route) { return route.Identity; });
            ids.Sort(StringComparer.Ordinal);
            return String.Join("\n", ids.ToArray());
        }

        private static List<Trial> Inspect()
        {
            List<Trial> result = new List<Trial>();
            List<Route> routes = ReadRoutes();
            string topology = Topology(routes);
            for (uint index = 0; index < 32; index++)
            {
                Device device = new Device { Size = (uint)Marshal.SizeOf(typeof(Device)) };
                if (!EnumDisplayDevicesW(null, index, ref device, 0)) break;
                if ((device.Flags & 1) == 0) continue; // DISPLAY_DEVICE_ATTACHED_TO_DESKTOP
                Mode current;
                if (!ReadMode(device.Name, CurrentSettings, out current) || current.Frequency <= 1) continue;
                ScreenInfo row = new ScreenInfo {
                    Device = device.Name, Width = current.Width, Height = current.Height, ActiveHz = current.Frequency,
                    Primary = (device.Flags & 4) != 0, State = "TopologyUnavailable" // DISPLAY_DEVICE_PRIMARY_DEVICE
                };
                Trial trial = new Trial { Screen = row, Device = device.Name, Original = current, Topology = topology };
                result.Add(trial);
                if (routes == null) continue;
                List<Route> connected = routes.FindAll(delegate(Route route) { return route.Source == device.Name; });
                if (connected.Count != 1) { row.State = "SharedOrUnverifiedOutput"; continue; }
                Route selected = connected[0];
                trial.RouteIdentity = selected.Identity;
                trial.SignalSize = selected.SignalSize;
                row.Monitor = selected.Monitor;
                if (selected.ActiveHz.HasValue && selected.ActiveHz.Value > 1) row.ActiveHz = selected.ActiveHz.Value;
                if (!selected.Available || GetSystemMetrics(0x1000) != 0) { row.State = "UnverifiedOrRemoteOutput"; continue; } // SM_REMOTESESSION
                bool highestFound = FindHighest(device.Name, current, out trial.Candidate);
                if (highestFound) row.MaxTestedHz = trial.Candidate.Frequency;
                if (selected.Dynamic) { row.State = "DynamicRefreshActive"; continue; }
                if (!highestFound) { row.State = "NoTestedMode"; continue; }
                if (trial.Candidate.Frequency == current.Frequency) { row.State = "AtHighestTestedRate"; continue; }
                if (trial.Candidate.Frequency < current.Frequency) { row.State = "AboveHighestTestedRate"; continue; }
                if (!selected.ActiveHz.HasValue || Math.Abs(row.ActiveHz - current.Frequency) > 1)
                    { row.State = "ActiveRateUnverified"; continue; }
                if (trial.SignalSize == null || !ReadMode(device.Name, RegistrySettings, out trial.Saved) || !SameMode(trial.Saved, current) ||
                    SetFrequency(device.Name, current, TestOnly) != 0)
                { row.State = "OriginalModeUnverified"; continue; }
                row.State = "UpgradeAvailable";
            }
            return result;
        }

        public static ScreenInfo[] GetScreens()
        {
            return Inspect().ConvertAll(delegate(Trial trial) { return trial.Screen; }).ToArray();
        }

        public static Trial PreparePrimary()
        {
            return Inspect().Find(delegate(Trial trial) { return trial.Screen.Primary && trial.Screen.State == "UpgradeAvailable"; });
        }

        private static bool ReadUnchangedDisplay(Trial trial, bool restoring, out Mode mode)
        {
            if (!ReadMode(trial.Device, CurrentSettings, out mode)) return false;
            if (!restoring && (!SameGeometry(mode, trial.Original) || mode.X != trial.Original.X || mode.Y != trial.Original.Y)) return false;
            List<Route> routes = ReadRoutes();
            if (routes == null) return false;
            List<Route> selected = routes.FindAll(delegate(Route route) { return route.Source == trial.Device; });
            if (selected.Count != 1 || !String.Equals(selected[0].Identity, trial.RouteIdentity, StringComparison.Ordinal)) return false;
            return restoring || (String.Equals(Topology(routes), trial.Topology, StringComparison.Ordinal) &&
                String.Equals(selected[0].SignalSize, trial.SignalSize, StringComparison.Ordinal) &&
                selected[0].ActiveHz.HasValue && Math.Abs(selected[0].ActiveHz.Value - mode.Frequency) <= 1);
        }

        public static bool Preview(Trial trial)
        {
            Mode active, saved;
            if (!ReadUnchangedDisplay(trial, false, out active) || !SameMode(active, trial.Original) ||
                !ReadMode(trial.Device, RegistrySettings, out saved) || !SameMode(saved, trial.Saved)) return false;
            trial.Attempted = true;
            return SetFrequency(trial.Device, trial.Candidate, 0) == 0 &&
                ReadUnchangedDisplay(trial, false, out active) && SameMode(active, trial.Candidate);
        }

        public static bool Keep(Trial trial)
        {
            Mode active, saved;
            if (!trial.Attempted || !ReadUnchangedDisplay(trial, false, out active) || !SameMode(active, trial.Candidate) ||
                !ReadMode(trial.Device, RegistrySettings, out saved) || !SameMode(saved, trial.Saved)) return false;
            trial.SaveAttempted = true;
            if (SetFrequency(trial.Device, trial.Candidate, SaveForUser) != 0) return false;
            return ReadMode(trial.Device, RegistrySettings, out saved) && SameMode(saved, trial.Candidate) &&
                ReadUnchangedDisplay(trial, false, out active) && SameMode(active, trial.Candidate);
        }

        public static bool Restore(Trial trial)
        {
            if (!trial.Attempted) return true;
            Mode active, saved;
            if (!ReadUnchangedDisplay(trial, true, out active) ||
                (active.Frequency != trial.Original.Frequency && active.Frequency != trial.Candidate.Frequency)) return false;
            bool registryRestored = !trial.SaveAttempted ||
                (ReadMode(trial.Device, RegistrySettings, out saved) && (SameMode(saved, trial.Saved) ||
                (SameMode(saved, trial.Candidate) && SetFrequency(trial.Device, trial.Saved, SaveForUser | NoReset) == 0)));
            if (active.Frequency == trial.Candidate.Frequency && SetFrequency(trial.Device, trial.Original, 0) != 0) return false;
            return registryRestored && ReadMode(trial.Device, RegistrySettings, out saved) && SameMode(saved, trial.Saved) &&
                ReadUnchangedDisplay(trial, true, out active) && SameMode(active, trial.Original);
        }
    }
}
