using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace UniBridge.Core.Services;

/// <summary>
/// Discovers nearby UniBridge peers via UDP LAN beacons (port 47593) and manages saved paired Wi-Fi peers.
/// Compatible with both macOS and Windows UniBridge beacons.
/// </summary>
public sealed class WiFiDiscoveryService : IDisposable
{
    public const int BeaconPort = 47593;

    private sealed record UdpBeaconPayload(
        string peerId,
        string name,
        string platform,
        int port,
        bool requiresAuth
    );

    private readonly object _lock = new();
    private readonly Dictionary<string, DiscoveredLANPeer> _discovered = new(StringComparer.OrdinalIgnoreCase);
    private readonly List<PairedLANPeer> _paired = [];
    private readonly string _storePath;

    private CancellationTokenSource? _cts;
    private UdpClient? _udpListener;

    public WiFiDiscoveryService(string? customStoreDirectory = null)
    {
        var root = customStoreDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "UniBridge");
        Directory.CreateDirectory(root);
        _storePath = Path.Combine(root, "paired_peers.json");
        LoadPairedPeers();
    }

    public event Action? PeersChanged;

    public IReadOnlyList<DiscoveredLANPeer> DiscoveredPeers
    {
        get
        {
            lock (_lock)
            {
                var cutoff = DateTime.UtcNow.AddSeconds(-30);
                var stale = _discovered.Where(k => k.Value.LastSeen < cutoff).Select(k => k.Key).ToList();
                foreach (var key in stale) _discovered.Remove(key);
                return _discovered.Values.OrderBy(p => p.Name, StringComparer.OrdinalIgnoreCase).ToList();
            }
        }
    }

    public IReadOnlyList<PairedLANPeer> PairedPeers
    {
        get
        {
            lock (_lock)
            {
                return _paired.ToList();
            }
        }
    }

    public void Start(string? localPeerId = null, string? localName = null, int? localServerPort = null)
    {
        Stop();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;

        try
        {
            _udpListener = new UdpClient();
            _udpListener.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            _udpListener.Client.Bind(new IPEndPoint(IPAddress.Any, BeaconPort));
            _udpListener.EnableBroadcast = true;
            _ = Task.Run(() => ListenLoopAsync(_udpListener, ct), ct);
        }
        catch
        {
            // Port may be unavailable in restricted environments; manual pairing still works.
        }

        if (!string.IsNullOrEmpty(localPeerId) && localServerPort is > 0)
        {
            _ = Task.Run(() => BroadcastLoopAsync(localPeerId, localName ?? Environment.MachineName, localServerPort.Value, ct), ct);
        }
    }

    public void Stop()
    {
        try { _cts?.Cancel(); } catch { /* ignore */ }
        try { _udpListener?.Close(); } catch { /* ignore */ }
        try { _udpListener?.Dispose(); } catch { /* ignore */ }
        _udpListener = null;
        _cts?.Dispose();
        _cts = null;
    }

    public void SavePairedPeer(PairedLANPeer peer)
    {
        lock (_lock)
        {
            _paired.RemoveAll(p => string.Equals(p.Id, peer.Id, StringComparison.OrdinalIgnoreCase)
                                   || string.Equals(p.BaseUrl, peer.BaseUrl, StringComparison.OrdinalIgnoreCase));
            _paired.Add(peer);
            PersistPairedPeersLocked();
        }
        PeersChanged?.Invoke();
    }

    public void RemovePairedPeer(string id)
    {
        lock (_lock)
        {
            _paired.RemoveAll(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase));
            PersistPairedPeersLocked();
        }
        PeersChanged?.Invoke();
    }

    private async Task ListenLoopAsync(UdpClient listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var res = await listener.ReceiveAsync(ct).ConfigureAwait(false);
                var json = Encoding.UTF8.GetString(res.Buffer);
                var beacon = JsonSerializer.Deserialize<UdpBeaconPayload>(json);
                if (beacon is null || string.IsNullOrWhiteSpace(beacon.peerId) || beacon.port <= 0) continue;

                var host = res.RemoteEndPoint.Address.ToString();
                var baseUrl = $"http://{host}:{beacon.port}";
                var discovered = new DiscoveredLANPeer(
                    beacon.peerId,
                    string.IsNullOrWhiteSpace(beacon.name) ? host : beacon.name,
                    baseUrl,
                    host,
                    beacon.port,
                    string.IsNullOrWhiteSpace(beacon.platform) ? "LAN" : beacon.platform,
                    beacon.requiresAuth,
                    DateTime.UtcNow);

                lock (_lock)
                {
                    _discovered[beacon.peerId] = discovered;
                }
                PeersChanged?.Invoke();
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch
            {
                await Task.Delay(500, ct).ConfigureAwait(false);
            }
        }
    }

    private static async Task BroadcastLoopAsync(string peerId, string name, int serverPort, CancellationToken ct)
    {
        using var sender = new UdpClient();
        sender.EnableBroadcast = true;
        var payload = JsonSerializer.Serialize(new UdpBeaconPayload(peerId, name, "Windows", serverPort, true));
        var bytes = Encoding.UTF8.GetBytes(payload);
        var endpoint = new IPEndPoint(IPAddress.Broadcast, BeaconPort);

        while (!ct.IsCancellationRequested)
        {
            try
            {
                await sender.SendAsync(bytes, endpoint, ct).ConfigureAwait(false);
            }
            catch
            {
                // Ignore transient broadcast error
            }

            try
            {
                await Task.Delay(TimeSpan.FromSeconds(4), ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }
        }
    }

    private void LoadPairedPeers()
    {
        try
        {
            if (!File.Exists(_storePath)) return;
            var json = File.ReadAllText(_storePath);
            var list = JsonSerializer.Deserialize<List<PairedLANPeer>>(json);
            if (list is null) return;
            lock (_lock)
            {
                _paired.Clear();
                _paired.AddRange(list);
            }
        }
        catch
        {
            // Ignore malformed store
        }
    }

    private void PersistPairedPeersLocked()
    {
        try
        {
            var json = JsonSerializer.Serialize(_paired, new JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(_storePath, json);
        }
        catch
        {
            // Ignore IO errors
        }
    }

    public void Dispose() => Stop();
}
