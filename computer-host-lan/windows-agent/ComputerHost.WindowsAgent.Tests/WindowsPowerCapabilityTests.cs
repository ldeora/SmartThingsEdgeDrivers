using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace ComputerHost.WindowsAgent;

public static class WindowsPowerCapabilityTests
{
    private static void Assert(bool condition, string message)
    {
        if (!condition) throw new Exception("FAILED: " + message);
        Console.WriteLine("PASS " + message);
    }

    public static void Run()
    {
        Assert(Marshal.SizeOf<WindowsPowerCapabilities.NativeCapabilities>() == 76,
            "marshaled native capability buffer covers entire SDK structure");
        Assert(Unsafe.SizeOf<WindowsPowerCapabilities.NativeCapabilities>() == 76,
            "actual managed blittable storage covers entire SDK structure");
        Assert(Marshal.OffsetOf<WindowsPowerCapabilities.NativeCapabilities>("SystemS3").ToInt32() == 5 &&
               Marshal.OffsetOf<WindowsPowerCapabilities.NativeCapabilities>("AoAc").ToInt32() == 20,
            "managed BOOLEAN offsets match SDK contract");

        foreach (var (s3, aoac, expected) in new (byte, byte, SuspendCapability)[]
        {
            (0, 0, SuspendCapability.Unsupported),
            (0, 1, SuspendCapability.Unsupported),
            (1, 0, SuspendCapability.Supported),
            (1, 1, SuspendCapability.Unknown),
            (255, 0, SuspendCapability.Supported),
            (0, 255, SuspendCapability.Unsupported),
        })
        {
            var observation = WindowsPowerCapabilities.Observe(
                (out WindowsPowerCapabilities.NativeCapabilities native) =>
                {
                    native = new() { SystemS3 = s3, AoAc = aoac };
                    return 1;
                });
            Assert(observation == new WindowsSuspendObservation(expected, s3 != 0, aoac != 0),
                $"capability policy S3={s3} AoAc={aoac}: {expected}");
        }

        var failed = WindowsPowerCapabilities.Observe(
            (out WindowsPowerCapabilities.NativeCapabilities native) =>
            {
                native = new() { SystemS3 = 1, AoAc = 0 };
                return 0;
            });
        Assert(failed == new WindowsSuspendObservation(SuspendCapability.Unknown, null, null),
            "failed native call cannot establish support even with positive buffer");

        foreach (var exception in new Exception[]
        {
            new DllNotFoundException(), new EntryPointNotFoundException(),
            new BadImageFormatException(), new MarshalDirectiveException(),
            new PlatformNotSupportedException(), new Win32Exception(5)
        })
        {
            var unknown = WindowsPowerCapabilities.Observe(
                (out WindowsPowerCapabilities.NativeCapabilities native) => throw exception);
            Assert(unknown == failed, "native boundary failure remains unknown: " + exception.GetType().Name);
        }

        // Actual native read, never a power operation. Native SDK executable
        // is independently compiled in the Windows workflow.
        if (OperatingSystem.IsWindows())
        {
            var actual = WindowsPowerCapabilities.Observe();
            Assert(actual.SystemS3.HasValue && actual.AoAc.HasValue,
                "actual Windows GetPwrCapabilities returned readable evidence");
            Console.WriteLine($"WINDOWS_SUSPEND_OBSERVATION S3={actual.SystemS3} AoAc={actual.AoAc} eligibility={actual.Capability}");
        }
        else
        {
            Assert(WindowsPowerCapabilities.Observe() == failed, "non-Windows probe remains unknown");
        }
    }
}
