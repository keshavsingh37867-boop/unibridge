import CryptoKit
import Foundation
import Network

/// Embedded HTTP/1.1 + Bonjour file sharing & LAN peer transfer server for UniBridge v3.0.
@MainActor
public final class WiFiLANServer: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var port: UInt16 = 0
    @Published public private(set) var peerID: String
    @Published public var sharedRootURL: URL
    @Published public var isReadOnly: Bool = false
    @Published public var pairingToken: String
    @Published public private(set) var activityLog: [LANActivityItem] = []
    @Published public private(set) var lastError: String?

    public var onRemoteUploadOrMutation: (@MainActor () -> Void)?

    private var listener: NWListener?
    private let networkQueue = DispatchQueue(label: "com.keshav.UniBridge.wifiserver", qos: .userInitiated)
    private let stateLock = NSLock()
    private var serverConfig: ServerSnapshot

    private struct ServerSnapshot: Sendable {
        var peerID: String
        var deviceName: String
        var sharedRoot: URL
        var isReadOnly: Bool
        var token: String
    }

    public init(
        sharedRootURL: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser,
        peerID: String? = nil
    ) {
        let resolvedPeerID = peerID ?? Self.loadOrCreatePeerID()
        let initialToken = LANPairingHelper.makePairingToken()
        let devName = Host.current().localizedName ?? "Mac"
        self.peerID = resolvedPeerID
        self.sharedRootURL = sharedRootURL
        self.pairingToken = initialToken
        self.serverConfig = ServerSnapshot(
            peerID: resolvedPeerID,
            deviceName: devName,
            sharedRoot: sharedRootURL.standardizedFileURL,
            isReadOnly: false,
            token: initialToken
        )
    }

    public func updateSharedRoot(_ url: URL) {
        sharedRootURL = url.standardizedFileURL
        syncSnapshot()
    }

    public func setReadOnly(_ readOnly: Bool) {
        isReadOnly = readOnly
        syncSnapshot()
    }

    public func regenerateToken() {
        pairingToken = LANPairingHelper.makePairingToken()
        syncSnapshot()
    }

    public func setCustomToken(_ token: String) {
        let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        pairingToken = cleaned
        syncSnapshot()
    }

    public func start(preferredPort: UInt16 = 8420, advertiseBonjour: Bool = true) async throws -> UInt16 {
        if isRunning, port > 0 {
            return port
        }
        stop()
        lastError = nil
        syncSnapshot()

        do {
            return try await startListener(portValue: preferredPort, advertiseBonjour: advertiseBonjour)
        } catch {
            if preferredPort != 0 {
                return try await startListener(portValue: 0, advertiseBonjour: advertiseBonjour)
            }
            throw error
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        port = 0
    }

    public func pairingURL(forIP ipAddress: String) -> String? {
        guard isRunning, port > 0, !ipAddress.isEmpty else { return nil }
        return "http://\(ipAddress):\(port)/?token=\(pairingToken)"
    }

    private func syncSnapshot() {
        let devName = Host.current().localizedName ?? "Mac"
        stateLock.withLock {
            serverConfig = ServerSnapshot(
                peerID: peerID,
                deviceName: devName,
                sharedRoot: sharedRootURL.standardizedFileURL,
                isReadOnly: isReadOnly,
                token: pairingToken
            )
        }
    }

    private func currentSnapshot() -> ServerSnapshot {
        stateLock.withLock { serverConfig }
    }

    private func startListener(portValue: UInt16, advertiseBonjour: Bool) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if portValue != 0, let nwPort = NWEndpoint.Port(rawValue: portValue) {
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.any), port: nwPort)
        }

        let newListener = try NWListener(using: params)
        if advertiseBonjour {
            let snap = currentSnapshot()
            let txt = NWTXTRecord([
                "peerId": snap.peerID,
                "platform": "macOS",
                "version": "3.0.0"
            ])
            newListener.service = NWListener.Service(name: snap.deviceName, type: "_unibridge._tcp", txtRecord: txt)
        }

        let startedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumeOnce = ResumeOnceBox<UInt16>()

            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let boundPort = newListener.port?.rawValue ?? portValue
                    Task { @MainActor in
                        self?.isRunning = true
                        self?.port = boundPort
                        self?.lastError = nil
                    }
                    resumeOnce.resume(returning: boundPort, via: continuation)
                case .failed(let err):
                    newListener.cancel()
                    Task { @MainActor in
                        self?.isRunning = false
                        self?.port = 0
                        self?.lastError = err.localizedDescription
                    }
                    resumeOnce.resume(throwing: err, via: continuation)
                case .cancelled:
                    resumeOnce.resume(throwing: WiFiLANError.cancelled, via: continuation)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                Task.detached(priority: .userInitiated) {
                    await self.handleConnection(connection)
                }
            }

            newListener.start(queue: networkQueue)
        }

        self.listener = newListener
        return startedPort
    }

    private func recordActivity(client: String, action: String, detail: String, mutated: Bool) {
        let item = LANActivityItem(clientAddress: client, action: action, detail: detail)
        activityLog.insert(item, at: 0)
        if activityLog.count > 40 {
            activityLog.removeLast(activityLog.count - 40)
        }
        if mutated {
            onRemoteUploadOrMutation?()
        }
    }

    private static func loadOrCreatePeerID() -> String {
        let key = "com.keshav.UniBridge.peerID"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let created = "mac-\(UUID().uuidString.prefix(8).lowercased())"
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    // MARK: - HTTP/1.1 Connection Handling

    private nonisolated func handleConnection(_ connection: NWConnection) async {
        let clientDesc = Self.remoteEndpointDescription(connection.endpoint)
        connection.start(queue: networkQueue)
        defer { connection.cancel() }

        let stream = ConnectionByteStream(connection: connection)

        do {
            guard let headerData = try await stream.readUntilHeaderEnd(maxHeaderBytes: 65_536) else {
                return
            }
            guard let head = Self.parseHTTPHead(headerData) else {
                try await Self.sendError(connection, status: 400, message: "Malformed HTTP request.")
                return
            }

            if head.headers["expect"]?.lowercased().contains("100-continue") == true {
                try await Self.sendRaw(connection, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
            }

            let snap = await MainActor.run { self.currentSnapshot() }
            let authToken = Self.extractToken(from: head)
            let isAuthorized = (authToken == snap.token)

            let path = head.path
            if path == "/" {
                if !isAuthorized {
                    let body = Self.loginHTML(errorNotice: authToken != nil && !authToken!.isEmpty)
                    try await Self.sendResponse(connection, status: 200, contentType: "text/html; charset=utf-8", body: Data(body.utf8))
                    return
                }
                let html = Self.mobilePortalHTML(deviceName: snap.deviceName, sharedName: snap.sharedRoot.lastPathComponent, isReadOnly: snap.isReadOnly)
                var extraHeaders: [(String, String)] = []
                if let qTok = head.queryItems["token"], qTok == snap.token {
                    extraHeaders.append(("Set-Cookie", "unibridge_token=\(snap.token); Path=/; SameSite=Lax"))
                }
                try await Self.sendResponse(
                    connection,
                    status: 200,
                    contentType: "text/html; charset=utf-8",
                    body: Data(html.utf8),
                    extraHeaders: extraHeaders
                )
                return
            }

            guard isAuthorized else {
                try await Self.sendJSONError(connection, status: 401, message: "Unauthorized: invalid or missing pairing token.")
                return
            }

            switch (head.method, path) {
            case ("GET", "/api/v1/ping"):
                try await Self.sendJSON(connection, status: 200, object: ["ok": true, "peerId": snap.peerID])

            case ("GET", "/api/v1/info"):
                let space = FileBrowserService.volumeSpaceInfo(for: snap.sharedRoot)
                let info = LANPeerInfo(
                    peerId: snap.peerID,
                    deviceName: snap.deviceName,
                    platform: "macOS",
                    version: "3.0.0",
                    sharedRootName: snap.sharedRoot.lastPathComponent,
                    isReadOnly: snap.isReadOnly,
                    totalBytes: space.total,
                    availableBytes: space.available
                )
                try await Self.sendCodableJSON(connection, status: 200, value: info)

            case ("GET", "/api/v1/list"):
                let rel = head.queryItems["path"] ?? "/"
                let showHidden = head.queryItems["showHidden"] == "1"
                let targetDir = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: rel)
                let items = try FileBrowserService.listContents(of: targetDir, showHidden: showHidden, sortBy: .name, ascending: true)
                let dtos = items.map { item -> LANFileEntryDTO in
                    let childRel = Self.relativePath(of: item.url, under: snap.sharedRoot)
                    return LANFileEntryDTO(
                        name: item.name,
                        path: childRel,
                        isDirectory: item.isDirectory && !item.isPackage,
                        size: item.isDirectory && !item.isPackage ? 0 : item.size,
                        modifiedEpoch: item.modifiedDate == .distantPast ? 0 : Int64(item.modifiedDate.timeIntervalSince1970),
                        isHidden: item.isHidden
                    )
                }
                try await Self.sendCodableJSON(connection, status: 200, value: dtos)

            case ("GET", "/api/v1/hash"):
                let rel = head.queryItems["path"] ?? "/"
                let targetFile = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: rel)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: targetFile.path, isDirectory: &isDir), !isDir.boolValue else {
                    try await Self.sendJSONError(connection, status: 404, message: "File not found.")
                    return
                }
                let size = (try? FileManager.default.attributesOfItem(atPath: targetFile.path)[.size] as? NSNumber)?.int64Value ?? 0
                let digest = try await ChecksumService.sha256Hex(ofLocalURL: targetFile)
                let resp = LANHashResponse(path: Self.relativePath(of: targetFile, under: snap.sharedRoot), size: size, sha256: digest)
                try await Self.sendCodableJSON(connection, status: 200, value: resp)

            case ("GET", "/api/v1/thumbnail"):
                let rel = head.queryItems["path"] ?? "/"
                let maxPx = Int(head.queryItems["maxPx"] ?? "240") ?? 240
                let targetFile = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: rel)
                guard let jpeg = await ThumbnailGenerator.generateJPEGData(for: targetFile, maxPixelSize: min(512, max(64, maxPx))) else {
                    try await Self.sendJSONError(connection, status: 404, message: "Thumbnail unavailable.")
                    return
                }
                try await Self.sendResponse(
                    connection,
                    status: 200,
                    contentType: "image/jpeg",
                    body: jpeg,
                    extraHeaders: [("Cache-Control", "private, max-age=60")]
                )

            case ("GET", "/api/v1/search"):
                let rel = head.queryItems["path"] ?? "/"
                let query = (head.queryItems["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let showHidden = head.queryItems["showHidden"] == "1"
                let maxResults = min(500, max(1, Int(head.queryItems["maxResults"] ?? "250") ?? 250))
                let rootDir = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: rel)
                let matches = Self.runLocalDeepSearch(
                    sharedRoot: snap.sharedRoot,
                    searchRoot: rootDir,
                    query: query,
                    showHidden: showHidden,
                    maxResults: maxResults
                )
                try await Self.sendCodableJSON(connection, status: 200, value: matches)

            case ("GET", "/api/v1/download"):
                let rel = head.queryItems["path"] ?? "/"
                let targetFile = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: rel)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: targetFile.path, isDirectory: &isDir), !isDir.boolValue else {
                    try await Self.sendJSONError(connection, status: 404, message: "File not found.")
                    return
                }
                try await Self.streamDownloadFile(connection: connection, fileURL: targetFile, rangeHeader: head.headers["range"])
                await MainActor.run {
                    self.recordActivity(client: clientDesc, action: "Downloaded", detail: targetFile.lastPathComponent, mutated: false)
                }

            case ("POST", "/api/v1/upload"):
                guard !snap.isReadOnly else {
                    try await Self.sendJSONError(connection, status: 403, message: "Wi-Fi sharing is currently Read-Only.")
                    return
                }
                let rel = head.queryItems["path"] ?? ""
                let targetFile = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: rel)
                let expectedSHA = head.headers["x-expected-sha256"]?.trimmingCharacters(in: .whitespacesAndNewlines)
                let modEpoch = head.headers["x-modified-epoch"].flatMap(TimeInterval.init)
                let uploadResp = try await Self.receiveRawUpload(
                    stream: stream,
                    contentLength: head.contentLength,
                    destinationURL: targetFile,
                    expectedSHA256: expectedSHA,
                    modifiedDate: modEpoch.map { Date(timeIntervalSince1970: $0) }
                )
                try await Self.sendCodableJSON(connection, status: 200, value: uploadResp)
                await MainActor.run {
                    self.recordActivity(client: clientDesc, action: "Uploaded", detail: targetFile.lastPathComponent, mutated: true)
                }

            case ("POST", "/api/v1/web-upload"):
                guard !snap.isReadOnly else {
                    try await Self.sendJSONError(connection, status: 403, message: "Wi-Fi sharing is currently Read-Only.")
                    return
                }
                let relDir = head.queryItems["dir"] ?? "/"
                let destDir = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: relDir)
                let contentType = head.headers["content-type"] ?? ""
                let uploadedNames = try await Self.receiveMultipartUpload(
                    stream: stream,
                    contentLength: head.contentLength,
                    contentTypeHeader: contentType,
                    destinationDirectory: destDir
                )
                try await Self.sendCodableJSON(connection, status: 200, value: ["uploaded": uploadedNames])
                if !uploadedNames.isEmpty {
                    let summary = uploadedNames.count == 1 ? uploadedNames[0] : "\(uploadedNames.count) files"
                    await MainActor.run {
                        self.recordActivity(client: clientDesc, action: "Uploaded (Web)", detail: summary, mutated: true)
                    }
                }

            case ("POST", "/api/v1/mkdir"):
                guard !snap.isReadOnly else {
                    try await Self.sendJSONError(connection, status: 403, message: "Read-only mode.")
                    return
                }
                let body = try await stream.readExact(head.contentLength)
                guard let dict = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let relPath = dict["path"] as? String
                else {
                    try await Self.sendJSONError(connection, status: 400, message: "Missing path.")
                    return
                }
                let targetDir = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: relPath)
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                try await Self.sendJSON(connection, status: 200, object: ["ok": true])
                await MainActor.run {
                    self.recordActivity(client: clientDesc, action: "Created Folder", detail: targetDir.lastPathComponent, mutated: true)
                }

            case ("POST", "/api/v1/rename"):
                guard !snap.isReadOnly else {
                    try await Self.sendJSONError(connection, status: 403, message: "Read-only mode.")
                    return
                }
                let body = try await stream.readExact(head.contentLength)
                guard let dict = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let fromPath = dict["fromPath"] as? String,
                      let toPath = dict["toPath"] as? String
                else {
                    try await Self.sendJSONError(connection, status: 400, message: "Missing fromPath/toPath.")
                    return
                }
                let fromURL = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: fromPath)
                let toURL = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: toPath)
                try FileManager.default.moveItem(at: fromURL, to: toURL)
                try await Self.sendJSON(connection, status: 200, object: ["ok": true])
                await MainActor.run {
                    self.recordActivity(client: clientDesc, action: "Renamed", detail: toURL.lastPathComponent, mutated: true)
                }

            case ("POST", "/api/v1/delete"):
                guard !snap.isReadOnly else {
                    try await Self.sendJSONError(connection, status: 403, message: "Read-only mode.")
                    return
                }
                let body = try await stream.readExact(head.contentLength)
                guard let dict = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let relPath = dict["path"] as? String
                else {
                    try await Self.sendJSONError(connection, status: 400, message: "Missing path.")
                    return
                }
                let targetURL = try Self.resolveSafeURL(root: snap.sharedRoot, relativePath: relPath)
                guard targetURL.standardizedFileURL.path != snap.sharedRoot.standardizedFileURL.path else {
                    try await Self.sendJSONError(connection, status: 403, message: "Cannot delete shared root.")
                    return
                }
                try FileBrowserService.removeItem(at: targetURL, permanentlyIfTrashUnavailable: true)
                try await Self.sendJSON(connection, status: 200, object: ["ok": true])
                await MainActor.run {
                    self.recordActivity(client: clientDesc, action: "Deleted", detail: targetURL.lastPathComponent, mutated: true)
                }

            default:
                try await Self.sendJSONError(connection, status: 404, message: "Endpoint not found.")
            }
        } catch let httpErr as HTTPHandleError {
            try? await Self.sendJSONError(connection, status: httpErr.status, message: httpErr.message)
        } catch {
            try? await Self.sendJSONError(connection, status: 500, message: error.localizedDescription)
        }
    }

    // MARK: - Path Sandboxing & Search

    private nonisolated static func resolveSafeURL(root: URL, relativePath: String) throws -> URL {
        let stdRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" {
            return stdRoot
        }
        let cleanSegments = trimmed
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." }

        if cleanSegments.contains("..") {
            throw HTTPHandleError(status: 403, message: "Path traversal rejected.")
        }

        var cursor = stdRoot
        for seg in cleanSegments {
            cursor = cursor.appendingPathComponent(seg)
        }
        let resolved = cursor.standardizedFileURL
        guard resolved.path == stdRoot.path || resolved.path.hasPrefix(stdRoot.path + "/") else {
            throw HTTPHandleError(status: 403, message: "Path outside shared folder.")
        }
        return resolved
    }

    private nonisolated static func relativePath(of url: URL, under root: URL) -> String {
        let r = root.resolvingSymlinksInPath().standardizedFileURL.path
        let p = url.resolvingSymlinksInPath().standardizedFileURL.path
        if p == r { return "/" }
        if p.hasPrefix(r + "/") {
            return String(p.dropFirst(r.count))
        }
        return "/\(url.lastPathComponent)"
    }

    private nonisolated static func runLocalDeepSearch(
        sharedRoot: URL,
        searchRoot: URL,
        query: String,
        showHidden: Bool,
        maxResults: Int
    ) -> [LANFileEntryDTO] {
        guard !query.isEmpty else { return [] }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .totalFileSizeKey, .contentModificationDateKey, .isHiddenKey]
        let opts: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        guard let enumerator = fm.enumerator(at: searchRoot, includingPropertiesForKeys: keys, options: opts) else {
            return []
        }

        var results: [LANFileEntryDTO] = []
        let resolvedSearchRoot = searchRoot.resolvingSymlinksInPath().standardizedFileURL
        let basePath = resolvedSearchRoot.path
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasPrefix(".unibridge.") && name.hasSuffix(".part") { continue }
            guard name.localizedCaseInsensitiveContains(query) else { continue }

            let rv = try? url.resourceValues(forKeys: Set(keys))
            let isDir = (rv?.isDirectory ?? false) && !(rv?.isPackage ?? false)
            let size = isDir ? 0 : Int64(rv?.fileSize ?? rv?.totalFileSize ?? 0)
            let mod = rv?.contentModificationDate ?? .distantPast
            let isHidden = rv?.isHidden ?? name.hasPrefix(".")
            let apiPath = relativePath(of: url, under: sharedRoot)
            let urlPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            let relDisplay = urlPath.hasPrefix(basePath + "/")
                ? String(urlPath.dropFirst(basePath.count + 1))
                : name

            results.append(LANFileEntryDTO(
                name: name,
                path: apiPath,
                isDirectory: isDir,
                size: size,
                modifiedEpoch: mod == .distantPast ? 0 : Int64(mod.timeIntervalSince1970),
                isHidden: isHidden,
                relativeSearchPath: relDisplay
            ))
            if results.count >= maxResults { break }
        }
        return results
    }

    // MARK: - Streaming Transfer Handlers

    private nonisolated static func streamDownloadFile(
        connection: NWConnection,
        fileURL: URL,
        rangeHeader: String?
    ) async throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let totalSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        var startOffset: Int64 = 0
        var endOffset: Int64 = max(0, totalSize - 1)
        var isPartial = false

        if let rangeHeader, rangeHeader.lowercased().hasPrefix("bytes="), totalSize > 0 {
            let spec = String(rangeHeader.dropFirst("bytes=".count))
            let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                if let s = Int64(parts[0]) {
                    startOffset = max(0, min(s, totalSize - 1))
                    if let e = Int64(parts[1]) {
                        endOffset = max(startOffset, min(e, totalSize - 1))
                    }
                    isPartial = true
                }
            }
        }

        let lengthToSend: Int64 = totalSize == 0 ? 0 : (endOffset - startOffset + 1)
        let escapedName = fileURL.lastPathComponent.replacingOccurrences(of: "\"", with: "_")
        var headerLines = [
            isPartial ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK",
            "Content-Type: application/octet-stream",
            "Content-Length: \(lengthToSend)",
            "Accept-Ranges: bytes",
            "Content-Disposition: attachment; filename=\"\(escapedName)\"",
            "Connection: close"
        ]
        if isPartial {
            headerLines.append("Content-Range: bytes \(startOffset)-\(endOffset)/\(totalSize)")
        }
        let headerString = headerLines.joined(separator: "\r\n") + "\r\n\r\n"
        try await sendRaw(connection, Data(headerString.utf8))

        guard lengthToSend > 0 else { return }

        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { try? fh.close() }
        if startOffset > 0 {
            try fh.seek(toOffset: UInt64(startOffset))
        }

        var remaining = lengthToSend
        let chunkLimit = 262_144
        while remaining > 0 {
            let toRead = Int(min(Int64(chunkLimit), remaining))
            guard let chunk = try fh.read(upToCount: toRead), !chunk.isEmpty else {
                break
            }
            try await sendRaw(connection, chunk)
            remaining -= Int64(chunk.count)
        }
    }

    private nonisolated static func receiveRawUpload(
        stream: ConnectionByteStream,
        contentLength: Int64,
        destinationURL: URL,
        expectedSHA256: String?,
        modifiedDate: Date?
    ) async throws -> LANUploadResponse {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let partURL = parentDir.appendingPathComponent(".unibridge.\(UUID().uuidString).part")
        fm.createFile(atPath: partURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: partURL)
        var hasher = SHA256()

        do {
            var remaining = max(0, contentLength)
            while remaining > 0 {
                let chunk = try await stream.readChunk(maxBytes: Int(min(Int64(262_144), remaining)))
                guard let chunk, !chunk.isEmpty else {
                    throw HTTPHandleError(status: 400, message: "Upload stream truncated prematurely.")
                }
                try fh.write(contentsOf: chunk)
                hasher.update(data: chunk)
                remaining -= Int64(chunk.count)
            }
            try fh.synchronize()
            try fh.close()

            let actualSHA = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            if let expectedSHA256, !expectedSHA256.isEmpty,
               actualSHA.caseInsensitiveCompare(expectedSHA256) != .orderedSame
            {
                try? fm.removeItem(at: partURL)
                throw HTTPHandleError(
                    status: 422,
                    message: "SHA-256 verification failed on receiver (expected \(expectedSHA256.prefix(12))..., got \(actualSHA.prefix(12))...)."
                )
            }

            if let modifiedDate {
                try? fm.setAttributes([.modificationDate: modifiedDate], ofItemAtPath: partURL.path)
            }
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: partURL, to: destinationURL)

            let size = (try? fm.attributesOfItem(atPath: destinationURL.path)[.size] as? NSNumber)?.int64Value ?? contentLength
            return LANUploadResponse(path: destinationURL.lastPathComponent, size: size, sha256: actualSHA)
        } catch {
            try? fh.close()
            try? fm.removeItem(at: partURL)
            throw error
        }
    }

    private nonisolated static func receiveMultipartUpload(
        stream: ConnectionByteStream,
        contentLength: Int64,
        contentTypeHeader: String,
        destinationDirectory: URL
    ) async throws -> [String] {
        guard let boundary = parseMultipartBoundary(from: contentTypeHeader) else {
            throw HTTPHandleError(status: 400, message: "Missing multipart boundary.")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let spoolURL = fm.temporaryDirectory.appendingPathComponent("unibridge-spool-\(UUID().uuidString).tmp")
        fm.createFile(atPath: spoolURL.path, contents: nil)
        defer { try? fm.removeItem(at: spoolURL) }

        let spoolWriter = try FileHandle(forWritingTo: spoolURL)
        var remaining = max(0, contentLength)
        while remaining > 0 {
            let chunk = try await stream.readChunk(maxBytes: Int(min(Int64(262_144), remaining)))
            guard let chunk, !chunk.isEmpty else {
                try? spoolWriter.close()
                throw HTTPHandleError(status: 400, message: "Upload body truncated.")
            }
            try spoolWriter.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
        try spoolWriter.synchronize()
        try spoolWriter.close()

        return try parseMultipartSpoolFile(
            spoolURL: spoolURL,
            boundary: boundary,
            destinationDirectory: destinationDirectory
        )
    }

    private nonisolated static func parseMultipartSpoolFile(
        spoolURL: URL,
        boundary: String,
        destinationDirectory: URL
    ) throws -> [String] {
        let data = try Data(contentsOf: spoolURL, options: .mappedIfSafe)
        let boundaryMarker = Data("--\(boundary)".utf8)
        let crlfCrlf = Data("\r\n\r\n".utf8)
        var uploaded: [String] = []

        var searchStart = data.startIndex
        while let startBoundaryRange = data.range(of: boundaryMarker, in: searchStart..<data.endIndex) {
            var partStart = startBoundaryRange.upperBound
            if data[partStart...].starts(with: Data("--".utf8)) {
                break
            }
            if data[partStart...].starts(with: Data("\r\n".utf8)) {
                partStart = data.index(partStart, offsetBy: 2)
            }
            guard let headerEnd = data.range(of: crlfCrlf, in: partStart..<data.endIndex) else {
                break
            }
            let partHeaderStr = String(data: data[partStart..<headerEnd.lowerBound], encoding: .utf8) ?? ""
            let bodyStart = headerEnd.upperBound

            guard let nextBoundary = data.range(of: boundaryMarker, in: bodyStart..<data.endIndex) else {
                break
            }
            var bodyEnd = nextBoundary.lowerBound
            if bodyEnd >= data.index(bodyStart, offsetBy: 2),
               data[data.index(bodyEnd, offsetBy: -2)..<bodyEnd] == Data("\r\n".utf8)
            {
                bodyEnd = data.index(bodyEnd, offsetBy: -2)
            }

            if let filename = parseDispositionFilename(from: partHeaderStr), !filename.isEmpty {
                let safeName = (filename as NSString).lastPathComponent
                if FileBrowserService.isValidFileName(safeName) {
                    let target = FileBrowserService.uniqueDestinationURL(
                        for: destinationDirectory.appendingPathComponent(safeName)
                    )
                    try data[bodyStart..<bodyEnd].write(to: target, options: .atomic)
                    uploaded.append(target.lastPathComponent)
                }
            }
            searchStart = nextBoundary.lowerBound
        }
        return uploaded
    }

    // MARK: - Parsing & Response Utilities

    private struct HTTPHead {
        let method: String
        let path: String
        let queryItems: [String: String]
        let headers: [String: String]
        let contentLength: Int64
    }

    private nonisolated static func parseHTTPHead(_ headerData: Data) -> HTTPHead? {
        guard let raw = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            return nil
        }
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        let comps = URLComponents(string: rawTarget)
        let path = comps?.path ?? rawTarget
        var queryMap: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            queryMap[item.name] = item.value ?? ""
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }
        let contentLength = Int64(headers["content-length"] ?? "0") ?? 0
        return HTTPHead(method: method, path: path, queryItems: queryMap, headers: headers, contentLength: contentLength)
    }

    private nonisolated static func extractToken(from head: HTTPHead) -> String? {
        if let auth = head.headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
            return String(auth.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
        }
        if let headerTok = head.headers["x-unibridge-token"], !headerTok.isEmpty {
            return headerTok
        }
        if let qTok = head.queryItems["token"], !qTok.isEmpty {
            return qTok
        }
        if let cookie = head.headers["cookie"] {
            for part in cookie.split(separator: ";") {
                let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                if kv.count == 2 && kv[0] == "unibridge_token" {
                    return String(kv[1])
                }
            }
        }
        return nil
    }

    private nonisolated static func parseMultipartBoundary(from contentType: String) -> String? {
        for part in contentType.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var value = String(trimmed.dropFirst("boundary=".count))
                if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value
            }
        }
        return nil
    }

    private nonisolated static func parseDispositionFilename(from partHeaders: String) -> String? {
        for line in partHeaders.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("content-disposition:") {
                for segment in line.split(separator: ";") {
                    let trimmed = segment.trimmingCharacters(in: .whitespaces)
                    if trimmed.lowercased().hasPrefix("filename=") {
                        var name = String(trimmed.dropFirst("filename=".count))
                        if name.hasPrefix("\"") && name.hasSuffix("\"") && name.count >= 2 {
                            name = String(name.dropFirst().dropLast())
                        }
                        return name
                    }
                }
            }
        }
        return nil
    }

    private nonisolated static func sendRaw(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private nonisolated static func sendResponse(
        _ connection: NWConnection,
        status: Int,
        contentType: String,
        body: Data,
        extraHeaders: [(String, String)] = []
    ) async throws {
        let reason = httpReason(for: status)
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close"
        ]
        for (k, v) in extraHeaders {
            lines.append("\(k): \(v)")
        }
        var payload = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        payload.append(body)
        try await sendRaw(connection, payload)
    }

    private nonisolated static func sendCodableJSON<T: Encodable>(_ connection: NWConnection, status: Int, value: T) async throws {
        let data = try JSONEncoder().encode(value)
        try await sendResponse(connection, status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    private nonisolated static func sendJSON(_ connection: NWConnection, status: Int, object: Any) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await sendResponse(connection, status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    private nonisolated static func sendJSONError(_ connection: NWConnection, status: Int, message: String) async throws {
        try await sendJSON(connection, status: status, object: ["error": message])
    }

    private nonisolated static func sendError(_ connection: NWConnection, status: Int, message: String) async throws {
        try await sendResponse(connection, status: status, contentType: "text/plain; charset=utf-8", body: Data(message.utf8))
    }

    private nonisolated static func httpReason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 422: return "Unprocessable Entity"
        default: return "Error"
        }
    }

    private nonisolated static func remoteEndpointDescription(_ endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            return "\(host)"
        default:
            return "LAN Client"
        }
    }

    // MARK: - Embedded Mobile & Browser Web Portal

    private nonisolated static func loginHTML(errorNotice: Bool) -> String {
        let errHTML = errorNotice ? "<p class='err'>Invalid pairing token. Check the code in UniBridge.</p>" : ""
        return """
        <!doctype html>
        <html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>UniBridge Wi-Fi Pair</title>
        <style>
          body{margin:0;font-family:-apple-system,system-ui,sans-serif;background:#0d1117;color:#e6edf3;display:flex;align-items:center;justify-content:center;min-height:100vh;padding:20px}
          .card{max-width:380px;width:100%;background:#161b22;border:1px solid #30363d;border-radius:16px;padding:24px;box-sizing:border-box}
          h1{margin:0 0 8px;font-size:20px} p{color:#8b949e;font-size:14px;line-height:1.45}
          .err{color:#f85149;font-weight:600}
          input{width:100%;box-sizing:border-box;padding:12px;border-radius:10px;border:1px solid #30363d;background:#0d1117;color:#fff;font-size:16px;margin:14px 0}
          button{width:100%;padding:12px;border:none;border-radius:10px;background:#2f81f7;color:#fff;font-size:15px;font-weight:600;cursor:pointer}
        </style></head><body>
        <div class="card">
          <h1>UniBridge Wi-Fi Portal</h1>
          <p>Scan the QR code in UniBridge or enter the pairing token shown on screen.</p>
          \(errHTML)
          <form method="get" action="/">
            <input type="text" name="token" placeholder="Pairing token (e.g. 482910-a1b2)" required autofocus>
            <button type="submit">Connect</button>
          </form>
        </div></body></html>
        """
    }

    private nonisolated static func mobilePortalHTML(deviceName: String, sharedName: String, isReadOnly: Bool) -> String {
        let escapedDev = deviceName.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let escapedRoot = sharedName.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let uploadBlock = isReadOnly
            ? "<div class='pill ro'>Read-Only Share</div>"
            : """
              <label class="upload-btn">
                <input id="fileInput" type="file" multiple hidden>
                + Upload Photos / Files
              </label>
              <button class="sec-btn" onclick="createFolder()">+ Folder</button>
              """
        return """
        <!doctype html>
        <html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>UniBridge — \(escapedDev)</title>
        <style>
          :root{color-scheme:dark}
          body{margin:0;font-family:-apple-system,system-ui,sans-serif;background:#0d1117;color:#e6edf3}
          header{position:sticky;top:0;z-index:10;background:#161b22ee;backdrop-filter:blur(10px);border-bottom:1px solid #30363d;padding:12px 16px}
          .top{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}
          .title{font-weight:700;font-size:16px} .sub{font-size:12px;color:#8b949e}
          .actions{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-top:10px}
          .upload-btn,.sec-btn{display:inline-flex;align-items:center;gap:6px;padding:8px 14px;border-radius:10px;font-size:13px;font-weight:600;cursor:pointer;border:1px solid #30363d}
          .upload-btn{background:#2f81f7;border-color:#2f81f7;color:#fff}
          .sec-btn{background:#21262d;color:#e6edf3}
          .pill.ro{background:#3d2b10;color:#f0883e;padding:6px 10px;border-radius:999px;font-size:12px;font-weight:600}
          .crumbs{display:flex;gap:6px;align-items:center;overflow-x:auto;padding:10px 16px 0;font-size:13px;color:#8b949e}
          .crumbs button{background:none;border:none;color:#58a6ff;padding:2px 4px;font-size:13px;cursor:pointer}
          .search-wrap{padding:10px 16px}
          .search-wrap input{width:100%;box-sizing:border-box;padding:10px 12px;border-radius:10px;border:1px solid #30363d;background:#161b22;color:#e6edf3;font-size:14px}
          #progWrap{display:none;margin:0 16px 10px;background:#161b22;border:1px solid #30363d;border-radius:10px;padding:10px 12px}
          progress{width:100%;height:8px}
          .list{padding:6px 12px 40px;display:flex;flex-direction:column;gap:8px}
          .row{display:flex;align-items:center;gap:12px;background:#161b22;border:1px solid #30363d;border-radius:12px;padding:10px 12px}
          .thumb{width:42px;height:42px;border-radius:8px;background:#21262d;display:flex;align-items:center;justify-content:center;overflow:hidden;flex-shrink:0;font-size:20px}
          .thumb img{width:100%;height:100%;object-fit:cover}
          .meta{flex:1;min-width:0} .name{font-weight:600;font-size:14px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
          .info{font-size:12px;color:#8b949e;margin-top:2px}
          .dl{background:#21262d;color:#e6edf3;text-decoration:none;border:1px solid #30363d;padding:7px 11px;border-radius:8px;font-size:12px;font-weight:600;flex-shrink:0}
          .empty{text-align:center;color:#8b949e;padding:40px 16px;font-size:14px}
        </style></head><body>
        <header>
          <div class="top">
            <div>
              <div class="title">UniBridge v3.0 — \(escapedDev)</div>
              <div class="sub">Shared folder: \(escapedRoot)</div>
            </div>
            <button class="sec-btn" onclick="loadDir(curPath)">Refresh</button>
          </div>
          <div class="actions">\(uploadBlock)</div>
        </header>
        <div class="crumbs" id="crumbs"></div>
        <div class="search-wrap"><input id="q" placeholder="Filter or search..." oninput="onSearch()"></div>
        <div id="progWrap"><div id="progText" class="sub" style="margin-bottom:6px">Uploading...</div><progress id="progBar" value="0" max="100"></progress></div>
        <div class="list" id="list"></div>
        <script>
        let curPath = '/';
        const imgExts = new Set(['jpg','jpeg','png','gif','webp','heic','heif','bmp','svg']);
        function fmtSize(b){ if(!b)return '0 B'; const u=['B','KB','MB','GB']; let i=0; while(b>=1024&&i<3){b/=1024;i++} return b.toFixed(i?1:0)+' '+u[i]; }
        function renderCrumbs(){
          const c = document.getElementById('crumbs'); c.innerHTML='';
          const parts = curPath.split('/').filter(Boolean);
          const rootBtn = document.createElement('button'); rootBtn.textContent='Home'; rootBtn.onclick=()=>loadDir('/'); c.appendChild(rootBtn);
          let acc='';
          for(const p of parts){ acc+='/'+p; const target=acc; const sep=document.createElement('span'); sep.textContent='/'; c.appendChild(sep);
            const b=document.createElement('button'); b.textContent=p; b.onclick=()=>loadDir(target); c.appendChild(b); }
        }
        async function loadDir(path){
          curPath = path || '/'; renderCrumbs();
          const res = await fetch('/api/v1/list?path='+encodeURIComponent(curPath));
          const items = await res.json(); renderItems(items);
        }
        let searchTimer=null;
        function onSearch(){
          clearTimeout(searchTimer);
          const q = document.getElementById('q').value.trim();
          if(!q){ loadDir(curPath); return; }
          searchTimer = setTimeout(async ()=>{
            const res = await fetch('/api/v1/search?path='+encodeURIComponent(curPath)+'&query='+encodeURIComponent(q));
            renderItems(await res.json());
          }, 220);
        }
        function renderItems(items){
          const el = document.getElementById('list'); el.innerHTML='';
          if(!items.length){ el.innerHTML='<div class="empty">No files found here</div>'; return; }
          for(const it of items){
            const row = document.createElement('div'); row.className='row';
            const ext = it.name.split('.').pop().toLowerCase();
            const th = document.createElement('div'); th.className='thumb';
            if(it.isDirectory){ th.textContent='📁'; }
            else if(imgExts.has(ext)){ th.innerHTML='<img loading="lazy" src="/api/v1/thumbnail?maxPx=160&path='+encodeURIComponent(it.path)+'">'; }
            else { th.textContent='📄'; }
            const meta = document.createElement('div'); meta.className='meta';
            const name = document.createElement('div'); name.className='name'; name.textContent=it.name;
            const info = document.createElement('div'); info.className='info';
            info.textContent = (it.isDirectory ? 'Folder' : fmtSize(it.size)) + (it.relativeSearchPath ? ' • '+it.relativeSearchPath : '');
            meta.appendChild(name); meta.appendChild(info);
            row.appendChild(th); row.appendChild(meta);
            if(it.isDirectory){
              row.style.cursor='pointer'; row.onclick=()=>loadDir(it.path);
              const openBtn = document.createElement('span'); openBtn.className='dl'; openBtn.textContent='Open'; row.appendChild(openBtn);
            } else {
              const a = document.createElement('a'); a.className='dl'; a.textContent='Download';
              a.href='/api/v1/download?path='+encodeURIComponent(it.path); row.appendChild(a);
            }
            el.appendChild(row);
          }
        }
        const inp = document.getElementById('fileInput');
        if(inp){
          inp.addEventListener('change', ()=>{
            if(!inp.files.length) return;
            const fd = new FormData();
            for(const f of inp.files) fd.append('files', f, f.name);
            const pw = document.getElementById('progWrap'), pb = document.getElementById('progBar'), pt = document.getElementById('progText');
            pw.style.display='block'; pb.value=0; pt.textContent='Uploading '+inp.files.length+' file(s)...';
            const xhr = new XMLHttpRequest();
            xhr.open('POST', '/api/v1/web-upload?dir='+encodeURIComponent(curPath));
            xhr.upload.onprogress = e => { if(e.lengthComputable){ const pct=Math.round(e.loaded*100/e.total); pb.value=pct; pt.textContent='Uploading... '+pct+'%'; } };
            xhr.onload = () => { pw.style.display='none'; inp.value=''; loadDir(curPath); };
            xhr.onerror = () => { pt.textContent='Upload failed'; };
            xhr.send(fd);
          });
        }
        async function createFolder(){
          const name = prompt('New folder name:'); if(!name) return;
          const p = curPath==='/' ? '/'+name : curPath+'/'+name;
          await fetch('/api/v1/mkdir',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({path:p})});
          loadDir(curPath);
        }
        loadDir('/');
        </script></body></html>
        """
    }
}

private struct HTTPHandleError: Error {
    let status: Int
    let message: String
}

private final class ResumeOnceBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func resume(returning value: Value, via continuation: CheckedContinuation<Value, Error>) {
        let shouldResume = lock.withLock {
            if done { return false }
            done = true
            return true
        }
        if shouldResume {
            continuation.resume(returning: value)
        }
    }

    func resume(throwing error: Error, via continuation: CheckedContinuation<Value, Error>) {
        let shouldResume = lock.withLock {
            if done { return false }
            done = true
            return true
        }
        if shouldResume {
            continuation.resume(throwing: error)
        }
    }
}

private final class ConnectionByteStream: @unchecked Sendable {
    private let connection: NWConnection
    private var buffer = Data()
    private var eof = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func readUntilHeaderEnd(maxHeaderBytes: Int) async throws -> Data? {
        let marker = Data("\r\n\r\n".utf8)
        while true {
            if let range = buffer.range(of: marker) {
                let head = Data(buffer[..<range.lowerBound])
                buffer.removeSubrange(..<range.upperBound)
                return head
            }
            if buffer.count > maxHeaderBytes {
                throw HTTPHandleError(status: 431, message: "Request headers too large.")
            }
            guard let chunk = try await receiveNextChunk(), !chunk.isEmpty else {
                return nil
            }
            buffer.append(chunk)
        }
    }

    func readChunk(maxBytes: Int) async throws -> Data? {
        if !buffer.isEmpty {
            let take = min(maxBytes, buffer.count)
            let out = Data(buffer.prefix(take))
            buffer.removeFirst(take)
            return out
        }
        if eof { return nil }
        guard let next = try await receiveNextChunk(), !next.isEmpty else {
            return nil
        }
        if next.count <= maxBytes {
            return next
        }
        let out = Data(next.prefix(maxBytes))
        buffer.append(next.dropFirst(maxBytes))
        return out
    }

    func readExact(_ count: Int64) async throws -> Data {
        var collected = Data()
        var remaining = max(0, count)
        while remaining > 0 {
            guard let chunk = try await readChunk(maxBytes: Int(min(Int64(262_144), remaining))), !chunk.isEmpty else {
                throw HTTPHandleError(status: 400, message: "Unexpected EOF while reading body.")
            }
            collected.append(chunk)
            remaining -= Int64(chunk.count)
        }
        return collected
    }

    private func receiveNextChunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if isComplete {
                    self.eof = true
                }
                continuation.resume(returning: data)
            }
        }
    }
}
