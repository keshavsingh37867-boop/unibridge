import CryptoKit
import Foundation

/// Streaming SHA-256 computation and verification across local and remote endpoints.
public enum ChecksumService {
    private static let bufferSize = 1_048_576 // 1 MB

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(
        ofLocalURL url: URL,
        control: TransferControl? = nil,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> String {
        let totalSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return try await Task.detached(priority: .userInitiated) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            var hasher = SHA256()
            var hashedBytes: Int64 = 0

            while true {
                if let control, control.isCancelled {
                    throw TransferError.cancelled
                }
                if let control, control.isPaused {
                    try await control.waitIfPaused()
                }

                let chunk = try handle.read(upToCount: bufferSize)
                guard let chunk, !chunk.isEmpty else { break }
                hasher.update(data: chunk)
                hashedBytes += Int64(chunk.count)
                onProgress?(hashedBytes, totalSize)
            }

            let digest = hasher.finalize()
            return digest.map { String(format: "%02x", $0) }.joined()
        }.value
    }

    public static func verifyLocalFile(
        at url: URL,
        expectedSHA256: String,
        control: TransferControl? = nil
    ) async throws -> (matches: Bool, actual: String) {
        let actual = try await sha256Hex(ofLocalURL: url, control: control)
        return (actual.caseInsensitiveCompare(expectedSHA256) == .orderedSame, actual)
    }

    public static func computeSHA256(
        for entry: BrowserEntry,
        transferService: UnifiedTransferService,
        control: TransferControl = TransferControl(),
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> String {
        if let localURL = entry.localURL {
            return try await sha256Hex(ofLocalURL: localURL, control: control, onProgress: onProgress)
        }

        switch entry.location {
        case .local(let url):
            return try await sha256Hex(ofLocalURL: url, control: control, onProgress: onProgress)

        case .wifi(let peerID, let baseURL, let token, let path):
            let remotePath = entry.remotePath ?? path
            let hex = try await WiFiLANClient.shared.fetchRemoteSHA256(
                peerID: peerID,
                baseURL: baseURL,
                token: token,
                remotePath: remotePath
            )
            onProgress?(entry.size, entry.size)
            return hex

        case .adb(let serial, let path):
            let target = entry.remotePath ?? path
            if let fastHash = try? await transferService.adbService.computeRemoteSHA256(serial: serial, remotePath: target) {
                onProgress?(entry.size, entry.size)
                return fastHash
            }
            return try await streamExportAndHash(entry: entry, transferService: transferService, control: control, onProgress: onProgress)

        case .mtp, .ios:
            return try await streamExportAndHash(entry: entry, transferService: transferService, control: control, onProgress: onProgress)
        }
    }

    private static func streamExportAndHash(
        entry: BrowserEntry,
        transferService: UnifiedTransferService,
        control: TransferControl,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> String {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("unibridge-hash-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try await transferService.exportEntry(entry, toLocalURL: tempURL, control: control) { downloaded in
            onProgress?(downloaded / 2, max(entry.size, 1))
        }
        return try await sha256Hex(ofLocalURL: tempURL, control: control) { hashed, total in
            let half = max(entry.size, total) / 2
            onProgress?(half + hashed / 2, max(entry.size, total))
        }
    }
}
