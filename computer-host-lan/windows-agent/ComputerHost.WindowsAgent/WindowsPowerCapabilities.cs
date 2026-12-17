using System.Runtime.InteropServices;

namespace ComputerHost.WindowsAgent;

// This is read-only evidence, not execution authorization. The current
// release has not yet qualified Modern Standby or S1/S2-only operation.
public enum SuspendCapability
{
    Unknown,
    Unsupported,
    Supported
}

public readonly record struct WindowsSuspendObservation(
    SuspendCapability Capability, bool? SystemS3, bool? AoAc);

public static class WindowsPowerCapabilities
{
    // SYSTEM_POWER_CAPABILITIES in the current Windows SDK (winnt.h).
    // Only the two required BOOLEAN members are interpreted. Explicit size
    // reserves the ENTIRE native output buffer, including the remaining
    // fields. Native SDK compile-time assertions independently pin the ABI.
    // No managed bool fields: Win32 BOOLEAN is an unsigned byte.
    [StructLayout(LayoutKind.Explicit, Size = 76)]
    public struct NativeCapabilities
    {
        [FieldOffset(5)] public byte SystemS3;
        [FieldOffset(20)] public byte AoAc;
    }

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("powrprof.dll", ExactSpelling = true, SetLastError = true)]
    private static extern byte GetPwrCapabilities(out NativeCapabilities capabilities);

    public delegate byte ReadCapabilities(out NativeCapabilities capabilities);

    public static WindowsSuspendObservation Observe()
    {
        if (!OperatingSystem.IsWindows())
            return Unknown;
        return Observe(GetPwrCapabilities);
    }

    private static WindowsSuspendObservation Unknown =>
        new(SuspendCapability.Unknown, null, null);

    // Injectable native boundary. No exception text or raw structure data
    // goes onto the wire or into logs; the result carries only fixed evidence.
    public static WindowsSuspendObservation Observe(ReadCapabilities reader)
    {
        try
        {
            if (reader(out var capabilities) == 0)
                return Unknown;

            // BOOLEAN uses zero for false and nonzero for true.
            bool s3 = capabilities.SystemS3 != 0;
            bool aoac = capabilities.AoAc != 0;
            // Conflicting S3 and S0-idle evidence is inconclusive rather
            // than granting an unqualified sleep mechanism.
            var result = s3
                ? (aoac ? SuspendCapability.Unknown : SuspendCapability.Supported)
                : SuspendCapability.Unsupported;
            return new(result, s3, aoac);
        }
        catch (Exception ex) when (ex is DllNotFoundException or
            EntryPointNotFoundException or BadImageFormatException or
            MarshalDirectiveException or PlatformNotSupportedException or
            System.ComponentModel.Win32Exception)
        {
            return Unknown;
        }
    }
}
