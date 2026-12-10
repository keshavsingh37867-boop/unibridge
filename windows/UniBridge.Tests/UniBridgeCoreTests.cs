using System.Security.Cryptography;
using System.Text;
using UniBridge.Core.Models;
using UniBridge.Core.Services;
using Xunit;

namespace UniBridge.Tests;

public sealed class UniBridgeCoreTests : IDisposable
{
    private readonly string _rootDir;
    private readonly string _srcDir;
    private readonly string _dstDir;

    public UniBridgeCoreTests()
    {
        _rootDir = Path.Combine(Path.GetTempPath(), $"UniBridgeTests-{Guid.NewGuid():N}");
        _srcDir = Path.Combine(_rootDir, "src");
        _dstDir = Path.Combine(_rootDir, "dst");
        Directory.CreateDirectory(_srcDir);
        Directory.CreateDirectory(_dstDir);
    }

    public void Dispose()
    {
        try
        {
            if (Directory.Exists(_rootDir))
            {
                Directory.Delete(_rootDir, recursive: true);
            }
        }
        catch
        {
            // Best-effort cleanup
        }
    }

    private static string Sha256Hex(string path)
    {
        using var fs = File.OpenRead(path);
        return Convert.ToHexString(SHA256.HashData(fs));
    }

    private static byte[] MakeDeterministicBytes(int length, byte seed)
    {
        var data = new byte[length];
        for (int i = 0; i < length; i++)
        {
            data[i] = (byte)((i * 31 + seed) & 0xFF);
        }
        return data;
    }

    [Fact]
    public async Task ChunkedCopy_PreservesSha256IntegrityAndProgressMonotonicity()
    {
        var nested = Path.Combine(_srcDir, "bundle", "nested");
        Directory.CreateDirectory(nested);
        var fileA = Path.Combine(_srcDir, "bundle", "video.bin");
        var fileB = Path.Combine(nested, "note.txt");
        await File.WriteAllBytesAsync(fileA, MakeDeterministicBytes(1_500_000, 7));
        await File.WriteAllTextAsync(fileB, "Hello UniBridge Windows!", Encoding.UTF8);

        var engine = new LocalTransferEngine(chunkSize: 65_536);
        var control = new TransferControl();
        var observedBytes = new List<long>();

        var (completed, skipped) = await engine.ExecuteAsync(
            [Path.Combine(_srcDir, "bundle")],
            _dstDir,
            TransferMode.Copy,
            ConflictPolicy.AskEachTime,
            null,
            control,
            snap =>
            {
                observedBytes.Add(snap.BytesTransferred);
                return Task.CompletedTask;
            },
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false)));

        Assert.Equal(2, completed);
        Assert.Equal(0, skipped);
        Assert.Equal(Sha256Hex(fileA), Sha256Hex(Path.Combine(_dstDir, "bundle", "video.bin")));
        Assert.Equal(Sha256Hex(fileB), Sha256Hex(Path.Combine(_dstDir, "bundle", "nested", "note.txt")));

        for (int i = 1; i < observedBytes.Count; i++)
        {
            Assert.True(observedBytes[i] >= observedBytes[i - 1], "Progress should be monotonically non-decreasing.");
        }
    }

    [Fact]
    public async Task CrossVolumeChunkedMove_CopiesDeletesSourcesAndPreservesIntegrity()
    {
        var folder = Path.Combine(_srcDir, "move_me");
        Directory.CreateDirectory(folder);
        var file = Path.Combine(folder, "payload.dat");
        await File.WriteAllBytesAsync(file, MakeDeterministicBytes(400_000, 19));
        var expectedHash = Sha256Hex(file);

        var engine = new LocalTransferEngine(chunkSize: 65_536, allowSameVolumeMoveShortcut: false);
        var (completed, skipped) = await engine.ExecuteAsync(
            [folder],
            _dstDir,
            TransferMode.Move,
            ConflictPolicy.AskEachTime,
            null,
            new TransferControl(),
            _ => Task.CompletedTask,
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false)));

        Assert.Equal(1, completed);
        Assert.Equal(0, skipped);
        Assert.False(Directory.Exists(folder));
        Assert.Equal(expectedHash, Sha256Hex(Path.Combine(_dstDir, "move_me", "payload.dat")));
    }

    [Fact]
    public async Task MoveWithSkipConflict_PreservesExistingAndKeepsSourceIntact()
    {
        var srcFolder = Path.Combine(_srcDir, "sync");
        var dstFolder = Path.Combine(_dstDir, "sync");
        Directory.CreateDirectory(srcFolder);
        Directory.CreateDirectory(dstFolder);

        var srcFile = Path.Combine(srcFolder, "photo.jpg");
        var dstFile = Path.Combine(dstFolder, "photo.jpg");
        await File.WriteAllTextAsync(srcFile, "NEW_VERSION");
        await File.WriteAllTextAsync(dstFile, "OLD_VERSION");

        var engine = new LocalTransferEngine(allowSameVolumeMoveShortcut: false);
        var (completed, skipped) = await engine.ExecuteAsync(
            [srcFolder],
            _dstDir,
            TransferMode.Move,
            ConflictPolicy.SkipExisting,
            null,
            new TransferControl(),
            _ => Task.CompletedTask,
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false)));

        Assert.Equal(0, completed);
        Assert.Equal(1, skipped);
        Assert.Equal("OLD_VERSION", await File.ReadAllTextAsync(dstFile));
        Assert.True(File.Exists(srcFile), "Skipped source file must not be deleted during move.");
    }

    [Fact]
    public async Task ConflictKeepBothAndReplace_BehaveCorrectly()
    {
        var srcFile = Path.Combine(_srcDir, "doc.txt");
        var dstFile = Path.Combine(_dstDir, "doc.txt");
        await File.WriteAllTextAsync(srcFile, "UPDATED");
        await File.WriteAllTextAsync(dstFile, "ORIGINAL");

        var engine = new LocalTransferEngine();

        var (c1, s1) = await engine.ExecuteAsync(
            [srcFile],
            _dstDir,
            TransferMode.Copy,
            ConflictPolicy.KeepBoth,
            null,
            new TransferControl(),
            _ => Task.CompletedTask,
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false)));

        Assert.Equal(1, c1);
        Assert.Equal(0, s1);
        Assert.Equal("ORIGINAL", await File.ReadAllTextAsync(dstFile));
        Assert.Equal("UPDATED", await File.ReadAllTextAsync(Path.Combine(_dstDir, "doc (2).txt")));

        var (c2, _) = await engine.ExecuteAsync(
            [srcFile],
            _dstDir,
            TransferMode.Copy,
            ConflictPolicy.ReplaceExisting,
            null,
            new TransferControl(),
            _ => Task.CompletedTask,
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false)));

        Assert.Equal(1, c2);
        Assert.Equal("UPDATED", await File.ReadAllTextAsync(dstFile));
    }

    [Fact]
    public async Task SelfNestingCopy_ThrowsTransferException()
    {
        var parent = Path.Combine(_srcDir, "parent");
        var child = Path.Combine(parent, "child");
        Directory.CreateDirectory(child);
        await File.WriteAllTextAsync(Path.Combine(parent, "item.txt"), "abc");

        var engine = new LocalTransferEngine();
        await Assert.ThrowsAsync<TransferException>(() =>
            engine.ExecuteAsync(
                [parent],
                child,
                TransferMode.Copy,
                ConflictPolicy.AskEachTime,
                null,
                new TransferControl(),
                _ => Task.CompletedTask,
                _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false))));
    }

    [Fact]
    public async Task CancelMidTransfer_ThrowsOperationCanceledAndRemovesStagingPartFiles()
    {
        var bigFile = Path.Combine(_srcDir, "large.bin");
        await File.WriteAllBytesAsync(bigFile, MakeDeterministicBytes(2_500_000, 42));

        var engine = new LocalTransferEngine(chunkSize: 65_536, progressIntervalMs: 0);
        var control = new TransferControl();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            engine.ExecuteAsync(
                [bigFile],
                _dstDir,
                TransferMode.Copy,
                ConflictPolicy.ReplaceExisting,
                null,
                control,
                snap =>
                {
                    if (snap.BytesTransferred >= 131_072)
                    {
                        control.Cancel();
                    }
                    return Task.CompletedTask;
                },
                _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false))));

        Assert.False(File.Exists(Path.Combine(_dstDir, "large.bin")));
        Assert.Empty(Directory.GetFiles(_dstDir, "*.part"));
    }

    [Fact]
    public async Task PauseAndResume_CompletesTransfer()
    {
        var file = Path.Combine(_srcDir, "pausable.bin");
        await File.WriteAllBytesAsync(file, MakeDeterministicBytes(500_000, 5));

        var engine = new LocalTransferEngine(chunkSize: 65_536, progressIntervalMs: 0);
        var control = new TransferControl();
        bool pausedOnce = false;

        var task = engine.ExecuteAsync(
            [file],
            _dstDir,
            TransferMode.Copy,
            ConflictPolicy.ReplaceExisting,
            null,
            control,
            snap =>
            {
                if (!pausedOnce && snap.BytesTransferred >= 65_536)
                {
                    pausedOnce = true;
                    control.Pause();
                    _ = Task.Run(async () =>
                    {
                        await Task.Delay(120);
                        control.Resume();
                    });
                }
                return Task.CompletedTask;
            },
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false)));

        var (completed, _) = await task;
        Assert.True(pausedOnce);
        Assert.Equal(1, completed);
        Assert.Equal(Sha256Hex(file), Sha256Hex(Path.Combine(_dstDir, "pausable.bin")));
    }

    [Fact]
    public void FileBrowserService_ListsFiltersCreatesRenamesAndGeneratesUniquePaths()
    {
        File.WriteAllText(Path.Combine(_srcDir, "alpha.txt"), "a");
        File.WriteAllText(Path.Combine(_srcDir, ".hidden_dot"), "h");
        var created = FileBrowserService.CreateFolder(_srcDir, "Projects");
        Assert.True(Directory.Exists(created));

        var withoutHidden = FileBrowserService.ListContents(_srcDir, EndpointPlatform.WindowsPC, showHidden: false, SortField.Name, ascending: true);
        Assert.Equal(2, withoutHidden.Count);
        Assert.Equal("Projects", withoutHidden[0].Name);
        Assert.True(withoutHidden[0].IsDirectory);
        Assert.Equal("alpha.txt", withoutHidden[1].Name);

        var withHidden = FileBrowserService.ListContents(_srcDir, EndpointPlatform.WindowsPC, showHidden: true, SortField.Name, ascending: true);
        Assert.Equal(3, withHidden.Count);

        var renamed = FileBrowserService.RenameItem(Path.Combine(_srcDir, "alpha.txt"), "beta.txt");
        Assert.True(File.Exists(renamed));
        Assert.False(File.Exists(Path.Combine(_srcDir, "alpha.txt")));

        var unique = FileBrowserService.UniqueDestinationPath(renamed, isDirectory: false);
        Assert.Equal(Path.Combine(_srcDir, "beta (2).txt"), unique);

        Assert.True(FileBrowserService.IsValidFileName("normal_file.pdf"));
        Assert.False(FileBrowserService.IsValidFileName("   "));
        Assert.False(FileBrowserService.IsValidFileName("bad|name.txt"));
    }

    [Fact]
    public void AndroidAdbHelpers_QuoteAndParseCorrectly()
    {
        Assert.Equal("'it'\"'\"'s here'", AndroidADBService.ShellQuote("it's here"));

        const string dfSample = """
            Filesystem     1K-blocks     Used Available Use% Mounted on
            /dev/fuse      115248128 48120000  67128128  42% /storage/emulated
            """;
        var (total, avail) = AndroidADBService.ParseDfOutput(dfSample);
        Assert.Equal(115248128L * 1024L, total);
        Assert.Equal(67128128L * 1024L, avail);

        const string lsSample = """
            D|0|1730000100|DCIM
            F|4096|1730000200|readme.txt
            F|128|1730000300|.nomedia
            """;
        var visible = AndroidADBService.ParseDirectoryListing("SER123", "/sdcard", lsSample, showHidden: false, SortField.Name, ascending: true);
        Assert.Equal(2, visible.Count);
        Assert.Equal("DCIM", visible[0].Name);
        Assert.True(visible[0].IsDirectory);
        Assert.Equal("/sdcard/DCIM", visible[0].Location.Path);
        Assert.Equal("readme.txt", visible[1].Name);
        Assert.Equal(4096, visible[1].Size);

        var all = AndroidADBService.ParseDirectoryListing("SER123", "/sdcard", lsSample, showHidden: true, SortField.Name, ascending: true);
        Assert.Equal(3, all.Count);

        Assert.Throws<DirectoryNotFoundException>(() =>
            AndroidADBService.ParseDirectoryListing("SER123", "/sdcard/missing", "__ERR__No such folder", false, SortField.Name, true));
    }

    [Fact]
    public async Task UnifiedTransferService_LocalRoundTripAndListEntries()
    {
        var file = Path.Combine(_srcDir, "report.csv");
        await File.WriteAllTextAsync(file, "id,name\n1,UniBridge\n");

        var service = new UnifiedTransferService(new WindowsMTPService(), new AndroidADBService(), new WindowsIOSService());
        var pcEndpoint = StorageEndpoint.WindowsHome();
        var srcParent = RemoteLocation.Local(EndpointPlatform.WindowsPC, _srcDir);
        var dstDir = RemoteLocation.Local(EndpointPlatform.WindowsPC, _dstDir);

        var listed = await service.ListEntriesAsync(srcParent, false, SortField.Name, true);
        Assert.Single(listed);

        var (completed, skipped) = await service.ExecuteAsync(
            listed,
            pcEndpoint,
            srcParent,
            pcEndpoint,
            dstDir,
            TransferMode.Copy,
            ConflictPolicy.ReplaceExisting,
            new TransferControl(),
            _ => Task.CompletedTask,
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.CancelAll, false)));

        Assert.Equal(1, completed);
        Assert.Equal(0, skipped);
        Assert.True(File.Exists(Path.Combine(_dstDir, "report.csv")));
    }

    [Fact]
    public void FormattingHelpersAndDriveModel_FormatExpectedStrings()
    {
        Assert.Equal("512 B", FormattingHelpers.FormatByteCount(512));
        Assert.Equal("1 MB", FormattingHelpers.FormatByteCount(1_048_576));
        Assert.Equal("--", FormattingHelpers.FormatSpeed(0));
        Assert.Equal("10 KB/s", FormattingHelpers.FormatSpeed(10_240));
        Assert.Equal("1:05", FormattingHelpers.FormatDuration(65));
        Assert.Equal("1:01:05", FormattingHelpers.FormatDuration(3665));

        var fatDrive = new DriveInfoModel
        {
            Id = "E:",
            Name = "PENDRIVE (E:)",
            RootPath = @"E:\",
            FileSystemName = "FAT32",
            TotalBytes = 16_000_000_000,
            AvailableBytes = 8_000_000_000
        };
        Assert.True(fatDrive.IsFAT32);
        var endpoint = StorageEndpoint.FromDrive(fatDrive);
        Assert.Equal("FAT32: 4 GB max per file", endpoint.StatusMessage);
    }

    [Fact]
    public async Task PreviewCacheService_ResolvesLocalDirectlyAndTracksCachedRemoteEntries()
    {
        var sample = Path.Combine(_srcDir, "clip.txt");
        await File.WriteAllTextAsync(sample, "preview payload");

        var cacheDir = Path.Combine(_rootDir, "preview_cache");
        var unified = new UnifiedTransferService(new WindowsMTPService(), new AndroidADBService(), new WindowsIOSService());
        var cache = new PreviewCacheService(unified, cacheDir);

        var localEntry = new BrowserEntry
        {
            Id = sample,
            Name = "clip.txt",
            IsDirectory = false,
            Size = 15,
            ModifiedDate = DateTime.UtcNow,
            Location = RemoteLocation.Local(EndpointPlatform.WindowsPC, sample)
        };
        var resolvedLocal = await cache.ResolvePreviewPathAsync(localEntry);
        Assert.Equal(sample, resolvedLocal);

        var remoteEntry = new BrowserEntry
        {
            Id = "adb::SER1::/sdcard/DCIM/shot.jpg",
            Name = "shot.jpg",
            IsDirectory = false,
            Size = 4,
            ModifiedDate = new DateTime(2025, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            Location = new RemoteLocation
            {
                Platform = EndpointPlatform.AndroidADB,
                DeviceId = "SER1",
                Path = "/sdcard/DCIM/shot.jpg"
            }
        };

        var cachedPath = cache.GetCacheFilePath(remoteEntry);
        Assert.EndsWith("shot.jpg", cachedPath);
        Assert.Null(cache.GetExistingReadablePath(remoteEntry));

        Directory.CreateDirectory(Path.GetDirectoryName(cachedPath)!);
        await File.WriteAllTextAsync(cachedPath, "1234");
        Assert.Equal(cachedPath, cache.GetExistingReadablePath(remoteEntry));

        await File.WriteAllTextAsync(cachedPath, "1234567");
        Assert.Null(cache.GetExistingReadablePath(remoteEntry));

        cache.ClearCache();
        Assert.False(Directory.Exists(cacheDir));
    }

    [Fact]
    public async Task Sha256Verification_ComputesHashAndDetectsCorruption()
    {
        var fileA = Path.Combine(_srcDir, "payload.bin");
        var payload = new byte[512 * 1024 + 73];
        Random.Shared.NextBytes(payload);
        await File.WriteAllBytesAsync(fileA, payload);

        var hash = await ChecksumService.Sha256HexAsync(fileA);
        Assert.Equal(64, hash.Length);
        Assert.True(await ChecksumService.VerifyLocalFileAsync(fileA, hash));
        Assert.False(await ChecksumService.VerifyLocalFileAsync(fileA, new string('0', 64)));

        var engine = new LocalTransferEngine(chunkSize: 64 * 1024, progressIntervalMs: 0);
        TransferProgressSnapshot? lastSnap = null;
        var (completed, skipped) = await engine.ExecuteAsync(
            [fileA],
            _dstDir,
            TransferMode.Copy,
            ConflictPolicy.ReplaceExisting,
            destinationFileSystemHint: null,
            new TransferControl(),
            snap => { lastSnap = snap; return Task.CompletedTask; },
            _ => Task.FromResult(new ConflictDecision(ConflictResolution.Replace, false)),
            verifySha256: true);

        Assert.Equal(1, completed);
        Assert.Equal(0, skipped);
        Assert.NotNull(lastSnap);
        Assert.Equal(1, lastSnap!.FilesVerified);
        Assert.Equal(hash, lastSnap.LastVerifiedSha256);
    }

    [Fact]
    public void QRCodeAndPairingHelper_EncodesPngAndParsesPairingLinks()
    {
        var link = LANPairingHelper.BuildPairingUrl("http://192.168.1.42:47592/", "739104");
        Assert.Equal("http://192.168.1.42:47592/?token=739104", link);

        Assert.True(LANPairingHelper.TryParsePairingInput(link, null, out var parsedUrl, out var parsedToken));
        Assert.Equal("http://192.168.1.42:47592", parsedUrl);
        Assert.Equal("739104", parsedToken);

        Assert.True(LANPairingHelper.TryParsePairingInput("unibridge://pair?host=10.0.0.5&port=47592&token=998877", null, out parsedUrl, out parsedToken));
        Assert.Equal("http://10.0.0.5:47592", parsedUrl);
        Assert.Equal("998877", parsedToken);

        var pngBytes = QRCodeHelper.TryGeneratePngBytes(link, pixelsPerModule: 6);
        Assert.NotNull(pngBytes);
        Assert.True(pngBytes!.Length > 100);
        // PNG header: 89 50 4E 47 0D 0A 1A 0A
        Assert.Equal((byte)0x89, pngBytes[0]);
        Assert.Equal((byte)'P', pngBytes[1]);
        Assert.Equal((byte)'N', pngBytes[2]);
        Assert.Equal((byte)'G', pngBytes[3]);
    }

    [Fact]
    public async Task WiFiLANServerAndClient_AuthTransferThumbDeepSearchAndSecurity()
    {
        var shareDir = Path.Combine(_rootDir, "wifi-share");
        var subDir = Path.Combine(shareDir, "Album", "Nested");
        Directory.CreateDirectory(subDir);

        var notePath = Path.Combine(subDir, "trip-notes.txt");
        await File.WriteAllTextAsync(notePath, "UniBridge v3.0 Wi-Fi/LAN test note", Encoding.UTF8);

        var imgPath = Path.Combine(shareDir, "preview.png");
        using (var bmp = new System.Drawing.Bitmap(120, 80))
        using (var g = System.Drawing.Graphics.FromImage(bmp))
        {
            g.Clear(System.Drawing.Color.CornflowerBlue);
            bmp.Save(imgPath, System.Drawing.Imaging.ImageFormat.Png);
        }

        using var server = new WiFiLANServer();
        server.Start(shareDir, preferredPort: 0, customToken: "445566");
        Assert.True(server.IsRunning);
        Assert.True(server.Port > 0);

        Assert.Throws<UnauthorizedAccessException>(() => server.ResolveSafePath("../outside.txt"));

        var baseUrl = $"http://127.0.0.1:{server.Port}";
        using var client = new WiFiLANClient();

        // Wrong token must fail
        await Assert.ThrowsAsync<IOException>(() => client.FetchInfoAsync(baseUrl, "000000"));

        var info = await client.FetchInfoAsync(baseUrl, "445566");
        Assert.Equal(server.PeerId, info.PeerId);

        var rootEntries = await client.ListDirectoryAsync(baseUrl, "445566", server.PeerId, "/", false, SortField.Name, true);
        Assert.Contains(rootEntries, e => e.Name == "Album" && e.IsDirectory);
        Assert.Contains(rootEntries, e => e.Name == "preview.png" && !e.IsDirectory);

        // Live remote thumbnail over HTTP
        var thumbJpeg = await client.FetchThumbnailAsync(baseUrl, "445566", "/preview.png", 96);
        Assert.NotNull(thumbJpeg);
        Assert.True(thumbJpeg!.Length > 100);
        Assert.Equal((byte)0xFF, thumbJpeg[0]);
        Assert.Equal((byte)0xD8, thumbJpeg[1]);

        // Deep search over HTTP
        var deepMatches = await client.DeepSearchAsync(baseUrl, "445566", server.PeerId, "/", "trip", false);
        Assert.Single(deepMatches);
        Assert.Equal("trip-notes.txt", deepMatches[0].Name);
        Assert.Equal("Album/Nested", deepMatches[0].RelativeSearchPath);

        // Upload with SHA-256 verification + reject bad checksum
        var uploadSrc = Path.Combine(_srcDir, "upload.dat");
        var uploadData = Encoding.UTF8.GetBytes("SHA-256 Verified Upload Payload over Wi-Fi");
        await File.WriteAllBytesAsync(uploadSrc, uploadData);
        var uploadSha = await ChecksumService.Sha256HexAsync(uploadSrc);

        await Assert.ThrowsAsync<IOException>(() =>
            client.UploadFileAsync(baseUrl, "445566", uploadSrc, "/bad-upload.dat", uploadData.Length, new TransferControl(), _ => { }, new string('f', 64)));

        var upResp = await client.UploadFileAsync(baseUrl, "445566", uploadSrc, "/verified-upload.dat", uploadData.Length, new TransferControl(), _ => { }, uploadSha);
        Assert.True(upResp.Ok);
        Assert.True(upResp.Verified);
        Assert.Equal(uploadSha, upResp.Sha256);

        var remoteSha = await client.FetchRemoteSha256Async(baseUrl, "445566", "/verified-upload.dat");
        Assert.Equal(uploadSha, remoteSha);

        var dlDest = Path.Combine(_dstDir, "downloaded.dat");
        var dlRes = await client.DownloadFileAsync(baseUrl, "445566", "/verified-upload.dat", dlDest, new TransferControl(), _ => { }, computeSha256: true);
        Assert.Equal(uploadSha, dlRes.Sha256Hex);
        Assert.Equal(uploadData, await File.ReadAllBytesAsync(dlDest));

        server.Stop();
    }

    [Fact]
    public async Task FolderSyncService_IncrementalMirrorAndTwoWayMerge()
    {
        var leftRoot = Path.Combine(_rootDir, "sync-left");
        var rightRoot = Path.Combine(_rootDir, "sync-right");
        Directory.CreateDirectory(Path.Combine(leftRoot, "Docs"));
        Directory.CreateDirectory(Path.Combine(rightRoot, "Docs"));

        var sameL = Path.Combine(leftRoot, "Docs", "same.txt");
        var sameR = Path.Combine(rightRoot, "Docs", "same.txt");
        await File.WriteAllTextAsync(sameL, "identical-content");
        await File.WriteAllTextAsync(sameR, "identical-content");
        var fixedTime = new DateTime(2025, 6, 1, 12, 0, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(sameL, fixedTime);
        File.SetLastWriteTimeUtc(sameR, fixedTime);

        var onlyLeft = Path.Combine(leftRoot, "new-file.txt");
        await File.WriteAllTextAsync(onlyLeft, "fresh-from-left");

        var extraRight = Path.Combine(rightRoot, "obsolete.txt");
        await File.WriteAllTextAsync(extraRight, "delete-me");

        var unified = new UnifiedTransferService(new WindowsMTPService(), new AndroidADBService(), new WindowsIOSService());
        var sync = new FolderSyncService(unified, new ChecksumService());

        var planInc = await sync.AnalyzeSyncAsync(
            RemoteLocation.Local(EndpointPlatform.WindowsPC, leftRoot),
            RemoteLocation.Local(EndpointPlatform.WindowsPC, rightRoot),
            SyncDirectionMode.LeftToRightIncremental,
            SyncComparisonMethod.Sha256Checksum,
            includeHidden: false,
            deleteExtra: false);

        Assert.Equal(1, planInc.CopyCount);
        Assert.Equal(1, planInc.SkipCount);
        Assert.Equal(0, planInc.DeleteCount);

        var reportInc = await sync.ExecuteSyncAsync(planInc, new TransferControl(), verifySha256: true, _ => { });
        Assert.Equal(1, reportInc.CopiedCount);
        Assert.Equal(1, reportInc.SkippedCount);
        Assert.True(File.Exists(Path.Combine(rightRoot, "new-file.txt")));
        Assert.True(File.Exists(extraRight));

        // Now test Mirror Delete
        var planMirror = await sync.AnalyzeSyncAsync(
            RemoteLocation.Local(EndpointPlatform.WindowsPC, leftRoot),
            RemoteLocation.Local(EndpointPlatform.WindowsPC, rightRoot),
            SyncDirectionMode.LeftToRightMirror,
            SyncComparisonMethod.SizeAndModifiedDate,
            includeHidden: false,
            deleteExtra: true);

        Assert.Equal(1, planMirror.DeleteCount);
        var reportMirror = await sync.ExecuteSyncAsync(planMirror, new TransferControl(), verifySha256: false, _ => { });
        Assert.Equal(1, reportMirror.DeletedCount);
        Assert.False(File.Exists(extraRight));
    }

    [Fact]
    public async Task DeepSearchService_FindsNestedHiddenFilteredAndParsesAdb()
    {
        var searchRoot = Path.Combine(_rootDir, "search-tree");
        Directory.CreateDirectory(Path.Combine(searchRoot, "Alpha", "Beta"));
        Directory.CreateDirectory(Path.Combine(searchRoot, ".hidden-dir"));

        var matchFile = Path.Combine(searchRoot, "Alpha", "Beta", "vacation-photo.jpg");
        var hiddenFile = Path.Combine(searchRoot, ".hidden-dir", "vacation-secret.txt");
        await File.WriteAllTextAsync(matchFile, "img");
        await File.WriteAllTextAsync(hiddenFile, "sec");

        var unified = new UnifiedTransferService(new WindowsMTPService(), new AndroidADBService(), new WindowsIOSService());
        var deep = new DeepSearchService();

        var visOnly = await deep.SearchAsync(
            RemoteLocation.Local(EndpointPlatform.WindowsPC, searchRoot),
            "vacation",
            includeHidden: false,
            unified);
        Assert.Single(visOnly);
        Assert.Equal("vacation-photo.jpg", visOnly[0].Name);
        Assert.Equal("Alpha/Beta", visOnly[0].RelativeSearchPath);

        var parentLoc = DeepSearchService.GetParentFolderLocation(visOnly[0]);
        Assert.Equal(Path.GetFullPath(Path.Combine(searchRoot, "Alpha", "Beta")), Path.GetFullPath(parentLoc.Path));

        var withHidden = await deep.SearchAsync(
            RemoteLocation.Local(EndpointPlatform.WindowsPC, searchRoot),
            "vacation",
            includeHidden: true,
            unified);
        Assert.Equal(2, withHidden.Count);

        const string adbRaw = "F\t2048\t/sdcard/DCIM/Camera/IMG_001.jpg\nD\t0\t/sdcard/DCIM/Restored\nF\t12\t/sdcard/.trash/IMG_001_hidden.jpg\n";
        var adbParsed = AndroidADBService.ParseDeepSearchOutput(adbRaw, "SER1", "/sdcard", showHidden: false);
        Assert.Equal(2, adbParsed.Count);
        Assert.Equal("DCIM/Camera", adbParsed[0].RelativeSearchPath);
    }
}
