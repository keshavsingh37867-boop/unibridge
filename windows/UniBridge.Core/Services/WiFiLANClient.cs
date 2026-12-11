using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

/// <summary>
/// HTTP/1.1 client for communicating with peer UniBridge Wi-Fi/LAN servers (macOS &amp; Windows).
/// </summary>
public sealed class WiFiLANClient : IDisposable
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    private readonly HttpClient _http;

    public WiFiLANClient()
    {
        _http = new HttpClient
        {
            Timeout = Timeout.InfiniteTimeSpan
        };
    }

    public async Task<LANPeerInfo> FetchInfoAsync(string baseUrl, string token, CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(15));
        using var req = BuildRequest(HttpMethod.Get, baseUrl, "/api/v1/info", null, token);
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
        var json = await resp.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
        return JsonSerializer.Deserialize<LANPeerInfo>(json, JsonOptions)
               ?? throw new IOException("Invalid peer info response.");
    }

    public async Task<List<BrowserEntry>> ListDirectoryAsync(
        string baseUrl,
        string token,
        string peerId,
        string path,
        bool showHidden,
        SortField sortBy,
        bool ascending,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(25));
        var query = new Dictionary<string, string?>
        {
            ["path"] = string.IsNullOrEmpty(path) ? "/" : path,
            ["hidden"] = showHidden ? "1" : "0",
            ["sort"] = sortBy switch
            {
                SortField.Size => "size",
                SortField.DateModified => "date",
                SortField.Kind => "kind",
                _ => "name"
            },
            ["asc"] = ascending ? "1" : "0"
        };

        using var req = BuildRequest(HttpMethod.Get, baseUrl, "/api/v1/list", query, token);
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
        var json = await resp.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
        var dtos = JsonSerializer.Deserialize<List<LANFileEntryDTO>>(json, JsonOptions) ?? [];

        var entries = new List<BrowserEntry>(dtos.Count);
        foreach (var dto in dtos)
        {
            entries.Add(MapEntry(dto, peerId, baseUrl, token));
        }
        return entries;
    }

    public async Task CreateDirectoryAsync(
        string baseUrl,
        string token,
        string parentPath,
        string name,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(20));
        var payload = JsonSerializer.Serialize(new { path = parentPath, name });
        using var req = BuildRequest(HttpMethod.Post, baseUrl, "/api/v1/mkdir", null, token);
        req.Content = new StringContent(payload, Encoding.UTF8, "application/json");
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
    }

    public async Task RenameAsync(
        string baseUrl,
        string token,
        string path,
        string newName,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(20));
        var payload = JsonSerializer.Serialize(new { path, newName });
        using var req = BuildRequest(HttpMethod.Post, baseUrl, "/api/v1/rename", null, token);
        req.Content = new StringContent(payload, Encoding.UTF8, "application/json");
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
    }

    public async Task DeleteAsync(
        string baseUrl,
        string token,
        string path,
        bool isDirectory,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(30));
        var query = new Dictionary<string, string?>
        {
            ["path"] = path,
            ["dir"] = isDirectory ? "1" : "0"
        };
        using var req = BuildRequest(HttpMethod.Delete, baseUrl, "/api/v1/item", query, token);
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
    }

    public async Task<byte[]?> FetchThumbnailAsync(
        string baseUrl,
        string token,
        string remotePath,
        int maxSize = 192,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(15));
        var query = new Dictionary<string, string?>
        {
            ["path"] = remotePath,
            ["size"] = maxSize.ToString()
        };
        using var req = BuildRequest(HttpMethod.Get, baseUrl, "/api/v1/thumbnail", query, token);
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        if (resp.StatusCode == HttpStatusCode.NotFound || !resp.IsSuccessStatusCode)
        {
            return null;
        }
        return await resp.Content.ReadAsByteArrayAsync(cts.Token).ConfigureAwait(false);
    }

    public async Task<string> FetchRemoteSha256Async(
        string baseUrl,
        string token,
        string remotePath,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromMinutes(10));
        var query = new Dictionary<string, string?> { ["path"] = remotePath };
        using var req = BuildRequest(HttpMethod.Get, baseUrl, "/api/v1/hash", query, token);
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
        var json = await resp.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
        var parsed = JsonSerializer.Deserialize<LANHashResponse>(json, JsonOptions);
        return parsed?.Sha256 ?? throw new IOException("Remote peer did not return SHA-256 hash.");
    }

    public async Task<List<BrowserEntry>> DeepSearchAsync(
        string baseUrl,
        string token,
        string peerId,
        string rootPath,
        string queryText,
        bool showHidden,
        int maxResults = 300,
        CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(45));
        var query = new Dictionary<string, string?>
        {
            ["path"] = string.IsNullOrEmpty(rootPath) ? "/" : rootPath,
            ["q"] = queryText,
            ["hidden"] = showHidden ? "1" : "0",
            ["limit"] = maxResults.ToString()
        };
        using var req = BuildRequest(HttpMethod.Get, baseUrl, "/api/v1/search", query, token);
        using var resp = await _http.SendAsync(req, cts.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
        var json = await resp.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
        var dtos = JsonSerializer.Deserialize<List<LANFileEntryDTO>>(json, JsonOptions) ?? [];
        return dtos.Select(d => MapEntry(d, peerId, baseUrl, token)).ToList();
    }

    public async Task<(long BytesWritten, string? Sha256Hex)> DownloadFileAsync(
        string baseUrl,
        string token,
        string remotePath,
        string localPath,
        TransferControl control,
        Action<long> onProgress,
        bool computeSha256 = false)
    {
        var query = new Dictionary<string, string?> { ["path"] = remotePath };
        using var req = BuildRequest(HttpMethod.Get, baseUrl, "/api/v1/download", query, token);
        using var resp = await _http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, control.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);

        var dir = Path.GetDirectoryName(localPath);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var tempPath = localPath + ".ubtmp-" + Guid.NewGuid().ToString("N")[..8];

        using var hasher = computeSha256 ? IncrementalHash.CreateHash(HashAlgorithmName.SHA256) : null;
        long totalRead = 0;

        try
        {
            await using (var remoteStream = await resp.Content.ReadAsStreamAsync(control.Token).ConfigureAwait(false))
            await using (var fs = new FileStream(tempPath, FileMode.Create, FileAccess.Write, FileShare.None, 256 * 1024, useAsync: true))
            {
                var buffer = new byte[256 * 1024];
                while (true)
                {
                    await control.WaitIfPausedAsync().ConfigureAwait(false);
                    int read = await remoteStream.ReadAsync(buffer.AsMemory(0, buffer.Length), control.Token).ConfigureAwait(false);
                    if (read <= 0) break;

                    await fs.WriteAsync(buffer.AsMemory(0, read), control.Token).ConfigureAwait(false);
                    hasher?.AppendData(buffer, 0, read);
                    totalRead += read;
                    onProgress(totalRead);
                }
                await fs.FlushAsync(control.Token).ConfigureAwait(false);
            }

            if (File.Exists(localPath)) File.Delete(localPath);
            File.Move(tempPath, localPath);

            var hex = hasher is null ? null : Convert.ToHexString(hasher.GetHashAndReset()).ToLowerInvariant();
            return (totalRead, hex);
        }
        catch
        {
            try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch { /* ignore */ }
            throw;
        }
    }

    public async Task<LANUploadResponse> UploadFileAsync(
        string baseUrl,
        string token,
        string localPath,
        string remotePath,
        long fileSize,
        TransferControl control,
        Action<long> onProgress,
        string? expectedSha256 = null)
    {
        var query = new Dictionary<string, string?> { ["path"] = remotePath };
        using var req = BuildRequest(HttpMethod.Post, baseUrl, "/api/v1/upload", query, token);
        if (!string.IsNullOrWhiteSpace(expectedSha256))
        {
            req.Headers.TryAddWithoutValidation("X-Expected-SHA256", expectedSha256);
        }

        req.Content = new StreamingUploadContent(localPath, fileSize, control, onProgress);

        using var resp = await _http.SendAsync(req, HttpCompletionOption.ResponseContentRead, control.Token).ConfigureAwait(false);
        await EnsureSuccessAsync(resp).ConfigureAwait(false);
        var json = await resp.Content.ReadAsStringAsync(control.Token).ConfigureAwait(false);
        return JsonSerializer.Deserialize<LANUploadResponse>(json, JsonOptions)
               ?? new LANUploadResponse(true, remotePath, fileSize, expectedSha256 ?? string.Empty, true);
    }

    private static HttpRequestMessage BuildRequest(
        HttpMethod method,
        string baseUrl,
        string path,
        Dictionary<string, string?>? query,
        string token)
    {
        var cleanBase = LANPairingHelper.NormalizeBaseUrl(baseUrl);
        var sb = new StringBuilder(cleanBase);
        if (!path.StartsWith('/')) sb.Append('/');
        sb.Append(path);

        if (query is { Count: > 0 })
        {
            sb.Append('?');
            bool first = true;
            foreach (var kv in query)
            {
                if (!first) sb.Append('&');
                first = false;
                sb.Append(Uri.EscapeDataString(kv.Key));
                sb.Append('=');
                sb.Append(Uri.EscapeDataString(kv.Value ?? string.Empty));
            }
        }

        var req = new HttpRequestMessage(method, sb.ToString());
        if (!string.IsNullOrWhiteSpace(token))
        {
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        }
        return req;
    }

    private static async Task EnsureSuccessAsync(HttpResponseMessage resp)
    {
        if (resp.IsSuccessStatusCode) return;

        var body = string.Empty;
        try { body = await resp.Content.ReadAsStringAsync().ConfigureAwait(false); } catch { /* ignore */ }

        if (resp.StatusCode == HttpStatusCode.Unauthorized)
        {
            throw new IOException("Wi-Fi Peer rejected authentication token. Verify pairing PIN and reconnect.");
        }
        throw new IOException($"Wi-Fi Peer error ({(int)resp.StatusCode}): {(string.IsNullOrWhiteSpace(body) ? resp.ReasonPhrase : body)}");
    }

    private static BrowserEntry MapEntry(LANFileEntryDTO dto, string peerId, string baseUrl, string token)
    {
        var modified = dto.ModifiedEpoch > 0
            ? DateTimeOffset.FromUnixTimeSeconds((long)dto.ModifiedEpoch).LocalDateTime
            : DateTime.MinValue;

        return new BrowserEntry
        {
            Id = string.IsNullOrEmpty(dto.Id) ? $"wifi::{peerId}::{dto.Path}" : dto.Id,
            Name = dto.Name,
            IsDirectory = dto.IsDirectory,
            Size = dto.Size,
            ModifiedDate = modified,
            IsHidden = dto.IsHidden,
            RelativeSearchPath = dto.RelativeSearchPath,
            Location = RemoteLocation.WiFi(peerId, baseUrl, token, dto.Path)
        };
    }

    public void Dispose() => _http.Dispose();

    private sealed class StreamingUploadContent(
        string filePath,
        long fileSize,
        TransferControl control,
        Action<long> onProgress) : HttpContent
    {
        protected override async Task SerializeToStreamAsync(Stream stream, TransportContext? context)
        {
            const int chunkSize = 256 * 1024;
            var buffer = new byte[chunkSize];
            long uploaded = 0;

            await using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.Read, chunkSize, useAsync: true);
            while (true)
            {
                await control.WaitIfPausedAsync().ConfigureAwait(false);
                int read = await fs.ReadAsync(buffer.AsMemory(0, buffer.Length), control.Token).ConfigureAwait(false);
                if (read <= 0) break;

                await stream.WriteAsync(buffer.AsMemory(0, read), control.Token).ConfigureAwait(false);
                uploaded += read;
                onProgress(uploaded);
            }
            await stream.FlushAsync(control.Token).ConfigureAwait(false);
        }

        protected override bool TryComputeLength(out long length)
        {
            length = fileSize >= 0 ? fileSize : 0;
            return fileSize >= 0;
        }
    }
}
