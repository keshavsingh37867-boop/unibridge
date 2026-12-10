using System.Diagnostics;
using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

public sealed class UnifiedTransferService
{
    private readonly LocalTransferEngine _localEngine = new();
    private readonly WindowsMTPService _mtpService;
    private readonly AndroidADBService _adbService;
    private readonly WindowsIOSService _iosService;
    private readonly WiFiLANClient _wifiClient;

    public WindowsMTPService MtpService => _mtpService;
    public AndroidADBService AdbService => _adbService;
    public WindowsIOSService IosService => _iosService;
    public WiFiLANClient WifiClient => _wifiClient;

    public UnifiedTransferService(
        WindowsMTPService mtpService,
        AndroidADBService adbService,
        WindowsIOSService iosService,
        WiFiLANClient? wifiClient = null)
    {
        _mtpService = mtpService;
        _adbService = adbService;
        _iosService = iosService;
        _wifiClient = wifiClient ?? new WiFiLANClient();
    }

    public Task<List<BrowserEntry>> ListEntriesAsync(
        RemoteLocation location,
        bool showHidden,
        SortField sortBy,
        bool ascending,
        CancellationToken ct = default)
    {
        return location.Platform switch
        {
            EndpointPlatform.WindowsPC or EndpointPlatform.Pendrive =>
                Task.FromResult(FileBrowserService.ListContents(location.Path, location.Platform, showHidden, sortBy, ascending)),
            EndpointPlatform.AndroidMTP or EndpointPlatform.IOSMedia when location.DeviceId is not "local" && location.AppBundleId is null && location.Path.StartsWith('\\') =>
                _mtpService.ListDirectoryAsync(location.DeviceId, location.Platform, location.Path, showHidden, sortBy, ascending, ct),
            EndpointPlatform.AndroidADB =>
                _adbService.ListDirectoryAsync(location.DeviceId, location.Path, showHidden, sortBy, ascending, ct),
            EndpointPlatform.IOSMedia or EndpointPlatform.IOSApp =>
                _iosService.ListDirectoryAsync(location.DeviceId, location.AppBundleId, location.Path, showHidden, sortBy, ascending, ct),
            EndpointPlatform.WiFiLAN when !string.IsNullOrWhiteSpace(location.BaseUrl) =>
                _wifiClient.ListDirectoryAsync(location.BaseUrl, location.Token ?? string.Empty, location.DeviceId, location.Path, showHidden, sortBy, ascending, ct),
            _ => Task.FromResult(new List<BrowserEntry>())
        };
    }

    public async Task CreateFolderAsync(RemoteLocation parent, string name, CancellationToken ct = default)
    {
        var trimmed = name.Trim();
        if (!FileBrowserService.IsValidFileName(trimmed))
        {
            throw new ArgumentException("Folder name cannot be empty or contain invalid characters.");
        }

        switch (parent.Platform)
        {
            case EndpointPlatform.WindowsPC:
            case EndpointPlatform.Pendrive:
                FileBrowserService.CreateFolder(parent.Path, trimmed);
                break;
            case EndpointPlatform.AndroidMTP:
                await _mtpService.CreateDirectoryAsync(parent.DeviceId, JoinWindowsMtpPath(parent.Path, trimmed), ct).ConfigureAwait(false);
                break;
            case EndpointPlatform.AndroidADB:
                await _adbService.CreateDirectoryAsync(parent.DeviceId, JoinUnixPath(parent.Path, trimmed), ct).ConfigureAwait(false);
                break;
            case EndpointPlatform.IOSMedia:
            case EndpointPlatform.IOSApp:
                if (parent.Path.StartsWith('\\'))
                    await _mtpService.CreateDirectoryAsync(parent.DeviceId, JoinWindowsMtpPath(parent.Path, trimmed), ct).ConfigureAwait(false);
                else
                    await _iosService.CreateDirectoryAsync(parent.DeviceId, parent.AppBundleId, JoinUnixPath(parent.Path, trimmed), ct).ConfigureAwait(false);
                break;
            case EndpointPlatform.WiFiLAN:
                if (!string.IsNullOrWhiteSpace(parent.BaseUrl))
                    await _wifiClient.CreateDirectoryAsync(parent.BaseUrl, parent.Token ?? string.Empty, parent.Path, trimmed, ct).ConfigureAwait(false);
                break;
        }
    }

    public async Task RenameAsync(BrowserEntry entry, RemoteLocation parent, string newName, CancellationToken ct = default)
    {
        var trimmed = newName.Trim();
        if (!FileBrowserService.IsValidFileName(trimmed))
        {
            throw new ArgumentException("Name cannot be empty or contain invalid characters.");
        }

        switch (parent.Platform)
        {
            case EndpointPlatform.WindowsPC:
            case EndpointPlatform.Pendrive:
                FileBrowserService.RenameItem(entry.Location.Path, trimmed);
                break;
            case EndpointPlatform.AndroidMTP:
                await _mtpService.RenameAsync(parent.DeviceId, entry.Location.Path, trimmed, ct).ConfigureAwait(false);
                break;
            case EndpointPlatform.AndroidADB:
                await _adbService.RenameAsync(parent.DeviceId, entry.Location.Path, JoinUnixPath(parent.Path, trimmed), ct).ConfigureAwait(false);
                break;
            case EndpointPlatform.IOSMedia:
            case EndpointPlatform.IOSApp:
                if (entry.Location.Path.StartsWith('\\'))
                    await _mtpService.RenameAsync(parent.DeviceId, entry.Location.Path, trimmed, ct).ConfigureAwait(false);
                else
                    await _iosService.RenameAsync(parent.DeviceId, parent.AppBundleId, entry.Location.Path, JoinUnixPath(parent.Path, trimmed), ct).ConfigureAwait(false);
                break;
            case EndpointPlatform.WiFiLAN:
                if (!string.IsNullOrWhiteSpace(entry.Location.BaseUrl))
                    await _wifiClient.RenameAsync(entry.Location.BaseUrl, entry.Location.Token ?? string.Empty, entry.Location.Path, trimmed, ct).ConfigureAwait(false);
                break;
        }
    }

    public async Task DeleteAsync(IReadOnlyList<BrowserEntry> entries, RemoteLocation parent, bool permanentIfNeeded, CancellationToken ct = default)
    {
        foreach (var entry in entries)
        {
            switch (parent.Platform)
            {
                case EndpointPlatform.WindowsPC:
                case EndpointPlatform.Pendrive:
                    FileBrowserService.RemoveItem(entry.Location.Path, permanentIfNeeded);
                    break;
                case EndpointPlatform.AndroidMTP:
                    await _mtpService.DeleteAsync(parent.DeviceId, entry.Location.Path, entry.IsDirectory, ct).ConfigureAwait(false);
                    break;
                case EndpointPlatform.AndroidADB:
                    await _adbService.DeleteAsync(parent.DeviceId, entry.Location.Path, ct).ConfigureAwait(false);
                    break;
                case EndpointPlatform.IOSMedia:
                case EndpointPlatform.IOSApp:
                    if (entry.Location.Path.StartsWith('\\'))
                        await _mtpService.DeleteAsync(parent.DeviceId, entry.Location.Path, entry.IsDirectory, ct).ConfigureAwait(false);
                    else
                        await _iosService.DeleteAsync(parent.DeviceId, parent.AppBundleId, entry.Location.Path, ct).ConfigureAwait(false);
                    break;
                case EndpointPlatform.WiFiLAN:
                    if (!string.IsNullOrWhiteSpace(entry.Location.BaseUrl))
                        await _wifiClient.DeleteAsync(entry.Location.BaseUrl, entry.Location.Token ?? string.Empty, entry.Location.Path, entry.IsDirectory, ct).ConfigureAwait(false);
                    break;
            }
        }
    }

    public async Task<(int filesCompleted, int filesSkipped)> ExecuteAsync(
        IReadOnlyList<BrowserEntry> entries,
        StorageEndpoint sourceEndpoint,
        RemoteLocation sourceParent,
        StorageEndpoint destinationEndpoint,
        RemoteLocation destinationDirectory,
        TransferMode mode,
        ConflictPolicy conflictPolicy,
        TransferControl control,
        Func<TransferProgressSnapshot, Task> onProgress,
        Func<ConflictPrompt, Task<ConflictDecision>> onConflict,
        bool verifySha256 = false)
    {
        if (entries.Count == 0) throw new TransferException("No items selected.");
        if (destinationEndpoint.isReadOnlyFlag()) throw new TransferException($"'{destinationEndpoint.Name}' is read-only.");
        if (mode == TransferMode.Move && sourceEndpoint.IsReadOnly)
        {
            throw new TransferException($"'{sourceEndpoint.Name}' is read-only; cannot move items. Use Copy instead.");
        }

        if (destinationDirectory.IsLocal && entries.All(e => e.Location.IsLocal))
        {
            var localPaths = entries.Select(e => e.Location.Path).ToList();
            return await _localEngine.ExecuteAsync(
                localPaths,
                destinationDirectory.Path,
                mode,
                conflictPolicy,
                destinationEndpoint.Drive?.FileSystemName,
                control,
                onProgress,
                onConflict,
                verifySha256).ConfigureAwait(false);
        }

        var plan = await ExpandPlanAsync(entries, control.Token).ConfigureAwait(false);
        long totalBytes = plan.Files.Sum(f => f.Size);
        if (destinationEndpoint.AvailableBytes > 0 && totalBytes > destinationEndpoint.AvailableBytes)
        {
            throw new TransferException($"Insufficient free space on '{destinationEndpoint.Name}'.");
        }

        var policy = conflictPolicy;
        long bytesCompletedBeforeFile = 0;
        int filesCompleted = 0;
        int filesSkipped = 0;
        int filesVerified = 0;
        string? lastVerifiedSha = null;
        double emaSpeed = 0;
        var sampleWatch = Stopwatch.StartNew();
        long lastSampleBytes = 0;
        var movedSources = new List<PlannedItem>();
        var skippedRoots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        await onProgress(MakeSnapshot(totalBytes, 0, plan.Files.Count, 0, 0, plan.Files.FirstOrDefault()?.Name ?? "", 0)).ConfigureAwait(false);

        var dirCache = new Dictionary<string, RemoteLocation>(StringComparer.OrdinalIgnoreCase) { [""] = destinationDirectory };
        foreach (var dir in plan.Directories)
        {
            await control.WaitIfPausedAsync().ConfigureAwait(false);
            await EnsureRemoteDirectoryAsync(dir.RelativeComponents, destinationDirectory, dirCache, control.Token).ConfigureAwait(false);
        }

        var stagingRoot = Path.Combine(Path.GetTempPath(), $"UniBridgeStage-{Guid.NewGuid():N}");
        Directory.CreateDirectory(stagingRoot);
        try
        {
            foreach (var file in plan.Files)
            {
                await control.WaitIfPausedAsync().ConfigureAwait(false);

                var destFolder = await EnsureRemoteDirectoryAsync(file.ParentComponents, destinationDirectory, dirCache, control.Token).ConfigureAwait(false);
                var targetName = file.Name;

                var existing = await FindExistingAsync(destFolder, targetName, control.Token).ConfigureAwait(false);
                if (existing is not null)
                {
                    ConflictResolution resolution;
                    if (policy == ConflictPolicy.AskEachTime)
                    {
                        var decision = await onConflict(new ConflictPrompt
                        {
                            SourceName = file.Name,
                            DestinationPathDisplay = $"{destinationEndpoint.Name}: {destFolder.Path}/{targetName}",
                            SourceSize = file.Size,
                            DestinationSize = existing.Size,
                            SourceDate = file.ModifiedDate,
                            DestinationDate = existing.ModifiedDate
                        }).ConfigureAwait(false);

                        resolution = decision.Resolution;
                        if (decision.ApplyToAll)
                        {
                            policy = resolution switch
                            {
                                ConflictResolution.Replace => ConflictPolicy.ReplaceExisting,
                                ConflictResolution.Skip => ConflictPolicy.SkipExisting,
                                ConflictResolution.KeepBoth => ConflictPolicy.KeepBoth,
                                _ => policy
                            };
                        }
                    }
                    else
                    {
                        resolution = policy switch
                        {
                            ConflictPolicy.ReplaceExisting => ConflictResolution.Replace,
                            ConflictPolicy.SkipExisting => ConflictResolution.Skip,
                            ConflictPolicy.KeepBoth => ConflictResolution.KeepBoth,
                            _ => ConflictResolution.Skip
                        };
                    }

                    switch (resolution)
                    {
                        case ConflictResolution.CancelAll:
                            control.Cancel();
                            throw new OperationCanceledException();
                        case ConflictResolution.Skip:
                            filesSkipped++;
                            bytesCompletedBeforeFile += file.Size;
                            skippedRoots.Add(file.RootEntryId);
                            await onProgress(MakeSnapshot(totalBytes, bytesCompletedBeforeFile, plan.Files.Count, filesCompleted, filesSkipped, file.Name, emaSpeed)).ConfigureAwait(false);
                            continue;
                        case ConflictResolution.KeepBoth:
                            targetName = await UniqueTargetNameAsync(destFolder, targetName, control.Token).ConfigureAwait(false);
                            break;
                        case ConflictResolution.Replace:
                            if (!destFolder.IsLocal)
                            {
                                await DeleteAsync([existing], destFolder, true, control.Token).ConfigureAwait(false);
                            }
                            break;
                    }
                }

                long fileStart = bytesCompletedBeforeFile;
                void ReportProgress(long fileBytes)
                {
                    long totalNow = Math.Min(totalBytes, fileStart + fileBytes);
                    double dt = sampleWatch.Elapsed.TotalSeconds;
                    if (dt >= 0.15)
                    {
                        var delta = Math.Max(0, totalNow - lastSampleBytes);
                        var instant = delta / dt;
                        emaSpeed = emaSpeed == 0 ? instant : (0.3 * instant + 0.7 * emaSpeed);
                        lastSampleBytes = totalNow;
                        sampleWatch.Restart();
                        _ = onProgress(MakeSnapshot(totalBytes, totalNow, plan.Files.Count, filesCompleted, filesSkipped, file.Name, emaSpeed));
                    }
                }

                var verifiedSha = await TransferSingleAsync(file, targetName, destFolder, stagingRoot, control, verifySha256, ReportProgress).ConfigureAwait(false);
                bytesCompletedBeforeFile += file.Size;
                filesCompleted++;
                if (verifySha256 && !string.IsNullOrEmpty(verifiedSha))
                {
                    filesVerified++;
                    lastVerifiedSha = verifiedSha;
                }
                movedSources.Add(file);

                await onProgress(MakeSnapshot(totalBytes, bytesCompletedBeforeFile, plan.Files.Count, filesCompleted, filesSkipped, file.Name, emaSpeed, filesVerified, lastVerifiedSha)).ConfigureAwait(false);
            }

            if (mode == TransferMode.Move)
            {
                foreach (var item in movedSources)
                {
                    await DeleteAsync([item.OriginalEntry], sourceParent, true, control.Token).ConfigureAwait(false);
                }
                foreach (var root in entries.Where(e => e.IsDirectory && !skippedRoots.Contains(e.Id)))
                {
                    try { await DeleteAsync([root], sourceParent, true, control.Token).ConfigureAwait(false); } catch { }
                }
            }

            return (filesCompleted, filesSkipped);
        }
        finally
        {
            try { Directory.Delete(stagingRoot, recursive: true); } catch { }
        }
    }

    private sealed record PlannedDir(string[] RelativeComponents);
    private sealed record PlannedItem(string RootEntryId, string Name, long Size, DateTime ModifiedDate, string[] ParentComponents, BrowserEntry OriginalEntry);

    private async Task<(List<PlannedDir> Directories, List<PlannedItem> Files)> ExpandPlanAsync(IReadOnlyList<BrowserEntry> entries, CancellationToken ct)
    {
        var dirs = new List<PlannedDir>();
        var files = new List<PlannedItem>();

        async Task WalkAsync(BrowserEntry entry, string[] parentComps, string rootId)
        {
            ct.ThrowIfCancellationRequested();
            if (!entry.IsDirectory)
            {
                files.Add(new PlannedItem(rootId, entry.Name, entry.Size, entry.ModifiedDate, parentComps, entry));
                return;
            }

            var curComps = parentComps.Append(entry.Name).ToArray();
            dirs.Add(new PlannedDir(curComps));
            var children = await ListEntriesAsync(entry.Location, true, SortField.Name, true, ct).ConfigureAwait(false);
            foreach (var child in children)
            {
                await WalkAsync(child, curComps, rootId).ConfigureAwait(false);
            }
        }

        foreach (var e in entries)
        {
            await WalkAsync(e, [], e.Id).ConfigureAwait(false);
        }
        return (dirs, files);
    }

    public Task<RemoteLocation> EnsureSubdirectoryAsync(RemoteLocation parent, string folderName, CancellationToken ct = default)
    {
        var cache = new Dictionary<string, RemoteLocation>(StringComparer.OrdinalIgnoreCase) { [""] = parent };
        return EnsureRemoteDirectoryAsync([folderName], parent, cache, ct);
    }

    private async Task<RemoteLocation> EnsureRemoteDirectoryAsync(
        string[] relativeComponents,
        RemoteLocation root,
        Dictionary<string, RemoteLocation> cache,
        CancellationToken ct)
    {
        if (relativeComponents.Length == 0) return root;
        var key = string.Join('/', relativeComponents);
        if (cache.TryGetValue(key, out var hit)) return hit;

        var parent = await EnsureRemoteDirectoryAsync(relativeComponents[..^1], root, cache, ct).ConfigureAwait(false);
        var folderName = relativeComponents[^1];
        var next = AppendPath(parent, folderName);

        if (parent.IsLocal)
        {
            Directory.CreateDirectory(next.Path);
        }
        else
        {
            var existing = await ListEntriesAsync(parent, true, SortField.Name, true, ct).ConfigureAwait(false);
            if (!existing.Any(x => string.Equals(x.Name, folderName, StringComparison.OrdinalIgnoreCase)))
            {
                await CreateFolderAsync(parent, folderName, ct).ConfigureAwait(false);
            }
        }

        cache[key] = next;
        return next;
    }

    private async Task<BrowserEntry?> FindExistingAsync(RemoteLocation folder, string name, CancellationToken ct)
    {
        if (folder.IsLocal)
        {
            var path = Path.Combine(folder.Path, name);
            if (!File.Exists(path)) return null;
            var fi = new FileInfo(path);
            return new BrowserEntry
            {
                Id = path,
                Name = name,
                IsDirectory = false,
                Size = fi.Length,
                ModifiedDate = fi.LastWriteTime,
                Location = RemoteLocation.Local(folder.Platform, path)
            };
        }

        var items = await ListEntriesAsync(folder, true, SortField.Name, true, ct).ConfigureAwait(false);
        return items.FirstOrDefault(i => string.Equals(i.Name, name, StringComparison.OrdinalIgnoreCase));
    }

    private async Task<string> UniqueTargetNameAsync(RemoteLocation folder, string preferred, CancellationToken ct)
    {
        var items = await ListEntriesAsync(folder, true, SortField.Name, true, ct).ConfigureAwait(false);
        var existing = new HashSet<string>(items.Select(i => i.Name), StringComparer.OrdinalIgnoreCase);
        if (!existing.Contains(preferred)) return preferred;

        var ext = Path.GetExtension(preferred);
        var stem = string.IsNullOrEmpty(ext) ? preferred : Path.GetFileNameWithoutExtension(preferred);
        int i = 2;
        while (true)
        {
            var candidate = string.IsNullOrEmpty(ext) ? $"{stem} ({i})" : $"{stem} ({i}){ext}";
            if (!existing.Contains(candidate)) return candidate;
            i++;
        }
    }

    private async Task<string?> TransferSingleAsync(
        PlannedItem file,
        string targetName,
        RemoteLocation destFolder,
        string stagingRoot,
        TransferControl control,
        bool verifySha256,
        Action<long> onProgress)
    {
        string localSourcePath;
        string? tempDownload = null;
        string? expectedSha = null;

        if (file.OriginalEntry.Location.IsLocal)
        {
            localSourcePath = file.OriginalEntry.Location.Path;
            if (verifySha256)
            {
                expectedSha = await ChecksumService.Sha256HexAsync(localSourcePath, control.Token).ConfigureAwait(false);
            }
        }
        else if (destFolder.IsLocal)
        {
            var finalPath = Path.Combine(destFolder.Path, targetName);
            var partPath = Path.Combine(destFolder.Path, $".unibridge.{Guid.NewGuid():N}.part");
            try
            {
                var actualSha = await DownloadRemoteAsync(file.OriginalEntry.Location, partPath, file.Size, control, verifySha256, onProgress).ConfigureAwait(false);
                if (verifySha256)
                {
                    actualSha ??= await ChecksumService.Sha256HexAsync(partPath, control.Token).ConfigureAwait(false);
                    if (file.OriginalEntry.Location.Platform == EndpointPlatform.WiFiLAN && !string.IsNullOrWhiteSpace(file.OriginalEntry.Location.BaseUrl))
                    {
                        var remoteSha = await _wifiClient.FetchRemoteSha256Async(
                            file.OriginalEntry.Location.BaseUrl,
                            file.OriginalEntry.Location.Token ?? string.Empty,
                            file.OriginalEntry.Location.Path,
                            control.Token).ConfigureAwait(false);
                        if (!string.Equals(actualSha, remoteSha, StringComparison.OrdinalIgnoreCase))
                            throw new TransferException($"SHA-256 verification failed for {targetName}. Expected {remoteSha}, got {actualSha}.");
                    }
                    else if (file.OriginalEntry.Location.Platform == EndpointPlatform.AndroidADB)
                    {
                        var remoteSha = await _adbService.ComputeRemoteSha256Async(
                            file.OriginalEntry.Location.DeviceId,
                            file.OriginalEntry.Location.Path,
                            control.Token).ConfigureAwait(false);
                        if (!string.Equals(actualSha, remoteSha, StringComparison.OrdinalIgnoreCase))
                            throw new TransferException($"SHA-256 verification failed for {targetName}. Expected {remoteSha}, got {actualSha}.");
                    }
                }
                File.Move(partPath, finalPath, overwrite: true);
                return actualSha;
            }
            catch
            {
                try { if (File.Exists(partPath)) File.Delete(partPath); } catch { }
                throw;
            }
        }
        else
        {
            tempDownload = Path.Combine(stagingRoot, $"{Guid.NewGuid():N}-{targetName}");
            expectedSha = await DownloadRemoteAsync(file.OriginalEntry.Location, tempDownload, file.Size, control, verifySha256, b => onProgress(b / 2)).ConfigureAwait(false);
            if (verifySha256 && string.IsNullOrEmpty(expectedSha))
            {
                expectedSha = await ChecksumService.Sha256HexAsync(tempDownload, control.Token).ConfigureAwait(false);
            }
            localSourcePath = tempDownload;
        }

        try
        {
            long uploadSize = new FileInfo(localSourcePath).Length;
            bool isStaged = tempDownload is not null;
            void UploadProgress(long uploaded) => onProgress(isStaged ? (uploadSize / 2 + uploaded / 2) : uploaded);

            var targetLoc = AppendPath(destFolder, targetName);
            switch (destFolder.Platform)
            {
                case EndpointPlatform.AndroidMTP:
                    await _mtpService.UploadFileAsync(destFolder.DeviceId, localSourcePath, targetLoc.Path, uploadSize, control, UploadProgress).ConfigureAwait(false);
                    if (verifySha256 && expectedSha is not null)
                    {
                        var verifyFile = Path.Combine(stagingRoot, $"{Guid.NewGuid():N}-verify");
                        await _mtpService.DownloadFileAsync(destFolder.DeviceId, targetLoc.Path, verifyFile, uploadSize, control, _ => { }).ConfigureAwait(false);
                        var destSha = await ChecksumService.Sha256HexAsync(verifyFile, control.Token).ConfigureAwait(false);
                        try { File.Delete(verifyFile); } catch { }
                        if (!string.Equals(expectedSha, destSha, StringComparison.OrdinalIgnoreCase))
                            throw new TransferException($"SHA-256 verification failed after MTP upload for {targetName}.");
                    }
                    break;
                case EndpointPlatform.AndroidADB:
                    await _adbService.PushFileAsync(destFolder.DeviceId, localSourcePath, targetLoc.Path, uploadSize, control, UploadProgress).ConfigureAwait(false);
                    if (verifySha256 && expectedSha is not null)
                    {
                        var remoteSha = await _adbService.ComputeRemoteSha256Async(destFolder.DeviceId, targetLoc.Path, control.Token).ConfigureAwait(false);
                        if (!string.Equals(expectedSha, remoteSha, StringComparison.OrdinalIgnoreCase))
                            throw new TransferException($"SHA-256 verification failed after ADB push for {targetName}.");
                    }
                    break;
                case EndpointPlatform.IOSMedia:
                case EndpointPlatform.IOSApp:
                    if (destFolder.Path.StartsWith('\\'))
                        await _mtpService.UploadFileAsync(destFolder.DeviceId, localSourcePath, targetLoc.Path, uploadSize, control, UploadProgress).ConfigureAwait(false);
                    else
                        await _iosService.UploadFileAsync(destFolder.DeviceId, destFolder.AppBundleId, localSourcePath, targetLoc.Path, uploadSize, control, UploadProgress).ConfigureAwait(false);
                    break;
                case EndpointPlatform.WiFiLAN:
                    if (string.IsNullOrWhiteSpace(destFolder.BaseUrl))
                        throw new TransferException("Wi-Fi Peer URL is missing.");
                    var upResp = await _wifiClient.UploadFileAsync(
                        destFolder.BaseUrl,
                        destFolder.Token ?? string.Empty,
                        localSourcePath,
                        targetLoc.Path,
                        uploadSize,
                        control,
                        UploadProgress,
                        verifySha256 ? expectedSha : null).ConfigureAwait(false);
                    if (verifySha256 && expectedSha is not null && !string.Equals(expectedSha, upResp.Sha256, StringComparison.OrdinalIgnoreCase))
                        throw new TransferException($"SHA-256 verification failed on Wi-Fi Peer for {targetName}.");
                    break;
            }
            return expectedSha;
        }
        finally
        {
            if (tempDownload is not null)
            {
                try { if (File.Exists(tempDownload)) File.Delete(tempDownload); } catch { }
            }
        }
    }

    public async Task ExportEntryAsync(
        BrowserEntry entry,
        string localDestPath,
        TransferControl control,
        Action<long> onProgress)
    {
        if (entry.Location.IsLocal)
        {
            File.Copy(entry.Location.Path, localDestPath, overwrite: true);
            onProgress(entry.Size);
            return;
        }

        await DownloadRemoteAsync(entry.Location, localDestPath, entry.Size, control, false, onProgress).ConfigureAwait(false);
    }

    private async Task<string?> DownloadRemoteAsync(
        RemoteLocation source,
        string localDest,
        long expectedSize,
        TransferControl control,
        bool computeSha256,
        Action<long> onProgress)
    {
        switch (source.Platform)
        {
            case EndpointPlatform.AndroidMTP:
                await _mtpService.DownloadFileAsync(source.DeviceId, source.Path, localDest, expectedSize, control, onProgress).ConfigureAwait(false);
                return computeSha256 ? await ChecksumService.Sha256HexAsync(localDest, control.Token).ConfigureAwait(false) : null;
            case EndpointPlatform.AndroidADB:
                await _adbService.PullFileAsync(source.DeviceId, source.Path, localDest, expectedSize, control, onProgress).ConfigureAwait(false);
                return computeSha256 ? await ChecksumService.Sha256HexAsync(localDest, control.Token).ConfigureAwait(false) : null;
            case EndpointPlatform.IOSMedia:
            case EndpointPlatform.IOSApp:
                if (source.Path.StartsWith('\\'))
                    await _mtpService.DownloadFileAsync(source.DeviceId, source.Path, localDest, expectedSize, control, onProgress).ConfigureAwait(false);
                else
                    await _iosService.DownloadFileAsync(source.DeviceId, source.AppBundleId, source.Path, localDest, expectedSize, control, onProgress).ConfigureAwait(false);
                return computeSha256 ? await ChecksumService.Sha256HexAsync(localDest, control.Token).ConfigureAwait(false) : null;
            case EndpointPlatform.WiFiLAN:
                if (string.IsNullOrWhiteSpace(source.BaseUrl))
                    throw new TransferException("Wi-Fi Peer URL is missing.");
                var res = await _wifiClient.DownloadFileAsync(
                    source.BaseUrl,
                    source.Token ?? string.Empty,
                    source.Path,
                    control: control,
                    localPath: localDest,
                    onProgress: onProgress,
                    computeSha256: computeSha256).ConfigureAwait(false);
                return res.Sha256Hex;
            default:
                throw new NotSupportedException($"Unsupported source platform: {source.Platform}");
        }
    }

    private static RemoteLocation AppendPath(RemoteLocation parent, string child)
    {
        if (parent.IsLocal)
        {
            return parent with { Path = Path.Combine(parent.Path, child) };
        }
        if (parent.Path.StartsWith('\\'))
        {
            return parent with { Path = JoinWindowsMtpPath(parent.Path, child) };
        }
        return parent with { Path = JoinUnixPath(parent.Path, child) };
    }

    private static string JoinWindowsMtpPath(string parent, string child) =>
        parent == @"\" ? $@"\{child}" : $@"{parent.TrimEnd('\\')}\{child}";

    private static string JoinUnixPath(string parent, string child) =>
        parent == "/" ? $"/{child}" : $"{parent.TrimEnd('/')}/{child}";

    private static TransferProgressSnapshot MakeSnapshot(
        long totalBytes,
        long transferred,
        int totalFiles,
        int completed,
        int skipped,
        string currentFile,
        double speed,
        int filesVerified = 0,
        string? lastVerifiedSha256 = null)
    {
        var remaining = Math.Max(0, totalBytes - transferred);
        double? eta = remaining > 0 && speed > 1024 ? remaining / speed : null;
        return new TransferProgressSnapshot
        {
            TotalBytes = totalBytes,
            BytesTransferred = transferred,
            TotalFiles = totalFiles,
            FilesCompleted = completed,
            FilesSkipped = skipped,
            CurrentFileName = currentFile,
            SpeedBytesPerSecond = speed,
            EstimatedSecondsRemaining = eta,
            FilesVerified = filesVerified,
            LastVerifiedSha256 = lastVerifiedSha256
        };
    }
}

file static class EndpointExtensions
{
    public static bool isReadOnlyFlag(this StorageEndpoint endpoint) => endpoint.IsReadOnly;
}
