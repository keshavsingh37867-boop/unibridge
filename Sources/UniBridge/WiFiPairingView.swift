import AppKit
import SwiftUI
import UniBridgeCore
import UniformTypeIdentifiers

@MainActor
private final class WiFiPairingSheetModel: ObservableObject {
    @Published var selectedTab: Int = 0
    @Published var connectURLText: String = ""
    @Published var connectTokenText: String = ""
    @Published var isPairing: Bool = false
    @Published var pairError: String?
}

struct WiFiPairingSheet: View {
    @ObservedObject var state: AppState
    @ObservedObject private var server: WiFiLANServer
    @ObservedObject private var discovery: WiFiDiscoveryService
    @StateObject private var model = WiFiPairingSheetModel()

    init(state: AppState) {
        self.state = state
        self._server = ObservedObject(wrappedValue: state.deviceManager.wifiServer)
        self._discovery = ObservedObject(wrappedValue: state.deviceManager.wifiDiscovery)
    }

    private var activePairingURL: String? {
        server.pairingURL(forIP: state.selectedLANInterfaceIP)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            Picker("", selection: $model.selectedTab) {
                Text("Share This Mac (QR Code)").tag(0)
                Text("Connect to LAN Peer").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            if model.selectedTab == 0 {
                shareHostTab
            } else {
                connectPeerTab
            }
        }
        .frame(width: 720, height: 610)
        .background(Color(nsColor: .underPageBackgroundColor))
        .onAppear {
            state.refreshLANInterfaces()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 9)
                .fill(Color.cyan.opacity(0.16))
                .frame(width: 34, height: 34)
                .overlay {
                    Image(systemName: server.isRunning ? "wifi" : "wifi.circle")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(server.isRunning ? .green : .cyan)
                }

            VStack(alignment: .leading, spacing: 2) {
                Text("Wi-Fi / LAN Transfer & QR Pairing")
                    .font(.headline)
                Text("Transfer wirelessly with iPhone, Android, Windows PC, or another Mac over local Wi-Fi")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                state.showWiFiPairingSheet = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var shareHostTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(server.isRunning ? Color.green : Color.secondary.opacity(0.5))
                                .frame(width: 9, height: 9)
                            Text(server.isRunning ? "Wi-Fi Server Active on Port \(server.port)" : "Wi-Fi Server Stopped")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(server.isRunning
                             ? "Scan the QR code with any phone camera, or pair another UniBridge app."
                             : "Start sharing to generate a live QR code and pairing link.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        state.toggleWiFiSharing()
                    } label: {
                        Label(server.isRunning ? "Stop Sharing" : "Start Wi-Fi Share", systemImage: server.isRunning ? "stop.circle.fill" : "play.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(server.isRunning ? .orange : .blue)
                }
                .padding(14)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))

                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 10) {
                        if let urlStr = activePairingURL,
                           let qrImg = QRCodeGenerator.generateNSImage(for: urlStr, size: 420)
                        {
                            Image(nsImage: qrImg)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 196, height: 196)
                                .padding(10)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)

                            Text("Scan with iPhone or Android Camera")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .frame(width: 216, height: 216)
                                .overlay {
                                    VStack(spacing: 10) {
                                        Image(systemName: "qrcode")
                                            .font(.system(size: 46))
                                            .foregroundStyle(.tertiary)
                                        Button("Start Server for QR") {
                                            state.toggleWiFiSharing()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("SHARED FOLDER")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.blue)
                                Text(server.sharedRootURL.path)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("Choose...") {
                                    state.chooseWiFiSharedFolder()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            if let activeLocal = state.pane(state.activePane).currentLocation?.localURL,
                               activeLocal.standardizedFileURL != server.sharedRootURL.standardizedFileURL
                            {
                                Button("Use Active Pane Folder (\(activeLocal.lastPathComponent))") {
                                    server.updateSharedRoot(activeLocal)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }
                        }

                        Divider()

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("NETWORK INTERFACE")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                                Picker("", selection: $state.selectedLANInterfaceIP) {
                                    if state.availableLANInterfaces.isEmpty {
                                        Text("127.0.0.1 (Loopback)").tag("127.0.0.1")
                                    } else {
                                        ForEach(state.availableLANInterfaces) { iface in
                                            Text("\(iface.name) — \(iface.address)").tag(iface.address)
                                        }
                                    }
                                }
                                .labelsHidden()
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("ACCESS MODE")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                                Toggle("Read-Only", isOn: Binding(
                                    get: { server.isReadOnly },
                                    set: { server.setReadOnly($0) }
                                ))
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("PAIRING TOKEN & URL")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(server.pairingToken)
                                    .font(.system(.callout, design: .monospaced).weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .textSelection(.enabled)

                                Button {
                                    server.regenerateToken()
                                } label: {
                                    Label("New Token", systemImage: "arrow.clockwise")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            if let urlStr = activePairingURL {
                                HStack(spacing: 6) {
                                    Text(urlStr)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button("Copy Link") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(urlStr, forType: .string)
                                        state.showToast("Pairing Link Copied", subtitle: urlStr, icon: "doc.on.clipboard.fill", style: .info)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    if let url = URL(string: urlStr) {
                                        Button("Test in Browser") {
                                            NSWorkspace.shared.open(url)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                            }
                        }
                    }
                    .padding(14)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("RECENT WI-FI ACTIVITY")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    if server.activityLog.isEmpty {
                        Text("No wireless transfers received yet. Scan the QR code from your phone to upload or browse files.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(server.activityLog.prefix(8)) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.up.arrow.down.circle.fill")
                                    .foregroundStyle(.cyan)
                                Text(item.action)
                                    .font(.caption.weight(.semibold))
                                Text(item.detail)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.clientAddress)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(item.timestamp, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                .padding(14)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
    }

    private var connectPeerTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("PAIR BY URL, PIN, OR QR IMAGE")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            pickAndDecodeQRImage()
                        } label: {
                            Label("Scan QR Image...", systemImage: "qrcode.viewfinder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        TextField("Pairing URL or host:port (e.g. http://192.168.1.42:8420/?token=...)", text: $model.connectURLText)
                            .textFieldStyle(.roundedBorder)
                        TextField("Token (optional if in URL)", text: $model.connectTokenText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                        Button {
                            connectNow()
                        } label: {
                            if model.isPairing {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Connect")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isPairing || model.connectURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let pairError = model.pairError {
                        Text(pairError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(14)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))

                VStack(alignment: .leading, spacing: 8) {
                    Text("NEARBY UNIBRIDGE PEERS (BONJOUR & LAN)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)

                    if discovery.discoveredPeers.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Listening for nearby UniBridge peers on your Wi-Fi network...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(discovery.discoveredPeers) { peer in
                            HStack(spacing: 10) {
                                Image(systemName: "desktopcomputer")
                                    .font(.title3)
                                    .foregroundStyle(.cyan)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(peer.name)
                                        .font(.callout.weight(.semibold))
                                    Text("\(peer.platform) • \(peer.baseURL)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Select Peer") {
                                    model.connectURLText = peer.baseURL
                                    model.pairError = nil
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(14)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))

                VStack(alignment: .leading, spacing: 8) {
                    Text("PAIRED WI-FI DEVICES")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)

                    if discovery.pairedPeers.isEmpty {
                        Text("No paired Wi-Fi peers yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(discovery.pairedPeers) { peer in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(peer.isOnline ? Color.green : Color.orange)
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(peer.name)
                                        .font(.callout.weight(.semibold))
                                    Text("\(peer.platform) • \(peer.baseURL)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Open Left") {
                                    state.selectEndpoint(peer.toStorageEndpoint(), in: .left)
                                    state.showWiFiPairingSheet = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("Open Right") {
                                    state.selectEndpoint(peer.toStorageEndpoint(), in: .right)
                                    state.showWiFiPairingSheet = false
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button(role: .destructive) {
                                    state.removeLANPeer(peer)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(14)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
    }

    private func connectNow() {
        model.pairError = nil
        model.isPairing = true
        let urlStr = model.connectURLText
        let token = model.connectTokenText
        Task {
            defer { model.isPairing = false }
            do {
                let peer = try await state.pairWithLANPeer(urlString: urlStr, manualToken: token)
                state.selectEndpoint(peer.toStorageEndpoint(), in: .right)
                state.showWiFiPairingSheet = false
            } catch {
                model.pairError = error.localizedDescription
            }
        }
    }

    private func pickAndDecodeQRImage() {
        let panel = NSOpenPanel()
        panel.title = "Select a QR Code Screenshot or Image"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            if let decoded = QRCodeGenerator.decodeQRString(fromImageURL: url) {
                model.connectURLText = decoded
                if let parsed = LANPairingHelper.parsePairingString(decoded), !parsed.token.isEmpty {
                    model.connectTokenText = parsed.token
                }
                model.pairError = nil
                connectNow()
            } else {
                model.pairError = "No QR code detected inside '\(url.lastPathComponent)'."
            }
        }
    }
}
