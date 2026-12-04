namespace ComputerHost.WindowsAgent;

/// <summary>The wire contract is shared with the shared Linux protocol-v2 agent.</summary>
public static class AgentContract
{
    public const string Protocol = "computer-host-agent";
    public const int ApiVersion = 2;
    public const string Platform = "windows";
    public const string AgentVersion = "0.3.0-beta.1";
    public const string ServiceType = "_computerhost._tcp.local";
    public const int DefaultPort = 8765;

    public const string HardwareFeature = "hardware-capabilities-v1";
    public static readonly string[] MonitoringFeatures = ["health", "metrics", HardwareFeature, "wol-metadata"];
    public static readonly string[] SupportedPowerActions = ["reboot", "shutdown", "suspend"];

    // Successful v2 responses stay flat; payload fields cannot replace the
    // authoritative envelope. Errors retain their existing HTTP contracts.
    public static Dictionary<string, object?> Envelope(string installationId,
        params (string Key, object? Value)[] payload)
    {
        var response = new Dictionary<string, object?>
        {
            ["protocol"] = Protocol, ["api_version"] = ApiVersion,
            ["platform"] = Platform, ["id"] = installationId
        };
        foreach (var (key, value) in payload)
            response.Add(key, value);
        return response;
    }

    public static Dictionary<string, object?> PowerAccepted(string installationId, string action) =>
        Envelope(installationId, ("accepted", true), ("action", action));
}
