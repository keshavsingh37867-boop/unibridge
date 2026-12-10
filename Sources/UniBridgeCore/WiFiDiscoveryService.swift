import Darwin
import Foundation
import Network

/// Discovers nearby UniBridge peers over Bonjour (`_unibridge._tcp`) and cross-platform UDP LAN beacons.
@MainActor
public final class WiFiDiscoveryService: ObservableObject {
    public static let udpBeaconPort: UInt16 = 47593

    @Published public private(set) var discoveredPeers: [DiscoveredLANPeer] = []
    @Published public private(set) var pairedPeers: [PairedLANPeer] = []

    private var bonjourBrowser: NWBrowser?
    private var udpSocketFD: Int32 = -1
    private var udpReadSource: DispatchSourceRead?
    private var beaconTask: Task<Void, Never>?
    private var pruneTask: Task<Void, Never>?
    private var selfPeerID: String = ""
    private var selfPortProvider: (() -> UInt16)?
    private let networkQueue = DispatchQueue(label: "com.keshav.UniBridge.wifidiscovery", qos: .utility)

    private struct UDPBeaconPayload: Codable {
        let peerId: String
        let name: String
        let platform: String
        let port: UInt16
        let version: String
    }

    public init() {
        loadSavedPairedPeers()
    }

    public func start(selfPeerID: String, serverPortProvider: @escaping () -> UInt16) {
        self.selfPeerID = selfPeerID
        self.selfPortProvider = serverPortProvider
        startBonjourBrowser()
        startUDPListener()
        startBeaconLoop()
        startPruneLoop()
    }

    public func stop() {
        bonjourBrowser?.cancel()
        bonjourBrowser = nil
        beaconTask?.cancel()
        beaconTask = nil
        pruneTask?.cancel()
        pruneTask = nil
        if let source = udpReadSource {
            source.cancel()
            udpReadSource = nil
            udpSocketFD = -1
        } else if udpSocketFD >= 0 {
            close(udpSocketFD)
            udpSocketFD = -1
        }
    }

    public func pairWithURLString(_ raw: String, manualToken: String? = nil) async throws -> PairedLANPeer {
        guard let parsed = LANPairingHelper.parsePairingString(raw) else {
            throw WiFiLANError.invalidURL
        }
        let token = (manualToken?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? parsed.token
        guard !token.isEmpty else {
            throw WiFiLANError.unauthorized
        }
        return try await pair(baseURL: parsed.baseURL, token: token)
    }

    public func pair(baseURL: String, token: String) async throws -> PairedLANPeer {
        let normalizedBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let info = try await WiFiLANClient.shared.fetchInfo(baseURL: normalizedBase, token: token)
        let peer = PairedLANPeer(
            id: info.peerId,
            name: info.deviceName,
            baseURL: normalizedBase,
            token: token,
            platform: info.platform,
            isReadOnly: info.isReadOnly,
            totalBytes: info.totalBytes,
            availableBytes: info.availableBytes,
            isOnline: true
        )
        upsertPairedPeer(peer)
        return peer
    }

    public func removePairedPeer(_ peer: PairedLANPeer) {
        pairedPeers.removeAll { $0.id == peer.id }
        savePairedPeers()
    }

    public func refreshPairedPeersStatus() async -> [StorageEndpoint] {
        guard !pairedPeers.isEmpty else { return [] }
        var updated: [PairedLANPeer] = []
        for var peer in pairedPeers {
            do {
                let info = try await WiFiLANClient.shared.fetchInfo(baseURL: peer.baseURL, token: peer.token)
                peer.name = info.deviceName
                peer.platform = info.platform
                peer.isReadOnly = info.isReadOnly
                peer.totalBytes = info.totalBytes
                peer.availableBytes = info.availableBytes
                peer.isOnline = true
            } catch {
                peer.isOnline = false
            }
            updated.append(peer)
        }
        pairedPeers = updated
        savePairedPeers()
        return updated.map { $0.toStorageEndpoint() }
    }

    private func upsertPairedPeer(_ peer: PairedLANPeer) {
        if let idx = pairedPeers.firstIndex(where: { $0.id == peer.id || $0.baseURL == peer.baseURL }) {
            pairedPeers[idx] = peer
        } else {
            pairedPeers.append(peer)
        }
        savePairedPeers()
    }

    // MARK: - Bonjour Discovery

    private func startBonjourBrowser() {
        guard bonjourBrowser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_unibridge._tcp", domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.handleBonjourResults(results)
            }
        }
        browser.start(queue: networkQueue)
        bonjourBrowser = browser
    }

    private func handleBonjourResults(_ results: Set<NWBrowser.Result>) {
        for result in results {
            var peerID = ""
            var platform = "macOS"
            var version = "3.0.0"
            if case .bonjour(let txt) = result.metadata {
                peerID = txt.dictionary["peerId"] ?? ""
                platform = txt.dictionary["platform"] ?? "macOS"
                version = txt.dictionary["version"] ?? "3.0.0"
            }
            if !peerID.isEmpty && peerID == selfPeerID {
                continue
            }
            let serviceName: String
            if case .service(let name, _, _, _) = result.endpoint {
                serviceName = name
            } else {
                serviceName = "UniBridge Peer"
            }
            resolveBonjourEndpoint(result.endpoint, serviceName: serviceName, peerID: peerID, platform: platform, version: version)
        }
    }

    private func resolveBonjourEndpoint(
        _ endpoint: NWEndpoint,
        serviceName: String,
        peerID: String,
        platform: String,
        version: String
    ) {
        let conn = NWConnection(to: endpoint, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                if let remoteEndpoint = conn.currentPath?.remoteEndpoint,
                   case .hostPort(let host, let port) = remoteEndpoint
                {
                    let hostStr = Self.cleanIPString("\(host)")
                    let portVal = port.rawValue
                    let resolvedID = peerID.isEmpty ? "\(hostStr):\(portVal)" : peerID
                    Task { @MainActor [weak self] in
                        guard let self, resolvedID != self.selfPeerID else { return }
                        self.upsertDiscoveredPeer(DiscoveredLANPeer(
                            id: resolvedID,
                            name: serviceName,
                            host: hostStr,
                            port: portVal,
                            platform: platform,
                            version: version,
                            lastSeen: Date()
                        ))
                    }
                }
                conn.cancel()
            case .failed, .cancelled:
                conn.cancel()
            default:
                break
            }
        }
        conn.start(queue: networkQueue)
    }

    // MARK: - Cross-Platform UDP LAN Beacon (macOS <-> Windows)

    private func startUDPListener() {
        guard udpSocketFD < 0 else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.udpBeaconPort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0 else {
            close(fd)
            return
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        udpSocketFD = fd

        let sockFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: sockFD, queue: networkQueue)
        source.setCancelHandler {
            close(sockFD)
        }
        source.setEventHandler { [weak self] in
            var buf = [UInt8](repeating: 0, count: 2048)
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &sender) { ptr -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(sockFD, &buf, buf.count, 0, sa, &senderLen)
                }
            }
            guard n > 0 else { return }
            let data = Data(buf.prefix(n))
            guard let beacon = try? JSONDecoder().decode(UDPBeaconPayload.self, from: data) else { return }
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let ipOK = withUnsafePointer(to: &sender) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    getnameinfo(sa, senderLen, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0
                }
            }
            guard ipOK else { return }
            let senderIP = String(decoding: hostBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            Task { @MainActor [weak self] in
                guard let self, beacon.peerId != self.selfPeerID, beacon.port > 0 else { return }
                self.upsertDiscoveredPeer(DiscoveredLANPeer(
                    id: beacon.peerId,
                    name: beacon.name,
                    host: senderIP,
                    port: beacon.port,
                    platform: beacon.platform,
                    version: beacon.version,
                    lastSeen: Date()
                ))
            }
        }
        source.resume()
        udpReadSource = source
    }

    private func startBeaconLoop() {
        beaconTask?.cancel()
        beaconTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self {
                    let activePort = self.selfPortProvider?() ?? 0
                    if activePort > 0 {
                        let payload = UDPBeaconPayload(
                            peerId: self.selfPeerID,
                            name: Host.current().localizedName ?? "Mac",
                            platform: "macOS",
                            port: activePort,
                            version: "3.0.0"
                        )
                        if let json = try? JSONEncoder().encode(payload) {
                            Self.sendUDPBroadcast(data: json, port: Self.udpBeaconPort)
                        }
                    }
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func startPruneLoop() {
        pruneTask?.cancel()
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard let self else { continue }
                let cutoff = Date().addingTimeInterval(-18)
                self.discoveredPeers.removeAll { $0.lastSeen < cutoff }
            }
        }
    }

    private func upsertDiscoveredPeer(_ peer: DiscoveredLANPeer) {
        if let idx = discoveredPeers.firstIndex(where: { $0.id == peer.id }) {
            discoveredPeers[idx] = peer
        } else {
            discoveredPeers.append(peer)
        }
    }

    private nonisolated static func sendUDPBroadcast(data: Data, port: UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        dst.sin_addr = in_addr(s_addr: INADDR_BROADCAST.bigEndian)

        _ = data.withUnsafeBytes { rawBuf in
            withUnsafePointer(to: &dst) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, rawBuf.baseAddress, data.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private nonisolated static func cleanIPString(_ raw: String) -> String {
        if let pct = raw.firstIndex(of: "%") {
            return String(raw[..<pct])
        }
        return raw
    }

    private static let pairedPeersDefaultsKey = "com.keshav.UniBridge.pairedLANPeers.v3"

    private func loadSavedPairedPeers() {
        guard let data = UserDefaults.standard.data(forKey: Self.pairedPeersDefaultsKey),
              let saved = try? JSONDecoder().decode([PairedLANPeer].self, from: data)
        else { return }
        pairedPeers = saved.map { var p = $0; p.isOnline = false; return p }
    }

    private func savePairedPeers() {
        if let data = try? JSONEncoder().encode(pairedPeers) {
            UserDefaults.standard.set(data, forKey: Self.pairedPeersDefaultsKey)
        }
    }
}
