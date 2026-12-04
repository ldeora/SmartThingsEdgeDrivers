using System.Runtime.InteropServices;

namespace ComputerHost.WindowsAgent;

public sealed class WindowsSuspendState
{
    private sealed record Snapshot(SuspendCapability Capability, ulong SampledAt);
    private Snapshot _snapshot = new(SuspendCapability.Unknown, 0);
    private readonly Func<WindowsSuspendObservation> _probe;
    private readonly Func<ulong> _clock;
    private readonly object _probeGate = new();
    public const ulong LeaseMilliseconds = 75_000;

    public WindowsSuspendState() : this(WindowsPowerCapabilities.Observe, WindowsMetrics.GetTickCount64) { }

    public WindowsSuspendState(Func<WindowsSuspendObservation> probe, Func<ulong> clock)
    {
        _probe = probe;
        _clock = clock;
    }

    private static WindowsSuspendObservation Unknown =>
        new(SuspendCapability.Unknown, null, null);

    // Nonblocking HTTP read. GetTickCount64 is elapsed system time, including
    // sleep; no capability API, subprocess or synchronization wait in info.
    public SuspendCapability Read()
    {
        var current = Volatile.Read(ref _snapshot);
        if (current.Capability != SuspendCapability.Supported)
            return current.Capability;
        try
        {
            var now = _clock();
            return now >= current.SampledAt && now - current.SampledAt < LeaseMilliseconds
                ? SuspendCapability.Supported : SuspendCapability.Unknown;
        }
        catch (Exception) { return SuspendCapability.Unknown; }
    }

    // One observation in flight across worker and authenticated requests.
    // Contention or a failed probe is inconclusive, never positive, and
    // cannot renew the cached lease. Dispatch waits at most 250 ms for the gate.
    public const int DispatchProbeWaitMilliseconds = 250;

    public WindowsSuspendObservation ProbeFresh(bool dispatch = false)
    {
        // Only authenticated dispatch may wait briefly for another probe.
        // This bounds gate acquisition, not the synchronous native call.
        if (!Monitor.TryEnter(_probeGate, dispatch ? DispatchProbeWaitMilliseconds : 0))
            return Unknown;
        try
        {
            var observed = _probe();
            if (observed.Capability == SuspendCapability.Unsupported)
            {
                Volatile.Write(ref _snapshot, new Snapshot(SuspendCapability.Unsupported, 0));
                return observed;
            }
            if (observed.Capability == SuspendCapability.Unknown)
                return observed;
            if (observed.Capability != SuspendCapability.Supported)
                return Unknown;
            var now = _clock();
            Volatile.Write(ref _snapshot, new Snapshot(SuspendCapability.Supported, now));
            return observed;
        }
        catch (Exception)
        {
            // Ordinary managed exceptions, including unexpected interop
            // failures, cannot terminate monitoring or authorize execution.
            return Unknown;
        }
        finally { Monitor.Exit(_probeGate); }
    }
}

public sealed class WindowsSuspendSamplingService(
    WindowsSuspendState state, ILogger<WindowsSuspendSamplingService> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Do not block host startup on native capability observation.
        await Task.Yield();
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(30));
        WindowsSuspendObservation? previous = null;
        while (!stoppingToken.IsCancellationRequested)
        {
            var observed = state.ProbeFresh();
            if (previous != observed)
            {
                logger.LogInformation("Windows suspend evidence S3={S3} AoAc={AoAc} eligibility={Capability}",
                    observed.SystemS3, observed.AoAc, observed.Capability);
                previous = observed;
            }
            try { if (!await timer.WaitForNextTickAsync(stoppingToken)) break; }
            catch (OperationCanceledException) { break; }
        }
    }
}

public readonly record struct WindowsHardwareView(Dictionary<string, object?> Hardware, string[] Actions);

public static class WindowsHardwareInfo
{
    public static WindowsHardwareView Read(WindowsSuspendState state, bool enabled) =>
        Build(state.Read(), enabled, RuntimeInformation.ProcessArchitecture, IntPtr.Size * 8);

    public static WindowsHardwareView Build(SuspendCapability capability, bool enabled,
        Architecture processArchitecture, int pointerBits)
    {
        // Only Windows x64 installers are currently supported. This is the
        // agent process architecture, including x64 emulation, not OS/CPU.
        var hardware = new Dictionary<string, object?>
        {
            ["wake_on_lan"] = "unknown",
            ["suspend"] = capability switch
            {
                SuspendCapability.Supported => "supported",
                SuspendCapability.Unsupported => "unsupported",
                _ => "unknown"
            },
            ["architecture_state"] = processArchitecture == Architecture.X64 ? "supported" :
                Enum.IsDefined(processArchitecture) ? "unsupported" : "unknown"
        };
        if (processArchitecture == Architecture.X64)
            hardware["architecture"] = "amd64";
        if (pointerBits is 32 or 64)
            hardware["userspace_bits"] = pointerBits;
        string[] actions = !enabled ? [] :
            capability == SuspendCapability.Supported ? ["reboot", "shutdown", "suspend"] :
            ["reboot", "shutdown"];
        return new(hardware, actions);
    }
}
