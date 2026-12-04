using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging.Abstractions;

namespace ComputerHost.WindowsAgent;

public static class WindowsSuspendIntegrationTests
{
    private static readonly WindowsSuspendObservation Positive = new(SuspendCapability.Supported, true, false);
    private static readonly WindowsSuspendObservation Negative = new(SuspendCapability.Unsupported, false, false);
    private static readonly WindowsSuspendObservation Unknown = new(SuspendCapability.Unknown, null, null);

    private static void Assert(bool condition, string message)
    {
        if (!condition) throw new Exception("FAILED: " + message);
        Console.WriteLine("PASS " + message);
    }

    private static PowerDispatcher Dispatcher(WindowsSuspendState state, Action<string> execute,
        Func<TimeSpan, Task>? delay = null, CancellationToken stopping = default) =>
        new(NullLogger<PowerDispatcher>.Instance, execute, delay ?? (_ => Task.CompletedTask), state, stopping);

    public static async Task Run()
    {
        CacheAndWire();
        AuthAndPrequeue();
        await Contention();
        await DispatchContention();
        await DelayedRefusal("confirmed negative", () => Negative);
        await DelayedRefusal("unknown", () => Unknown);
        await DelayedRefusal("unexpected exception", () => throw new TypeLoadException());
        await DelayedRefusal("service stopping", () => Positive, stop: true);
        await DelayedSuccess();
    }

    private static void CacheAndWire()
    {
        ulong now = 100;
        var observation = Positive;
        var calls = 0;
        var fail = false;
        var state = new WindowsSuspendState(() =>
        {
            calls++;
            if (fail) throw new SEHException();
            return observation;
        }, () => now);
        Assert(state.Read() == SuspendCapability.Unknown && calls == 0,
            "startup cache unknown and no request-driven capability read");
        state.ProbeFresh();
        var view = WindowsHardwareInfo.Read(state, true);
        Assert(view.Hardware["suspend"] as string == "supported" &&
               view.Actions.SequenceEqual(new[] { "reboot", "shutdown", "suspend" }) && calls == 1,
            "same positive cache drives wire and action list");
        observation = Unknown;
        now += 30_000;
        state.ProbeFresh();
        Assert(state.Read() == SuspendCapability.Supported, "inconclusive retains positive lease");
        fail = true;
        now += 30_000;
        Assert(state.ProbeFresh() == Unknown && state.Read() == SuspendCapability.Supported,
            "unexpected managed exception retains original lease and monitoring");
        now = 75_100;
        view = WindowsHardwareInfo.Read(state, true);
        Assert(view.Hardware["suspend"] as string == "unknown" &&
               view.Actions.SequenceEqual(new[] { "reboot", "shutdown" }),
            "expiry removes suspend from the same wire snapshot");
        fail = false;
        observation = Positive;
        state.ProbeFresh();
        Assert(state.Read() == SuspendCapability.Supported, "positive evidence recovers expired lease");
        observation = Negative;
        state.ProbeFresh();
        Assert(state.Read() == SuspendCapability.Unsupported, "definite negative immediately invalidates lease");
        observation = Unknown;
        state.ProbeFresh();
        Assert(state.Read() == SuspendCapability.Unsupported, "unknown cannot resurrect revoked positive");
        observation = Positive;
        state.ProbeFresh();
        now--;
        Assert(state.Read() == SuspendCapability.Unknown, "clock regression cannot extend lease");

        var off = WindowsHardwareInfo.Build(SuspendCapability.Supported, false, Architecture.X64, 64);
        Assert(off.Actions.Length == 0 && off.Hardware["suspend"] as string == "supported" &&
               off.Hardware["architecture"] as string == "amd64" &&
               off.Hardware["wake_on_lan"] as string == "unknown",
            "monitoring-only native capability is independent of power opt-in");
        foreach (var arch in new[] { Architecture.Arm64, Architecture.X86 })
        {
            var unsupported = WindowsHardwareInfo.Build(SuspendCapability.Unknown, true, arch, 64);
            Assert(!unsupported.Hardware.ContainsKey("architecture") &&
                   unsupported.Hardware["architecture_state"] as string == "unsupported",
                "unpublished Windows execution target cannot imply amd64: " + arch);
        }
        var unknown = WindowsHardwareInfo.Build(SuspendCapability.Unknown, true, (Architecture)999, 0);
        Assert(unknown.Hardware["architecture_state"] as string == "unknown" &&
               !unknown.Hardware.ContainsKey("architecture") && !unknown.Hardware.ContainsKey("userspace_bits"),
            "unknown target and pointer width omitted without coercion");
    }

    private static void AuthAndPrequeue()
    {
        int calls = 0;
        var observation = Positive;
        var state = new WindowsSuspendState(() => { calls++; return observation; }, () => 1);
        state.ProbeFresh();
        observation = Negative;
        var executed = new List<string>();
        var dispatcher = Dispatcher(state, executed.Add);
        var auth = new PowerAuthentication(new string('a', 64));
        var context = new DefaultHttpContext();
        const string id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
        const string remote = "unknown";
        string nonce = auth.Issue(remote)!;
        context.Request.Headers["X-ComputerHost-Nonce"] = nonce;
        context.Request.Headers["X-ComputerHost-Signature"] = new string('0', 64);
        int? Status(bool enabled, string action) =>
            ((IStatusCodeHttpResult)WindowsPowerRequest.Handle(action, context, id, enabled, auth, dispatcher)).StatusCode;
        Assert(Status(false, "suspend") == 403 && calls == 1, "disabled power does not probe");
        Assert(Status(true, "bogus") == 404 && calls == 1, "unknown action does not probe");
        Assert(Status(true, "suspend") == 401 && calls == 1, "invalid HMAC precedes fresh probe");
        context.Request.Headers["X-ComputerHost-Signature"] = auth.Sign("suspend", nonce);
        Assert(Status(true, "suspend") == 409 && calls == 2 && executed.Count == 0,
            "fresh negative after valid cached evidence refuses before queueing");
        Assert(Status(true, "suspend") == 401 && calls == 2, "definite refusal consumes nonce");
        Assert(dispatcher.TrySchedule("shutdown") == PowerDispatchResult.Accepted &&
               executed.SequenceEqual(new[] { "shutdown" }) && calls == 2,
            "refusal releases slot and does not change mandatory action behavior");
        Assert(dispatcher.TrySchedule("suspend") == PowerDispatchResult.SuspendUnavailable && calls == 2,
            "known negative cached state refuses without extra native call");

        var error = false;
        var failing = new WindowsSuspendState(() => error ? throw new TypeLoadException() : Positive, () => 1);
        failing.ProbeFresh();
        error = true;
        Assert(Dispatcher(failing, _ => throw new Exception("must not execute")).TrySchedule("suspend") ==
               PowerDispatchResult.SuspendUnavailable, "unexpected fresh exception refuses before queueing");
    }

    private static async Task Contention()
    {
        using var entered = new ManualResetEventSlim();
        using var release = new ManualResetEventSlim();
        var blocking = false;
        var state = new WindowsSuspendState(() =>
        {
            if (blocking)
            {
                entered.Set();
                if (!release.Wait(TimeSpan.FromSeconds(5))) throw new TimeoutException();
            }
            return Positive;
        }, () => 1);
        state.ProbeFresh();
        blocking = true;
        var task = Task.Run(() => state.ProbeFresh());
        try
        {
            Assert(entered.Wait(TimeSpan.FromSeconds(5)), "worker holds native observation gate");
            Assert(state.Read() == SuspendCapability.Supported, "cache read does not wait behind native probe");
            Assert(state.ProbeFresh() == Unknown, "concurrent observation fails closed without waiting");
        }
        finally { release.Set(); await task.WaitAsync(TimeSpan.FromSeconds(5)); }
    }

    private static async Task DispatchContention()
    {
        using var entered = new ManualResetEventSlim();
        using var release = new ManualResetEventSlim();
        int reads = 0;
        var state = new WindowsSuspendState(() =>
        {
            if (Interlocked.Increment(ref reads) == 2)
            {
                entered.Set();
                if (!release.Wait(TimeSpan.FromSeconds(5))) throw new TimeoutException();
            }
            return Positive;
        }, () => 1);
        state.ProbeFresh();
        var worker = Task.Run(() => state.ProbeFresh());
        try
        {
            Assert(entered.Wait(TimeSpan.FromSeconds(5)), "contended dispatch fixture holds gate");
            var watch = System.Diagnostics.Stopwatch.StartNew();
            Assert(state.ProbeFresh(dispatch: true) == Unknown && reads == 2,
                "dispatch refuses when gate remains occupied");
            Assert(watch.ElapsedMilliseconds >= 200 && watch.Elapsed < TimeSpan.FromSeconds(3),
                "dispatch gate wait is bounded and not immediate");
            // Release from a dedicated thread, not a queued pool continuation.
            var releaser = new Thread(() => { Thread.Sleep(30); release.Set(); });
            releaser.Start();
            try
            {
                Assert(state.ProbeFresh(dispatch: true) == Positive && reads == 3,
                    "short contention permits independent fresh dispatch observation");
            }
            finally { releaser.Join(); }
        }
        finally { release.Set(); await worker.WaitAsync(TimeSpan.FromSeconds(5)); }
    }

    private static async Task DelayedRefusal(string label, Func<WindowsSuspendObservation> recheck, bool stop = false)
    {
        var phase = 0;
        var state = new WindowsSuspendState(() => Volatile.Read(ref phase) == 0 ? Positive : recheck(), () => 1);
        state.ProbeFresh();
        var entered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var executed = new ConcurrentQueue<string>();
        using var stopping = new CancellationTokenSource();
        var dispatcher = Dispatcher(state, executed.Enqueue, delay =>
        {
            if (delay != TimeSpan.FromSeconds(3)) throw new InvalidOperationException("wrong grace");
            entered.TrySetResult(true);
            return release.Task;
        }, stopping.Token);
        Assert(dispatcher.TrySchedule("suspend") == PowerDispatchResult.Accepted, "queued acceptance: " + label);
        try
        {
            await entered.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Assert(dispatcher.TrySchedule("reboot") == PowerDispatchResult.Busy, "slot held during grace: " + label);
            Volatile.Write(ref phase, 1);
            if (stop) stopping.Cancel();
        }
        finally { release.TrySetResult(true); }
        var deadline = System.Diagnostics.Stopwatch.StartNew();
        PowerDispatchResult result;
        do
        {
            result = dispatcher.TrySchedule("reboot");
            if (result != PowerDispatchResult.Busy) break;
            await Task.Delay(10);
        } while (deadline.Elapsed < TimeSpan.FromSeconds(5));
        Assert(result == PowerDispatchResult.Accepted &&
               executed.SequenceEqual(new[] { "reboot" }),
            "delayed recheck refuses execution and releases slot: " + label);
    }

    private static async Task DelayedSuccess()
    {
        var calls = 0;
        var state = new WindowsSuspendState(() => { Interlocked.Increment(ref calls); return Positive; }, () => 1);
        state.ProbeFresh();
        var done = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var dispatcher = Dispatcher(state, action => done.TrySetResult(action));
        Assert(dispatcher.TrySchedule("suspend") == PowerDispatchResult.Accepted, "positive prequeue accepted");
        Assert(await done.Task.WaitAsync(TimeSpan.FromSeconds(5)) == "suspend" && calls == 3,
            "positive cached, prequeue and delayed observations are separate");
    }
}
