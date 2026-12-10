import Darwin
import Foundation

public struct LANPeerInfo: Codable, Sendable {
    public let peerId: String
    public let deviceName: String
    public let platform: String
    public let version: String
    public let sharedRootName: String
    public let isReadOnly: Bool
    public let totalBytes: Int64
    public let availableBytes: Int64

    public init(
        peerId: String,
        deviceName: String,
        platform: String,
        version: String,
        sharedRootName: String,
        isReadOnly: Bool,
        totalBytes: Int64,
        availableBytes: Int64
    ) {
        self.peerId = peerId
        self.deviceName = deviceName
        self.platform = platform
        self.version = version
        self.sharedRootName = sharedRootName
        self.isReadOnly = isReadOnly
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }
}

public struct LANFileEntryDTO: Codable, Sendable {
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedEpoch: Int64
    public let isHidden: Bool
    public let relativeSearchPath: String?

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64,
        modifiedEpoch: Int64,
        isHidden: Bool,
        relativeSearchPath: String? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedEpoch = modifiedEpoch
        self.isHidden = isHidden
        self.relativeSearchPath = relativeSearchPath
    }
}

public struct LANHashResponse: Codable, Sendable {
    public let path: String
    public let size: Int64
    public let sha256: String
}

public struct LANUploadResponse: Codable, Sendable {
    public let path: String
    public let size: Int64
    public let sha256: String
}

public struct PairedLANPeer: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var name: String
    public var baseURL: String
    public var token: String
    public var platform: String
    public var isReadOnly: Bool
    public var totalBytes: Int64
    public var availableBytes: Int64
    public var isOnline: Bool

    public init(
        id: String,
        name: String,
        baseURL: String,
        token: String,
        platform: String = "macOS",
        isReadOnly: Bool = false,
        totalBytes: Int64 = 0,
        availableBytes: Int64 = 0,
        isOnline: Bool = true
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.token = token
        self.platform = platform
        self.isReadOnly = isReadOnly
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.isOnline = isOnline
    }

    public func toStorageEndpoint() -> StorageEndpoint {
        StorageEndpoint(
            id: "wifi::\(id)",
            platform: .wifiLAN,
            name: "\(name) (Wi-Fi)",
            subtitle: "\(platform) • \(baseURL)",
            detailBadge: isOnline ? (isReadOnly ? "Wi-Fi Read-Only" : "Wi-Fi LAN") : "Offline",
            totalBytes: totalBytes,
            availableBytes: availableBytes,
            isReadOnly: isReadOnly,
            requiresAttention: !isOnline,
            statusMessage: isOnline ? nil : "LAN peer '\(name)' is offline or unreachable.",
            rootLocation: .wifi(peerID: id, baseURL: baseURL, token: token, path: "/"),
            wifiPeerID: id,
            wifiBaseURL: baseURL,
            wifiToken: token
        )
    }
}

public struct DiscoveredLANPeer: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let host: String
    public let port: UInt16
    public let platform: String
    public let version: String
    public let lastSeen: Date

    public var baseURL: String {
        "http://\(host):\(port)"
    }

    public init(
        id: String,
        name: String,
        host: String,
        port: UInt16,
        platform: String,
        version: String,
        lastSeen: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.platform = platform
        self.version = version
        self.lastSeen = lastSeen
    }
}

public struct LANActivityItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let clientAddress: String
    public let action: String
    public let detail: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        clientAddress: String,
        action: String,
        detail: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.clientAddress = clientAddress
        self.action = action
        self.detail = detail
    }
}

public struct LANNetworkInterface: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let address: String

    public init(name: String, address: String) {
        self.id = "\(name):\(address)"
        self.name = name
        self.address = address
    }
}

public enum LANPairingHelper {
    public static func parsePairingString(_ raw: String) -> (baseURL: String, token: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let normalized: String
        if !trimmed.contains("://") {
            normalized = "http://\(trimmed)"
        } else {
            normalized = trimmed
        }

        guard let comps = URLComponents(string: normalized) else { return nil }

        if comps.scheme?.lowercased() == "unibridge" {
            let items = comps.queryItems ?? []
            guard let host = items.first(where: { $0.name == "host" })?.value,
                  let port = items.first(where: { $0.name == "port" })?.value,
                  let token = items.first(where: { $0.name == "token" })?.value,
                  !host.isEmpty, !token.isEmpty
            else { return nil }
            return ("http://\(host):\(port)", token)
        }

        guard let host = comps.host, !host.isEmpty else { return nil }
        let portPart = comps.port.map { ":\($0)" } ?? ""
        let scheme = comps.scheme ?? "http"
        let token = comps.queryItems?.first(where: { $0.name == "token" })?.value ?? ""
        return ("\(scheme)://\(host)\(portPart)", token)
    }

    public static func makePairingToken() -> String {
        let digits = (0..<6).map { _ in String(Int.random(in: 0...9)) }.joined()
        let suffix = UUID().uuidString.prefix(4).lowercased()
        return "\(digits)-\(suffix)"
    }

    public static func localIPv4Interfaces() -> [LANNetworkInterface] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [LANNetworkInterface] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let iface = current.pointee
            let flags = Int32(iface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback,
               let addr = iface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET)
            {
                let name = String(cString: iface.ifa_name)
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if rc == 0 {
                    let ip = String(decoding: hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !ip.hasPrefix("169.254.") && !ip.hasPrefix("127.") {
                        results.append(LANNetworkInterface(name: name, address: ip))
                    }
                }
            }
            cursor = iface.ifa_next
        }

        return results.sorted { lhs, rhs in
            let score: (String) -> Int = { name in
                if name == "en0" { return 0 }
                if name == "en1" { return 1 }
                if name.hasPrefix("en") { return 2 }
                return 3
            }
            let s1 = score(lhs.name)
            let s2 = score(rhs.name)
            if s1 != s2 { return s1 < s2 }
            return lhs.address < rhs.address
        }
    }
}
