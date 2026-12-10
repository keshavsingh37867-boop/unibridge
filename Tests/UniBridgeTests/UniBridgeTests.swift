import AppKit
import CryptoKit
import Foundation
import PDFKit
import UniBridgeCore
import Testing

@Suite("UniBridgeCore Tests")
struct UniBridgeTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UniBridgeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    @Test("Chunked binary copy preserves exact bytes and reports progress")
    func chunkedCopyIntegrityAndProgress() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let macDir = root.appendingPathComponent("mac", isDirectory: true)
        let driveDir = root.appendingPathComponent("pendrive", isDirectory: true)
        try FileManager.default.createDirectory(at: macDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveDir, withIntermediateDirectories: true)

        // ~320 KB deterministic binary payload across multiple 64 KB chunks
        let payload = Data((0..<(320 * 1024)).map { UInt8($0 & 0xFF) })
        let sourceFile = macDir.appendingPathComponent("video_clip.bin")
        try payload.write(to: sourceFile)

        let engine = TransferEngine(chunkSize: 65_536)
        let control = TransferControl()
        actor Recorder {
            var snapshots: [TransferProgressSnapshot] = []
            func append(_ s: TransferProgressSnapshot) { snapshots.append(s) }
            func all() -> [TransferProgressSnapshot] { snapshots }
        }
        let recorder = Recorder()

        let result = try await engine.execute(
            sources: [sourceFile],
            destinationDirectory: driveDir,
            mode: .copy,
            conflictPolicy: .ask,
            control: control,
            onProgress: { snapshot in
                await recorder.append(snapshot)
            },
            onConflict: { _ in (.skip, false) }
        )

        #expect(result.filesCompleted == 1)
        #expect(result.filesSkipped == 0)

        let destFile = driveDir.appendingPathComponent("video_clip.bin")
        #expect(FileManager.default.fileExists(atPath: destFile.path))
        #expect(try sha256(of: sourceFile) == sha256(of: destFile))

        let snapshots = await recorder.all()
        #expect(!snapshots.isEmpty)
        #expect(snapshots.last?.bytesTransferred == Int64(payload.count))
    }

    @Test("Recursive folder move copies nested structure and cleans source after completion")
    func recursiveFolderMove() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let macDir = root.appendingPathComponent("mac", isDirectory: true)
        let driveDir = root.appendingPathComponent("pendrive", isDirectory: true)
        let album = macDir.appendingPathComponent("TripPhotos", isDirectory: true)
        let nested = album.appendingPathComponent("Day1/RAW", isDirectory: true)
        let emptyDir = album.appendingPathComponent("EmptySubfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: driveDir, withIntermediateDirectories: true)

        let fileA = album.appendingPathComponent("notes.txt")
        let fileB = nested.appendingPathComponent("img001.raw")
        try Data("Hello pendrive".utf8).write(to: fileA)
        try Data(repeating: 0xAB, count: 4096).write(to: fileB)

        let engine = TransferEngine(chunkSize: 65_536)
        let result = try await engine.execute(
            sources: [album],
            destinationDirectory: driveDir,
            mode: .move,
            conflictPolicy: .replace,
            control: TransferControl(),
            onProgress: { _ in },
            onConflict: { _ in (.replace, false) }
        )

        #expect(result.filesCompleted == 2)
        #expect(FileManager.default.fileExists(atPath: driveDir.appendingPathComponent("TripPhotos/notes.txt").path))
        #expect(FileManager.default.fileExists(atPath: driveDir.appendingPathComponent("TripPhotos/Day1/RAW/img001.raw").path))
        #expect(FileManager.default.fileExists(atPath: driveDir.appendingPathComponent("TripPhotos/EmptySubfolder").path))
        // Source files and empty moved directories should be cleaned up.
        #expect(!FileManager.default.fileExists(atPath: fileA.path))
        #expect(!FileManager.default.fileExists(atPath: fileB.path))
        #expect(!FileManager.default.fileExists(atPath: album.path))
    }

    @Test("Conflict policies: skip, replace, keepBoth, and apply-to-all")
    func conflictPolicies() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let dstDir = root.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let srcFile = srcDir.appendingPathComponent("report.txt")
        let existingDst = dstDir.appendingPathComponent("report.txt")
        try Data("NEW_CONTENT".utf8).write(to: srcFile)
        try Data("OLD_CONTENT".utf8).write(to: existingDst)

        let engine = TransferEngine()

        // 1. Skip preserves existing file
        let skipRes = try await engine.execute(
            sources: [srcFile],
            destinationDirectory: dstDir,
            mode: .copy,
            conflictPolicy: .skip,
            control: TransferControl(),
            onProgress: { _ in },
            onConflict: { _ in Issue.record("Should not prompt when policy is .skip"); return (.cancelAll, false) }
        )
        #expect(skipRes.filesSkipped == 1)
        #expect(try String(contentsOf: existingDst, encoding: .utf8) == "OLD_CONTENT")

        // 2. Keep Both creates `report (2).txt`
        let keepRes = try await engine.execute(
            sources: [srcFile],
            destinationDirectory: dstDir,
            mode: .copy,
            conflictPolicy: .keepBoth,
            control: TransferControl(),
            onProgress: { _ in },
            onConflict: { _ in (.skip, false) }
        )
        #expect(keepRes.filesCompleted == 1)
        let renamedCopy = dstDir.appendingPathComponent("report (2).txt")
        #expect(FileManager.default.fileExists(atPath: renamedCopy.path))
        #expect(try String(contentsOf: renamedCopy, encoding: .utf8) == "NEW_CONTENT")
        #expect(try String(contentsOf: existingDst, encoding: .utf8) == "OLD_CONTENT")

        // 3. Replace overwrites existing file
        let replaceRes = try await engine.execute(
            sources: [srcFile],
            destinationDirectory: dstDir,
            mode: .copy,
            conflictPolicy: .replace,
            control: TransferControl(),
            onProgress: { _ in },
            onConflict: { _ in (.skip, false) }
        )
        #expect(replaceRes.filesCompleted == 1)
        #expect(try String(contentsOf: existingDst, encoding: .utf8) == "NEW_CONTENT")
    }

    @Test("Move does not delete source file when destination skips conflict")
    func moveWithSkipPreservesSource() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let dstDir = root.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let srcFile = srcDir.appendingPathComponent("important.pdf")
        let dstFile = dstDir.appendingPathComponent("important.pdf")
        try Data("SRC".utf8).write(to: srcFile)
        try Data("EXISTING".utf8).write(to: dstFile)

        let engine = TransferEngine()
        let outcome = try await engine.execute(
            sources: [srcFile],
            destinationDirectory: dstDir,
            mode: .move,
            conflictPolicy: .skip,
            control: TransferControl(),
            onProgress: { _ in },
            onConflict: { _ in (.skip, false) }
        )

        #expect(outcome.filesSkipped == 1)
        #expect(FileManager.default.fileExists(atPath: srcFile.path))
        #expect(try String(contentsOf: dstFile, encoding: .utf8) == "EXISTING")
    }

    @Test("Cancel stops transfer, leaves no temp files, and preserves source on move")
    func cancelCleansUpAndPreservesSource() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let dstDir = root.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x5A, count: 512 * 1024)
        let srcFile = srcDir.appendingPathComponent("large.dat")
        try payload.write(to: srcFile)

        let control = TransferControl()
        let engine = TransferEngine(chunkSize: 65_536, allowSameVolumeMoveShortcut: false)

        await #expect(throws: TransferError.self) {
            _ = try await engine.execute(
                sources: [srcFile],
                destinationDirectory: dstDir,
                mode: .move,
                conflictPolicy: .replace,
                control: control,
                onProgress: { snapshot in
                    if snapshot.bytesTransferred > 0 {
                        control.cancel()
                    }
                },
                onConflict: { _ in (.replace, false) }
            )
        }

        // No destination file or leftover .part files
        let dstContents = try FileManager.default.contentsOfDirectory(atPath: dstDir.path)
        #expect(dstContents.isEmpty)
        // Source remains intact
        #expect(FileManager.default.fileExists(atPath: srcFile.path))
    }

    @Test("Pause and resume gate completes transfer cleanly")
    func pauseAndResume() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let dstDir = root.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let srcFile = srcDir.appendingPathComponent("stream.bin")
        try Data(repeating: 0x7E, count: 256 * 1024).write(to: srcFile)

        let control = TransferControl()
        control.pause()

        let engine = TransferEngine(chunkSize: 65_536)
        let task = Task {
            try await engine.execute(
                sources: [srcFile],
                destinationDirectory: dstDir,
                mode: .copy,
                conflictPolicy: .replace,
                control: control,
                onProgress: { _ in },
                onConflict: { _ in (.replace, false) }
            )
        }

        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("stream.bin").path))

        control.resume()
        let outcome = try await task.value
        #expect(outcome.filesCompleted == 1)
        #expect(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("stream.bin").path))
    }

    @Test("Self-nesting folder guard prevents recursive infinite copy")
    func preventsCopyingFolderIntoItself() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        let nested = folder.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let engine = TransferEngine()
        await #expect(throws: TransferError.self) {
            _ = try await engine.execute(
                sources: [folder],
                destinationDirectory: nested,
                mode: .copy,
                conflictPolicy: .ask,
                control: TransferControl(),
                onProgress: { _ in },
                onConflict: { _ in (.skip, false) }
            )
        }
    }

    @Test("FileBrowserService lists, sorts, hides dotfiles, creates folders, and renames")
    func fileBrowserOperations() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("a".utf8).write(to: root.appendingPathComponent("zeta.txt"))
        try Data("abcd".utf8).write(to: root.appendingPathComponent("alpha.txt"))
        try Data("hidden".utf8).write(to: root.appendingPathComponent(".DS_Store"))
        _ = try FileBrowserService.createFolder(named: "Photos", in: root)

        let visibleOnly = try FileBrowserService.listContents(of: root, showHidden: false, sortBy: .name, ascending: true)
        #expect(visibleOnly.map(\.name) == ["Photos", "alpha.txt", "zeta.txt"])

        let withHidden = try FileBrowserService.listContents(of: root, showHidden: true, sortBy: .name, ascending: true)
        #expect(withHidden.contains { $0.name == ".DS_Store" })

        let renamed = try FileBrowserService.renameItem(
            at: root.appendingPathComponent("zeta.txt"),
            to: "beta.txt"
        )
        #expect(renamed.lastPathComponent == "beta.txt")
        #expect(FileManager.default.fileExists(atPath: renamed.path))
    }

    @Test("DriveInfo flags FAT32, NTFS read-only, and capacity usage accurately")
    func driveInfoClassificationAndCapacity() {
        let fat32Drive = DriveInfo(
            id: "disk4s1",
            name: "SANDISK OTG",
            volumeURL: URL(fileURLWithPath: "/Volumes/SANDISK OTG"),
            busProtocol: "USB",
            connectionKind: .usbOTG,
            fileSystemName: "MS-DOS (FAT32)",
            totalBytes: 32_000_000_000,
            availableBytes: 8_000_000_000,
            isReadOnly: false
        )
        #expect(fat32Drive.isFAT32)
        #expect(!fat32Drive.isNTFSReadOnly)
        #expect(fat32Drive.usedBytes == 24_000_000_000)
        #expect(abs(fat32Drive.usageFraction - 0.75) < 0.001)

        let ntfsDrive = DriveInfo(
            id: "disk5s1",
            name: "WIN_DRIVE",
            volumeURL: URL(fileURLWithPath: "/Volumes/WIN_DRIVE"),
            busProtocol: "USB",
            connectionKind: .usbOTG,
            fileSystemName: "NTFS",
            totalBytes: 64_000_000_000,
            availableBytes: 16_000_000_000,
            isReadOnly: true
        )
        #expect(ntfsDrive.isNTFSReadOnly)
        #expect(!ntfsDrive.isFAT32)
    }

    @Test("DriveMonitor refreshes and manages custom folder targets without crashing")
    @MainActor
    func driveMonitorCustomTargetLifecycle() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let monitor = DriveMonitor()
        monitor.refreshDrives()
        let initialCount = monitor.drives.count

        monitor.addCustomFolderTarget(root)
        #expect(monitor.drives.count == initialCount + 1)
        let custom = try #require(monitor.drives.first { $0.isCustomFolder && $0.volumeURL == root })
        #expect(custom.connectionKind == .customFolder)

        monitor.removeCustomFolderTarget(custom)
        #expect(monitor.drives.count == initialCount)
    }

    @Test("FAT32 4 GB limit blocks oversized file before starting transfer")
    func fat32FourGigabyteGuard() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let dstDir = root.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        // Create a sparse 4 GiB + 1 byte file so the test takes milliseconds and uses almost zero disk blocks.
        let oversized = srcDir.appendingPathComponent("huge_backup.iso")
        FileManager.default.createFile(atPath: oversized.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: 4_294_967_296)
        try handle.close()

        let engine = TransferEngine()
        await #expect(throws: TransferError.self) {
            _ = try await engine.execute(
                sources: [oversized],
                destinationDirectory: dstDir,
                mode: .copy,
                conflictPolicy: .replace,
                destinationFileSystemHint: "MS-DOS (FAT32)",
                control: TransferControl(),
                onProgress: { _ in },
                onConflict: { _ in (.replace, false) }
            )
        }
    }

    @Test("AndroidADBService shell quoting safely escapes spaces, quotes, and dollar signs")
    func adbShellQuoting() {
        let path = "/sdcard/My Documents/photo's $100 (1).jpg"
        let quoted = AndroidADBService.shellQuote(path)
        #expect(quoted == "'/sdcard/My Documents/photo'\"'\"'s $100 (1).jpg'")
    }

    @Test("UnifiedTransferService executes local-to-local transfers and browser operations")
    func unifiedServiceLocalWorkflow() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let leftDir = root.appendingPathComponent("mac", isDirectory: true)
        let rightDir = root.appendingPathComponent("pendrive", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)

        let sourceURL = leftDir.appendingPathComponent("note.txt")
        try Data("Unified transfer payload".utf8).write(to: sourceURL)

        let mtp = AndroidMTPService()
        let adb = AndroidADBService()
        let ios = IOSDeviceService()
        let unified = UnifiedTransferService(mtpService: mtp, adbService: adb, iosService: ios)

        try await unified.createFolder(named: "Exports", in: .local(rightDir))
        let rightItems = try await unified.listEntries(
            at: .local(rightDir),
            showHidden: false,
            sortBy: .name,
            ascending: true
        )
        #expect(rightItems.map(\.name) == ["Exports"])

        let leftItems = try await unified.listEntries(
            at: .local(leftDir),
            showHidden: false,
            sortBy: .name,
            ascending: true
        )
        #expect(leftItems.count == 1)

        let leftEp = StorageEndpoint.macHome()
        let rightEp = StorageEndpoint(
            id: "test::drive",
            platform: .pendrive,
            name: "Test Drive",
            subtitle: "USB",
            detailBadge: "exFAT",
            totalBytes: 1_000_000_000,
            availableBytes: 500_000_000,
            rootLocation: .local(rightDir)
        )

        let outcome = try await unified.execute(
            entries: leftItems,
            from: leftEp,
            sourceParent: .local(leftDir),
            to: rightEp,
            destinationDirectory: .local(rightDir.appendingPathComponent("Exports")),
            mode: .copy,
            conflictPolicy: .replace,
            control: TransferControl(),
            onProgress: { _ in },
            onConflict: { _ in (.replace, false) }
        )

        #expect(outcome.filesCompleted == 1)
        let copied = rightDir.appendingPathComponent("Exports/note.txt")
        #expect(try String(contentsOf: copied, encoding: .utf8) == "Unified transfer payload")
    }

    @Test("CDeviceBridge Android MTP and iOS discovery services run cleanly")
    func nativeBridgesSmokeCheck() async {
        let mtp = AndroidMTPService()
        let ios = IOSDeviceService()
        let adb = AndroidADBService()

        _ = await mtp.discoverEndpoints()
        _ = await ios.discoverEndpoints()
        _ = await adb.discoverEndpoints()
    }

    @Test("PreviewCacheService resolves local items directly and manages deterministic cache paths")
    func previewCacheLifecycle() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("sample.txt")
        try Data("hello preview".utf8).write(to: fileURL)

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let unified = UnifiedTransferService(
            mtpService: AndroidMTPService(),
            adbService: AndroidADBService(),
            iosService: IOSDeviceService()
        )
        let cache = PreviewCacheService(transferService: unified, cacheDirectory: cacheDir)

        let localEntry = BrowserEntry(
            id: fileURL.path,
            name: "sample.txt",
            isDirectory: false,
            size: 13,
            modifiedDate: Date(timeIntervalSince1970: 1_700_000_000),
            location: .local(fileURL)
        )
        let resolvedLocal = try await cache.resolvePreviewURL(for: localEntry)
        #expect(resolvedLocal == fileURL)

        let remoteEntry = BrowserEntry(
            id: "adb::SER1::/sdcard/DCIM/trip.jpg",
            name: "trip.jpg",
            isDirectory: false,
            size: 5,
            modifiedDate: Date(timeIntervalSince1970: 1_700_000_100),
            location: .adb(serial: "SER1", path: "/sdcard/DCIM/trip.jpg"),
            remotePath: "/sdcard/DCIM/trip.jpg"
        )
        let expectedPath = cache.cacheFileURL(for: remoteEntry)
        #expect(expectedPath.lastPathComponent == "trip.jpg")
        #expect(cache.existingReadableURL(for: remoteEntry) == nil)

        try FileManager.default.createDirectory(at: expectedPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("wrong".utf8).write(to: expectedPath)
        #expect(cache.existingReadableURL(for: remoteEntry) == expectedPath)

        try Data("bad-size".utf8).write(to: expectedPath)
        #expect(cache.existingReadableURL(for: remoteEntry) == nil)

        cache.clearCache()
        #expect(!FileManager.default.fileExists(atPath: cacheDir.path))
    }

    @Test("SHA-256 verification checks integrity during TransferEngine copy and detects mismatches")
    func sha256VerificationAndChecksumService() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let dstDir = root.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let payload = Data((0..<(256 * 1024)).map { UInt8(($0 * 13) & 0xFF) })
        let srcFile = srcDir.appendingPathComponent("verified.bin")
        try payload.write(to: srcFile)
        let expectedSHA = ChecksumService.sha256Hex(of: payload)

        let streamedSHA = try await ChecksumService.sha256Hex(ofLocalURL: srcFile)
        #expect(streamedSHA == expectedSHA)
        let okCheck = try await ChecksumService.verifyLocalFile(at: srcFile, expectedSHA256: expectedSHA)
        #expect(okCheck.matches)
        let badCheck = try await ChecksumService.verifyLocalFile(at: srcFile, expectedSHA256: String(repeating: "0", count: 64))
        #expect(!badCheck.matches)

        actor SnapRecorder {
            var last: TransferProgressSnapshot?
            func record(_ s: TransferProgressSnapshot) { last = s }
            func getLast() -> TransferProgressSnapshot? { last }
        }
        let recorder = SnapRecorder()

        let engine = TransferEngine(chunkSize: 65_536)
        let outcome = try await engine.execute(
            sources: [srcFile],
            destinationDirectory: dstDir,
            mode: .copy,
            conflictPolicy: .replace,
            verifySHA256: true,
            control: TransferControl(),
            onProgress: { snap in await recorder.record(snap) },
            onConflict: { _ in (.replace, false) }
        )

        #expect(outcome.filesCompleted == 1)
        let lastSnap = await recorder.getLast()
        #expect(lastSnap?.filesVerified == 1)
        #expect(lastSnap?.lastVerifiedSHA256 == expectedSHA)
    }

    @Test("QRCodeGenerator encodes and decodes pairing URLs and LANPairingHelper parses links")
    func qrCodeAndPairingHelperRoundTrip() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let urlStr = "http://192.168.1.45:8420/?token=482910-ab12"
        let pngData = try #require(QRCodeGenerator.generatePNGData(for: urlStr, size: 360))
        #expect(pngData.count > 200)

        let imgURL = root.appendingPathComponent("pair_qr.png")
        try pngData.write(to: imgURL)
        let decoded = try #require(QRCodeGenerator.decodeQRString(fromImageURL: imgURL))
        #expect(decoded == urlStr)

        let parsedHTTP = try #require(LANPairingHelper.parsePairingString(urlStr))
        #expect(parsedHTTP.baseURL == "http://192.168.1.45:8420")
        #expect(parsedHTTP.token == "482910-ab12")

        let parsedCustom = try #require(LANPairingHelper.parsePairingString("unibridge://pair?host=10.0.0.8&port=9000&token=999111-zz00"))
        #expect(parsedCustom.baseURL == "http://10.0.0.8:9000")
        #expect(parsedCustom.token == "999111-zz00")
    }

    @Test("WiFiLANServer and WiFiLANClient perform auth, SHA-256 verified transfer, thumbnails, and deep search")
    @MainActor
    func wifiLANServerClientEndToEnd() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let sharedDir = root.appendingPathComponent("shared", isDirectory: true)
        let localDir = root.appendingPathComponent("local", isDirectory: true)
        let nestedDir = sharedDir.appendingPathComponent("Albums/Summer", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)

        // Create a real PNG image inside shared/Albums/Summer for thumbnail + search tests
        let imgURL = nestedDir.appendingPathComponent("sunset_banner.png")
        try createSamplePNG(at: imgURL, width: 120, height: 80)

        let uploadSrc = localDir.appendingPathComponent("notes_v3.bin")
        let uploadPayload = Data((0..<(128 * 1024)).map { UInt8($0 & 0xFF) })
        try uploadPayload.write(to: uploadSrc)
        let expectedUploadSHA = ChecksumService.sha256Hex(of: uploadPayload)

        let server = WiFiLANServer(sharedRootURL: sharedDir, peerID: "test-mac-peer")
        let port = try await server.start(preferredPort: 0, advertiseBonjour: false)
        defer { server.stop() }
        #expect(port > 0)

        let baseURL = "http://127.0.0.1:\(port)"
        let token = server.pairingToken
        let client = WiFiLANClient()

        // 1. Unauthorized token must fail
        await #expect(throws: WiFiLANError.self) {
            _ = try await client.fetchInfo(baseURL: baseURL, token: "wrong-token")
        }

        // 2. Authorized info & listing
        let info = try await client.fetchInfo(baseURL: baseURL, token: token)
        #expect(info.peerId == "test-mac-peer")
        #expect(info.sharedRootName == "shared")

        let rootEntries = try await client.listDirectory(
            peerID: info.peerId,
            baseURL: baseURL,
            token: token,
            path: "/",
            showHidden: false,
            sortBy: .name,
            ascending: true
        )
        #expect(rootEntries.map(\.name) == ["Albums"])

        // 3. Upload with invalid expected SHA-256 fails cleanly with checksumMismatch
        await #expect(throws: WiFiLANError.self) {
            _ = try await client.uploadFile(
                baseURL: baseURL,
                token: token,
                fromLocalURL: uploadSrc,
                remotePath: "/bad_upload.bin",
                fileSize: Int64(uploadPayload.count),
                expectedSHA256: String(repeating: "f", count: 64),
                control: TransferControl(),
                onProgress: { _ in }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: sharedDir.appendingPathComponent("bad_upload.bin").path))

        // 4. UnifiedTransferService transfer local -> WiFi with SHA-256 verify
        let unified = UnifiedTransferService(
            mtpService: AndroidMTPService(),
            adbService: AndroidADBService(),
            iosService: IOSDeviceService(),
            wifiClient: client
        )
        let localEp = StorageEndpoint.macHome()
        let wifiEp = PairedLANPeer(
            id: info.peerId,
            name: info.deviceName,
            baseURL: baseURL,
            token: token
        ).toStorageEndpoint()

        let uploadEntry = BrowserEntry(fileItem: FileItem(
            url: uploadSrc,
            name: "notes_v3.bin",
            isDirectory: false,
            size: Int64(uploadPayload.count),
            modifiedDate: Date()
        ))

        let txOutcome = try await unified.execute(
            entries: [uploadEntry],
            from: localEp,
            sourceParent: .local(localDir),
            to: wifiEp,
            destinationDirectory: wifiEp.rootLocation,
            mode: .copy,
            conflictPolicy: .replace,
            verifySHA256: true,
            control: TransferControl(),
            onProgress: { _ in },
            onConflict: { _ in (.replace, false) }
        )
        #expect(txOutcome.filesCompleted == 1)

        let remoteSHA = try await client.fetchRemoteSHA256(
            peerID: info.peerId,
            baseURL: baseURL,
            token: token,
            remotePath: "/notes_v3.bin"
        )
        #expect(remoteSHA == expectedUploadSHA)

        // 5. Remote thumbnail fetch over Wi-Fi + ThumbnailService cache
        let searchHits = try await client.deepSearch(
            peerID: info.peerId,
            baseURL: baseURL,
            token: token,
            rootPath: "/",
            query: "sunset",
            showHidden: false
        )
        #expect(searchHits.count == 1)
        #expect(searchHits[0].relativeSearchPath == "Albums/Summer/sunset_banner.png")

        let thumbCache = ThumbnailService(
            previewCache: PreviewCacheService(transferService: unified, cacheDirectory: root.appendingPathComponent("pcache")),
            mtpService: AndroidMTPService(),
            cacheDirectory: root.appendingPathComponent("tcache")
        )
        let remoteThumb = await thumbCache.thumbnail(for: searchHits[0], maxPixelSize: 128)
        #expect(remoteThumb != nil)

        // 6. Download over Wi-Fi preserves exact bytes
        let downloadedCopy = localDir.appendingPathComponent("downloaded_notes.bin")
        try await client.downloadFile(
            baseURL: baseURL,
            token: token,
            remotePath: "/notes_v3.bin",
            toLocalURL: downloadedCopy,
            expectedSize: Int64(uploadPayload.count),
            control: TransferControl(),
            onProgress: { _ in }
        )
        #expect(try sha256(of: downloadedCopy) == expectedUploadSHA)
    }

    @Test("Smart incremental folder sync handles incremental, mirror delete, two-way merge, and SHA-256 skip")
    func smartIncrementalFolderSyncModes() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let leftDir = root.appendingPathComponent("left", isDirectory: true)
        let rightDir = root.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir.appendingPathComponent("Sub"), withIntermediateDirectories: true)

        // Identical file on both sides (should be skipped)
        let sharedTime = Date(timeIntervalSince1970: 1_700_000_000)
        let leftSame = leftDir.appendingPathComponent("same.txt")
        let rightSame = rightDir.appendingPathComponent("same.txt")
        try Data("IDENTICAL".utf8).write(to: leftSame)
        try Data("IDENTICAL".utf8).write(to: rightSame)
        try FileManager.default.setAttributes([.modificationDate: sharedTime], ofItemAtPath: leftSame.path)
        try FileManager.default.setAttributes([.modificationDate: sharedTime], ofItemAtPath: rightSame.path)

        // New file only on left
        let leftNew = leftDir.appendingPathComponent("Sub/new_from_left.txt")
        try Data("NEW_LEFT".utf8).write(to: leftNew)

        // Updated file on left (newer)
        let leftUpdated = leftDir.appendingPathComponent("doc.txt")
        let rightOld = rightDir.appendingPathComponent("doc.txt")
        try Data("OLD_DOC".utf8).write(to: rightOld)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: rightOld.path)
        try Data("UPDATED_DOC_V2".utf8).write(to: leftUpdated)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_005_000)], ofItemAtPath: leftUpdated.path)

        // Extra file only on right
        let rightOnly = rightDir.appendingPathComponent("only_right.txt")
        try Data("FROM_RIGHT".utf8).write(to: rightOnly)

        let unified = UnifiedTransferService(
            mtpService: AndroidMTPService(),
            adbService: AndroidADBService(),
            iosService: IOSDeviceService()
        )
        let syncService = FolderSyncService(transferService: unified)
        let leftEp = StorageEndpoint.macHome()
        let rightEp = StorageEndpoint(
            id: "test::right",
            platform: .pendrive,
            name: "Right",
            subtitle: "Test",
            detailBadge: "exFAT",
            rootLocation: .local(rightDir)
        )

        // 1. Two-way merge sync
        let twoWayPlan = try await syncService.analyzeSync(
            sourceEndpoint: leftEp,
            sourceRoot: .local(leftDir),
            targetEndpoint: rightEp,
            targetRoot: .local(rightDir),
            mode: .twoWayMerge,
            comparisonMethod: .sizeAndTimestamp
        )
        #expect(twoWayPlan.unchangedCount == 1)
        #expect(twoWayPlan.copyCount == 2) // new_from_left + only_right
        #expect(twoWayPlan.updateCount == 1) // doc.txt

        let twoWayReport = try await syncService.executeSync(plan: twoWayPlan, verifySHA256: true) { _ in }
        #expect(twoWayReport.filesCopied == 2)
        #expect(twoWayReport.filesUpdated == 1)
        #expect(twoWayReport.filesSkippedUnchanged == 1)
        #expect(twoWayReport.filesVerifiedSHA256 == 3)
        #expect(try String(contentsOf: leftDir.appendingPathComponent("only_right.txt"), encoding: .utf8) == "FROM_RIGHT")
        #expect(try String(contentsOf: rightDir.appendingPathComponent("Sub/new_from_left.txt"), encoding: .utf8) == "NEW_LEFT")
        #expect(try String(contentsOf: rightDir.appendingPathComponent("doc.txt"), encoding: .utf8) == "UPDATED_DOC_V2")

        // 2. Mirror sync with deleteExtraneousOnMirror removes target-only file
        let mirrorExtra = rightDir.appendingPathComponent("stale_extra.txt")
        try Data("DELETE_ME".utf8).write(to: mirrorExtra)

        let mirrorPlan = try await syncService.analyzeSync(
            sourceEndpoint: leftEp,
            sourceRoot: .local(leftDir),
            targetEndpoint: rightEp,
            targetRoot: .local(rightDir),
            mode: .oneWayMirror,
            comparisonMethod: .sha256Checksum,
            deleteExtraneousOnMirror: true
        )
        #expect(mirrorPlan.deleteCount == 1)
        #expect(mirrorPlan.unchangedCount == 4)

        let mirrorReport = try await syncService.executeSync(plan: mirrorPlan, verifySHA256: true) { _ in }
        #expect(mirrorReport.filesDeleted == 1)
        #expect(!FileManager.default.fileExists(atPath: mirrorExtra.path))
    }

    @Test("DeepSearchService searches recursively, filters hidden files, and resolves parent folder")
    func deepSearchRecursiveAndParentResolution() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("Projects/2026/Trips", isDirectory: true)
        let hiddenDir = root.appendingPathComponent(".secret", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)

        let matchFile = dirA.appendingPathComponent("mountain_trip_guide.md")
        let hiddenMatch = hiddenDir.appendingPathComponent("mountain_hidden.txt")
        try Data("hike".utf8).write(to: matchFile)
        try Data("hidden".utf8).write(to: hiddenMatch)

        let unified = UnifiedTransferService(
            mtpService: AndroidMTPService(),
            adbService: AndroidADBService(),
            iosService: IOSDeviceService()
        )
        let searchService = DeepSearchService(transferService: unified)

        let visibleHits = try await searchService.search(at: .local(root), query: "mountain", showHidden: false)
        #expect(visibleHits.count == 1)
        #expect(visibleHits[0].relativeSearchPath == "Projects/2026/Trips/mountain_trip_guide.md")
        #expect(DeepSearchService.parentFolderLocation(for: visibleHits[0]).localURL?.resolvingSymlinksInPath().standardizedFileURL == dirA.resolvingSymlinksInPath().standardizedFileURL)

        let allHits = try await searchService.search(at: .local(root), query: "mountain", showHidden: true)
        #expect(allHits.count == 2)

        // ADB deep search output parsing
        let adbSample = """
        F|2048|1730000100|/sdcard/DCIM/Camera/sunset_1.jpg
        D|0|1730000200|/sdcard/Pictures/Sunset
        F|128|1730000300|/sdcard/.hidden/sunset_tmp.jpg
        """
        let adbParsed = try AndroidADBService.parseDeepSearchOutput(
            serial: "SER9",
            rootPath: "/sdcard",
            output: adbSample,
            showHidden: false
        )
        #expect(adbParsed.count == 2)
        #expect(adbParsed[0].relativeSearchPath == "DCIM/Camera/sunset_1.jpg")
        #expect(DeepSearchService.parentFolderLocation(for: adbParsed[0]) == .adb(serial: "SER9", path: "/sdcard/DCIM/Camera"))
    }

    @Test("ThumbnailService generates local image and PDF thumbnails with caching")
    func thumbnailServiceLocalImageAndPDF() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let imgURL = root.appendingPathComponent("card.png")
        try createSamplePNG(at: imgURL, width: 300, height: 200)

        let pdfURL = root.appendingPathComponent("sheet.pdf")
        try createSamplePDF(at: pdfURL)

        let unified = UnifiedTransferService(
            mtpService: AndroidMTPService(),
            adbService: AndroidADBService(),
            iosService: IOSDeviceService()
        )
        let thumbCacheDir = root.appendingPathComponent("thumbs", isDirectory: true)
        let thumbService = ThumbnailService(
            previewCache: PreviewCacheService(transferService: unified, cacheDirectory: root.appendingPathComponent("pc")),
            mtpService: AndroidMTPService(),
            cacheDirectory: thumbCacheDir
        )

        let imgEntry = BrowserEntry(fileItem: FileItem(url: imgURL, name: "card.png", isDirectory: false, size: 100, modifiedDate: Date()))
        let imgThumb = await thumbService.thumbnail(for: imgEntry, maxPixelSize: 120)
        #expect(imgThumb != nil)

        let pdfEntry = BrowserEntry(fileItem: FileItem(url: pdfURL, name: "sheet.pdf", isDirectory: false, size: 100, modifiedDate: Date()))
        let pdfThumb = await thumbService.thumbnail(for: pdfEntry, maxPixelSize: 120)
        #expect(pdfThumb != nil)

        let cachedFiles = try FileManager.default.contentsOfDirectory(atPath: thumbCacheDir.path)
        #expect(cachedFiles.count == 2)
    }

    private func createSamplePNG(at url: URL, width: Int, height: Int) throws {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "TestPNG", code: 1)
        }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }

    private func createSamplePDF(at url: URL) throws {
        let doc = PDFDocument()
        let img = NSImage(size: NSSize(width: 200, height: 260))
        img.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 200, height: 260).fill()
        NSColor.systemTeal.setFill()
        NSRect(x: 20, y: 180, width: 160, height: 40).fill()
        img.unlockFocus()
        if let page = PDFPage(image: img) {
            doc.insert(page, at: 0)
        }
        doc.write(to: url)
    }
}
