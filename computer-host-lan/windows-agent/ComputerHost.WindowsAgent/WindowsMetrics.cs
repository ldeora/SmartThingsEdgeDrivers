using System.Runtime.InteropServices;

namespace ComputerHost.WindowsAgent;

public sealed class WindowsMetrics
{
    private readonly CpuWindow _cpu;

    public WindowsMetrics() : this(new CpuWindow(() => GetTickCount64() / 1000.0)) { }

    public WindowsMetrics(CpuWindow cpu) { _cpu = cpu; }

    [StructLayout(LayoutKind.Sequential)]
    private struct WinFileTime { public uint Low; public uint High; public readonly ulong Value => ((ulong)High << 32) | Low; }

    [StructLayout(LayoutKind.Sequential)]
    private struct MemoryStatus
    {
        public uint Length;
        public uint MemoryLoad;
        public ulong TotalPhys;
        public ulong AvailPhys;
        public ulong TotalPageFile;
        public ulong AvailPageFile;
        public ulong TotalVirtual;
        public ulong AvailVirtual;
        public ulong AvailExtendedVirtual;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetSystemTimes(out WinFileTime idle, out WinFileTime kernel, out WinFileTime user);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GlobalMemoryStatusEx(ref MemoryStatus status);

    [DllImport("kernel32.dll")]
    public static extern ulong GetTickCount64();

    public readonly record struct CpuSample(ulong Idle, ulong Kernel, ulong User);

    private static bool Valid(CpuSample sample) => sample.Idle <= sample.Kernel;

    // Kernel includes Idle. Subtract the cumulative counters before
    // conversion to double; do not overflow an unsigned sum of deltas.
    private static (double Total, double Idle)? Delta(CpuSample first, CpuSample after)
    {
        if (!Valid(first) || !Valid(after) || after.Idle < first.Idle ||
            after.Kernel < first.Kernel || after.User < first.User) return null;
        var kernel = after.Kernel - first.Kernel;
        var user = after.User - first.User;
        var idle = after.Idle - first.Idle;
        var total = (double)kernel + user;
        return total > 0 && idle <= kernel ? (total, idle) : null;
    }

    /// <summary>CPU utilization from cumulative counter deltas.</summary>
    public static double? CpuPercent(CpuSample? before, CpuSample after)
    {
        if (before is not CpuSample first) return null;
        var delta = Delta(first, after);
        if (delta is null) return null;
        return Math.Round(100.0 * (delta.Value.Total - delta.Value.Idle) / delta.Value.Total, 1);
    }

    public sealed class CpuWindow(Func<double> clock)
    {
        public const double SampleSeconds = 2;
        public const double WindowSeconds = 10;
        public const double MaxGapSeconds = 4;
        private const int MaxSamples = 16;
        private readonly object _gate = new();
        private readonly List<(double Time, CpuSample Counters)> _samples = new();
        private double? _current;

        public void Record(CpuSample? counters)
        {
            lock (_gate)
            {
                var now = clock();
                _current = null;
                if (!double.IsFinite(now) || counters is not CpuSample sample || !Valid(sample))
                {
                    _samples.Clear();
                    return;
                }
                if (_samples.Count > 0)
                {
                    var previous = _samples[^1];
                    var gap = now - previous.Time;
                    if (!(gap > 0 && gap <= MaxGapSeconds) ||
                        Delta(previous.Counters, sample) is null)
                        _samples.Clear();
                }
                _samples.Add((now, sample));
                if (_samples.Count > MaxSamples) _samples.RemoveAt(0);
                var cutoff = now - WindowSeconds;
                while (_samples.Count > 1 && _samples[1].Time <= cutoff)
                    _samples.RemoveAt(0);
                var first = _samples[0];
                if (first.Time > cutoff || _samples.Count < 2) return;
                var second = _samples[1];
                var full = Delta(first.Counters, sample);
                var edge = Delta(first.Counters, second.Counters);
                if (full is null || edge is null) return;
                var fraction = (cutoff - first.Time) / (second.Time - first.Time);
                var total = full.Value.Total - fraction * edge.Value.Total;
                var idle = full.Value.Idle - fraction * edge.Value.Idle;
                if (total > 0 && idle >= 0 && idle <= total)
                    _current = Math.Round(100.0 * (total - idle) / total, 1);
            }
        }

        public double? Read()
        {
            lock (_gate)
            {
                if (_samples.Count == 0) return null;
                var age = clock() - _samples[^1].Time;
                return age >= 0 && age <= MaxGapSeconds ? _current : null;
            }
        }
    }

    public void SampleCpu()
    {
        if (!GetSystemTimes(out var idle, out var kernel, out var user))
        {
            var error = Marshal.GetLastWin32Error();
            _cpu.Record(null);
            throw new System.ComponentModel.Win32Exception(error, "GetSystemTimes failed");
        }
        _cpu.Record(new CpuSample(idle.Value, kernel.Value, user.Value));
    }

    public object Read(string id, string bootId)
    {
        var mem = new MemoryStatus { Length = (uint)Marshal.SizeOf<MemoryStatus>() };
        if (!GlobalMemoryStatusEx(ref mem))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "GlobalMemoryStatusEx failed");
        var memoryAvailableBytes = Math.Min(mem.AvailPhys, mem.TotalPhys);
        var memoryUsedBytes = mem.TotalPhys - memoryAvailableBytes;
        double? disk = null;
        long? diskTotalBytes = null;
        long? diskUsedBytes = null;
        long? diskAvailableBytes = null;
        try
        {
            var windowsPath = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            var root = Path.GetPathRoot(windowsPath);
            if (!string.IsNullOrEmpty(root))
            {
                var drive = new DriveInfo(root);
                if (drive.IsReady && drive.TotalSize > 0)
                {
                    var totalBytes = drive.TotalSize;
                    var availableBytes = drive.AvailableFreeSpace;
                    var freeBytes = drive.TotalFreeSpace;
                    if (availableBytes >= 0 && availableBytes <= totalBytes &&
                        freeBytes >= 0 && freeBytes <= totalBytes)
                    {
                        // Keep the original percent. Quotas may make AvailableFreeSpace
                        // smaller than TotalFreeSpace; these are distinct measurements.
                        disk = Math.Round(100.0 * (totalBytes - availableBytes) / totalBytes, 1);
                        diskTotalBytes = totalBytes;
                        diskUsedBytes = totalBytes - freeBytes;
                        diskAvailableBytes = availableBytes;
                    }
                }
            }
        }
        catch (IOException) { /* Unknown metric is not zero. */ }
        catch (UnauthorizedAccessException) { /* Unknown metric is not zero. */ }
        var cpu = _cpu.Read();
        return new
        {
            protocol = AgentContract.Protocol,
            api_version = AgentContract.ApiVersion,
            platform = AgentContract.Platform,
            id,
            cpu_usage_percent = cpu,
            memory_usage_percent = Math.Round(100.0 * memoryUsedBytes / Math.Max(1.0, mem.TotalPhys), 1),
            memory_total_bytes = mem.TotalPhys,
            memory_used_bytes = memoryUsedBytes,
            memory_available_bytes = memoryAvailableBytes,
            disk_root_usage_percent = disk,
            disk_root_total_bytes = diskTotalBytes,
            disk_root_used_bytes = diskUsedBytes,
            disk_root_available_bytes = diskAvailableBytes,
            cpu_temperature_c = (double?)null,
            cpu_temperature_label = (string?)null,
            uptime_seconds = Math.Round(GetTickCount64() / 1000.0, 1),
            boot_id = bootId
        };
    }
}

public sealed class CpuSamplingService(WindowsMetrics metrics, ILogger<CpuSamplingService> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(WindowsMetrics.CpuWindow.SampleSeconds));
        while (!stoppingToken.IsCancellationRequested)
        {
            try { metrics.SampleCpu(); }
            catch (Exception ex) { logger.LogWarning(ex, "Windows CPU sample unavailable"); }
            try { if (!await timer.WaitForNextTickAsync(stoppingToken)) break; }
            catch (OperationCanceledException) { break; }
        }
    }
}
