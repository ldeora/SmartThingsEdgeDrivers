using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace ComputerHost.WindowsAgent;

/// <summary>Exact local HTTP authority allowlist; never resolve a request's Host.</summary>
public sealed class HostAuthority
{
    private readonly HashSet<string> names = new(StringComparer.OrdinalIgnoreCase) { "localhost" };

    public HostAuthority(IEnumerable<string> localNames, string? aliases = null)
    {
        foreach (var value in localNames)
        {
            var name = DnsName(value);
            if (name is null) continue;
            names.Add(name);
            var shortName = name.Split('.')[0];
            names.Add(shortName);
            names.Add(shortName + ".local");
        }

        if (string.IsNullOrWhiteSpace(aliases)) return;
        var entries = aliases.Split(',');
        if (entries.Length > 16)
            throw new ArgumentException("At most 16 HTTP host aliases may be configured.");
        foreach (var entry in entries)
        {
            var name = DnsName(entry.Trim());
            if (name is null || IsIpv4(name))
                throw new ArgumentException("Invalid HTTP host alias; use exact DNS names without ports.");
            names.Add(name);
        }
    }

    public static HostAuthority ForLocalMachine(string? aliases)
    {
        var localNames = new List<string> { Environment.MachineName };
        try
        {
            // Local system DNS configuration, not resolution of client input.
            var network = IPGlobalProperties.GetIPGlobalProperties();
            var host = network.HostName;
            if (!string.IsNullOrWhiteSpace(host))
            {
                localNames.Add(host);
                if (!host.Contains('.') && !string.IsNullOrWhiteSpace(network.DomainName))
                    localNames.Add(host + "." + network.DomainName);
            }
        }
        catch (NetworkInformationException)
        {
            // Short machine name and literal IP access remain available.
        }
        return new HostAuthority(localNames, aliases);
    }

    private static string? DnsName(string value)
    {
        if (value.EndsWith('.')) value = value[..^1];
        if (value.Length is < 1 or > 253) return null;
        foreach (var label in value.Split('.'))
        {
            if (label.Length is < 1 or > 63 ||
                !char.IsAsciiLetterOrDigit(label[0]) ||
                !char.IsAsciiLetterOrDigit(label[^1]) ||
                label.Any(c => !char.IsAsciiLetterOrDigit(c) && c != '-'))
                return null;
        }
        return value;
    }

    private static bool IsIpv4(string value)
    {
        var parts = value.Split('.');
        return parts.Length == 4 && parts.All(part =>
            part.Length is >= 1 and <= 3 &&
            (part.Length == 1 || part[0] != '0') &&
            part.All(char.IsAsciiDigit) &&
            int.TryParse(part, out var number) && number <= 255);
    }

    private static bool ValidPort(string suffix) =>
        suffix.Length is >= 2 and <= 6 && suffix[0] == ':' &&
        suffix[1..].All(char.IsAsciiDigit) &&
        int.TryParse(suffix[1..], out var port) && port is >= 1 and <= 65535;

    public bool Allows(string? authority)
    {
        if (string.IsNullOrEmpty(authority) || authority.Length > 260) return false;
        if (authority[0] == '[')
        {
            var end = authority.IndexOf(']');
            if (end < 0 || (end + 1 != authority.Length && !ValidPort(authority[(end + 1)..])))
                return false;
            var literal = authority[1..end];
            if (literal.Any(c => !char.IsAsciiHexDigit(c) && c != ':' && c != '.'))
                return false; // no scoped, escaped or otherwise ambiguous literals
            if (literal.Contains('.') && !IsIpv4(literal[(literal.LastIndexOf(':') + 1)..]))
                return false;
            return IPAddress.TryParse(literal, out var address) &&
                address.AddressFamily == AddressFamily.InterNetworkV6;
        }

        var colon = authority.IndexOf(':');
        var host = colon < 0 ? authority : authority[..colon];
        if (colon >= 0 && !ValidPort(authority[colon..])) return false;
        if (IsIpv4(host)) return true;
        var name = DnsName(host);
        return name is not null && names.Contains(name);
    }
}
