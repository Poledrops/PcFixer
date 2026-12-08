using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace PCFixer
{
    public static class GamingGraphics
    {
        private const int DxgiNotFound = unchecked((int)0x887a0002);
        private static readonly Guid Factory1 = new Guid("770aae78-f26f-4dba-a829-253c83d1b387");
        private static readonly Guid Factory5 = new Guid("7632e1f5-ee65-4dca-87fd-84cd75f8838d");
        private static readonly Guid Output2 = new Guid("595e39d1-2724-4663-99b1-da969de28364");
        private static readonly Guid Device12 = new Guid("189819f1-1db6-4b57-be54-1821339b85f7");

        [DllImport("dxgi.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int CreateDXGIFactory1(ref Guid iid, out IntPtr factory);

        [DllImport("d3d11.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int D3D11CreateDevice(IntPtr adapter, uint driverType, IntPtr software,
            uint flags, IntPtr levels, uint levelCount, uint sdkVersion, IntPtr device,
            out uint featureLevel, IntPtr context);

        [DllImport("d3d12.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int D3D12CreateDevice(IntPtr adapter, uint featureLevel, ref Guid iid, IntPtr device);

        [DllImport("d3d12.dll", EntryPoint = "D3D12CreateDevice", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int OpenD3D12Device(IntPtr adapter, uint featureLevel, ref Guid iid, out IntPtr device);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int CheckFeatureSupport(IntPtr device, int feature, out uint data, uint bytes);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int EnumerateInterface(IntPtr parent, uint index, out IntPtr result);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private delegate bool SupportsOverlays(IntPtr output);

        [DllImport("powrprof.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern uint PowerGetUserConfiguredACPowerMode(out Guid mode);

        [DllImport("powrprof.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern uint PowerGetUserConfiguredDCPowerMode(out Guid mode);

        // Read only. The exports exist on Windows 11. Older builds return null.
        public static Guid? ProbePowerMode(bool onBattery)
        {
            try
            {
                Guid mode;
                uint status = onBattery ? PowerGetUserConfiguredDCPowerMode(out mode) : PowerGetUserConfiguredACPowerMode(out mode);
                if (status != 0)
                    return null;
                return mode;
            }
            catch (EntryPointNotFoundException) { return null; }
        }

        public static bool? ProbeTearingSupport()
        {
            IntPtr factory;
            Guid iid = Factory5;
            if (CreateDXGIFactory1(ref iid, out factory) < 0)
                return null;
            try
            {
                // IDXGIFactory5::CheckFeatureSupport, DXGI_FEATURE_PRESENT_ALLOW_TEARING.
                var check = (CheckFeatureSupport)Method(factory, 28, typeof(CheckFeatureSupport));
                uint enabled;
                if (check(factory, 0, out enabled, sizeof(uint)) < 0)
                    return null;
                return enabled != 0;
            }
            finally { Marshal.Release(factory); }
        }

        public sealed class Direct3DResult
        {
            public string D3D11HResult { get; set; }
            public string D3D11FeatureLevel { get; set; }
            public string D3D12AtFeatureLevel110HResult { get; set; }
            public uint? ShaderCacheSupportFlags { get; set; }
            public bool? AutomaticDiskShaderCacheSupported { get; set; }
        }

        public static Direct3DResult ProbeDirect3D(bool queryShaderCache)
        {
            Direct3DResult result = new Direct3DResult();
            uint level;
            int status = D3D11CreateDevice(IntPtr.Zero, 1, IntPtr.Zero, 0, IntPtr.Zero, 0, 7,
                IntPtr.Zero, out level, IntPtr.Zero);
            result.D3D11HResult = Hex(status);
            if (status >= 0)
                result.D3D11FeatureLevel = (level >> 12) + "." + ((level >> 8) & 0xf);
            Guid iid = Device12;
            status = D3D12CreateDevice(IntPtr.Zero, 0xb000, ref iid, IntPtr.Zero);
            result.D3D12AtFeatureLevel110HResult = Hex(status);
            IntPtr device;
            if (queryShaderCache && status >= 0 && OpenD3D12Device(IntPtr.Zero, 0xb000, ref iid, out device) >= 0)
            {
                try
                {
                    // ID3D12Device::CheckFeatureSupport, D3D12_FEATURE_SHADER_CACHE.
                    var check = (CheckFeatureSupport)Method(device, 13, typeof(CheckFeatureSupport));
                    uint flags;
                    if (check(device, 19, out flags, sizeof(uint)) >= 0)
                    {
                        result.ShaderCacheSupportFlags = flags;
                        result.AutomaticDiskShaderCacheSupported = (flags & 8) != 0;
                    }
                }
                finally { Marshal.Release(device); }
            }
            return result;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct AdapterInfo
        {
            public uint Handle;
            public uint LuidLowPart;
            public int LuidHighPart;
            public uint SourceCount;
            public int PrecisePresentRegionsPreferred;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct AdapterList
        {
            public uint Count;
            public IntPtr Adapters;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct WddmFeature
        {
            public uint Adapter;
            public uint FeatureId;
            public ushort Version;
            public ushort Flags;
        }

        [DllImport("gdi32.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int D3DKMTEnumAdapters2(ref AdapterList adapters);

        [DllImport("gdi32.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int D3DKMTIsFeatureEnabled(ref WddmFeature feature);

        [DllImport("gdi32.dll", ExactSpelling = true)]
        [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
        private static extern int D3DKMTCloseAdapter(ref uint adapter);

        public sealed class HardwareSchedulingResult
        {
            public uint WddmAdapterIndex { get; set; }
            public string Status { get; set; }
            public bool? Enabled { get; set; }
            public bool? SupportedByDriver { get; set; }
            public bool? SupportedOnCurrentConfig { get; set; }
        }

        public static HardwareSchedulingResult[] ProbeHardwareScheduling()
        {
            List<HardwareSchedulingResult> results = new List<HardwareSchedulingResult>();
            const int maximumAdapters = 32;
            int adapterSize = Marshal.SizeOf(typeof(AdapterInfo));
            AdapterList list = new AdapterList { Count = maximumAdapters, Adapters = Marshal.AllocHGlobal(maximumAdapters * adapterSize) };
            bool enumerated = false;
            try
            {
                if (D3DKMTEnumAdapters2(ref list) != 0 || list.Count > maximumAdapters) return results.ToArray();
                enumerated = true;
                for (uint index = 0; index < list.Count; index++)
                {
                    uint handle = unchecked((uint)Marshal.ReadInt32(list.Adapters, (int)index * adapterSize));
                    // DXGK_FEATURE_HWSCH in the Windows SDK has feature ID 0.
                    WddmFeature feature = new WddmFeature { Adapter = handle, FeatureId = 0 };
                    int status = D3DKMTIsFeatureEnabled(ref feature);
                    HardwareSchedulingResult row = new HardwareSchedulingResult { WddmAdapterIndex = index, Status = Hex(status) };
                    if (status == 0 && (feature.Flags & 2) != 0)
                    {
                        row.Enabled = (feature.Flags & 1) != 0;
                        row.SupportedByDriver = (feature.Flags & 4) != 0;
                        row.SupportedOnCurrentConfig = (feature.Flags & 8) != 0;
                    }
                    results.Add(row);
                }
            }
            finally
            {
                if (enumerated)
                {
                    for (int index = 0; index < list.Count; index++)
                    {
                        uint handle = unchecked((uint)Marshal.ReadInt32(list.Adapters, index * adapterSize));
                        if (handle != 0) D3DKMTCloseAdapter(ref handle);
                    }
                }
                Marshal.FreeHGlobal(list.Adapters);
            }
            return results.ToArray();
        }

        public sealed class OverlayResult
        {
            public uint AdapterIndex { get; set; }
            public uint OutputIndex { get; set; }
            public bool? SupportsOverlays { get; set; }
        }

        public static OverlayResult[] ProbeOverlays()
        {
            Guid iid = Factory1;
            IntPtr factory;
            Marshal.ThrowExceptionForHR(CreateDXGIFactory1(ref iid, out factory));
            List<OverlayResult> results = new List<OverlayResult>();
            try
            {
                // IDXGIFactory1::EnumAdapters1 and IDXGIAdapter::EnumOutputs.
                var enumerateAdapters = (EnumerateInterface)Method(factory, 12, typeof(EnumerateInterface));
                for (uint adapterIndex = 0; adapterIndex < 32; adapterIndex++)
                {
                    IntPtr adapter;
                    int status = enumerateAdapters(factory, adapterIndex, out adapter);
                    if (status == DxgiNotFound) break;
                    Marshal.ThrowExceptionForHR(status);
                    try
                    {
                        var enumerateOutputs = (EnumerateInterface)Method(adapter, 7, typeof(EnumerateInterface));
                        for (uint outputIndex = 0; outputIndex < 32; outputIndex++)
                        {
                            IntPtr output;
                            status = enumerateOutputs(adapter, outputIndex, out output);
                            if (status == DxgiNotFound) break;
                            Marshal.ThrowExceptionForHR(status);
                            try
                            {
                                OverlayResult row = new OverlayResult { AdapterIndex = adapterIndex, OutputIndex = outputIndex };
                                IntPtr output2;
                                Guid outputIid = Output2;
                                if (Marshal.QueryInterface(output, ref outputIid, out output2) >= 0)
                                {
                                    try
                                    {
                                        // IDXGIOutput2::SupportsOverlays.
                                        var supports = (SupportsOverlays)Method(output2, 23, typeof(SupportsOverlays));
                                        row.SupportsOverlays = supports(output2);
                                    }
                                    finally { Marshal.Release(output2); }
                                }
                                results.Add(row);
                            }
                            finally { Marshal.Release(output); }
                        }
                    }
                    finally { Marshal.Release(adapter); }
                }
            }
            finally { Marshal.Release(factory); }
            return results.ToArray();
        }

        private static Delegate Method(IntPtr instance, int slot, Type signature)
        {
            IntPtr table = Marshal.ReadIntPtr(instance);
            return Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(table, slot * IntPtr.Size), signature);
        }

        private static string Hex(int status) { return "0x" + unchecked((uint)status).ToString("X8"); }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern IntPtr LoadLibraryExW(string fileName, IntPtr file, uint flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Ansi, ExactSpelling = true)]
        private static extern IntPtr GetProcAddress(IntPtr module, string symbol);
        [DllImport("kernel32.dll")]
        private static extern bool FreeLibrary(IntPtr module);

        [StructLayout(LayoutKind.Sequential)]
        private struct VulkanInstanceCreateInfo
        {
            public uint Type;
            public IntPtr Next;
            public uint Flags;
            public IntPtr ApplicationInfo;
            public uint LayerCount;
            public IntPtr LayerNames;
            public uint ExtensionCount;
            public IntPtr ExtensionNames;
        }

        [UnmanagedFunctionPointer(CallingConvention.Winapi)]
        private delegate int CreateInstance(ref VulkanInstanceCreateInfo info, IntPtr allocator, out IntPtr instance);
        [UnmanagedFunctionPointer(CallingConvention.Winapi)]
        private delegate int EnumeratePhysicalDevices(IntPtr instance, ref uint count, IntPtr devices);
        [UnmanagedFunctionPointer(CallingConvention.Winapi)]
        private delegate void DestroyInstance(IntPtr instance, IntPtr allocator);

        public sealed class VulkanResult
        {
            public string State { get; set; }
            public int? Result { get; set; }
            public uint? PhysicalDeviceCount { get; set; }
        }

        public static VulkanResult ProbeVulkan()
        {
            // LOAD_LIBRARY_SEARCH_SYSTEM32. Use the loader delivered with the Windows driver.
            IntPtr module = LoadLibraryExW("vulkan-1.dll", IntPtr.Zero, 0x800);
            if (module == IntPtr.Zero) return new VulkanResult { State = "LoaderUnavailable" };
            try
            {
                IntPtr createPointer = GetProcAddress(module, "vkCreateInstance");
                IntPtr enumeratePointer = GetProcAddress(module, "vkEnumeratePhysicalDevices");
                IntPtr destroyPointer = GetProcAddress(module, "vkDestroyInstance");
                if (createPointer == IntPtr.Zero || enumeratePointer == IntPtr.Zero || destroyPointer == IntPtr.Zero)
                    return new VulkanResult { State = "LoaderExportsUnavailable" };
                var create = (CreateInstance)Marshal.GetDelegateForFunctionPointer(createPointer, typeof(CreateInstance));
                var enumerate = (EnumeratePhysicalDevices)Marshal.GetDelegateForFunctionPointer(enumeratePointer, typeof(EnumeratePhysicalDevices));
                var destroy = (DestroyInstance)Marshal.GetDelegateForFunctionPointer(destroyPointer, typeof(DestroyInstance));
                VulkanInstanceCreateInfo info = new VulkanInstanceCreateInfo { Type = 1 };
                IntPtr instance;
                int status = create(ref info, IntPtr.Zero, out instance);
                if (status != 0) return new VulkanResult { State = "InstanceCreationFailed", Result = status };
                try
                {
                    uint count = 0;
                    status = enumerate(instance, ref count, IntPtr.Zero);
                    if (status != 0) return new VulkanResult { State = "EnumerationFailed", Result = status };
                    return new VulkanResult { State = count == 0 ? "NoPhysicalDevice" : "Observed", Result = status, PhysicalDeviceCount = count };
                }
                finally { destroy(instance, IntPtr.Zero); }
            }
            finally { FreeLibrary(module); }
        }
    }
}
