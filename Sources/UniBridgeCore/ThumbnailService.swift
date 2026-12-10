import AppKit
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Generates compact JPEG thumbnails from local images, videos, and PDFs without loading full bitmaps into memory.
public enum ThumbnailGenerator {
    public static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "svg", "raw", "dng"
    ]
    public static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "avi", "mkv"
    ]

    public static func supportsThumbnail(fileName: String, isDirectory: Bool) -> Bool {
        guard !isDirectory else { return false }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext) || videoExtensions.contains(ext) || ext == "pdf"
    }

    public static func generateJPEGData(for localURL: URL, maxPixelSize: Int = 240) async -> Data? {
        let ext = localURL.pathExtension.lowercased()
        if imageExtensions.contains(ext) {
            return await Task.detached(priority: .utility) {
                generateImageThumbnailJPEG(url: localURL, maxPixelSize: maxPixelSize, ext: ext)
            }.value
        }
        if videoExtensions.contains(ext) {
            return await generateVideoThumbnailJPEG(url: localURL, maxPixelSize: maxPixelSize)
        }
        if ext == "pdf" {
            return await Task.detached(priority: .utility) {
                generatePDFThumbnailJPEG(url: localURL, maxPixelSize: maxPixelSize)
            }.value
        }
        return nil
    }

    private static func generateImageThumbnailJPEG(url: URL, maxPixelSize: Int, ext: String) -> Data? {
        if ext == "svg" {
            guard let img = NSImage(contentsOf: url) else { return nil }
            return encodeNSImageToJPEG(img, maxPixelSize: maxPixelSize)
        }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return encodeCGImageToJPEG(cgImage)
    }

    private static func generateVideoThumbnailJPEG(url: URL, maxPixelSize: Int) async -> Data? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: max(64, maxPixelSize), height: max(64, maxPixelSize))
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        let candidates = [
            CMTime(seconds: 1.0, preferredTimescale: 600),
            CMTime(seconds: 0.1, preferredTimescale: 600),
            .zero
        ]
        for time in candidates {
            if Task.isCancelled { return nil }
            if let cgImage = try? await generator.image(at: time).image {
                return encodeCGImageToJPEG(cgImage)
            }
        }
        return nil
    }

    private static func generatePDFThumbnailJPEG(url: URL, maxPixelSize: Int) -> Data? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else {
            return nil
        }
        let target = CGFloat(max(64, maxPixelSize))
        let img = page.thumbnail(of: NSSize(width: target, height: target), for: .cropBox)
        return encodeNSImageToJPEG(img, maxPixelSize: maxPixelSize)
    }

    public static func encodeCGImageToJPEG(_ cgImage: CGImage, quality: CGFloat = 0.82) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private static func encodeNSImageToJPEG(_ image: NSImage, maxPixelSize: Int) -> Data? {
        let orig = image.size
        guard orig.width > 0, orig.height > 0 else { return nil }
        let scale = min(1.0, CGFloat(maxPixelSize) / max(orig.width, orig.height))
        let targetW = max(1, Int((orig.width * scale).rounded()))
        let targetH = max(1, Int((orig.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: targetW, height: targetH)
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = ctx
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: targetW, height: targetH).fill()
        image.draw(in: NSRect(x: 0, y: 0, width: targetW, height: targetH))
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }
}

/// Memory + bounded disk thumbnail cache supporting local, Wi-Fi/LAN, Android (MTP/ADB), and iOS entries.
public final class ThumbnailService: @unchecked Sendable {
    public static let maxAutoRemoteThumbnailBytes: Int64 = 20 * 1024 * 1024

    private let previewCache: PreviewCacheService
    private let mtpService: AndroidMTPService
    private let cacheRoot: URL
    private let maxDiskBytes: Int64
    private let memoryCache = NSCache<NSString, NSImage>()
    private let diskLock = NSLock()
    private let remoteSemaphore = AsyncSemaphore(value: 2)

    public init(
        previewCache: PreviewCacheService,
        mtpService: AndroidMTPService,
        cacheDirectory: URL? = nil,
        maxDiskBytes: Int64 = 150 * 1024 * 1024
    ) {
        self.previewCache = previewCache
        self.mtpService = mtpService
        self.cacheRoot = cacheDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("UniBridgeThumbnailCache", isDirectory: true)
        self.maxDiskBytes = maxDiskBytes
        self.memoryCache.countLimit = 300
    }

    public func thumbnail(for entry: BrowserEntry, maxPixelSize: Int = 240) async -> NSImage? {
        guard ThumbnailGenerator.supportsThumbnail(fileName: entry.name, isDirectory: entry.isDirectory && !entry.isPackage) else {
            return nil
        }

        let key = cacheKey(for: entry, maxPixelSize: maxPixelSize)
        if let hit = memoryCache.object(forKey: key as NSString) {
            return hit
        }

        let diskURL = diskCacheURL(forKey: key)
        if let data = try? Data(contentsOf: diskURL), let img = NSImage(data: data) {
            memoryCache.setObject(img, forKey: key as NSString)
            return img
        }

        if Task.isCancelled { return nil }

        // Local or already-cached file path: fast direct decode without waiting on remote semaphore.
        if let localReadable = previewCache.existingReadableURL(for: entry) {
            if let jpegData = await ThumbnailGenerator.generateJPEGData(for: localReadable, maxPixelSize: maxPixelSize),
               let img = NSImage(data: jpegData)
            {
                storeInCaches(data: jpegData, image: img, key: key, diskURL: diskURL)
                return img
            }
            return nil
        }

        // Remote entry: rate-limit concurrent USB / LAN fetches.
        await remoteSemaphore.wait()
        defer { Task { await remoteSemaphore.signal() } }
        if Task.isCancelled { return nil }

        let fetchedData = await fetchRemoteThumbnailData(for: entry, maxPixelSize: maxPixelSize)
        guard let fetchedData, let img = NSImage(data: fetchedData) else {
            return nil
        }
        storeInCaches(data: fetchedData, image: img, key: key, diskURL: diskURL)
        return img
    }

    public func clearCache() {
        memoryCache.removeAllObjects()
        diskLock.withLock {
            try? FileManager.default.removeItem(at: cacheRoot)
        }
    }

    private func fetchRemoteThumbnailData(for entry: BrowserEntry, maxPixelSize: Int) async -> Data? {
        switch entry.location {
        case .local(let url):
            return await ThumbnailGenerator.generateJPEGData(for: url, maxPixelSize: maxPixelSize)

        case .wifi(let peerID, let baseURL, let token, let path):
            let remotePath = entry.remotePath ?? path
            return try? await WiFiLANClient.shared.fetchThumbnail(
                peerID: peerID,
                baseURL: baseURL,
                token: token,
                remotePath: remotePath,
                maxPixelSize: maxPixelSize
            )

        case .mtp(let bus, let dev, _, _, _):
            if let objID = entry.mtpObjectID,
               let mtpThumb = await mtpService.fetchThumbnailData(busLocation: bus, devNum: dev, objectID: objID)
            {
                return mtpThumb
            }
            return await fallbackDownloadAndThumb(entry: entry, maxPixelSize: maxPixelSize)

        case .adb, .ios:
            return await fallbackDownloadAndThumb(entry: entry, maxPixelSize: maxPixelSize)
        }
    }

    private func fallbackDownloadAndThumb(entry: BrowserEntry, maxPixelSize: Int) async -> Data? {
        let ext = entry.fileExtension
        let isImageOrPDF = ThumbnailGenerator.imageExtensions.contains(ext) || ext == "pdf"
        guard isImageOrPDF, entry.size > 0, entry.size <= Self.maxAutoRemoteThumbnailBytes else {
            return nil
        }
        guard let cachedLocal = try? await previewCache.resolvePreviewURL(for: entry) else {
            return nil
        }
        return await ThumbnailGenerator.generateJPEGData(for: cachedLocal, maxPixelSize: maxPixelSize)
    }

    private func cacheKey(for entry: BrowserEntry, maxPixelSize: Int) -> String {
        let raw = "\(entry.id)|\(entry.size)|\(Int64(entry.modifiedDate.timeIntervalSince1970))|\(maxPixelSize)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func diskCacheURL(forKey key: String) -> URL {
        cacheRoot.appendingPathComponent("\(key).jpg", isDirectory: false)
    }

    private func storeInCaches(data: Data, image: NSImage, key: String, diskURL: URL) {
        memoryCache.setObject(image, forKey: key as NSString)
        diskLock.withLock {
            let fm = FileManager.default
            try? fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            try? data.write(to: diskURL, options: .atomic)
            pruneDiskCacheLocked()
        }
    }

    private func pruneDiskCacheLocked() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var files: [(url: URL, size: Int64, mtime: Date)] = []
        var total: Int64 = 0
        for url in urls {
            let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(rv?.fileSize ?? 0)
            let mtime = rv?.contentModificationDate ?? .distantPast
            files.append((url, sz, mtime))
            total += sz
        }
        guard total > maxDiskBytes else { return }
        files.sort { $0.mtime < $1.mtime }
        for item in files where total > maxDiskBytes {
            if (try? fm.removeItem(at: item.url)) != nil {
                total -= item.size
            }
        }
    }
}

private actor AsyncSemaphore {
    private var value: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(value: Int) {
        self.value = max(1, value)
    }

    func wait() async {
        if value > 0 {
            value -= 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func signal() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            value += 1
        }
    }
}
