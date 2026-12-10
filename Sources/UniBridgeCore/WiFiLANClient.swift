import Foundation

public enum WiFiLANError: LocalizedError, Sendable {
    case invalidURL
    case unauthorized
    case serverError(Int, String)
    case networkError(String)
    case checksumMismatch(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid Wi-Fi/LAN peer URL."
        case .unauthorized:
            return "Authentication failed. Check the pairing token/PIN."
        case .serverError(let code, let msg):
            return msg.isEmpty ? "Peer returned HTTP \(code)." : msg
        case .networkError(let msg):
            return msg
        case .checksumMismatch(let msg):
            return msg
        case .cancelled:
            return "Transfer cancelled."
        }
    }
}

/// Async HTTP/1.1 client for communicating with paired UniBridge Wi-Fi/LAN peers (macOS or Windows).
public final class WiFiLANClient: @unchecked Sendable {
    public static let shared = WiFiLANClient()

    private let session: URLSession
    private let thumbSession: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60 * 60 * 6
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)

        let tcfg = URLSessionConfiguration.ephemeral
        tcfg.timeoutIntervalForRequest = 8
        tcfg.timeoutIntervalForResource = 12
        self.thumbSession = URLSession(configuration: tcfg)
    }

    public func fetchInfo(baseURL: String, token: String) async throws -> LANPeerInfo {
        let req = try buildRequest(baseURL: baseURL, path: "/api/v1/info", queryItems: [], token: token, method: "GET")
        let (data, resp) = try await session.data(for: req)
        try validateHTTPResponse(resp, data: data)
        return try JSONDecoder().decode(LANPeerInfo.self, from: data)
    }

    public func listDirectory(
        peerID: String,
        baseURL: String,
        token: String,
        path: String,
        showHidden: Bool,
        sortBy: SortField,
        ascending: Bool
    ) async throws -> [BrowserEntry] {
        let req = try buildRequest(
            baseURL: baseURL,
            path: "/api/v1/list",
            queryItems: [
                URLQueryItem(name: "path", value: path),
                URLQueryItem(name: "showHidden", value: showHidden ? "1" : "0")
            ],
            token: token,
            method: "GET"
        )
        let (data, resp) = try await session.data(for: req)
        try validateHTTPResponse(resp, data: data)
        let dtos = try JSONDecoder().decode([LANFileEntryDTO].self, from: data)
        let entries = dtos.compactMap { dto -> BrowserEntry? in
            if !showHidden && dto.isHidden { return nil }
            return Self.toBrowserEntry(dto: dto, peerID: peerID, baseURL: baseURL, token: token)
        }
        return FormattingHelpers.sortBrowserEntries(entries, by: sortBy, ascending: ascending)
    }

    public func createDirectory(baseURL: String, token: String, remotePath: String) async throws {
        var req = try buildRequest(baseURL: baseURL, path: "/api/v1/mkdir", queryItems: [], token: token, method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["path": remotePath])
        let (data, resp) = try await session.data(for: req)
        try validateHTTPResponse(resp, data: data)
    }

    public func rename(baseURL: String, token: String, fromPath: String, toPath: String) async throws {
        var req = try buildRequest(baseURL: baseURL, path: "/api/v1/rename", queryItems: [], token: token, method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["fromPath": fromPath, "toPath": toPath])
        let (data, resp) = try await session.data(for: req)
        try validateHTTPResponse(resp, data: data)
    }

    public func delete(baseURL: String, token: String, remotePath: String) async throws {
        var req = try buildRequest(baseURL: baseURL, path: "/api/v1/delete", queryItems: [], token: token, method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["path": remotePath])
        let (data, resp) = try await session.data(for: req)
        try validateHTTPResponse(resp, data: data)
    }

    public func fetchThumbnail(
        peerID: String,
        baseURL: String,
        token: String,
        remotePath: String,
        maxPixelSize: Int = 240
    ) async throws -> Data {
        _ = peerID
        let req = try buildRequest(
            baseURL: baseURL,
            path: "/api/v1/thumbnail",
            queryItems: [
                URLQueryItem(name: "path", value: remotePath),
                URLQueryItem(name: "maxPx", value: String(maxPixelSize))
            ],
            token: token,
            method: "GET"
        )
        let (data, resp) = try await thumbSession.data(for: req)
        try validateHTTPResponse(resp, data: data)
        return data
    }

    public func fetchRemoteSHA256(
        peerID: String,
        baseURL: String,
        token: String,
        remotePath: String
    ) async throws -> String {
        _ = peerID
        let req = try buildRequest(
            baseURL: baseURL,
            path: "/api/v1/hash",
            queryItems: [URLQueryItem(name: "path", value: remotePath)],
            token: token,
            method: "GET"
        )
        let (data, resp) = try await session.data(for: req)
        try validateHTTPResponse(resp, data: data)
        let decoded = try JSONDecoder().decode(LANHashResponse.self, from: data)
        return decoded.sha256
    }

    public func deepSearch(
        peerID: String,
        baseURL: String,
        token: String,
        rootPath: String,
        query: String,
        showHidden: Bool,
        maxResults: Int = 300
    ) async throws -> [BrowserEntry] {
        let req = try buildRequest(
            baseURL: baseURL,
            path: "/api/v1/search",
            queryItems: [
                URLQueryItem(name: "path", value: rootPath),
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "showHidden", value: showHidden ? "1" : "0"),
                URLQueryItem(name: "maxResults", value: String(maxResults))
            ],
            token: token,
            method: "GET"
        )
        let (data, resp) = try await session.data(for: req)
        try validateHTTPResponse(resp, data: data)
        let dtos = try JSONDecoder().decode([LANFileEntryDTO].self, from: data)
        return dtos.map { Self.toBrowserEntry(dto: $0, peerID: peerID, baseURL: baseURL, token: token) }
    }

    public func downloadFile(
        baseURL: String,
        token: String,
        remotePath: String,
        toLocalURL localURL: URL,
        expectedSize: Int64,
        control: TransferControl,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let req = try buildRequest(
            baseURL: baseURL,
            path: "/api/v1/download",
            queryItems: [URLQueryItem(name: "path", value: remotePath)],
            token: token,
            method: "GET"
        )

        let (asyncBytes, resp) = try await session.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw WiFiLANError.networkError("Invalid HTTP response.")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw WiFiLANError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            throw WiFiLANError.serverError(http.statusCode, "Download failed with HTTP \(http.statusCode).")
        }

        FileManager.default.createFile(atPath: localURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(262_144)
        var downloaded: Int64 = 0

        for try await byte in asyncBytes {
            if control.isCancelled {
                throw WiFiLANError.cancelled
            }
            if control.isPaused {
                try await control.waitIfPaused()
            }
            buffer.append(byte)
            if buffer.count >= 262_144 {
                try handle.write(contentsOf: buffer)
                downloaded += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                onProgress(downloaded)
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            downloaded += Int64(buffer.count)
        }
        try handle.synchronize()
        onProgress(max(expectedSize, downloaded))
    }

    public func uploadFile(
        baseURL: String,
        token: String,
        fromLocalURL localURL: URL,
        remotePath: String,
        fileSize: Int64,
        expectedSHA256: String? = nil,
        modifiedDate: Date? = nil,
        control: TransferControl,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> LANUploadResponse {
        var req = try buildRequest(
            baseURL: baseURL,
            path: "/api/v1/upload",
            queryItems: [URLQueryItem(name: "path", value: remotePath)],
            token: token,
            method: "POST"
        )
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(String(max(0, fileSize)), forHTTPHeaderField: "Content-Length")
        if let expectedSHA256 {
            req.setValue(expectedSHA256, forHTTPHeaderField: "X-Expected-SHA256")
        }
        if let modifiedDate {
            req.setValue(String(Int64(modifiedDate.timeIntervalSince1970)), forHTTPHeaderField: "X-Modified-Epoch")
        }

        let delegate = UploadProgressDelegate(onProgress: onProgress)
        let uploadSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { uploadSession.finishTasksAndInvalidate() }

        let (data, resp): (Data, URLResponse) = try await withCheckedThrowingContinuation { continuation in
            let task = uploadSession.uploadTask(with: req, fromFile: localURL) { data, response, error in
                if let error {
                    if (error as NSError).code == NSURLErrorCancelled {
                        continuation.resume(throwing: WiFiLANError.cancelled)
                    } else {
                        continuation.resume(throwing: WiFiLANError.networkError(error.localizedDescription))
                    }
                    return
                }
                guard let response else {
                    continuation.resume(throwing: WiFiLANError.networkError("No response from peer."))
                    return
                }
                continuation.resume(returning: (data ?? Data(), response))
            }

            Task {
                var wasPaused = false
                while task.state == .running || task.state == .suspended {
                    if control.isCancelled {
                        task.cancel()
                        break
                    }
                    let pausedNow = control.isPaused
                    if pausedNow && !wasPaused {
                        task.suspend()
                        wasPaused = true
                    } else if !pausedNow && wasPaused {
                        task.resume()
                        wasPaused = false
                    }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
            }

            task.resume()
        }

        if control.isCancelled {
            throw WiFiLANError.cancelled
        }
        try validateHTTPResponse(resp, data: data)
        onProgress(fileSize)
        return try JSONDecoder().decode(LANUploadResponse.self, from: data)
    }

    private func buildRequest(
        baseURL: String,
        path: String,
        queryItems: [URLQueryItem],
        token: String,
        method: String
    ) throws -> URLRequest {
        let trimmedBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard var comps = URLComponents(string: trimmedBase) else {
            throw WiFiLANError.invalidURL
        }
        comps.path = path
        if !queryItems.isEmpty {
            comps.queryItems = queryItems
        }
        guard let url = comps.url else {
            throw WiFiLANError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw WiFiLANError.networkError("Invalid response.")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw msg.isEmpty ? WiFiLANError.unauthorized : WiFiLANError.serverError(http.statusCode, msg)
        }
        if http.statusCode == 422 {
            let msg = String(data: data, encoding: .utf8) ?? "SHA-256 verification failed on peer."
            throw WiFiLANError.checksumMismatch(msg)
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw WiFiLANError.serverError(http.statusCode, msg)
        }
    }

    public static func toBrowserEntry(
        dto: LANFileEntryDTO,
        peerID: String,
        baseURL: String,
        token: String
    ) -> BrowserEntry {
        BrowserEntry(
            id: "wifi::\(peerID)::\(dto.path)",
            name: dto.name,
            isDirectory: dto.isDirectory,
            isPackage: false,
            size: dto.isDirectory ? 0 : dto.size,
            modifiedDate: dto.modifiedEpoch > 0
                ? Date(timeIntervalSince1970: TimeInterval(dto.modifiedEpoch))
                : Date.distantPast,
            isHidden: dto.isHidden,
            location: .wifi(peerID: peerID, baseURL: baseURL, token: token, path: dto.path),
            remotePath: dto.path,
            relativeSearchPath: dto.relativeSearchPath
        )
    }
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Int64) -> Void

    init(onProgress: @escaping @Sendable (Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        onProgress(totalBytesSent)
    }
}
