import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (@Sendable () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}

@main
struct UniBridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("UniBridge") {
            ContentView(state: appState)
                .onAppear {
                    let cache = appState.previewCache
                    let thumbCache = appState.thumbnailService
                    appDelegate.onWillTerminate = {
                        cache.clearCache()
                        thumbCache.clearCache()
                    }
                }
        }
        .defaultSize(width: 1320, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Folder in Active Pane") {
                    appState.promptNewFolder(in: appState.activePane)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(appState.endpoint(for: appState.activePane)?.isReadOnly != false)

                Button("New Folder in Opposite Pane") {
                    appState.promptNewFolder(in: appState.activePane.other)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(appState.endpoint(for: appState.activePane.other)?.isReadOnly != false)
            }

            CommandGroup(after: .pasteboard) {
                Button("Select All in Active Pane") {
                    appState.selectAll(in: appState.activePane)
                }
                .keyboardShortcut("a", modifiers: .command)

                Button("Deselect All") {
                    appState.clearSelection(appState.activePane)
                }
                .keyboardShortcut(.escape, modifiers: [])
            }

            CommandMenu("View") {
                Button(appState.showInspector ? "Hide File Inspector" : "Show File Inspector") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        appState.showInspector.toggle()
                    }
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Review Selected File") {
                    let selected = appState.selectedEntries(for: appState.activePane)
                    if selected.count == 1, let first = selected.first {
                        appState.openQuickReview(first, in: appState.activePane)
                    }
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled({
                    let sel = appState.selectedEntries(for: appState.activePane)
                    guard sel.count == 1, let first = sel.first else { return true }
                    return first.isDirectory && !first.isPackage
                }())

                Divider()

                Button("List View") {
                    appState.setViewMode(.list, in: appState.activePane)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Grid View") {
                    appState.setViewMode(.grid, in: appState.activePane)
                }
                .keyboardShortcut("2", modifiers: .command)

                Divider()

                Button(appState.showHiddenFiles ? "Hide Hidden Files" : "Show Hidden Files") {
                    appState.toggleShowHidden()
                }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            }

            CommandMenu("Devices") {
                Button("Rescan All Devices & Refresh") {
                    appState.refreshAll()
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Wi-Fi / LAN & QR Pairing...") {
                    appState.showWiFiPairingSheet = true
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])

                Button("Smart Incremental Folder Sync...") {
                    appState.showFolderSyncSheet = true
                }
                .keyboardShortcut("y", modifiers: [.command, .shift])

                Toggle("SHA-256 Transfer Verification", isOn: $appState.verifySHA256)
                    .keyboardShortcut("v", modifiers: [.command, .shift])

                Button("Swap Left & Right Panes") {
                    appState.swapPanes()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Safe Eject Pendrive") {
                    if appState.endpoint(for: .right)?.platform == .pendrive {
                        appState.ejectPendrive(in: .right)
                    } else if appState.endpoint(for: .left)?.platform == .pendrive {
                        appState.ejectPendrive(in: .left)
                    }
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(
                    appState.endpoint(for: .right)?.platform != .pendrive &&
                    appState.endpoint(for: .left)?.platform != .pendrive
                )

                Divider()

                Button("Copy Left -> Right") {
                    appState.transferSelected(from: .left, to: .right, mode: .copy)
                }
                .disabled(!appState.canTransferLeftToRight)

                Button("Copy Right -> Left") {
                    appState.transferSelected(from: .right, to: .left, mode: .copy)
                }
                .disabled(!appState.canTransferRightToLeft)
            }
        }
    }
}
