using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json.Serialization;

namespace UniBridge.Core.Services;

public sealed record LANPeerInfo(
    [property: JsonPropertyName("peerId")] string PeerId,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("platform")] string Platform,
    [property: JsonPropertyName("version")] string Version,
    [property: JsonPropertyName("port")] int Port,
    [property: JsonPropertyName("requiresAuth")] bool RequiresAuth,
    [property: JsonPropertyName("totalBytes")] long TotalBytes,
    [property: JsonPropertyName("availableBytes")] long AvailableBytes,
    [property: JsonPropertyName("isReadOnly")] bool IsReadOnly
);

public sealed record LANFileEntryDTO(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("path")] string Path,
    [property: JsonPropertyName("isDirectory")] bool IsDirectory,
    [property: JsonPropertyName("size")] long Size,
    [property: JsonPropertyName("modifiedEpoch")] double ModifiedEpoch,
    [property: JsonPropertyName("isHidden")] bool IsHidden,
    [property: JsonPropertyName("relativeSearchPath")] string? RelativeSearchPath
);

public sealed record LANHashResponse(
    [property: JsonPropertyName("path")] string Path,
    [property: JsonPropertyName("sha256")] string Sha256,
    [property: JsonPropertyName("size")] long Size
);

public sealed record LANUploadResponse(
    [property: JsonPropertyName("ok")] bool Ok,
    [property: JsonPropertyName("path")] string Path,
    [property: JsonPropertyName("bytesWritten")] long BytesWritten,
    [property: JsonPropertyName("sha256")] string Sha256,
    [property: JsonPropertyName("verified")] bool Verified
);

public sealed record PairedLANPeer(
    string Id,
    string Name,
    string BaseUrl,
    string Token,
    string Platform,
    DateTime LastSeen
);

public sealed record DiscoveredLANPeer(
    string Id,
    string Name,
    string BaseUrl,
    string Host,
    int Port,
    string Platform,
    bool RequiresAuth,
    DateTime LastSeen
);

public sealed record LANActivityItem(
    string Id,
    DateTime Timestamp,
    string Action,
    string Detail
);

public sealed record LANNetworkInterface(
    string Id,
    string Name,
    string Address
);

public static class LANPairingHelper
{
    public static string BuildPairingUrl(string baseUrl, string token)
    {
        var normalized = NormalizeBaseUrl(baseUrl);
        if (string.IsNullOrWhiteSpace(token)) return normalized;
        return $"{normalized}/?token={Uri.EscapeDataString(token)}";
    }

    public static string NormalizeBaseUrl(string raw)
    {
        var trimmed = raw.Trim().TrimEnd('/');
        if (!trimmed.Contains("://", StringComparison.Ordinal))
        {
            trimmed = "http://" + trimmed;
        }
        return trimmed;
    }

    public static bool TryParsePairingInput(string rawInput, string? manualToken, out string baseUrl, out string token)
    {
        baseUrl = string.Empty;
        token = (manualToken ?? string.Empty).Trim();

        var input = (rawInput ?? string.Empty).Trim();
        if (string.IsNullOrEmpty(input)) return false;

        if (input.StartsWith("unibridge://", StringComparison.OrdinalIgnoreCase))
        {
            if (Uri.TryCreate(input, UriKind.Absolute, out var customUri))
            {
                var query = ParseQueryString(customUri.Query);
                if (query.TryGetValue("url", out var urlVal) && !string.IsNullOrWhiteSpace(urlVal))
                {
                    baseUrl = NormalizeBaseUrl(urlVal);
                }
                else if (query.TryGetValue("host", out var hostVal) && !string.IsNullOrWhiteSpace(hostVal))
                {
                    var port = query.TryGetValue("port", out var pVal) && int.TryParse(pVal, out var pNum) ? pNum : 47592;
                    baseUrl = $"http://{hostVal}:{port}";
                }

                if (query.TryGetValue("token", out var tok) && !string.IsNullOrWhiteSpace(tok))
                {
                    token = tok.Trim();
                }

                return !string.IsNullOrEmpty(baseUrl);
            }
        }

        var withScheme = NormalizeBaseUrl(input);
        if (!Uri.TryCreate(withScheme, UriKind.Absolute, out var uri) || string.IsNullOrWhiteSpace(uri.Host))
        {
            return false;
        }

        var portPart = uri.IsDefaultPort ? string.Empty : $":{uri.Port}";
        baseUrl = $"{uri.Scheme}://{uri.Host}{portPart}";

        var q = ParseQueryString(uri.Query);
        if (q.TryGetValue("token", out var qToken) && !string.IsNullOrWhiteSpace(qToken))
        {
            token = qToken.Trim();
        }
        return true;
    }

    public static Dictionary<string, string> ParseQueryString(string? query)
    {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrWhiteSpace(query)) return result;

        var trimmed = query.TrimStart('?');
        foreach (var pair in trimmed.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var idx = pair.IndexOf('=');
            if (idx < 0)
            {
                result[Uri.UnescapeDataString(pair)] = string.Empty;
            }
            else
            {
                var k = Uri.UnescapeDataString(pair[..idx]);
                var v = Uri.UnescapeDataString(pair[(idx + 1)..]);
                result[k] = v;
            }
        }
        return result;
    }

    public static List<LANNetworkInterface> GetLocalIPv4Interfaces()
    {
        var list = new List<LANNetworkInterface>();
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up) continue;
                if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;

                var props = ni.GetIPProperties();
                foreach (var ua in props.UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    if (IPAddress.IsLoopback(ua.Address)) continue;
                    var ip = ua.Address.ToString();
                    if (ip.StartsWith("169.254.", StringComparison.Ordinal)) continue;

                    list.Add(new LANNetworkInterface(ip, ni.Name, ip));
                }
            }
        }
        catch
        {
            // Ignore network enumeration error on headless/restricted hosts
        }

        if (list.Count == 0)
        {
            list.Add(new LANNetworkInterface("127.0.0.1", "Loopback", "127.0.0.1"));
        }

        return list;
    }
}
