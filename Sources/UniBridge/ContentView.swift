import AppKit
import SwiftUI
import UniBridgeCore

struct ContentView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 10) {
                topToolbar

                DeviceStripView(state: state)

                HStack(spacing: 10) {
                    DevicePaneView(state: state, side: .left)
                    centerTransferStrip
                    DevicePaneView(state: state, side: .right)

                    if state.showInspector {
                        InspectorView(state: state)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                TransferDrawerView(state: state)
            }
            .padding(12)

            if let toast = state.toast {
                ToastBannerView(toast: toast) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.dismissToast()
                    }
                }
                .padding(.top, 54)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(50)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: state.toast?.id)
        .animation(.easeInOut(duration: 0.18), value: state.showInspector)
        .frame(minWidth: 1120, minHeight: 720)
        .background(Color(nsColor: .underPageBackgroundColor))
        .background(KeyShortcutBridge(state: state))
        .sheet(item: $state.activeConflict) { conflict in
            ConflictResolutionSheet(
                conflict: conflict,
                applyToAll: $state.conflictApplyToAll
            ) { resolution, applyToAll in
                state.resolveConflict(resolution: resolution, applyToAll: applyToAll)
            }
        }
        .sheet(item: $state.namePrompt) { prompt in
            NameInputSheet(
                prompt: prompt,
                text: $state.namePromptText
            ) { updatedPrompt in
                state.submitNamePrompt(updatedPrompt)
            } onCancel: {
                state.namePrompt = nil
            }
        }
        .sheet(item: $state.activeReview) { review in
            QuickReviewSheet(state: state, review: review)
        }
        .sheet(isPresented: $state.showWiFiPairingSheet) {
            WiFiPairingSheet(state: state)
        }
        .sheet(isPresented: $state.showFolderSyncSheet) {
            FolderSyncSheet(state: state)
        }
        .alert(item: $state.deletePrompt) { prompt in
            Alert(
                title: Text("Delete \(prompt.entries.count) item(s)?"),
                message: Text(
                    prompt.isRemoteOrRemovable
                        ? "Files on USB pendrives, Android, or iOS devices are deleted directly if Trash is unavailable."
                        : "Selected items will be moved to the Mac Trash."
                ),
                primaryButton: .destructive(Text("Delete")) {
                    state.confirmDelete(prompt)
                },
                secondaryButton: .cancel {
                    state.deletePrompt = nil
                }
            )
        }
        .alert("Notice", isPresented: Binding(
            get: { state.alertMessage != nil },
            set: { if !$0 { state.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {
                state.alertMessage = nil
            }
        } message: {
            Text(state.alertMessage ?? "")
        }
    }

    private var topToolbar: some View {
        let externalCount = state.endpoints.filter { $0.platform != .macOS }.count

        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive.fill.badge.checkmark")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 0) {
                    Text("UniBridge v3.0")
                        .font(.headline)
                    Text("Mac • USB/OTG • Android • iOS • Wi-Fi/LAN")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()
                .frame(height: 28)

            HStack(spacing: 6) {
                Circle()
                    .fill(externalCount > 0 ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(externalCount == 0
                     ? "No external devices detected"
                     : "\(externalCount) connected endpoint\(externalCount == 1 ? "" : "s")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 7))

            Spacer()

            Button {
                state.showWiFiPairingSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: state.deviceManager.wifiServer.isRunning ? "wifi" : "qrcode")
                        .foregroundStyle(state.deviceManager.wifiServer.isRunning ? Color.green : Color.cyan)
                    Text(state.deviceManager.wifiServer.isRunning ? "Wi-Fi Live" : "Wi-Fi / QR")
                }
            }
            .buttonStyle(.bordered)
            .help("Wi-Fi / LAN transfer & QR pairing (Cmd+Shift+W)")

            Button {
                state.showFolderSyncSheet = true
            } label: {
                Label("Sync", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.bordered)
            .help("Smart incremental folder sync between panes (Cmd+Shift+Y)")

            Toggle(isOn: $state.verifySHA256) {
                Label("SHA-256", systemImage: state.verifySHA256 ? "checkmark.shield.fill" : "shield")
            }
            .toggleStyle(.button)
            .tint(state.verifySHA256 ? .green : .secondary)
            .help("Verify copied and synced files using SHA-256 checksums (Cmd+Shift+V)")

            Button {
                state.swapPanes()
            } label: {
                Label("Swap", systemImage: "arrow.left.arrow.right")
            }
            .buttonStyle(.bordered)
            .help("Swap left and right device panes (Cmd+Shift+S)")

            Menu {
                Picker("If File Exists", selection: $state.conflictPolicy) {
                    ForEach(ConflictPolicy.allCases, id: \.self) { policy in
                        Text(policy.rawValue).tag(policy)
                    }
                }
            } label: {
                Label("Conflicts: \(state.conflictPolicy.rawValue)", systemImage: "doc.on.doc")
            }
            .menuStyle(.borderedButton)
            .fixedSize()

            Toggle(isOn: Binding(
                get: { state.showHiddenFiles },
                set: { _ in state.toggleShowHidden() }
            )) {
                Label("Hidden", systemImage: state.showHiddenFiles ? "eye.fill" : "eye.slash")
            }
            .toggleStyle(.button)
            .help("Show or hide hidden files (Cmd+Shift+.)")

            Toggle(isOn: $state.showInspector) {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .toggleStyle(.button)
            .help("Toggle File Inspector & Preview (Cmd+I or Space)")

            Button {
                state.rescanDevices()
            } label: {
                if state.deviceManager.isScanning {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderedProminent)
            .help("Rescan USB, Android, and iOS devices (Cmd+R)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
        )
    }

    private var centerTransferStrip: some View {
        let leftSelected = state.leftPane.selection.count
        let rightSelected = state.rightPane.selection.count
        let leftReadOnly = state.endpoint(for: .left)?.isReadOnly ?? false
        let rightReadOnly = state.endpoint(for: .right)?.isReadOnly ?? false

        return VStack(spacing: 12) {
            Spacer()

            VStack(spacing: 8) {
                Text("Left -> Right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                Button {
                    state.transferSelected(from: .left, to: .right, mode: .copy)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.title3)
                        Text("Copy")
                            .font(.caption.weight(.semibold))
                        if leftSelected > 0 {
                            Text("\(leftSelected)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.22))
                                .clipShape(Capsule())
                        }
                    }
                    .frame(width: 74, height: 60)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(!state.canTransferLeftToRight)
                .help("Copy selected files from Left Pane to Right Pane")

                Button {
                    state.transferSelected(from: .left, to: .right, mode: .move)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "arrow.right.square")
                            .font(.callout)
                        Text("Move")
                            .font(.caption.weight(.medium))
                    }
                    .frame(width: 74, height: 42)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .disabled(!state.canTransferLeftToRight || leftReadOnly)
                .help("Move selected files from Left Pane to Right Pane")
            }

            Divider()
                .frame(width: 56)

            VStack(spacing: 8) {
                Text("Right -> Left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                Button {
                    state.transferSelected(from: .right, to: .left, mode: .copy)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.left.circle.fill")
                            .font(.title3)
                        Text("Copy")
                            .font(.caption.weight(.semibold))
                        if rightSelected > 0 {
                            Text("\(rightSelected)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.22))
                                .clipShape(Capsule())
                        }
                    }
                    .frame(width: 74, height: 60)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .disabled(!state.canTransferRightToLeft)
                .help("Copy selected files from Right Pane to Left Pane")

                Button {
                    state.transferSelected(from: .right, to: .left, mode: .move)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "arrow.left.square")
                            .font(.callout)
                        Text("Move")
                            .font(.caption.weight(.medium))
                    }
                    .frame(width: 74, height: 42)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .disabled(!state.canTransferRightToLeft || rightReadOnly)
                .help("Move selected files from Right Pane to Left Pane")
            }

            Spacer()
        }
        .padding(.vertical, 8)
    }
}

private struct ToastBannerView: View {
    let toast: ToastState
    let onDismiss: () -> Void

    private var tint: Color {
        switch toast.style {
        case .success: return .green
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.icon)
                .font(.title3)
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(toast.title)
                    .font(.callout.weight(.semibold))
                if let sub = toast.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.leading, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThickMaterial)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(tint.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

private struct KeyShortcutBridge: NSViewRepresentable {
    let state: AppState

    func makeNSView(context: Context) -> KeyMonitorNSView {
        let view = KeyMonitorNSView()
        view.state = state
        return view
    }

    func updateNSView(_ nsView: KeyMonitorNSView, context: Context) {
        nsView.state = state
    }
}

@MainActor
private final class KeyMonitorNSView: NSView {
    weak var state: AppState?
    private nonisolated(unsafe) var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let state = self.state else { return event }
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    return event
                }
                if state.activeConflict != nil || state.namePrompt != nil || state.deletePrompt != nil {
                    return event
                }

                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if state.activeReview != nil {
                    if (event.keyCode == 53 || event.keyCode == 49) && mods.isEmpty {
                        state.closeQuickReview()
                        return nil
                    }
                    if event.keyCode == 123 && mods.isEmpty {
                        state.stepQuickReview(delta: -1)
                        return nil
                    }
                    if event.keyCode == 124 && mods.isEmpty {
                        state.stepQuickReview(delta: 1)
                        return nil
                    }
                    return event
                }
                if event.keyCode == 49 && mods.isEmpty {
                    // Spacebar: toggle Inspector / Preview
                    state.showInspector.toggle()
                    return nil
                }
                if event.keyCode == 36 && mods.isEmpty {
                    // Return: open selected item if single selection
                    let sel = state.selectedEntries(for: state.activePane)
                    if sel.count == 1, let first = sel.first {
                        state.openEntry(first, in: state.activePane)
                        return nil
                    }
                }
                if event.keyCode == 51 && mods.isEmpty {
                    // Backspace: delete selected items if any, else go up
                    let sel = state.selectedEntries(for: state.activePane)
                    if !sel.isEmpty {
                        state.requestDelete(entries: sel, in: state.activePane)
                    } else if state.canGoUp(state.activePane) {
                        state.goUp(state.activePane)
                    }
                    return nil
                }
                if event.keyCode == 53 && mods.isEmpty {
                    // Esc: clear selection or close inspector
                    if !state.pane(state.activePane).selection.isEmpty {
                        state.clearSelection(state.activePane)
                    } else if state.showInspector {
                        state.showInspector = false
                    }
                    return nil
                }
                return event
            }
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

private struct ConflictResolutionSheet: View {
    let conflict: ActiveConflictState
    @Binding var applyToAll: Bool
    let onDecide: (ConflictResolution, Bool) -> Void

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("File Already Exists")
                        .font(.headline)
                    Text("'\(conflict.prompt.sourceName)' already exists at \(conflict.prompt.destinationPathDisplay).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            HStack(spacing: 12) {
                fileCard(
                    title: "Incoming File",
                    size: conflict.prompt.sourceSize,
                    date: conflict.prompt.sourceDate
                )
                fileCard(
                    title: "Existing File",
                    size: conflict.prompt.destinationSize,
                    date: conflict.prompt.destinationDate
                )
            }

            Toggle("Apply this choice to all remaining conflicts in this transfer", isOn: $applyToAll)
                .font(.callout)

            HStack {
                Button("Cancel Transfer", role: .cancel) {
                    onDecide(.cancelAll, false)
                }
                Spacer()
                Button("Skip") {
                    onDecide(.skip, applyToAll)
                }
                Button("Keep Both") {
                    onDecide(.keepBoth, applyToAll)
                }
                Button("Replace") {
                    onDecide(.replace, applyToAll)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 490)
    }

    private func fileCard(title: String, size: Int64, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(FormattingHelpers.formatByteCount(size))
                .font(.callout.weight(.medium))
            Text(date.map { Self.df.string(from: $0) } ?? "Unknown date")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct NameInputSheet: View {
    let prompt: NamePromptState
    @Binding var text: String
    let onSubmit: (NamePromptState) -> Void
    let onCancel: () -> Void

    private var titleText: String {
        switch prompt.kind {
        case .newFolder: return "Create New Folder"
        case .rename: return "Rename Item"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(titleText)
                .font(.headline)

            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        onSubmit(prompt)
                    }
                }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button("Confirm") {
                    onSubmit(prompt)
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}
