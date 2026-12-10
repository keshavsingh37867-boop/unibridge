using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

/// <summary>
/// Performs recursive deep search across subfolders on all supported UniBridge endpoints.
/// </summary>
public sealed class DeepSearchService
{
    public async Task<List<BrowserEntry>> SearchAsync(
        RemoteLocation root,
        string query,
        bool includeHidden,
        UnifiedTransferService transferService,
        int maxResults = 300,
        IProgress<List<BrowserEntry>>? progress = null,
        CancellationToken ct = default)
    {
        var needle = (query ?? string.Empty).Trim();
        if (string.IsNullOrEmpty(needle)) return [];

        switch (root.Platform)
        {
            case EndpointPlatform.WindowsPC:
            case EndpointPlatform.Pendrive:
                return await SearchLocalAsync(root, needle, includeHidden, maxResults, progress, ct).ConfigureAwait(false);

            case EndpointPlatform.WiFiLAN:
                if (string.IsNullOrWhiteSpace(root.BaseUrl)) return [];
                var wifiResults = await transferService.WifiClient
                    .DeepSearchAsync(root.BaseUrl, root.Token ?? string.Empty, root.DeviceId, root.Path, needle, includeHidden, maxResults, ct)
                    .ConfigureAwait(false);
                progress?.Report(wifiResults);
                return wifiResults;

            case EndpointPlatform.AndroidADB:
                var adbResults = await transferService.AdbService
                    .DeepSearchAsync(root.DeviceId, root.Path, needle, includeHidden, maxResults, ct)
                    .ConfigureAwait(false);
                progress?.Report(adbResults);
                return adbResults;

            case EndpointPlatform.AndroidMTP:
            case EndpointPlatform.IOSMedia:
            case EndpointPlatform.IOSApp:
                return await SearchByBfsAsync(root, needle, includeHidden, transferService, maxResults, progress, ct)
                    .ConfigureAwait(false);

            default:
                return [];
        }
    }

    public static RemoteLocation GetParentFolderLocation(BrowserEntry entry)
    {
        var path = entry.Location.Path;
        if (entry.Location.IsLocal)
        {
            var parent = Path.GetDirectoryName(path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            if (string.IsNullOrWhiteSpace(parent)) parent = Path.GetPathRoot(path) ?? @"C:\";
            return entry.Location.WithPath(parent);
        }

        if (entry.Location.Platform == EndpointPlatform.AndroidMTP)
        {
            var normalized = path.Replace('/', '\\').TrimEnd('\\');
            var idx = normalized.LastIndexOf('\\');
            var parent = idx > 0 ? normalized[..idx] : @"\";
            return entry.Location.WithPath(parent);
        }

        var unix = path.Replace('\\', '/').TrimEnd('/');
        var lastSlash = unix.LastIndexOf('/');
        var parentUnix = lastSlash > 0 ? unix[..lastSlash] : "/";
        return entry.Location.WithPath(parentUnix);
    }

    private static Task<List<BrowserEntry>> SearchLocalAsync(
        RemoteLocation root,
        string needle,
        bool includeHidden,
        int maxResults,
        IProgress<List<BrowserEntry>>? progress,
        CancellationToken ct)
    {
        return Task.Run(() =>
        {
            var results = new List<BrowserEntry>();
            if (!Directory.Exists(root.Path)) return results;

            var startFull = Path.GetFullPath(root.Path);
            var queue = new Queue<(string Dir, int Depth)>();
            queue.Enqueue((startFull, 0));

            while (queue.Count > 0 && results.Count < maxResults)
            {
                ct.ThrowIfCancellationRequested();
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

                bool batchAdded = false;
                foreach (var info in children)
                {
                    if (results.Count >= maxResults) break;
                    ct.ThrowIfCancellationRequested();

                    bool isDir = info is DirectoryInfo;
                    bool isHidden = info.Name.StartsWith('.') || info.Attributes.HasFlag(FileAttributes.Hidden);
                    if (!includeHidden && isHidden) continue;

                    if (info.Name.Contains(needle, StringComparison.OrdinalIgnoreCase))
                    {
                        var rel = Path.GetRelativePath(startFull, info.FullName);
                        var parentRel = Path.GetDirectoryName(rel)?.Replace('\\', '/');
                        results.Add(new BrowserEntry
                        {
                            Id = $"local::{info.FullName}",
                            Name = info.Name,
                            IsDirectory = isDir,
                            Size = info is FileInfo fi ? fi.Length : 0,
                            ModifiedDate = info.LastWriteTime,
                            IsHidden = isHidden,
                            RelativeSearchPath = string.IsNullOrEmpty(parentRel) || parentRel == "." ? string.Empty : parentRel,
                            Location = root.WithPath(info.FullName)
                        });
                        batchAdded = true;
                    }

                    if (isDir && depth < 12)
                    {
                        queue.Enqueue((info.FullName, depth + 1));
                    }
                }

                if (batchAdded && results.Count % 25 == 0)
                {
                    progress?.Report(results.ToList());
                }
            }

            progress?.Report(results.ToList());
            return results;
        }, ct);
    }

    private static async Task<List<BrowserEntry>> SearchByBfsAsync(
        RemoteLocation root,
        string needle,
        bool includeHidden,
        UnifiedTransferService transferService,
        int maxResults,
        IProgress<List<BrowserEntry>>? progress,
        CancellationToken ct)
    {
        var results = new List<BrowserEntry>();
        var queue = new Queue<(RemoteLocation Loc, string RelParent, int Depth)>();
        queue.Enqueue((root, string.Empty, 0));
        int dirsVisited = 0;

        while (queue.Count > 0 && dirsVisited < 300 && results.Count < maxResults)
        {
            ct.ThrowIfCancellationRequested();
            var (loc, relParent, depth) = queue.Dequeue();
            dirsVisited++;

            List<BrowserEntry> entries;
            try
            {
                entries = await transferService
                    .ListEntriesAsync(loc, includeHidden, SortField.Name, true, ct)
                    .ConfigureAwait(false);
            }
            catch
            {
                continue;
            }

            foreach (var entry in entries)
            {
                if (results.Count >= maxResults) break;
                if (entry.Name.Contains(needle, StringComparison.OrdinalIgnoreCase))
                {
                    results.Add(entry with { RelativeSearchPath = relParent });
                }

                if (entry.IsDirectory && depth < 6)
                {
                    var nextRel = string.IsNullOrEmpty(relParent) ? entry.Name : $"{relParent}/{entry.Name}";
                    queue.Enqueue((entry.Location, nextRel, depth + 1));
                }
            }

            progress?.Report(results.ToList());
        }

        return results;
    }
}
