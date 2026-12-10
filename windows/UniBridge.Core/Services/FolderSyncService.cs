using UniBridge.Core.Models;

namespace UniBridge.Core.Services;

public enum SyncDirectionMode
{
    LeftToRightIncremental,
    LeftToRightMirror,
    RightToLeftIncremental,
    RightToLeftMirror,
    TwoWayMerge
}

public enum SyncComparisonMethod
{
    SizeAndModifiedDate,
    Sha256Checksum
}

public enum SyncItemAction
{
    CopyLeftToRight,
    CopyRightToLeft,
    DeleteFromRight,
    DeleteFromLeft,
    SkipIdentical
}

public sealed record SyncPlanItem
{
    public required string RelativePath { get; init; }
    public required SyncItemAction Action { get; init; }
    public long SizeBytes { get; init; }
    public BrowserEntry? LeftEntry { get; init; }
    public BrowserEntry? RightEntry { get; init; }
    public string Reason { get; init; } = string.Empty;
    public bool IsSelected { get; set; } = true;
}

public sealed record SyncPlan(
    RemoteLocation LeftRoot,
    RemoteLocation RightRoot,
    SyncDirectionMode Mode,
    SyncComparisonMethod Comparison,
    bool DeleteExtra,
    IReadOnlyList<SyncPlanItem> Items
)
{
    public int CopyCount => Items.Count(i => i.IsSelected && i.Action is SyncItemAction.CopyLeftToRight or SyncItemAction.CopyRightToLeft);
    public int DeleteCount => Items.Count(i => i.IsSelected && i.Action is SyncItemAction.DeleteFromLeft or SyncItemAction.DeleteFromRight);
    public int SkipCount => Items.Count(i => i.Action == SyncItemAction.SkipIdentical);
    public long TransferBytes => Items
        .Where(i => i.IsSelected && i.Action is SyncItemAction.CopyLeftToRight or SyncItemAction.CopyRightToLeft)
        .Sum(i => i.SizeBytes);
    public long SkippedBytes => Items
        .Where(i => i.Action == SyncItemAction.SkipIdentical)
        .Sum(i => i.SizeBytes);
}

public sealed record SyncExecutionReport(
    int CopiedCount,
    int DeletedCount,
    int SkippedCount,
    int VerifiedCount,
    long BytesTransferred
);

/// <summary>
/// Analyzes incremental / mirror / two-way diffs across any two UniBridge folder endpoints and executes selective sync.
/// </summary>
public sealed class FolderSyncService(UnifiedTransferService transferService, ChecksumService checksumService)
{
    private sealed record FlattenedEntry(string RelativePath, BrowserEntry Entry);

    public async Task<SyncPlan> AnalyzeSyncAsync(
        RemoteLocation leftRoot,
        RemoteLocation rightRoot,
        SyncDirectionMode mode,
        SyncComparisonMethod comparison,
        bool includeHidden,
        bool deleteExtra,
        CancellationToken ct = default,
        Action<string>? onStatus = null)
    {
        onStatus?.Invoke("Scanning left folder...");
        var leftFiles = await FlattenTreeAsync(leftRoot, includeHidden, ct).ConfigureAwait(false);
        onStatus?.Invoke($"Found {leftFiles.Count} left files. Scanning right folder...");
        var rightFiles = await FlattenTreeAsync(rightRoot, includeHidden, ct).ConfigureAwait(false);

        var leftMap = leftFiles.ToDictionary(x => x.RelativePath, x => x.Entry, StringComparer.Ordinal);
        var rightMap = rightFiles.ToDictionary(x => x.RelativePath, x => x.Entry, StringComparer.Ordinal);

        var allKeys = leftMap.Keys.Union(rightMap.Keys, StringComparer.Ordinal)
            .OrderBy(k => k, StringComparer.OrdinalIgnoreCase)
            .ToList();

        var planItems = new List<SyncPlanItem>(allKeys.Count);
        bool effDelete = deleteExtra || mode is SyncDirectionMode.LeftToRightMirror or SyncDirectionMode.RightToLeftMirror;

        int idx = 0;
        foreach (var rel in allKeys)
        {
            ct.ThrowIfCancellationRequested();
            idx++;
            if (comparison == SyncComparisonMethod.Sha256Checksum && idx % 10 == 0)
            {
                onStatus?.Invoke($"Comparing checksums ({idx}/{allKeys.Count})...");
            }

            leftMap.TryGetValue(rel, out var leftEntry);
            rightMap.TryGetValue(rel, out var rightEntry);

            switch (mode)
            {
                case SyncDirectionMode.LeftToRightIncremental:
                case SyncDirectionMode.LeftToRightMirror:
                    if (leftEntry is not null && rightEntry is null)
                    {
                        planItems.Add(new SyncPlanItem
                        {
                            RelativePath = rel,
                            Action = SyncItemAction.CopyLeftToRight,
                            SizeBytes = leftEntry.Size,
                            LeftEntry = leftEntry,
                            Reason = "New in source"
                        });
                    }
                    else if (leftEntry is null && rightEntry is not null)
                    {
                        if (effDelete)
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.DeleteFromRight,
                                SizeBytes = rightEntry.Size,
                                RightEntry = rightEntry,
                                Reason = "Missing in source (Mirror delete)"
                            });
                        }
                    }
                    else if (leftEntry is not null && rightEntry is not null)
                    {
                        bool identical = await AreIdenticalAsync(leftEntry, rightEntry, comparison, ct).ConfigureAwait(false);
                        if (identical)
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.SkipIdentical,
                                SizeBytes = leftEntry.Size,
                                LeftEntry = leftEntry,
                                RightEntry = rightEntry,
                                Reason = comparison == SyncComparisonMethod.Sha256Checksum ? "Identical (SHA-256)" : "Identical (Size & Date)",
                                IsSelected = false
                            });
                        }
                        else
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.CopyLeftToRight,
                                SizeBytes = leftEntry.Size,
                                LeftEntry = leftEntry,
                                RightEntry = rightEntry,
                                Reason = "Modified in source"
                            });
                        }
                    }
                    break;

                case SyncDirectionMode.RightToLeftIncremental:
                case SyncDirectionMode.RightToLeftMirror:
                    if (rightEntry is not null && leftEntry is null)
                    {
                        planItems.Add(new SyncPlanItem
                        {
                            RelativePath = rel,
                            Action = SyncItemAction.CopyRightToLeft,
                            SizeBytes = rightEntry.Size,
                            RightEntry = rightEntry,
                            Reason = "New in source"
                        });
                    }
                    else if (rightEntry is null && leftEntry is not null)
                    {
                        if (effDelete)
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.DeleteFromLeft,
                                SizeBytes = leftEntry.Size,
                                LeftEntry = leftEntry,
                                Reason = "Missing in source (Mirror delete)"
                            });
                        }
                    }
                    else if (leftEntry is not null && rightEntry is not null)
                    {
                        bool identical = await AreIdenticalAsync(leftEntry, rightEntry, comparison, ct).ConfigureAwait(false);
                        if (identical)
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.SkipIdentical,
                                SizeBytes = rightEntry.Size,
                                LeftEntry = leftEntry,
                                RightEntry = rightEntry,
                                Reason = comparison == SyncComparisonMethod.Sha256Checksum ? "Identical (SHA-256)" : "Identical (Size & Date)",
                                IsSelected = false
                            });
                        }
                        else
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.CopyRightToLeft,
                                SizeBytes = rightEntry.Size,
                                LeftEntry = leftEntry,
                                RightEntry = rightEntry,
                                Reason = "Modified in source"
                            });
                        }
                    }
                    break;

                case SyncDirectionMode.TwoWayMerge:
                    if (leftEntry is not null && rightEntry is null)
                    {
                        planItems.Add(new SyncPlanItem
                        {
                            RelativePath = rel,
                            Action = SyncItemAction.CopyLeftToRight,
                            SizeBytes = leftEntry.Size,
                            LeftEntry = leftEntry,
                            Reason = "Only on Left -> Copy Right"
                        });
                    }
                    else if (rightEntry is not null && leftEntry is null)
                    {
                        planItems.Add(new SyncPlanItem
                        {
                            RelativePath = rel,
                            Action = SyncItemAction.CopyRightToLeft,
                            SizeBytes = rightEntry.Size,
                            RightEntry = rightEntry,
                            Reason = "Only on Right -> Copy Left"
                        });
                    }
                    else if (leftEntry is not null && rightEntry is not null)
                    {
                        bool identical = await AreIdenticalAsync(leftEntry, rightEntry, comparison, ct).ConfigureAwait(false);
                        if (identical)
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.SkipIdentical,
                                SizeBytes = leftEntry.Size,
                                LeftEntry = leftEntry,
                                RightEntry = rightEntry,
                                Reason = "Identical",
                                IsSelected = false
                            });
                        }
                        else if (leftEntry.ModifiedDate >= rightEntry.ModifiedDate)
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.CopyLeftToRight,
                                SizeBytes = leftEntry.Size,
                                LeftEntry = leftEntry,
                                RightEntry = rightEntry,
                                Reason = "Newer on Left"
                            });
                        }
                        else
                        {
                            planItems.Add(new SyncPlanItem
                            {
                                RelativePath = rel,
                                Action = SyncItemAction.CopyRightToLeft,
                                SizeBytes = rightEntry.Size,
                                LeftEntry = leftEntry,
                                RightEntry = rightEntry,
                                Reason = "Newer on Right"
                            });
                        }
                    }
                    break;
            }
        }

        return new SyncPlan(leftRoot, rightRoot, mode, comparison, effDelete, planItems);
    }

    public Task<SyncExecutionReport> ExecuteSyncAsync(
        SyncPlan plan,
        TransferControl control,
        bool verifySha256,
        Action<TransferProgressSnapshot> onProgress)
    {
        return ExecuteSyncAsync(
            plan,
            EndpointForLocation(plan.LeftRoot),
            EndpointForLocation(plan.RightRoot),
            control,
            verifySha256,
            onProgress);
    }

    public async Task<SyncExecutionReport> ExecuteSyncAsync(
        SyncPlan plan,
        StorageEndpoint leftEndpoint,
        StorageEndpoint rightEndpoint,
        TransferControl control,
        bool verifySha256,
        Action<TransferProgressSnapshot> onProgress)
    {
        var activeCopies = plan.Items
            .Where(i => i.IsSelected && i.Action is SyncItemAction.CopyLeftToRight or SyncItemAction.CopyRightToLeft)
            .ToList();
        var activeDeletes = plan.Items
            .Where(i => i.IsSelected && i.Action is SyncItemAction.DeleteFromLeft or SyncItemAction.DeleteFromRight)
            .ToList();
        var skipped = plan.SkipCount;

        long totalBytes = activeCopies.Sum(i => i.SizeBytes);
        int totalOps = activeCopies.Count + activeDeletes.Count;
        long bytesCompleted = 0;
        int opsCompleted = 0;
        int verifiedCount = 0;
        int copiedCount = 0;
        int deletedCount = 0;
        string? lastSha = null;
        var startedAt = DateTime.UtcNow;

        foreach (var item in activeCopies)
        {
            await control.WaitIfPausedAsync().ConfigureAwait(false);
            var isL2R = item.Action == SyncItemAction.CopyLeftToRight;
            var srcEntry = isL2R ? item.LeftEntry! : item.RightEntry!;
            var srcEndpoint = isL2R ? leftEndpoint : rightEndpoint;
            var dstEndpoint = isL2R ? rightEndpoint : leftEndpoint;
            var destRoot = isL2R ? plan.RightRoot : plan.LeftRoot;
            var srcParent = DeepSearchService.GetParentFolderLocation(srcEntry);

            var relParent = Path.GetDirectoryName(item.RelativePath)?.Replace('\\', '/');
            var targetFolder = string.IsNullOrEmpty(relParent) || relParent == "."
                ? destRoot
                : await EnsureRelativeSubfolderAsync(destRoot, relParent, control.Token).ConfigureAwait(false);

            long currentFileBytes = 0;
            int fileVerifiedThisRun = 0;
            await transferService.ExecuteAsync(
                [srcEntry],
                srcEndpoint,
                srcParent,
                dstEndpoint,
                targetFolder,
                TransferMode.Copy,
                ConflictPolicy.ReplaceExisting,
                control,
                snap =>
                {
                    currentFileBytes = snap.BytesTransferred;
                    fileVerifiedThisRun = Math.Max(fileVerifiedThisRun, snap.FilesVerified);
                    if (!string.IsNullOrEmpty(snap.LastVerifiedSha256)) lastSha = snap.LastVerifiedSha256;
                    var aggregateBytes = bytesCompleted + currentFileBytes;
                    var elapsed = Math.Max(0.05, (DateTime.UtcNow - startedAt).TotalSeconds);
                    var speed = aggregateBytes / elapsed;
                    double? eta = speed > 0 ? Math.Max(0, (totalBytes - aggregateBytes) / speed) : null;
                    onProgress(new TransferProgressSnapshot
                    {
                        TotalBytes = Math.Max(1, totalBytes),
                        BytesTransferred = aggregateBytes,
                        TotalFiles = Math.Max(1, totalOps),
                        FilesCompleted = opsCompleted,
                        FilesSkipped = skipped,
                        CurrentFileName = item.RelativePath,
                        SpeedBytesPerSecond = speed,
                        EstimatedSecondsRemaining = eta,
                        FilesVerified = verifiedCount + snap.FilesVerified,
                        LastVerifiedSha256 = lastSha
                    });
                    return Task.CompletedTask;
                },
                _ => Task.FromResult(new ConflictDecision(ConflictResolution.Replace, true)),
                verifySha256).ConfigureAwait(false);

            bytesCompleted += item.SizeBytes;
            opsCompleted++;
            copiedCount++;
            if (verifySha256)
            {
                verifiedCount += Math.Max(fileVerifiedThisRun, 1);
            }
        }

        foreach (var del in activeDeletes)
        {
            await control.WaitIfPausedAsync().ConfigureAwait(false);
            var targetEntry = del.Action == SyncItemAction.DeleteFromRight ? del.RightEntry : del.LeftEntry;
            if (targetEntry is not null)
            {
                var parentLoc = DeepSearchService.GetParentFolderLocation(targetEntry);
                await transferService.DeleteAsync([targetEntry], parentLoc, true, control.Token).ConfigureAwait(false);
                deletedCount++;
            }
            opsCompleted++;
            onProgress(new TransferProgressSnapshot
            {
                TotalBytes = Math.Max(1, totalBytes),
                BytesTransferred = bytesCompleted,
                TotalFiles = Math.Max(1, totalOps),
                FilesCompleted = opsCompleted,
                FilesSkipped = skipped,
                CurrentFileName = $"Deleted {del.RelativePath}",
                SpeedBytesPerSecond = 0,
                FilesVerified = verifiedCount,
                LastVerifiedSha256 = lastSha
            });
        }

        return new SyncExecutionReport(copiedCount, deletedCount, skipped, verifiedCount, bytesCompleted);
    }

    private static StorageEndpoint EndpointForLocation(RemoteLocation loc) => new()
    {
        Id = $"sync::{loc.Platform}::{loc.DeviceId}",
        Platform = loc.Platform,
        Name = loc.Platform.ToString(),
        Subtitle = loc.Path,
        DetailBadge = FormattingHelpers.PlatformBadge(loc.Platform),
        RootLocation = loc,
        WifiPeerId = loc.Platform == EndpointPlatform.WiFiLAN ? loc.DeviceId : null,
        WifiBaseUrl = loc.BaseUrl,
        WifiToken = loc.Token
    };

    private async Task<RemoteLocation> EnsureRelativeSubfolderAsync(RemoteLocation root, string relativeDir, CancellationToken ct)
    {
        var current = root;
        foreach (var segment in relativeDir.Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            current = await transferService.EnsureSubdirectoryAsync(current, segment, ct).ConfigureAwait(false);
        }
        return current;
    }

    private async Task<List<FlattenedEntry>> FlattenTreeAsync(RemoteLocation root, bool includeHidden, CancellationToken ct)
    {
        var list = new List<FlattenedEntry>();
        var stack = new Stack<(RemoteLocation Loc, string Prefix)>();
        stack.Push((root, string.Empty));

        while (stack.Count > 0)
        {
            ct.ThrowIfCancellationRequested();
            var (loc, prefix) = stack.Pop();
            var entries = await transferService.ListEntriesAsync(loc, includeHidden, SortField.Name, true, ct).ConfigureAwait(false);
            foreach (var entry in entries)
            {
                var rel = string.IsNullOrEmpty(prefix) ? entry.Name : $"{prefix}/{entry.Name}";
                if (entry.IsDirectory)
                {
                    stack.Push((entry.Location, rel));
                }
                else
                {
                    list.Add(new FlattenedEntry(rel, entry));
                }
            }
        }
        return list;
    }

    private async Task<bool> AreIdenticalAsync(
        BrowserEntry left,
        BrowserEntry right,
        SyncComparisonMethod method,
        CancellationToken ct)
    {
        if (left.Size != right.Size) return false;

        if (method == SyncComparisonMethod.Sha256Checksum)
        {
            var leftHash = await checksumService.ComputeSha256Async(transferService, left.Location, ct).ConfigureAwait(false);
            var rightHash = await checksumService.ComputeSha256Async(transferService, right.Location, ct).ConfigureAwait(false);
            return string.Equals(leftHash, rightHash, StringComparison.OrdinalIgnoreCase);
        }

        // Tolerance of 2 seconds covers FAT32 / MTP / HTTP epoch timestamp granularity
        var diff = Math.Abs((left.ModifiedDate.ToUniversalTime() - right.ModifiedDate.ToUniversalTime()).TotalSeconds);
        return diff <= 2.0;
    }
}
