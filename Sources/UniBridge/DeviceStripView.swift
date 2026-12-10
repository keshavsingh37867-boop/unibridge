import SwiftUI
import UniBridgeCore
import UniformTypeIdentifiers

struct DeviceStripView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.endpoints) { endpoint in
                    DeviceEndpointChip(
                        endpoint: endpoint,
                        isLeft: state.leftPane.selectedEndpointID == endpoint.id,
                        isRight: state.rightPane.selectedEndpointID == endpoint.id,
                        activePane: state.activePane,
                        isEjecting: state.isEjecting,
                        onAssign: { side in
                            state.setActivePane(side)
                            state.selectEndpoint(endpoint, in: side)
                        },
                        onClickDefault: {
                            state.selectEndpoint(endpoint, in: state.activePane)
                        },
                        onEject: {
                            state.ejectEndpoint(endpoint)
                        },
                        onDropProviders: { providers in
                            handleChipDrop(providers: providers, onto: endpoint)
                        }
                    )
                }

                Button {
                    state.chooseCustomFolderEndpoint(in: state.activePane)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text("Pin Folder")
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(Color.secondary.opacity(0.4))
                    )
                }
                .buttonStyle(.plain)
                .help("Pin any Mac folder as a quick target in the active pane")
            }
            .padding(.horizontal, 2)
        }
    }

    private func handleChipDrop(providers: [NSItemProvider], onto endpoint: StorageEndpoint) -> Bool {
        guard !endpoint.isReadOnly && !endpoint.requiresAttention else {
            state.showToast(
                "Cannot Drop Here",
                subtitle: endpoint.statusMessage ?? "\(endpoint.name) is read-only or needs attention",
                icon: "exclamationmark.triangle.fill",
                style: .warning
            )
            return false
        }

        let capturedDrag = state.activeInternalDrag
        state.activeInternalDrag = nil
        let isCommandMove = NSEvent.modifierFlags.contains(.command) && !NSEvent.modifierFlags.contains(.option)

        if let internalDrag = capturedDrag {
            state.dropOntoEndpoint(
                entries: internalDrag.entries,
                from: internalDrag.pane,
                endpoint: endpoint,
                mode: isCommandMove ? .move : .copy
            )
            return true
        }

        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        let collector = ChipDropURLCollector()
        let group = DispatchGroup()
        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collector.add(url)
                } else if let url = item as? URL {
                    collector.add(url)
                }
            }
        }
        group.notify(queue: .main) {
            Task { @MainActor in
                let urls = collector.urls
                if !urls.isEmpty {
                    state.handleFinderDrop(urls: urls, ontoEndpoint: endpoint)
                }
            }
        }
        return true
    }
}

private struct DeviceEndpointChip: View {
    let endpoint: StorageEndpoint
    let isLeft: Bool
    let isRight: Bool
    let activePane: PaneSide
    let isEjecting: Bool
    let onAssign: (PaneSide) -> Void
    let onClickDefault: () -> Void
    let onEject: () -> Void
    let onDropProviders: ([NSItemProvider]) -> Bool

    @StateObject private var hoverState = UIStateBox(false)
    @StateObject private var dropTargetState = UIStateBox(false)

    private var isHovered: Bool { hoverState.value }
    private var isDropTargeted: Bool { dropTargetState.value }

    private var accentColor: Color {
        switch endpoint.platform {
        case .macOS: return .blue
        case .pendrive: return .orange
        case .androidMTP, .androidADB: return .green
        case .iosMedia, .iosApp: return .indigo
        case .wifiLAN: return .cyan
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(accentColor.opacity(0.15))
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: endpoint.platform.sfSymbolName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }

                Circle()
                    .fill(endpoint.requiresAttention ? Color.orange : Color.green)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(endpoint.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)

                    if isLeft {
                        paneBadge("L", color: .blue, active: activePane == .left)
                    }
                    if isRight {
                        paneBadge("R", color: .teal, active: activePane == .right)
                    }
                }

                if endpoint.totalBytes > 0 {
                    HStack(spacing: 6) {
                        ProgressView(value: endpoint.usageFraction)
                            .tint(endpoint.usageFraction > 0.9 ? .red : accentColor)
                            .frame(width: 58)
                        Text("\(FormattingHelpers.formatByteCount(endpoint.availableBytes)) free")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(endpoint.requiresAttention ? "Action needed" : endpoint.detailBadge)
                        .font(.system(size: 10))
                        .foregroundStyle(endpoint.requiresAttention ? Color.orange : Color.secondary)
                }
            }

            if isHovered || isLeft || isRight {
                HStack(spacing: 3) {
                    Button("L") { onAssign(.left) }
                        .buttonStyle(MiniAssignButtonStyle(isSelected: isLeft, color: .blue))
                        .help("Open \(endpoint.name) in Left Pane")

                    Button("R") { onAssign(.right) }
                        .buttonStyle(MiniAssignButtonStyle(isSelected: isRight, color: .teal))
                        .help("Open \(endpoint.name) in Right Pane")

                    if endpoint.platform == .pendrive, endpoint.driveInfo != nil {
                        Button {
                            onEject()
                        } label: {
                            Image(systemName: "eject.fill")
                                .font(.system(size: 9))
                        }
                        .buttonStyle(MiniAssignButtonStyle(isSelected: false, color: .orange))
                        .disabled(isEjecting)
                        .help("Safe Eject \(endpoint.name)")
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isDropTargeted
                      ? accentColor.opacity(0.22)
                      : (isLeft || isRight ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .controlBackgroundColor)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isDropTargeted ? Color.accentColor : ((isLeft || isRight) ? accentColor.opacity(0.65) : Color.secondary.opacity(0.22)),
                    lineWidth: isDropTargeted ? 2 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                hoverState.value = hovering
            }
        }
        .onTapGesture {
            onClickDefault()
        }
        .onDrop(of: [.fileURL, .text], isTargeted: $dropTargetState.value) { providers in
            onDropProviders(providers)
        }
    }

    private func paneBadge(_ title: String, color: Color, active: Bool) -> some View {
        Text(title)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(active ? 0.9 : 0.25))
            .foregroundStyle(active ? Color.white : color)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

private struct MiniAssignButtonStyle: ButtonStyle {
    let isSelected: Bool
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(isSelected ? color : Color.secondary.opacity(0.16))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .opacity(configuration.isPressed ? 0.7 : 1.0)
    }
}

private final class ChipDropURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func add(_ url: URL) {
        lock.withLock { storage.append(url) }
    }

    var urls: [URL] {
        lock.withLock { storage }
    }
}
