import CryptoKit
import Foundation

/// Temporarily caches files fetched from connected Android/iOS devices so they can be
/// previewed, reviewed, and opened without permanently copying them into a destination folder.
public final class PreviewCacheService: @unchecked Sendable {
    private let transferService: UnifiedTransferService
    private let cacheRoot: URL
    private let maxCacheBytes: Int64
    private let lock = NSLock()

    public init(
        transferService: UnifiedTransferService,
        cacheDirectory: URL? = nil,
        maxCacheBytes: Int64 = 512 * 1024 * 1024
    ) {
        self.transferService = transferService
        self.cacheRoot = cacheDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("UniBridgePreviewCache", isDirectory: true)
        self.maxCacheBytes = maxCacheBytes
    }

    /// Returns a ready-to-read local URL immediately if the entry is local or already cached with matching size.
    public func existingReadableURL(for entry: BrowserEntry) -> URL? {
        if let local = entry.localURL, FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        guard !entry.isDirectory || entry.isPackage else { return nil }
        let cached = cacheFileURL(for: entry)
        guard FileManager.default.fileExists(atPath: cached.path) else { return nil }
        if entry.size > 0 {
            let actual = (try? FileManager.default.attributesOfItem(atPath: cached.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard actual == entry.size else { return nil }
        }
        touchAccessDate(cached)
        return cached
    }

    /// Computes a deterministic local cache URL retaining the file name and extension for OS/UI viewers.
    public func cacheFileURL(for entry: BrowserEntry) -> URL {
        let rawKey = "\(entry.id)|\(entry.size)|\(Int64(entry.modifiedDate.timeIntervalSince1970))"
        let digest = SHA256.hash(data: Data(rawKey.utf8))
        let hexKey = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let safeName = sanitizedFileName(entry.name)
        return cacheRoot
            .appendingPathComponent(hexKey, isDirectory: true)
            .appendingPathComponent(safeName, isDirectory: false)
    }

    /// Resolves a local readable URL for any entry, downloading remote files into the temporary preview cache when needed.
    public func resolvePreviewURL(
        for entry: BrowserEntry,
        control: TransferControl = TransferControl(),
        onProgress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws -> URL {
        if let ready = existingReadableURL(for: entry) {
            onProgress(entry.size, entry.size)
            return ready
        }
        guard !entry.isDirectory || entry.isPackage else {
            throw TransferError.ioError("Folders cannot be previewed as a single file: \(entry.name)")
        }

        let finalURL = cacheFileURL(for: entry)
        let dirURL = finalURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let partURL = dirURL.appendingPathComponent(".preview-\(UUID().uuidString).part")
        do {
            try await transferService.exportEntry(entry, toLocalURL: partURL, control: control) { downloaded in
                onProgress(downloaded, entry.size)
            }
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: partURL, to: finalURL)
            pruneCacheIfNeeded(keeping: finalURL)
            return finalURL
        } catch {
            try? FileManager.default.removeItem(at: partURL)
            throw error
        }
    }

    public func clearCache() {
        lock.withLock {
            try? FileManager.default.removeItem(at: cacheRoot)
        }
    }

    private func touchAccessDate(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func pruneCacheIfNeeded(keeping protectedURL: URL) {
        lock.withLock {
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(
                at: cacheRoot,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            var items: [(url: URL, size: Int64, mtime: Date)] = []
            var totalBytes: Int64 = 0

            for case let fileURL as URL in enumerator {
                let rv = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard rv?.isRegularFile == true else { continue }
                let size = Int64(rv?.fileSize ?? 0)
                let mtime = rv?.contentModificationDate ?? .distantPast
                items.append((fileURL, size, mtime))
                totalBytes += size
            }

            guard totalBytes > maxCacheBytes else { return }
            items.sort { $0.mtime < $1.mtime }

            for item in items where totalBytes > maxCacheBytes {
                if item.url.standardizedFileURL == protectedURL.standardizedFileURL {
                    continue
                }
                if (try? fm.removeItem(at: item.url)) != nil {
                    totalBytes -= item.size
                    let parent = item.url.deletingLastPathComponent()
                    if let remaining = try? fm.contentsOfDirectory(atPath: parent.path), remaining.isEmpty {
                        try? fm.removeItem(at: parent)
                    }
                }
            }
        }
    }

    private func sanitizedFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\\0")
        let parts = name.components(separatedBy: invalid).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_")
        return joined.isEmpty ? "preview.bin" : joined
    }
}
