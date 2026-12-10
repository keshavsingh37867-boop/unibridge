using System.Collections.Concurrent;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

/// <summary>
/// Built-in HTTP/1.1 + Web Portal Wi-Fi/LAN sharing server running on pure TcpListener (no Admin URLACL required).
/// Supports QR/PIN token authentication, Range downloads, SHA-256 verified uploads, remote thumbnails, and deep search.
/// </summary>
public sealed class WiFiLANServer : IDisposable
{
    private const int MaxHeaderBytes = 64 * 1024;
    private readonly ConcurrentQueue<LANActivityItem> _activity = new();
    private TcpListener? _listener;
    private CancellationTokenSource? _cts;
    private Task? _acceptLoop;

    public WiFiLANServer()
    {
        PeerId = Guid.NewGuid().ToString("N")[..12];
        PeerName = Environment.MachineName;
        AuthToken = GeneratePinToken();
    }

    public string PeerId { get; }
    public string PeerName { get; set; }
    public string AuthToken { get; private set; }
    public string SharedRootPath { get; private set; } = string.Empty;
    public int Port { get; private set; }
    public bool IsRunning { get; private set; }

    public event Action? StateChanged;

    public IReadOnlyList<LANActivityItem> ActivityLog => _activity.Reverse().ToList();

    public string RegenerateToken()
    {
        AuthToken = GeneratePinToken();
        LogActivity("Security", "Rotated pairing PIN token");
        StateChanged?.Invoke();
        return AuthToken;
    }

    public void Start(string sharedRootPath, int preferredPort = 47592, string? customToken = null)
    {
        Stop();

        var fullRoot = Path.GetFullPath(sharedRootPath);
        if (!Directory.Exists(fullRoot))
        {
            throw new DirectoryNotFoundException($"Shared folder does not exist: {fullRoot}");
        }

        SharedRootPath = fullRoot.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        if (string.IsNullOrWhiteSpace(SharedRootPath)) SharedRootPath = fullRoot;

        if (!string.IsNullOrWhiteSpace(customToken))
        {
            AuthToken = customToken.Trim();
        }
        else if (string.IsNullOrWhiteSpace(AuthToken))
        {
            AuthToken = GeneratePinToken();
        }

        TcpListener listener;
        try
        {
            listener = new TcpListener(IPAddress.Any, preferredPort);
            listener.Start(64);
        }
        catch when (preferredPort != 0)
        {
            listener = new TcpListener(IPAddress.Any, 0);
            listener.Start(64);
        }

        _listener = listener;
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        IsRunning = true;
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        _acceptLoop = Task.Run(() => AcceptLoopAsync(listener, ct), ct);

        LogActivity("Started", $"Sharing {Path.GetFileName(SharedRootPath)} on port {Port}");
        StateChanged?.Invoke();
    }

    public void Stop()
    {
        if (!IsRunning && _listener is null) return;
        IsRunning = false;
        try { _cts?.Cancel(); } catch { /* ignore */ }
        try { _listener?.Stop(); } catch { /* ignore */ }
        _listener = null;
        _cts?.Dispose();
        _cts = null;
        Port = 0;
        LogActivity("Stopped", "Wi-Fi sharing stopped");
        StateChanged?.Invoke();
    }

    private async Task AcceptLoopAsync(TcpListener listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var client = await listener.AcceptTcpClientAsync(ct).ConfigureAwait(false);
                _ = Task.Run(() => HandleClientAsync(client, ct), ct);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch
            {
                if (ct.IsCancellationRequested) break;
                await Task.Delay(100, ct).ConfigureAwait(false);
            }
        }
    }

    private async Task HandleClientAsync(TcpClient client, CancellationToken serverCt)
    {
        using (client)
        {
            client.NoDelay = true;
            try
            {
                using var stream = client.GetStream();
                var request = await ReadHttpRequestHeadAsync(stream, serverCt).ConfigureAwait(false);
                if (request is null) return;

                if (string.Equals(request.Path, "/health", StringComparison.OrdinalIgnoreCase))
                {
                    await WriteJsonAsync(stream, 200, "OK", new { ok = true }, serverCt).ConfigureAwait(false);
                    return;
                }

                bool setAuthCookie = false;
                if (!AuthorizeRequest(request, ref setAuthCookie))
                {
                    await WriteJsonAsync(stream, 401, "Unauthorized", new { error = "Invalid or missing pairing PIN token" }, serverCt)
                        .ConfigureAwait(false);
                    return;
                }

                await DispatchAsync(stream, request, setAuthCookie, serverCt).ConfigureAwait(false);
            }
            catch
            {
                // Ignore client disconnect or aborted stream
            }
        }
    }

    private async Task DispatchAsync(NetworkStream stream, ParsedHttpRequest req, bool setCookie, CancellationToken ct)
    {
        var method = req.Method.ToUpperInvariant();
        var path = req.Path;
        var query = LANPairingHelper.ParseQueryString(req.RawQuery);

        if (method == "GET" && path == "/")
        {
            var html = BuildWebPortalHtml();
            var headers = setCookie
                ? new Dictionary<string, string>
                {
                    ["Set-Cookie"] = $"ub_token={Uri.EscapeDataString(AuthToken)}; Path=/; HttpOnly; SameSite=Lax"
                }
                : null;
            await WriteBytesAsync(stream, 200, "OK", "text/html; charset=utf-8", Encoding.UTF8.GetBytes(html), headers, ct)
                .ConfigureAwait(false);
            return;
        }

        if (method == "GET" && path == "/api/v1/info")
        {
            long total = 0, avail = 0;
            try
            {
                var drive = Path.GetPathRoot(SharedRootPath);
                if (!string.IsNullOrEmpty(drive))
                {
                    var di = new DriveInfo(drive);
                    if (di.IsReady)
                    {
                        total = di.TotalSize;
                        avail = di.AvailableFreeSpace;
                    }
                }
            }
            catch { /* ignore */ }

            var info = new LANPeerInfo(PeerId, PeerName, "Windows", "3.0.0", Port, true, total, avail, false);
            await WriteJsonAsync(stream, 200, "OK", info, ct).ConfigureAwait(false);
            return;
        }

        if (method == "GET" && path == "/api/v1/list")
        {
            var rel = query.TryGetValue("path", out var p) ? p : "/";
            var showHidden = query.TryGetValue("hidden", out var h) && (h == "1" || h.Equals("true", StringComparison.OrdinalIgnoreCase));
            var sortStr = query.TryGetValue("sort", out var s) ? s : "name";
            var asc = !query.TryGetValue("asc", out var a) || a != "0";

            var dirPath = ResolveSafePath(rel);
            if (!Directory.Exists(dirPath))
            {
                await WriteJsonAsync(stream, 404, "Not Found", new { error = "Directory not found" }, ct).ConfigureAwait(false);
                return;
            }

            var entries = ListDirectoryDtos(dirPath, showHidden, sortStr, asc);
            await WriteJsonAsync(stream, 200, "OK", entries, ct).ConfigureAwait(false);
            return;
        }

        if (method == "GET" && path == "/api/v1/download")
        {
            var rel = query.TryGetValue("path", out var p) ? p : string.Empty;
            var filePath = ResolveSafePath(rel);
            if (!File.Exists(filePath))
            {
                await WriteJsonAsync(stream, 404, "Not Found", new { error = "File not found" }, ct).ConfigureAwait(false);
                return;
            }

            await SendFileWithRangeAsync(stream, req, filePath, ct).ConfigureAwait(false);
            LogActivity("Download", Path.GetFileName(filePath));
            return;
        }

        if (method == "POST" && path == "/api/v1/upload")
        {
            var rel = query.TryGetValue("path", out var p) ? p : string.Empty;
            if (string.IsNullOrWhiteSpace(rel))
            {
                await WriteJsonAsync(stream, 400, "Bad Request", new { error = "Missing target path" }, ct).ConfigureAwait(false);
                return;
            }

            var destPath = ResolveSafePath(rel);
            var parent = Path.GetDirectoryName(destPath);
            if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);

            var expectedSha = req.Headers.TryGetValue("X-Expected-SHA256", out var exp) ? exp.Trim().ToLowerInvariant() : null;
            var contentLen = req.ContentLength ?? 0;

            var tmpPath = destPath + ".ubtmp-" + Guid.NewGuid().ToString("N")[..8];
            using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            long written = 0;

            try
            {
                await using (var fs = new FileStream(tmpPath, FileMode.Create, FileAccess.Write, FileShare.None, 256 * 1024, useAsync: true))
                {
                    var initial = Math.Min(req.BodyPrefix.Length, (int)Math.Min(int.MaxValue, contentLen));
                    if (initial > 0)
                    {
                        await fs.WriteAsync(req.BodyPrefix.AsMemory(0, initial), ct).ConfigureAwait(false);
                        hasher.AppendData(req.BodyPrefix, 0, initial);
                        written += initial;
                    }

                    var buf = new byte[256 * 1024];
                    while (written < contentLen)
                    {
                        var remaining = contentLen - written;
                        int toRead = (int)Math.Min(buf.Length, remaining);
                        int read = await stream.ReadAsync(buf.AsMemory(0, toRead), ct).ConfigureAwait(false);
                        if (read <= 0) throw new IOException("Unexpected EOF during upload.");
                        await fs.WriteAsync(buf.AsMemory(0, read), ct).ConfigureAwait(false);
                        hasher.AppendData(buf, 0, read);
                        written += read;
                    }
                    await fs.FlushAsync(ct).ConfigureAwait(false);
                }

                var actualSha = Convert.ToHexString(hasher.GetHashAndReset()).ToLowerInvariant();
                if (!string.IsNullOrEmpty(expectedSha) && !string.Equals(actualSha, expectedSha, StringComparison.OrdinalIgnoreCase))
                {
                    try { File.Delete(tmpPath); } catch { /* ignore */ }
                    await WriteJsonAsync(stream, 422, "Unprocessable Entity", new
                    {
                        error = $"SHA-256 verification failed. Expected {expectedSha}, got {actualSha}."
                    }, ct).ConfigureAwait(false);
                    return;
                }

                if (File.Exists(destPath)) File.Delete(destPath);
                File.Move(tmpPath, destPath);
                LogActivity("Upload", $"{Path.GetFileName(destPath)} ({FormattingHelpers.FormatByteCount(written)})");

                await WriteJsonAsync(stream, 200, "OK", new LANUploadResponse(true, rel, written, actualSha, true), ct)
                    .ConfigureAwait(false);
            }
            catch
            {
                try { if (File.Exists(tmpPath)) File.Delete(tmpPath); } catch { /* ignore */ }
                throw;
            }
            return;
        }

        if (method == "POST" && path == "/api/v1/web-upload")
        {
            var dirRel = query.TryGetValue("dir", out var d) ? d : "/";
            var targetDir = ResolveSafePath(dirRel);
            Directory.CreateDirectory(targetDir);

            var boundary = ExtractMultipartBoundary(req.Headers.TryGetValue("Content-Type", out var ctHdr) ? ctHdr : string.Empty);
            if (string.IsNullOrEmpty(boundary))
            {
                await WriteJsonAsync(stream, 400, "Bad Request", new { error = "Missing multipart boundary" }, ct).ConfigureAwait(false);
                return;
            }

            var contentLen = req.ContentLength ?? 0;
            if (contentLen <= 0 || contentLen > 2L * 1024 * 1024 * 1024)
            {
                await WriteJsonAsync(stream, 400, "Bad Request", new { error = "Invalid Content-Length" }, ct).ConfigureAwait(false);
                return;
            }

            var rawBody = await ReadExactBodyAsync(stream, req.BodyPrefix, (int)contentLen, ct).ConfigureAwait(false);
            int savedCount = SaveMultipartFiles(rawBody, boundary, targetDir);
            LogActivity("Web Upload", $"{savedCount} file(s) -> {dirRel}");
            await WriteJsonAsync(stream, 200, "OK", new { ok = true, savedCount }, ct).ConfigureAwait(false);
            return;
        }

        if (method == "POST" && path == "/api/v1/mkdir")
        {
            var bodyBytes = await ReadExactBodyAsync(stream, req.BodyPrefix, (int)(req.ContentLength ?? 0), ct).ConfigureAwait(false);
            using var doc = JsonDocument.Parse(bodyBytes);
            var parentRel = doc.RootElement.TryGetProperty("path", out var pEl) ? pEl.GetString() ?? "/" : "/";
            var name = doc.RootElement.TryGetProperty("name", out var nEl) ? nEl.GetString() ?? string.Empty : string.Empty;
            var safeName = SanitizeSingleName(name);
            var parentFull = ResolveSafePath(parentRel);
            var target = Path.Combine(parentFull, safeName);
            Directory.CreateDirectory(target);
            LogActivity("New Folder", safeName);
            await WriteJsonAsync(stream, 200, "OK", new { ok = true }, ct).ConfigureAwait(false);
            return;
        }

        if (method == "POST" && path == "/api/v1/rename")
        {
            var bodyBytes = await ReadExactBodyAsync(stream, req.BodyPrefix, (int)(req.ContentLength ?? 0), ct).ConfigureAwait(false);
            using var doc = JsonDocument.Parse(bodyBytes);
            var itemRel = doc.RootElement.TryGetProperty("path", out var pEl) ? pEl.GetString() ?? string.Empty : string.Empty;
            var newName = doc.RootElement.TryGetProperty("newName", out var nEl) ? nEl.GetString() ?? string.Empty : string.Empty;
            var safeNewName = SanitizeSingleName(newName);
            var full = ResolveSafePath(itemRel);
            var parent = Path.GetDirectoryName(full) ?? SharedRootPath;
            var dest = Path.Combine(parent, safeNewName);
            if (Directory.Exists(full))
            {
                Directory.Move(full, dest);
            }
            else if (File.Exists(full))
            {
                File.Move(full, dest);
            }
            else
            {
                await WriteJsonAsync(stream, 404, "Not Found", new { error = "Item not found" }, ct).ConfigureAwait(false);
                return;
            }
            LogActivity("Rename", $"{Path.GetFileName(full)} -> {safeNewName}");
            await WriteJsonAsync(stream, 200, "OK", new { ok = true }, ct).ConfigureAwait(false);
            return;
        }

        if (method == "DELETE" && path == "/api/v1/item")
        {
            var rel = query.TryGetValue("path", out var p) ? p : string.Empty;
            var full = ResolveSafePath(rel);
            if (string.Equals(full, SharedRootPath, StringComparison.OrdinalIgnoreCase))
            {
                await WriteJsonAsync(stream, 403, "Forbidden", new { error = "Cannot delete shared root" }, ct).ConfigureAwait(false);
                return;
            }
            if (Directory.Exists(full))
            {
                Directory.Delete(full, true);
            }
            else if (File.Exists(full))
            {
                File.Delete(full);
            }
            else
            {
                await WriteJsonAsync(stream, 404, "Not Found", new { error = "Item not found" }, ct).ConfigureAwait(false);
                return;
            }
            LogActivity("Delete", Path.GetFileName(full));
            await WriteJsonAsync(stream, 200, "OK", new { ok = true }, ct).ConfigureAwait(false);
            return;
        }

        if (method == "GET" && path == "/api/v1/hash")
        {
            var rel = query.TryGetValue("path", out var p) ? p : string.Empty;
            var filePath = ResolveSafePath(rel);
            if (!File.Exists(filePath))
            {
                await WriteJsonAsync(stream, 404, "Not Found", new { error = "File not found" }, ct).ConfigureAwait(false);
                return;
            }
            var sha = await ChecksumService.Sha256HexAsync(filePath, ct).ConfigureAwait(false);
            var size = new FileInfo(filePath).Length;
            await WriteJsonAsync(stream, 200, "OK", new LANHashResponse(rel, sha, size), ct).ConfigureAwait(false);
            return;
        }

        if (method == "GET" && path == "/api/v1/thumbnail")
        {
            var rel = query.TryGetValue("path", out var p) ? p : string.Empty;
            var size = query.TryGetValue("size", out var s) && int.TryParse(s, out var px) ? px : 192;
            var filePath = ResolveSafePath(rel);
            var thumb = ThumbnailService.GenerateLocalImageThumbnailJpeg(filePath, size);
            if (thumb is null)
            {
                await WriteJsonAsync(stream, 404, "Not Found", new { error = "Thumbnail unavailable" }, ct).ConfigureAwait(false);
                return;
            }
            await WriteBytesAsync(stream, 200, "OK", "image/jpeg", thumb, new Dictionary<string, string>
            {
                ["Cache-Control"] = "private, max-age=300"
            }, ct).ConfigureAwait(false);
            return;
        }

        if (method == "GET" && path == "/api/v1/search")
        {
            var rel = query.TryGetValue("path", out var p) ? p : "/";
            var q = query.TryGetValue("q", out var qVal) ? qVal : string.Empty;
            var showHidden = query.TryGetValue("hidden", out var h) && h == "1";
            var limit = query.TryGetValue("limit", out var l) && int.TryParse(l, out var max) ? Math.Clamp(max, 1, 1000) : 300;
            var startDir = ResolveSafePath(rel);
            if (!Directory.Exists(startDir))
            {
                await WriteJsonAsync(stream, 404, "Not Found", new { error = "Directory not found" }, ct).ConfigureAwait(false);
                return;
            }
            var matches = RunLocalDeepSearch(startDir, q, showHidden, limit);
            await WriteJsonAsync(stream, 200, "OK", matches, ct).ConfigureAwait(false);
            return;
        }

        await WriteJsonAsync(stream, 404, "Not Found", new { error = "Unknown endpoint" }, ct).ConfigureAwait(false);
    }

    private List<LANFileEntryDTO> ListDirectoryDtos(string dirPath, bool showHidden, string sortBy, bool asc)
    {
        var items = new List<LANFileEntryDTO>();
        var di = new DirectoryInfo(dirPath);

        foreach (var sub in di.EnumerateDirectories())
        {
            bool hidden = sub.Name.StartsWith('.') || sub.Attributes.HasFlag(FileAttributes.Hidden);
            if (!showHidden && hidden) continue;
            var relPath = ToUnixRelativePath(sub.FullName);
            items.Add(new LANFileEntryDTO(
                $"wifi::{PeerId}::{relPath}",
                sub.Name,
                relPath,
                true,
                0,
                new DateTimeOffset(sub.LastWriteTimeUtc).ToUnixTimeSeconds(),
                hidden,
                null));
        }

        foreach (var file in di.EnumerateFiles())
        {
            bool hidden = file.Name.StartsWith('.') || file.Attributes.HasFlag(FileAttributes.Hidden);
            if (!showHidden && hidden) continue;
            var relPath = ToUnixRelativePath(file.FullName);
            items.Add(new LANFileEntryDTO(
                $"wifi::{PeerId}::{relPath}",
                file.Name,
                relPath,
                false,
                file.Length,
                new DateTimeOffset(file.LastWriteTimeUtc).ToUnixTimeSeconds(),
                hidden,
                null));
        }

        items.Sort((a, b) =>
        {
            if (a.IsDirectory != b.IsDirectory && sortBy is "name" or "kind")
            {
                return a.IsDirectory ? -1 : 1;
            }
            int cmp = sortBy switch
            {
                "size" => a.Size.CompareTo(b.Size),
                "date" => a.ModifiedEpoch.CompareTo(b.ModifiedEpoch),
                _ => StringComparer.OrdinalIgnoreCase.Compare(a.Name, b.Name)
            };
            return asc ? cmp : -cmp;
        });

        return items;
    }

    private List<LANFileEntryDTO> RunLocalDeepSearch(string startDir, string queryText, bool showHidden, int limit)
    {
        var results = new List<LANFileEntryDTO>();
        var needle = queryText.Trim();
        var queue = new Queue<(string Dir, int Depth)>();
        queue.Enqueue((startDir, 0));

        while (queue.Count > 0 && results.Count < limit)
        {
            var (currentDir, depth) = queue.Dequeue();
            IEnumerable<FileSystemInfo> children;
            try
            {
                children = new DirectoryInfo(currentDir).EnumerateFileSystemInfos();
            }
            catch
            {
                continue;
            }

            foreach (var item in children)
            {
                if (results.Count >= limit) break;
                bool isDir = item is DirectoryInfo;
                bool hidden = item.Name.StartsWith('.') || item.Attributes.HasFlag(FileAttributes.Hidden);
                if (!showHidden && hidden) continue;

                if (string.IsNullOrEmpty(needle) || item.Name.Contains(needle, StringComparison.OrdinalIgnoreCase))
                {
                    var relFromRoot = ToUnixRelativePath(item.FullName);
                    var relFromStart = Path.GetRelativePath(startDir, item.FullName).Replace('\\', '/');
                    var parentRel = Path.GetDirectoryName(relFromStart)?.Replace('\\', '/');
                    long size = item is FileInfo fi ? fi.Length : 0;

                    results.Add(new LANFileEntryDTO(
                        $"wifi::{PeerId}::{relFromRoot}",
                        item.Name,
                        relFromRoot,
                        isDir,
                        size,
                        new DateTimeOffset(item.LastWriteTimeUtc).ToUnixTimeSeconds(),
                        hidden,
                        string.IsNullOrEmpty(parentRel) || parentRel == "." ? string.Empty : parentRel));
                }

                if (isDir && depth < 8)
                {
                    queue.Enqueue((item.FullName, depth + 1));
                }
            }
        }

        return results;
    }

    public string ResolveSafePath(string? relativeOrUnixPath)
    {
        var clean = (relativeOrUnixPath ?? "/").Replace('/', Path.DirectorySeparatorChar)
            .TrimStart(Path.DirectorySeparatorChar);
        var combined = string.IsNullOrEmpty(clean) ? SharedRootPath : Path.Combine(SharedRootPath, clean);
        var full = Path.GetFullPath(combined).TrimEnd(Path.DirectorySeparatorChar);

        var rootPrefix = SharedRootPath.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        if (!string.Equals(full, SharedRootPath.TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase)
            && !full.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase))
        {
            throw new UnauthorizedAccessException("Path traversal blocked outside shared root.");
        }
        return full;
    }

    private string ToUnixRelativePath(string fullPath)
    {
        var rel = Path.GetRelativePath(SharedRootPath, fullPath).Replace('\\', '/');
        if (rel == ".") return "/";
        return "/" + rel.TrimStart('/');
    }

    private static string SanitizeSingleName(string name)
    {
        var trimmed = name.Trim();
        if (string.IsNullOrEmpty(trimmed) || trimmed == "." || trimmed == ".."
            || trimmed.IndexOfAny(['/', '\\']) >= 0)
        {
            throw new ArgumentException("Invalid file or folder name.");
        }
        return trimmed;
    }

    private bool AuthorizeRequest(ParsedHttpRequest req, ref bool setCookie)
    {
        if (string.IsNullOrEmpty(AuthToken)) return true;

        var expectedBytes = Encoding.UTF8.GetBytes(AuthToken);

        if (req.Headers.TryGetValue("Authorization", out var auth) &&
            auth.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase))
        {
            var supplied = Encoding.UTF8.GetBytes(auth[7..].Trim());
            if (FixedEquals(expectedBytes, supplied)) return true;
        }

        var query = LANPairingHelper.ParseQueryString(req.RawQuery);
        if (query.TryGetValue("token", out var qToken))
        {
            var supplied = Encoding.UTF8.GetBytes(qToken.Trim());
            if (FixedEquals(expectedBytes, supplied))
            {
                setCookie = true;
                return true;
            }
        }

        if (req.Headers.TryGetValue("Cookie", out var cookieHeader))
        {
            foreach (var part in cookieHeader.Split(';'))
            {
                var eq = part.IndexOf('=');
                if (eq <= 0) continue;
                var k = part[..eq].Trim();
                var v = Uri.UnescapeDataString(part[(eq + 1)..].Trim());
                if (string.Equals(k, "ub_token", StringComparison.Ordinal))
                {
                    if (FixedEquals(expectedBytes, Encoding.UTF8.GetBytes(v))) return true;
                }
            }
        }

        return false;
    }

    private static bool FixedEquals(byte[] a, byte[] b) =>
        a.Length == b.Length && CryptographicOperations.FixedTimeEquals(a, b);

    private static string GeneratePinToken() =>
        RandomNumberGenerator.GetInt32(100000, 1000000).ToString(CultureInfo.InvariantCulture);

    private void LogActivity(string action, string detail)
    {
        _activity.Enqueue(new LANActivityItem(Guid.NewGuid().ToString("N")[..8], DateTime.Now, action, detail));
        while (_activity.Count > 50) _activity.TryDequeue(out _);
    }

    private static async Task SendFileWithRangeAsync(NetworkStream stream, ParsedHttpRequest req, string filePath, CancellationToken ct)
    {
        var fi = new FileInfo(filePath);
        long fileLen = fi.Length;
        long start = 0;
        long end = Math.Max(0, fileLen - 1);
        bool isPartial = false;

        if (req.Headers.TryGetValue("Range", out var rangeHdr) &&
            rangeHdr.StartsWith("bytes=", StringComparison.OrdinalIgnoreCase))
        {
            var spec = rangeHdr[6..].Trim();
            var dash = spec.IndexOf('-');
            if (dash >= 0)
            {
                var sPart = spec[..dash].Trim();
                var ePart = spec[(dash + 1)..].Trim();
                if (long.TryParse(sPart, out var sVal) && sVal >= 0 && sVal < fileLen)
                {
                    start = sVal;
                    if (long.TryParse(ePart, out var eVal) && eVal >= start && eVal < fileLen)
                    {
                        end = eVal;
                    }
                    isPartial = true;
                }
            }
        }

        long contentLength = fileLen == 0 ? 0 : (end - start + 1);
        var headers = new StringBuilder();
        headers.Append(isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n");
        headers.Append("Content-Type: application/octet-stream\r\n");
        headers.Append($"Content-Length: {contentLength}\r\n");
        headers.Append("Accept-Ranges: bytes\r\n");
        headers.Append($"Content-Disposition: attachment; filename=\"{Uri.EscapeDataString(fi.Name)}\"\r\n");
        if (isPartial)
        {
            headers.Append($"Content-Range: bytes {start}-{end}/{fileLen}\r\n");
        }
        headers.Append("Connection: close\r\n\r\n");

        var headBytes = Encoding.ASCII.GetBytes(headers.ToString());
        await stream.WriteAsync(headBytes, ct).ConfigureAwait(false);

        if (contentLength > 0)
        {
            await using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.Read, 256 * 1024, useAsync: true);
            fs.Seek(start, SeekOrigin.Begin);
            var buffer = new byte[256 * 1024];
            long remaining = contentLength;
            while (remaining > 0)
            {
                int toRead = (int)Math.Min(buffer.Length, remaining);
                int read = await fs.ReadAsync(buffer.AsMemory(0, toRead), ct).ConfigureAwait(false);
                if (read <= 0) break;
                await stream.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                remaining -= read;
            }
        }
        await stream.FlushAsync(ct).ConfigureAwait(false);
    }

    private static async Task<ParsedHttpRequest?> ReadHttpRequestHeadAsync(NetworkStream stream, CancellationToken ct)
    {
        var buffer = new byte[8192];
        using var headStream = new MemoryStream();
        int headerEnd = -1;

        while (headStream.Length < MaxHeaderBytes)
        {
            int read = await stream.ReadAsync(buffer, ct).ConfigureAwait(false);
            if (read <= 0) return null;
            headStream.Write(buffer, 0, read);

            var data = headStream.GetBuffer();
            int len = (int)headStream.Length;
            headerEnd = IndexOfHeaderEnd(data, len);
            if (headerEnd >= 0) break;
        }

        if (headerEnd < 0) return null;

        var fullBuf = headStream.ToArray();
        var headerText = Encoding.ASCII.GetString(fullBuf, 0, headerEnd);
        int bodyStart = headerEnd + 4;
        var bodyPrefix = bodyStart < fullBuf.Length ? fullBuf[bodyStart..] : [];

        var lines = headerText.Split(["\r\n"], StringSplitOptions.None);
        if (lines.Length == 0) return null;

        var reqParts = lines[0].Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (reqParts.Length < 2) return null;

        var method = reqParts[0];
        var rawTarget = reqParts[1];
        var qIdx = rawTarget.IndexOf('?');
        var path = qIdx >= 0 ? rawTarget[..qIdx] : rawTarget;
        var rawQuery = qIdx >= 0 ? rawTarget[(qIdx + 1)..] : string.Empty;
        path = Uri.UnescapeDataString(path);

        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        for (int i = 1; i < lines.Length; i++)
        {
            var colon = lines[i].IndexOf(':');
            if (colon <= 0) continue;
            var k = lines[i][..colon].Trim();
            var v = lines[i][(colon + 1)..].Trim();
            headers[k] = v;
        }

        long? contentLen = headers.TryGetValue("Content-Length", out var clStr) && long.TryParse(clStr, out var cl)
            ? cl
            : null;

        return new ParsedHttpRequest(method, path, rawQuery, headers, contentLen, bodyPrefix);
    }

    private static int IndexOfHeaderEnd(byte[] data, int length)
    {
        for (int i = 0; i <= length - 4; i++)
        {
            if (data[i] == (byte)'\r' && data[i + 1] == (byte)'\n' && data[i + 2] == (byte)'\r' && data[i + 3] == (byte)'\n')
            {
                return i;
            }
        }
        return -1;
    }

    private static async Task<byte[]> ReadExactBodyAsync(NetworkStream stream, byte[] prefix, int expectedLength, CancellationToken ct)
    {
        if (expectedLength <= 0) return [];
        var result = new byte[expectedLength];
        int offset = Math.Min(prefix.Length, expectedLength);
        if (offset > 0)
        {
            Buffer.BlockCopy(prefix, 0, result, 0, offset);
        }

        while (offset < expectedLength)
        {
            int read = await stream.ReadAsync(result.AsMemory(offset, expectedLength - offset), ct).ConfigureAwait(false);
            if (read <= 0) throw new IOException("Unexpected EOF reading request body.");
            offset += read;
        }
        return result;
    }

    private static string ExtractMultipartBoundary(string contentType)
    {
        foreach (var part in contentType.Split(';'))
        {
            var trimmed = part.Trim();
            if (trimmed.StartsWith("boundary=", StringComparison.OrdinalIgnoreCase))
            {
                return trimmed[9..].Trim().Trim('"');
            }
        }
        return string.Empty;
    }

    private static int SaveMultipartFiles(byte[] body, string boundary, string targetDir)
    {
        var marker = Encoding.ASCII.GetBytes("--" + boundary);
        var crlfCrlf = "\r\n\r\n"u8.ToArray();
        int count = 0;
        int pos = IndexOfBytes(body, marker, 0);
        if (pos < 0) return 0;

        while (pos >= 0)
        {
            int partStart = pos + marker.Length;
            if (partStart + 1 < body.Length && body[partStart] == (byte)'-' && body[partStart + 1] == (byte)'-')
                break;

            if (partStart + 1 < body.Length && body[partStart] == (byte)'\r' && body[partStart + 1] == (byte)'\n')
                partStart += 2;

            int headerEnd = IndexOfBytes(body, crlfCrlf, partStart);
            if (headerEnd < 0) break;

            var partHeaders = Encoding.UTF8.GetString(body, partStart, headerEnd - partStart);
            int contentStart = headerEnd + 4;
            int nextBoundary = IndexOfBytes(body, marker, contentStart);
            if (nextBoundary < 0) break;

            int contentEnd = nextBoundary;
            if (contentEnd >= 2 && body[contentEnd - 2] == (byte)'\r' && body[contentEnd - 1] == (byte)'\n')
                contentEnd -= 2;

            var filename = ExtractFilenameFromDisposition(partHeaders);
            if (!string.IsNullOrWhiteSpace(filename) && contentEnd >= contentStart)
            {
                var safeName = Path.GetFileName(filename);
                if (!string.IsNullOrWhiteSpace(safeName))
                {
                    var dest = Path.Combine(targetDir, safeName);
                    using var fs = new FileStream(dest, FileMode.Create, FileAccess.Write, FileShare.None);
                    fs.Write(body, contentStart, contentEnd - contentStart);
                    count++;
                }
            }

            pos = nextBoundary;
        }
        return count;
    }

    private static string? ExtractFilenameFromDisposition(string headers)
    {
        foreach (var line in headers.Split(["\r\n"], StringSplitOptions.RemoveEmptyEntries))
        {
            if (!line.StartsWith("Content-Disposition", StringComparison.OrdinalIgnoreCase)) continue;
            var idx = line.IndexOf("filename=\"", StringComparison.OrdinalIgnoreCase);
            if (idx < 0) continue;
            var start = idx + 10;
            var end = line.IndexOf('"', start);
            if (end > start) return line[start..end];
        }
        return null;
    }

    private static int IndexOfBytes(byte[] haystack, byte[] needle, int startIndex)
    {
        for (int i = startIndex; i <= haystack.Length - needle.Length; i++)
        {
            bool match = true;
            for (int j = 0; j < needle.Length; j++)
            {
                if (haystack[i + j] != needle[j])
                {
                    match = false;
                    break;
                }
            }
            if (match) return i;
        }
        return -1;
    }

    private static async Task WriteJsonAsync(NetworkStream stream, int code, string reason, object payload, CancellationToken ct)
    {
        var json = JsonSerializer.Serialize(payload);
        await WriteBytesAsync(stream, code, reason, "application/json; charset=utf-8", Encoding.UTF8.GetBytes(json), null, ct)
            .ConfigureAwait(false);
    }

    private static async Task WriteBytesAsync(
        NetworkStream stream,
        int code,
        string reason,
        string contentType,
        byte[] body,
        Dictionary<string, string>? extraHeaders,
        CancellationToken ct)
    {
        var sb = new StringBuilder();
        sb.Append($"HTTP/1.1 {code} {reason}\r\n");
        sb.Append($"Content-Type: {contentType}\r\n");
        sb.Append($"Content-Length: {body.Length}\r\n");
        sb.Append("Connection: close\r\n");
        if (extraHeaders is not null)
        {
            foreach (var kv in extraHeaders)
            {
                sb.Append($"{kv.Key}: {kv.Value}\r\n");
            }
        }
        sb.Append("\r\n");

        var head = Encoding.ASCII.GetBytes(sb.ToString());
        await stream.WriteAsync(head, ct).ConfigureAwait(false);
        if (body.Length > 0)
        {
            await stream.WriteAsync(body, ct).ConfigureAwait(false);
        }
        await stream.FlushAsync(ct).ConfigureAwait(false);
    }

    private string BuildWebPortalHtml() => $$"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>UniBridge Wi-Fi Portal — {{WebUtility.HtmlEncode(PeerName)}}</title>
<style>
  body { margin:0; font-family:-apple-system,Segoe UI,Roboto,sans-serif; background:#0D1117; color:#F0F6FC; }
  header { padding:14px 18px; background:#161B22; border-bottom:1px solid #30363D; display:flex; align-items:center; justify-content:space-between; flex-wrap:wrap; gap:10px; }
  h1 { margin:0; font-size:17px; }
  .pill { font-size:12px; padding:4px 10px; border-radius:99px; background:#1F2631; color:#58A6FF; }
  main { max-width:920px; margin:16px auto; padding:0 14px; }
  .toolbar { display:flex; gap:8px; flex-wrap:wrap; margin-bottom:12px; align-items:center; }
  button, .btn { background:#238636; color:#fff; border:0; border-radius:8px; padding:8px 13px; font-weight:600; cursor:pointer; font-size:13px; }
  button.sec { background:#1F2631; color:#F0F6FC; border:1px solid #30363D; }
  input[type=search] { flex:1; min-width:160px; padding:8px 11px; border-radius:8px; border:1px solid #30363D; background:#161B22; color:#F0F6FC; }
  .dropzone { border:2px dashed #30363D; border-radius:10px; padding:16px; text-align:center; margin-bottom:14px; color:#8B949E; }
  .list { background:#161B22; border:1px solid #30363D; border-radius:10px; overflow:hidden; }
  .row { display:flex; align-items:center; justify-content:space-between; padding:10px 14px; border-bottom:1px solid #21262D; gap:10px; }
  .row:last-child { border-bottom:0; }
  .name { display:flex; align-items:center; gap:10px; min-width:0; flex:1; cursor:pointer; }
  .thumb { width:34px; height:34px; object-fit:cover; border-radius:6px; background:#0D1117; }
  .meta { color:#8B949E; font-size:12px; white-space:nowrap; }
  a { color:#58A6FF; text-decoration:none; font-size:13px; }
</style>
</head>
<body>
<header>
  <div><h1>UniBridge Wi-Fi Portal</h1><div class="meta">{{WebUtility.HtmlEncode(PeerName)}} • LAN Bridge</div></div>
  <span class="pill" id="cwdLabel">/</span>
</header>
<main>
  <div class="toolbar">
    <button class="sec" onclick="goUp()">⬆ Up</button>
    <button onclick="document.getElementById('filePicker').click()">＋ Upload Files</button>
    <button class="sec" onclick="createFolder()">📁 New Folder</button>
    <input id="filePicker" type="file" multiple style="display:none" onchange="uploadFiles(this.files)" />
    <input type="search" id="searchBox" placeholder="Search folder..." oninput="renderList()" />
  </div>
  <div class="dropzone" id="dz" ondragover="event.preventDefault()" ondrop="event.preventDefault();uploadFiles(event.dataTransfer.files)">
    Tap <b>Upload Files</b> or drag &amp; drop files here to transfer to PC over Wi-Fi
    <div id="statusMsg" style="margin-top:6px;color:#58A6FF;font-size:12px;"></div>
  </div>
  <div class="list" id="fileList"></div>
</main>
<script>
let cwd = "/";
let items = [];
async function load(dir) {
  cwd = dir || "/";
  document.getElementById("cwdLabel").textContent = cwd;
  const r = await fetch(`/api/v1/list?path=${encodeURIComponent(cwd)}`);
  items = await r.json();
  renderList();
}
function goUp() {
  if (cwd === "/") return;
  const parts = cwd.split("/").filter(Boolean);
  parts.pop();
  load("/" + parts.join("/"));
}
function fmt(b) {
  if (!b) return "0 B";
  const u = ["B","KB","MB","GB"]; let i = 0;
  while (b >= 1024 && i < 3) { b /= 1024; i++; }
  return b.toFixed(i ? 1 : 0) + " " + u[i];
}
function renderList() {
  const q = document.getElementById("searchBox").value.trim().toLowerCase();
  const root = document.getElementById("fileList");
  const filtered = items.filter(x => !q || x.name.toLowerCase().includes(q));
  root.innerHTML = filtered.length ? "" : '<div class="row"><span class="meta">Empty folder</span></div>';
  for (const x of filtered) {
    const row = document.createElement("div"); row.className = "row";
    const left = document.createElement("div"); left.className = "name";
    if (x.isDirectory) {
      left.innerHTML = `<span>📁</span><b>${esc(x.name)}</b>`;
      left.onclick = () => load(x.path);
    } else {
      const isImg = /\.(jpg|jpeg|png|gif|bmp|tif)$/i.test(x.name);
      const icon = isImg ? `<img class="thumb" src="/api/v1/thumbnail?path=${encodeURIComponent(x.path)}&size=72" loading="lazy" />` : `<span>📄</span>`;
      left.innerHTML = `${icon}<span>${esc(x.name)}</span>`;
    }
    const right = document.createElement("div"); right.style.display="flex"; right.style.gap="10px"; right.style.alignItems="center";
    if (!x.isDirectory) {
      right.innerHTML = `<span class="meta">${fmt(x.size)}</span><a href="/api/v1/download?path=${encodeURIComponent(x.path)}">Download</a>`;
    }
    row.appendChild(left); row.appendChild(right); root.appendChild(row);
  }
}
async function uploadFiles(files) {
  if (!files || !files.length) return;
  document.getElementById("statusMsg").textContent = `Uploading ${files.length} file(s)...`;
  const fd = new FormData();
  for (const f of files) fd.append("file", f, f.name);
  await fetch(`/api/v1/web-upload?dir=${encodeURIComponent(cwd)}`, { method: "POST", body: fd });
  document.getElementById("statusMsg").textContent = "Upload complete!";
  load(cwd);
}
async function createFolder() {
  const name = prompt("New folder name:");
  if (!name) return;
  await fetch("/api/v1/mkdir", { method: "POST", headers: {"Content-Type":"application/json"}, body: JSON.stringify({ path: cwd, name }) });
  load(cwd);
}
function esc(s) { return s.replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c])); }
load("/");
</script>
</body>
</html>
""";

    public void Dispose() => Stop();

    private sealed record ParsedHttpRequest(
        string Method,
        string Path,
        string RawQuery,
        Dictionary<string, string> Headers,
        long? ContentLength,
        byte[] BodyPrefix
    );
}
