using System.Security.Cryptography;
using System.Text;
using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

/// <summary>
/// Temporarily caches files pulled from connected Android/iOS devices so users can
/// preview, play, read, or open them directly without permanently transferring them.
/// </summary>
public sealed class PreviewCacheService
{
    private readonly UnifiedTransferService _transferService;
    private readonly string _cacheRoot;
    private readonly long _maxCacheBytes;
    private readonly object _pruneLock = new();

    public PreviewCacheService(
        UnifiedTransferService transferService,
        string? cacheDirectory = null,
        long maxCacheBytes = 512L * 1024 * 1024)
    {
        _transferService = transferService;
        _cacheRoot = cacheDirectory ?? Path.Combine(Path.GetTempPath(), "UniBridgePreviewCache");
        _maxCacheBytes = maxCacheBytes;
    }

    public string? GetExistingReadablePath(BrowserEntry entry)
    {
        if (entry.Location.IsLocal && File.Exists(entry.Location.Path))
        {
            return entry.Location.Path;
        }
        if (entry.IsDirectory) return null;

        var cached = GetCacheFilePath(entry);
        if (!File.Exists(cached)) return null;

        if (entry.Size > 0)
        {
            var actual = new FileInfo(cached).Length;
            if (actual != entry.Size) return null;
        }

        try { File.SetLastWriteTimeUtc(cached, DateTime.UtcNow); } catch { }
        return cached;
    }

    public string GetCacheFilePath(BrowserEntry entry)
    {
        var rawKey = $"{entry.Id}|{entry.Size}|{entry.ModifiedDate.ToUniversalTime().Ticks}";
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(rawKey));
        var hexKey = Convert.ToHexString(hash.AsSpan(0, 8)).ToLowerInvariant();
        var safeName = SanitizeFileName(entry.Name);
        return Path.Combine(_cacheRoot, hexKey, safeName);
    }

    public async Task<string> ResolvePreviewPathAsync(
        BrowserEntry entry,
        TransferControl? control = null,
        Action<long, long>? onProgress = null)
    {
        var existing = GetExistingReadablePath(entry);
        if (existing is not null)
        {
            onProgress?.Invoke(entry.Size, entry.Size);
            return existing;
        }

        if (entry.IsDirectory)
        {
            throw new FileNotFoundException($"Cannot preview folder '{entry.Name}'.");
        }

        var finalPath = GetCacheFilePath(entry);
        var dir = Path.GetDirectoryName(finalPath)!;
        Directory.CreateDirectory(dir);

        var activeControl = control ?? new TransferControl();
        var partPath = Path.Combine(dir, $".preview-{Guid.NewGuid():N}.part");
        try
        {
            await _transferService.ExportEntryAsync(
                entry,
                partPath,
                activeControl,
                downloaded => onProgress?.Invoke(downloaded, entry.Size)).ConfigureAwait(false);

            File.Move(partPath, finalPath, overwrite: true);
            PruneCacheIfNeeded(finalPath);
            return finalPath;
        }
        catch
        {
            try { if (File.Exists(partPath)) File.Delete(partPath); } catch { }
            throw;
        }
    }

    public void ClearCache()
    {
        lock (_pruneLock)
        {
            try
            {
                if (Directory.Exists(_cacheRoot))
                {
                    Directory.Delete(_cacheRoot, recursive: true);
                }
            }
            catch
            {
                // Ignore locked preview files during shutdown
            }
        }
    }

    private void PruneCacheIfNeeded(string protectedPath)
    {
        lock (_pruneLock)
        {
            if (!Directory.Exists(_cacheRoot)) return;
            var files = new DirectoryInfo(_cacheRoot)
                .EnumerateFiles("*", SearchOption.AllDirectories)
                .ToList();

            long totalBytes = files.Sum(f => f.Length);
            if (totalBytes <= _maxCacheBytes) return;

            var protectedFull = Path.GetFullPath(protectedPath);
            foreach (var fi in files.OrderBy(f => f.LastWriteTimeUtc))
            {
                if (totalBytes <= _maxCacheBytes) break;
                if (string.Equals(fi.FullName, protectedFull, StringComparison.OrdinalIgnoreCase)) continue;
                try
                {
                    long len = fi.Length;
                    var parent = fi.Directory;
                    fi.Delete();
                    totalBytes -= len;
                    if (parent is not null && parent.Exists && !parent.EnumerateFileSystemInfos().Any())
                    {
                        parent.Delete();
                    }
                }
                catch
                {
                    // Skip files still open in viewer
                }
            }
        }
    }

    private static string SanitizeFileName(string name)
    {
        var invalid = Path.GetInvalidFileNameChars();
        var clean = new string(name.Select(ch => invalid.Contains(ch) ? '_' : ch).ToArray()).Trim();
        return string.IsNullOrEmpty(clean) ? "preview.bin" : clean;
    }
}
