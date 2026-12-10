import AppKit
import Combine
import Foundation
import UniBridgeCore

public enum PaneSide: Sendable {
    case left
    case right

    public var other: PaneSide {
        self == .left ? .right : .left
    }
}

public struct ActiveConflictState: Identifiable {
    public let id = UUID()
    public let prompt: ConflictPrompt
    fileprivate let continuation: CheckedContinuation<(ConflictResolution, Bool), Never>
}

public struct NamePromptState: Identifiable {
    public enum Kind {
        case newFolder(pane: PaneSide, location: RemoteLocation)
        case rename(pane: PaneSide, parent: RemoteLocation, entry: BrowserEntry)
    }
    public let id = UUID()
    public let kind: Kind
    public var text: String
}

public struct DeletePromptState: Identifiable {
    public let id = UUID()
    public let pane: PaneSide
    public let parent: RemoteLocation
    public let entries: [BrowserEntry]
    public let isRemoteOrRemovable: Bool
}

public enum EntryCategory: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case folders = "Folders"
    case images = "Images"
    case videos = "Videos"
    case audio = "Audio"
    case documents = "Docs"
    case archives = "Archives"

    public var id: String { rawValue }

    public var sfSymbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .folders: return "folder.fill"
        case .images: return "photo.fill"
        case .videos: return "film.fill"
        case .audio: return "music.note"
        case .documents: return "doc.text.fill"
        case .archives: return "archivebox.fill"
        }
    }

    public func matches(_ entry: BrowserEntry) -> Bool {
        switch self {
        case .all:
            return true
        case .folders:
            return entry.isDirectory && !entry.isPackage
        case .images:
            return !entry.isDirectory && Self.imageExts.contains(entry.fileExtension)
        case .videos:
            return !entry.isDirectory && Self.videoExts.contains(entry.fileExtension)
        case .audio:
            return !entry.isDirectory && Self.audioExts.contains(entry.fileExtension)
        case .documents:
            return !entry.isDirectory && Self.docExts.contains(entry.fileExtension)
        case .archives:
            return !entry.isDirectory && Self.archiveExts.contains(entry.fileExtension)
        }
    }

    private static let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "svg", "raw", "dng"]
    private static let videoExts: Set<String> = ["mp4", "mov", "mkv", "avi", "webm", "m4v", "wmv", "flv"]
    private static let audioExts: Set<String> = ["mp3", "wav", "flac", "aac", "m4a", "ogg", "wma", "aiff"]
    private static let docExts: Set<String> = ["pdf", "doc", "docx", "txt", "md", "rtf", "csv", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "json", "xml", "yaml"]
    private static let archiveExts: Set<String> = ["zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "iso", "apk", "ipa"]
}

public enum PaneViewMode: String, CaseIterable, Sendable {
    case list = "List"
    case grid = "Grid"
}

public struct ToastState: Identifiable, Equatable, Sendable {
    public enum Style: Sendable {
        case info
        case success
        case warning
        case error
    }

    public let id = UUID()
    public let title: String
    public let subtitle: String?
    public let icon: String
    public let style: Style
}

@MainActor
public final class UIStateBox<Value>: ObservableObject {
    @Published public var value: Value

    public init(_ value: Value) {
        self.value = value
    }
}

public struct QuickReviewState: Identifiable, Equatable {
    public let id = UUID()
    public let entry: BrowserEntry
    public let pane: PaneSide
    public let sourceEndpointName: String
}

public struct PaneModel {
    public var selectedEndpointID: String?
    public var currentLocation: RemoteLocation?
    public var entries: [BrowserEntry] = []
    public var selection: Set<String> = []
    public var searchText: String = ""
    public var sortField: SortField = .name
    public var sortAscending: Bool = true
    public var viewMode: PaneViewMode = .list
    public var categoryFilter: EntryCategory = .all
    public var isDeepSearchEnabled: Bool = false
    public var isDeepSearching: Bool = false
    public var deepSearchScannedFolders: Int = 0
    public var deepSearchResults: [BrowserEntry]?
    public var pendingRevealSelectionID: String?
    public var dropTargetFolderID: String?
    public var errorMessage: String?
    public var isLoading: Bool = false
    public var isDropTargeted: Bool = false
    public var history: [RemoteLocation] = []
    public var historyIndex: Int = -1
    public var lastClickedID: String?
}

@MainActor
public final class AppState: ObservableObject {
    public static let autoPreviewMaxBytes: Int64 = 25 * 1024 * 1024

    public let deviceManager = DeviceManager()
    private let transferService: UnifiedTransferService
    public let previewCache: PreviewCacheService
    public let thumbnailService: ThumbnailService
    public let deepSearchService: DeepSearchService
    public let folderSyncService: FolderSyncService

    @Published public var leftPane = PaneModel()
    @Published public var rightPane = PaneModel()
    @Published public var activePane: PaneSide = .left

    @Published public var showHiddenFiles: Bool = false
    @Published public var verifySHA256: Bool = true
    @Published public var conflictPolicy: ConflictPolicy = .ask
    @Published public var jobs: [TransferJob] = []
    @Published public var activeConflict: ActiveConflictState?
    @Published public var conflictApplyToAll: Bool = false
    @Published public var namePrompt: NamePromptState?
    @Published public var namePromptText: String = ""
    @Published public var deletePrompt: DeletePromptState?
    @Published public var alertMessage: String?
    @Published public var toast: ToastState?
    @Published public var isEjecting: Bool = false
    @Published public var showTransferQueue: Bool = true
    @Published public var showWiFiPairingSheet: Bool = false
    @Published public var showFolderSyncSheet: Bool = false
    @Published public var availableLANInterfaces: [LANNetworkInterface] = LANPairingHelper.localIPv4Interfaces()
    @Published public var selectedLANInterfaceIP: String = LANPairingHelper.localIPv4Interfaces().first?.address ?? "127.0.0.1"
    @Published public var inspectorChecksumEntryID: String?
    @Published public var inspectorChecksumValue: String?
    @Published public var inspectorChecksumLoading: Bool = false
    @Published public var inspectorChecksumError: String?
    @Published public var showInspector: Bool = false {
        didSet {
            if showInspector {
                syncInspectorPreview()
            } else if activeReview == nil {
                cancelActivePreviewLoad()
            }
        }
    }
    @Published public var activeReview: QuickReviewState?
    @Published public var previewEntryID: String?
    @Published public var previewResolvedURL: URL?
    @Published public var previewIsLoading: Bool = false
    @Published public var previewProgress: Double = 0
    @Published public var previewDownloadedBytes: Int64 = 0
    @Published public var previewTotalBytes: Int64 = 0
    @Published public var previewErrorMessage: String?

    public var activeInternalDrag: (pane: PaneSide, entries: [BrowserEntry])?

    private var controls: [UUID: TransferControl] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private var toastDismissTask: Task<Void, Never>?
    private var previewControl: TransferControl?
    private var previewTask: Task<Void, Never>?
    private var checksumTask: Task<Void, Never>?
    private var deepSearchTasks: [PaneSide: Task<Void, Never>] = [:]

    public init() {
        let transferService = UnifiedTransferService(
            mtpService: deviceManager.mtpService,
            adbService: deviceManager.adbService,
            iosService: deviceManager.iosService
        )
        self.transferService = transferService
        let previewCache = PreviewCacheService(transferService: transferService)
        self.previewCache = previewCache
        self.thumbnailService = ThumbnailService(previewCache: previewCache, mtpService: deviceManager.mtpService)
        self.deepSearchService = DeepSearchService(transferService: transferService)
        self.folderSyncService = FolderSyncService(transferService: transferService)

        // Default Left Pane to Your Mac
        let macEndpoint = StorageEndpoint.macHome()
        leftPane.selectedEndpointID = macEndpoint.id
        leftPane.currentLocation = macEndpoint.rootLocation
        leftPane.history = [macEndpoint.rootLocation]
        leftPane.historyIndex = 0

        deviceManager.$endpoints
            .receive(on: RunLoop.main)
            .sink { [weak self] endpoints in
                self?.handleEndpointsUpdated(endpoints)
            }
            .store(in: &cancellables)

        deviceManager.wifiServer.onRemoteUploadOrMutation = { [weak self] in
            guard let self else { return }
            self.refreshPane(.left)
            self.refreshPane(.right)
            if let latest = self.deviceManager.wifiServer.activityLog.first {
                self.showToast(
                    "Wi-Fi \(latest.action)",
                    subtitle: latest.detail,
                    icon: "wifi",
                    style: .info
                )
            }
        }

        deviceManager.start()
        refreshPane(.left)
    }

    public var endpoints: [StorageEndpoint] {
        deviceManager.endpoints
    }

    public var macQuickLocations: [(label: String, icon: String, url: URL)] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var list: [(String, String, URL)] = [("Home", "house.fill", home)]
        let candidates: [(String, String, FileManager.SearchPathDirectory)] = [
            ("Desktop", "menubar.dock.rectangle", .desktopDirectory),
            ("Downloads", "arrow.down.circle.fill", .downloadsDirectory),
            ("Documents", "doc.text.fill", .documentDirectory),
            ("Pictures", "photo.fill", .picturesDirectory),
            ("Movies", "film.fill", .moviesDirectory)
        ]
        for (title, icon, dir) in candidates {
            if let url = fm.urls(for: dir, in: .userDomainMask).first {
                list.append((title, icon, url))
            }
        }
        return list
    }

    public func pane(_ side: PaneSide) -> PaneModel {
        side == .left ? leftPane : rightPane
    }

    private func updatePane(_ side: PaneSide, _ mutate: (inout PaneModel) -> Void) {
        if side == .left {
            mutate(&leftPane)
        } else {
            mutate(&rightPane)
        }
    }

    public func endpoint(for side: PaneSide) -> StorageEndpoint? {
        guard let id = pane(side).selectedEndpointID else { return nil }
        return endpoints.first { $0.id == id }
    }

    public func filteredEntries(for side: PaneSide) -> [BrowserEntry] {
        let model = pane(side)
        let q = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isDeepSearchEnabled && !q.isEmpty, let deepResults = model.deepSearchResults {
            return deepResults.filter { model.categoryFilter.matches($0) }
        }
        return model.entries.filter { entry in
            guard model.categoryFilter.matches(entry) else { return false }
            guard !q.isEmpty else { return true }
            return entry.name.localizedCaseInsensitiveContains(q)
        }
    }

    public func categoryCount(_ category: EntryCategory, in side: PaneSide) -> Int {
        let model = pane(side)
        let q = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isDeepSearchEnabled && !q.isEmpty, let deepResults = model.deepSearchResults {
            return deepResults.filter { category.matches($0) }.count
        }
        return model.entries.filter { entry in
            guard category.matches(entry) else { return false }
            guard !q.isEmpty else { return true }
            return entry.name.localizedCaseInsensitiveContains(q)
        }.count
    }

    public func selectedEntries(for side: PaneSide) -> [BrowserEntry] {
        orderedSelection(in: side)
    }

    public func setActivePane(_ side: PaneSide) {
        if activePane != side {
            activePane = side
            syncInspectorPreview()
        }
    }

    public func setViewMode(_ mode: PaneViewMode, in side: PaneSide) {
        activePane = side
        updatePane(side) { $0.viewMode = mode }
    }

    public func setCategoryFilter(_ category: EntryCategory, in side: PaneSide) {
        activePane = side
        updatePane(side) {
            $0.categoryFilter = category
            let valid = Set($0.entries.filter { category.matches($0) }.map(\.id))
            $0.selection = $0.selection.intersection(valid)
        }
    }

    public func setDropTargetFolder(_ folderID: String?, in side: PaneSide) {
        if pane(side).dropTargetFolderID != folderID {
            updatePane(side) { $0.dropTargetFolderID = folderID }
        }
    }

    public func selectAll(in side: PaneSide) {
        activePane = side
        let ids = Set(filteredEntries(for: side).map(\.id))
        updatePane(side) { $0.selection = ids }
        syncInspectorPreview()
    }

    public func invertSelection(in side: PaneSide) {
        activePane = side
        let visibleIDs = Set(filteredEntries(for: side).map(\.id))
        updatePane(side) { $0.selection = visibleIDs.subtracting($0.selection) }
        syncInspectorPreview()
    }

    public func copyPathToClipboard(_ entry: BrowserEntry) {
        let path = entry.localURL?.path ?? entry.location.displayPath
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(path, forType: .string)
        showToast("Path Copied", subtitle: path, icon: "doc.on.clipboard.fill", style: .info)
    }

    public func showToast(
        _ title: String,
        subtitle: String? = nil,
        icon: String = "checkmark.circle.fill",
        style: ToastState.Style = .success
    ) {
        toastDismissTask?.cancel()
        toast = ToastState(title: title, subtitle: subtitle, icon: icon, style: style)
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.toast = nil
            }
        }
    }

    public func dismissToast() {
        toastDismissTask?.cancel()
        toast = nil
    }

    public func pauseAllJobs() {
        for job in jobs where job.status == .transferring || job.status == .preparing {
            togglePause(jobID: job.id)
        }
    }

    public func cancelAllJobs() {
        for job in jobs where job.status.isActive {
            cancelJob(jobID: job.id)
        }
    }

    public func canGoBack(_ side: PaneSide) -> Bool {
        pane(side).historyIndex > 0
    }

    public func canGoForward(_ side: PaneSide) -> Bool {
        let m = pane(side)
        return m.historyIndex >= 0 && m.historyIndex < m.history.count - 1
    }

    public func canGoUp(_ side: PaneSide) -> Bool {
        guard let loc = pane(side).currentLocation, let ep = endpoint(for: side) else { return false }
        switch (loc, ep.rootLocation) {
        case (.local(let cur), .local(let root)):
            if ep.platform == .macOS {
                return cur.standardizedFileURL.path != "/"
            }
            return cur.standardizedFileURL.path != root.standardizedFileURL.path
        case (.mtp(_, _, _, _, let trail), _):
            return !trail.isEmpty
        case (.adb(_, let path), .adb(_, let rootPath)):
            return path != rootPath && path != "/"
        case (.ios(_, _, let path), .ios(_, _, let rootPath)):
            return path != rootPath && path != "/"
        case (.wifi(_, _, _, let path), _):
            return path != "/"
        default:
            return false
        }
    }

    public var activeJobCount: Int {
        jobs.filter { $0.status.isActive }.count
    }

    public var canTransferLeftToRight: Bool {
        let leftSel = leftPane.selection
        guard !leftSel.isEmpty,
              let leftEp = endpoint(for: .left),
              let rightEp = endpoint(for: .right),
              rightPane.currentLocation != nil,
              !rightEp.requiresAttention,
              !rightEp.isReadOnly
        else { return false }
        _ = leftEp
        return true
    }

    public var canTransferRightToLeft: Bool {
        let rightSel = rightPane.selection
        guard !rightSel.isEmpty,
              let rightEp = endpoint(for: .right),
              let leftEp = endpoint(for: .left),
              leftPane.currentLocation != nil,
              !leftEp.requiresAttention,
              !leftEp.isReadOnly
        else { return false }
        _ = rightEp
        return true
    }

    // MARK: - Device Discovery & Switching

    private func handleEndpointsUpdated(_ newEndpoints: [StorageEndpoint]) {
        // Keep Left Pane valid (default to Mac if disconnected)
        if let leftID = leftPane.selectedEndpointID,
           let match = newEndpoints.first(where: { $0.id == leftID })
        {
            if case .local(let url) = leftPane.currentLocation,
               !FileManager.default.fileExists(atPath: url.path)
            {
                navigate(side: .left, to: match.rootLocation, recordHistory: true)
            }
        } else if let mac = newEndpoints.first {
            selectEndpoint(mac, in: .left)
        }

        // Keep Right Pane valid or auto-select first connected external/mobile device!
        if let rightID = rightPane.selectedEndpointID,
           let match = newEndpoints.first(where: { $0.id == rightID })
        {
            if match.requiresAttention {
                updatePane(.right) {
                    $0.entries = []
                    $0.errorMessage = nil
                }
            } else if case .local(let url) = rightPane.currentLocation,
                      !FileManager.default.fileExists(atPath: url.path)
            {
                navigate(side: .right, to: match.rootLocation, recordHistory: true)
            }
        } else if let prevID = rightPane.selectedEndpointID,
                  prevID.hasPrefix("mtp::"),
                  let readyMTP = newEndpoints.first(where: { $0.platform == .androidMTP && !$0.requiresAttention })
        {
            selectEndpoint(readyMTP, in: .right)
        } else if let prevID = rightPane.selectedEndpointID,
                  prevID.hasPrefix("ios::"),
                  let readyIOS = newEndpoints.first(where: { ($0.platform == .iosMedia || $0.platform == .iosApp) && !$0.requiresAttention })
        {
            selectEndpoint(readyIOS, in: .right)
        } else if let autoExternal = newEndpoints.first(where: { $0.platform != .macOS }) {
            selectEndpoint(autoExternal, in: .right)
        } else {
            // No external device connected; clear right pane if previous device disappeared.
            if rightPane.selectedEndpointID != StorageEndpoint.macHome().id {
                updatePane(.right) {
                    $0.selectedEndpointID = nil
                    $0.currentLocation = nil
                    $0.entries = []
                    $0.selection = []
                    $0.history = []
                    $0.historyIndex = -1
                    $0.errorMessage = nil
                }
            }
        }
    }

    public func selectEndpoint(_ endpoint: StorageEndpoint, in side: PaneSide) {
        activePane = side
        updatePane(side) {
            $0.selectedEndpointID = endpoint.id
            $0.currentLocation = endpoint.rootLocation
            $0.selection = []
            $0.searchText = ""
            $0.deepSearchResults = nil
            $0.isDeepSearching = false
            $0.categoryFilter = .all
            $0.dropTargetFolderID = nil
            $0.history = [endpoint.rootLocation]
            $0.historyIndex = 0
            $0.lastClickedID = nil
            $0.errorMessage = nil
        }
        deepSearchTasks[side]?.cancel()
        refreshPane(side)
    }

    public func swapPanes() {
        let oldLeft = leftPane
        leftPane = rightPane
        rightPane = oldLeft
        activePane = activePane.other
        refreshAll()
        showToast("Panes Swapped", icon: "arrow.left.arrow.right", style: .info)
    }

    public func rescanDevices() {
        Task {
            await deviceManager.refreshNow()
            refreshPane(.left)
            refreshPane(.right)
            let count = endpoints.filter { $0.platform != .macOS }.count
            showToast(
                "Devices Refreshed",
                subtitle: count == 0 ? "No external devices detected" : "\(count) external endpoint\(count == 1 ? "" : "s") ready",
                icon: "arrow.clockwise.circle.fill",
                style: .info
            )
        }
    }

    public func ejectPendrive(in side: PaneSide) {
        guard let ep = endpoint(for: side) else { return }
        ejectEndpoint(ep)
    }

    public func ejectEndpoint(_ ep: StorageEndpoint) {
        guard let drive = ep.driveInfo else { return }
        if activeJobCount > 0 {
            alertMessage = "A transfer is currently running. Finish or cancel it before ejecting '\(drive.name)'."
            return
        }
        isEjecting = true
        Task {
            defer { isEjecting = false }
            do {
                try await deviceManager.ejectDrive(drive)
                showToast("Safely Ejected", subtitle: drive.name, icon: "eject.circle.fill", style: .success)
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

    public func chooseMacFolder(in side: PaneSide) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if case .local(let url) = pane(side).currentLocation {
            panel.directoryURL = url
        }
        panel.prompt = "Open Folder"
        if panel.runModal() == .OK, let url = panel.url {
            if endpoint(for: side)?.platform != .macOS {
                if let macEp = endpoints.first(where: { $0.platform == .macOS }) {
                    selectEndpoint(macEp, in: side)
                }
            }
            navigate(side: side, to: .local(url))
        }
    }

    public func chooseCustomFolderEndpoint(in side: PaneSide) {
        let panel = NSOpenPanel()
        panel.title = "Select Any Folder or Mounted Volume"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Target"
        if panel.runModal() == .OK, let url = panel.url {
            deviceManager.addCustomFolderTarget(url)
            if let match = deviceManager.endpoints.first(where: { $0.rootLocation == .local(url) }) {
                selectEndpoint(match, in: side)
            }
        }
    }

    // MARK: - Navigation & Listing

    public func navigate(side: PaneSide, to location: RemoteLocation, recordHistory: Bool = true) {
        updatePane(side) {
            $0.currentLocation = location
            $0.selection = []
            $0.lastClickedID = nil
            $0.deepSearchResults = nil
            $0.isDeepSearching = false
            if recordHistory {
                if $0.historyIndex < $0.history.count - 1 {
                    $0.history.removeSubrange(($0.historyIndex + 1)...)
                }
                if $0.history.last != location {
                    $0.history.append(location)
                    $0.historyIndex = $0.history.count - 1
                }
            }
        }
        deepSearchTasks[side]?.cancel()
        refreshPane(side)
    }

    public func goBack(_ side: PaneSide) {
        let model = pane(side)
        guard model.historyIndex > 0 else { return }
        let targetIndex = model.historyIndex - 1
        updatePane(side) { $0.historyIndex = targetIndex }
        navigate(side: side, to: model.history[targetIndex], recordHistory: false)
    }

    public func goForward(_ side: PaneSide) {
        let model = pane(side)
        guard model.historyIndex >= 0 && model.historyIndex < model.history.count - 1 else { return }
        let targetIndex = model.historyIndex + 1
        updatePane(side) { $0.historyIndex = targetIndex }
        navigate(side: side, to: model.history[targetIndex], recordHistory: false)
    }

    public func goUp(_ side: PaneSide) {
        guard canGoUp(side), let loc = pane(side).currentLocation else { return }
        switch loc {
        case .local(let url):
            navigate(side: side, to: .local(url.deletingLastPathComponent()))
        case .mtp(let bus, let dev, let storageID, _, let trail):
            let newTrail = Array(trail.dropLast())
            let parentID = newTrail.last?.folderID ?? 0
            navigate(
                side: side,
                to: .mtp(busLocation: bus, devNum: dev, storageID: storageID, folderID: parentID, trail: newTrail)
            )
        case .adb(let serial, let path):
            let parent = (path as NSString).deletingLastPathComponent
            navigate(side: side, to: .adb(serial: serial, path: parent.isEmpty ? "/" : parent))
        case .ios(let udid, let bundleID, let path):
            let parent = (path as NSString).deletingLastPathComponent
            navigate(side: side, to: .ios(udid: udid, appBundleID: bundleID, path: parent.isEmpty ? "/" : parent))
        case .wifi(let peerID, let baseURL, let token, let path):
            let parent = (path as NSString).deletingLastPathComponent
            navigate(side: side, to: .wifi(peerID: peerID, baseURL: baseURL, token: token, path: parent.isEmpty ? "/" : parent))
        }
    }

    public func refreshPane(_ side: PaneSide) {
        guard let loc = pane(side).currentLocation,
              let ep = endpoint(for: side)
        else {
            updatePane(side) {
                $0.entries = []
                $0.errorMessage = nil
                $0.isLoading = false
            }
            return
        }

        if ep.requiresAttention {
            updatePane(side) {
                $0.entries = []
                $0.errorMessage = nil
                $0.isLoading = false
            }
            return
        }

        let showHidden = showHiddenFiles
        let sortField = pane(side).sortField
        let ascending = pane(side).sortAscending

        updatePane(side) { $0.isLoading = true }

        Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await self.transferService.listEntries(
                    at: loc,
                    showHidden: showHidden,
                    sortBy: sortField,
                    ascending: ascending
                )
                await MainActor.run {
                    guard self.pane(side).currentLocation == loc else { return }
                    let validIDs = Set(list.map(\.id))
                    self.updatePane(side) {
                        $0.entries = list
                        $0.errorMessage = nil
                        $0.isLoading = false
                        if let pendingID = $0.pendingRevealSelectionID, validIDs.contains(pendingID) {
                            $0.selection = [pendingID]
                            $0.lastClickedID = pendingID
                            $0.pendingRevealSelectionID = nil
                        } else {
                            $0.selection = $0.selection.intersection(validIDs)
                            $0.pendingRevealSelectionID = nil
                        }
                    }
                    if self.pane(side).isDeepSearchEnabled && !self.pane(side).searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.triggerDeepSearch(in: side)
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.pane(side).currentLocation == loc else { return }
                    self.updatePane(side) {
                        $0.entries = []
                        $0.errorMessage = error.localizedDescription
                        $0.isLoading = false
                    }
                }
            }
        }
    }

    public func refreshAll() {
        rescanDevices()
    }

    public func toggleSort(side: PaneSide, field: SortField) {
        updatePane(side) {
            if $0.sortField == field {
                $0.sortAscending.toggle()
            } else {
                $0.sortField = field
                $0.sortAscending = true
            }
        }
        refreshPane(side)
    }

    public func toggleShowHidden() {
        showHiddenFiles.toggle()
        refreshPane(.left)
        refreshPane(.right)
    }

    // MARK: - Selection & Row Click

    public func handleRowClick(entry: BrowserEntry, side: PaneSide, modifiers: NSEvent.ModifierFlags) {
        activePane = side
        let visible = filteredEntries(for: side)
        var sel = pane(side).selection
        let anchor = pane(side).lastClickedID

        if modifiers.contains(.shift), let anchor,
           let anchorIdx = visible.firstIndex(where: { $0.id == anchor }),
           let targetIdx = visible.firstIndex(where: { $0.id == entry.id })
        {
            let lower = min(anchorIdx, targetIdx)
            let upper = max(anchorIdx, targetIdx)
            for i in lower...upper {
                sel.insert(visible[i].id)
            }
        } else if modifiers.contains(.command) {
            if sel.contains(entry.id) {
                sel.remove(entry.id)
            } else {
                sel.insert(entry.id)
            }
        } else {
            sel = [entry.id]
        }

        updatePane(side) {
            $0.selection = sel
            $0.lastClickedID = entry.id
        }
        syncInspectorPreview()
    }

    public func clearSelection(_ side: PaneSide) {
        activePane = side
        updatePane(side) { $0.selection = [] }
        syncInspectorPreview()
    }

    public func openEntry(_ entry: BrowserEntry, in side: PaneSide) {
        activePane = side
        if entry.isDirectory && !entry.isPackage {
            navigate(side: side, to: entry.location)
        } else {
            openQuickReview(entry, in: side)
        }
    }

    // MARK: - Remote & Local Content Preview

    public func syncInspectorPreview() {
        let selectedNow = selectedEntries(for: activePane)
        let currentSingleID = (selectedNow.count == 1) ? selectedNow.first?.id : nil
        if inspectorChecksumEntryID != currentSingleID {
            checksumTask?.cancel()
            inspectorChecksumEntryID = currentSingleID
            inspectorChecksumValue = nil
            inspectorChecksumError = nil
            inspectorChecksumLoading = false
        }

        if let review = activeReview {
            loadPreviewContent(for: review.entry, forceDownload: false)
            return
        }
        guard showInspector else { return }
        guard selectedNow.count == 1,
              let entry = selectedNow.first,
              !entry.isDirectory || entry.isPackage else {
            cancelActivePreviewLoad()
            previewEntryID = nil
            previewResolvedURL = nil
            previewErrorMessage = nil
            previewProgress = 0
            previewDownloadedBytes = 0
            previewTotalBytes = 0
            return
        }
        loadPreviewContent(for: entry, forceDownload: false)
    }

    public func loadPreviewContent(for entry: BrowserEntry, forceDownload: Bool) {
        guard !entry.isDirectory || entry.isPackage else {
            cancelActivePreviewLoad()
            return
        }

        if previewEntryID == entry.id,
           let existing = previewResolvedURL,
           !previewIsLoading,
           FileManager.default.fileExists(atPath: existing.path)
        {
            return
        }

        if previewEntryID == entry.id && previewIsLoading {
            return
        }

        cancelActivePreviewLoad()

        previewEntryID = entry.id
        previewErrorMessage = nil
        previewProgress = 0
        previewDownloadedBytes = 0
        previewTotalBytes = max(0, entry.size)

        if let ready = previewCache.existingReadableURL(for: entry) {
            previewResolvedURL = ready
            previewIsLoading = false
            previewProgress = 1.0
            previewDownloadedBytes = max(0, entry.size)
            return
        }

        previewResolvedURL = nil

        if !forceDownload && entry.size > Self.autoPreviewMaxBytes {
            return
        }

        startPreviewFetch(for: entry, openInAppWhenDone: false)
    }

    public func cancelActivePreviewLoad() {
        previewControl?.cancel()
        previewTask?.cancel()
        previewControl = nil
        previewTask = nil
        previewIsLoading = false
    }

    public func openQuickReview(_ entry: BrowserEntry, in side: PaneSide) {
        activePane = side
        if entry.isDirectory && !entry.isPackage {
            navigate(side: side, to: entry.location)
            return
        }
        updatePane(side) {
            $0.selection = [entry.id]
            $0.lastClickedID = entry.id
        }
        let sourceName = endpoint(for: side)?.name ?? "Device"
        activeReview = QuickReviewState(entry: entry, pane: side, sourceEndpointName: sourceName)
        loadPreviewContent(for: entry, forceDownload: true)
    }

    public func closeQuickReview() {
        activeReview = nil
        if !showInspector {
            cancelActivePreviewLoad()
        } else {
            syncInspectorPreview()
        }
    }

    private func reviewableEntries(for side: PaneSide) -> [BrowserEntry] {
        filteredEntries(for: side).filter { !$0.isDirectory || $0.isPackage }
    }

    public func canStepQuickReview(delta: Int) -> Bool {
        guard let review = activeReview else { return false }
        let items = reviewableEntries(for: review.pane)
        guard let idx = items.firstIndex(where: { $0.id == review.entry.id }) else { return false }
        let target = idx + delta
        return target >= 0 && target < items.count
    }

    public func stepQuickReview(delta: Int) {
        guard let review = activeReview else { return }
        let items = reviewableEntries(for: review.pane)
        guard let idx = items.firstIndex(where: { $0.id == review.entry.id }) else { return }
        let target = idx + delta
        guard target >= 0 && target < items.count else { return }
        let nextEntry = items[target]
        updatePane(review.pane) {
            $0.selection = [nextEntry.id]
            $0.lastClickedID = nextEntry.id
        }
        let sourceName = endpoint(for: review.pane)?.name ?? review.sourceEndpointName
        activeReview = QuickReviewState(entry: nextEntry, pane: review.pane, sourceEndpointName: sourceName)
        loadPreviewContent(for: nextEntry, forceDownload: false)
    }

    public func openInDefaultApp(_ entry: BrowserEntry, in side: PaneSide) {
        activePane = side
        if entry.isDirectory && !entry.isPackage {
            navigate(side: side, to: entry.location)
            return
        }
        if let ready = previewCache.existingReadableURL(for: entry) {
            NSWorkspace.shared.open(ready)
            return
        }

        let sourceName = endpoint(for: side)?.name ?? "Device"
        if activeReview == nil {
            activeReview = QuickReviewState(entry: entry, pane: side, sourceEndpointName: sourceName)
        }
        showToast(
            "Preparing to open '\(entry.name)'...",
            subtitle: "Caching temporary copy from \(sourceName)",
            icon: "arrow.up.forward.app",
            style: .info
        )
        startPreviewFetch(for: entry, openInAppWhenDone: true)
    }

    private func startPreviewFetch(for entry: BrowserEntry, openInAppWhenDone: Bool) {
        cancelActivePreviewLoad()

        let control = TransferControl()
        previewEntryID = entry.id
        previewResolvedURL = nil
        previewErrorMessage = nil
        previewProgress = 0
        previewDownloadedBytes = 0
        previewTotalBytes = max(0, entry.size)
        previewIsLoading = true
        previewControl = control

        let cache = previewCache
        let onProgress: @Sendable (Int64, Int64) -> Void = { [weak self] downloaded, total in
            guard let owner = self else { return }
            Task { @MainActor in
                guard owner.previewEntryID == entry.id else { return }
                owner.previewDownloadedBytes = downloaded
                let denom = total > 0 ? total : max(1, entry.size)
                owner.previewTotalBytes = denom
                if denom > 0 {
                    owner.previewProgress = min(1.0, max(0.0, Double(downloaded) / Double(denom)))
                }
            }
        }

        previewTask = Task { [weak self] in
            guard let owner = self else { return }
            do {
                let url = try await cache.resolvePreviewURL(for: entry, control: control, onProgress: onProgress)
                await MainActor.run {
                    guard owner.previewEntryID == entry.id else {
                        if openInAppWhenDone {
                            NSWorkspace.shared.open(url)
                        }
                        return
                    }
                    owner.previewResolvedURL = url
                    owner.previewIsLoading = false
                    owner.previewProgress = 1.0
                    owner.previewDownloadedBytes = max(owner.previewDownloadedBytes, entry.size)
                    owner.previewControl = nil
                    owner.previewTask = nil
                    if openInAppWhenDone {
                        NSWorkspace.shared.open(url)
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard owner.previewEntryID == entry.id else { return }
                    owner.previewIsLoading = false
                    owner.previewControl = nil
                    owner.previewTask = nil
                }
            } catch {
                await MainActor.run {
                    if owner.previewEntryID == entry.id {
                        if case TransferError.cancelled = error {
                            owner.previewIsLoading = false
                        } else {
                            owner.previewIsLoading = false
                            owner.previewErrorMessage = error.localizedDescription
                        }
                    }
                    owner.previewControl = nil
                    owner.previewTask = nil
                    if case TransferError.cancelled = error {
                        return
                    }
                    if openInAppWhenDone {
                        owner.showToast(
                            "Could not open '\(entry.name)'",
                            subtitle: error.localizedDescription,
                            icon: "exclamationmark.triangle.fill",
                            style: .error
                        )
                    }
                }
            }
        }
    }

    public func revealInFinder(_ entries: [BrowserEntry]) {
        let urls = entries.compactMap(\.localURL)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - Folder / Rename / Delete

    public func promptNewFolder(in side: PaneSide) {
        activePane = side
        guard let loc = pane(side).currentLocation,
              let ep = endpoint(for: side)
        else { return }

        if ep.isReadOnly || ep.requiresAttention {
            alertMessage = "'\(ep.name)' is currently read-only or requires attention."
            return
        }
        namePromptText = "New Folder"
        namePrompt = NamePromptState(kind: .newFolder(pane: side, location: loc), text: "New Folder")
    }

    public func promptRename(entry: BrowserEntry, in side: PaneSide) {
        activePane = side
        guard let loc = pane(side).currentLocation,
              let ep = endpoint(for: side)
        else { return }

        if ep.isReadOnly || ep.requiresAttention {
            alertMessage = "'\(ep.name)' is read-only and cannot rename items."
            return
        }
        namePromptText = entry.name
        namePrompt = NamePromptState(kind: .rename(pane: side, parent: loc, entry: entry), text: entry.name)
    }

    public func submitNamePrompt(_ prompt: NamePromptState) {
        let enteredName = namePromptText
        namePrompt = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                switch prompt.kind {
                case .newFolder(let side, let location):
                    try await self.transferService.createFolder(named: enteredName, in: location)
                    await MainActor.run {
                        self.refreshPane(side)
                        self.showToast("Folder Created", subtitle: enteredName, icon: "folder.badge.plus", style: .success)
                    }
                case .rename(let side, let parent, let entry):
                    try await self.transferService.rename(entry: entry, in: parent, to: enteredName)
                    await MainActor.run {
                        self.refreshPane(side)
                        self.showToast("Item Renamed", subtitle: enteredName, icon: "pencil.circle.fill", style: .success)
                    }
                }
            } catch {
                await MainActor.run { self.alertMessage = error.localizedDescription }
            }
        }
    }

    public func requestDelete(entries: [BrowserEntry], in side: PaneSide) {
        activePane = side
        guard !entries.isEmpty,
              let loc = pane(side).currentLocation,
              let ep = endpoint(for: side)
        else { return }

        if ep.isReadOnly || ep.requiresAttention {
            alertMessage = "'\(ep.name)' is read-only and cannot delete items."
            return
        }
        deletePrompt = DeletePromptState(
            pane: side,
            parent: loc,
            entries: entries,
            isRemoteOrRemovable: ep.platform != .macOS
        )
    }

    public func confirmDelete(_ prompt: DeletePromptState) {
        deletePrompt = nil
        let count = prompt.entries.count
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.transferService.delete(
                    entries: prompt.entries,
                    from: prompt.parent,
                    permanentlyIfTrashUnavailable: prompt.isRemoteOrRemovable
                )
                await MainActor.run {
                    self.refreshPane(prompt.pane)
                    self.showToast(
                        "Deleted \(count) item\(count == 1 ? "" : "s")",
                        icon: "trash.circle.fill",
                        style: .info
                    )
                }
            } catch {
                await MainActor.run { self.alertMessage = error.localizedDescription }
            }
        }
    }

    // MARK: - Transfers (Mac <-> Pendrive <-> Android <-> iOS)

    public func transferSelected(from sourceSide: PaneSide, to destSide: PaneSide, mode: TransferMode) {
        let selected = orderedSelection(in: sourceSide)
        transfer(entries: selected, from: sourceSide, to: destSide, mode: mode)
    }

    public func transfer(
        entries: [BrowserEntry],
        from sourceSide: PaneSide,
        to destSide: PaneSide,
        destinationOverride: RemoteLocation? = nil,
        mode: TransferMode
    ) {
        guard !entries.isEmpty,
              let sourceEp = endpoint(for: sourceSide),
              let sourceLoc = pane(sourceSide).currentLocation,
              let destEp = endpoint(for: destSide),
              let destLoc = destinationOverride ?? pane(destSide).currentLocation
        else {
            alertMessage = "Select a valid source and destination device."
            return
        }

        validateAndEnqueue(
            entries: entries,
            sourceEp: sourceEp,
            sourceParent: sourceLoc,
            destEp: destEp,
            destDir: destLoc,
            mode: mode
        )
    }

    public func dropOntoEndpoint(
        entries: [BrowserEntry],
        from sourceSide: PaneSide,
        endpoint destEp: StorageEndpoint,
        mode: TransferMode
    ) {
        guard !entries.isEmpty,
              let sourceEp = endpoint(for: sourceSide),
              let sourceLoc = pane(sourceSide).currentLocation
        else { return }

        validateAndEnqueue(
            entries: entries,
            sourceEp: sourceEp,
            sourceParent: sourceLoc,
            destEp: destEp,
            destDir: destEp.rootLocation,
            mode: mode
        )
    }

    public func handleFinderDrop(urls: [URL], onto targetSide: PaneSide, destinationOverride: RemoteLocation? = nil) {
        guard !urls.isEmpty,
              let destEp = endpoint(for: targetSide),
              let destLoc = destinationOverride ?? pane(targetSide).currentLocation
        else { return }

        let entries = buildEntriesFromFinderURLs(urls)
        let finderEp = StorageEndpoint.macHome()
        let parentURL = urls[0].deletingLastPathComponent()
        validateAndEnqueue(
            entries: entries,
            sourceEp: finderEp,
            sourceParent: .local(parentURL),
            destEp: destEp,
            destDir: destLoc,
            mode: .copy
        )
    }

    public func handleFinderDrop(urls: [URL], ontoEndpoint destEp: StorageEndpoint) {
        guard !urls.isEmpty else { return }
        let entries = buildEntriesFromFinderURLs(urls)
        let finderEp = StorageEndpoint.macHome()
        let parentURL = urls[0].deletingLastPathComponent()
        validateAndEnqueue(
            entries: entries,
            sourceEp: finderEp,
            sourceParent: .local(parentURL),
            destEp: destEp,
            destDir: destEp.rootLocation,
            mode: .copy
        )
    }

    private func validateAndEnqueue(
        entries: [BrowserEntry],
        sourceEp: StorageEndpoint,
        sourceParent: RemoteLocation,
        destEp: StorageEndpoint,
        destDir: RemoteLocation,
        mode: TransferMode
    ) {
        if destEp.requiresAttention {
            alertMessage = destEp.statusMessage ?? "Destination device '\(destEp.name)' is not ready."
            return
        }
        if destEp.isReadOnly {
            alertMessage = "'\(destEp.name)' is read-only and cannot receive files."
            return
        }
        if mode == .move && sourceEp.isReadOnly {
            alertMessage = "'\(sourceEp.name)' is read-only, so files cannot be moved (removed from source). Use Copy instead."
            return
        }

        enqueueTransfer(
            entries: entries,
            sourceEp: sourceEp,
            sourceParent: sourceParent,
            destEp: destEp,
            destDir: destDir,
            mode: mode
        )
    }

    private func buildEntriesFromFinderURLs(_ urls: [URL]) -> [BrowserEntry] {
        urls.map { url in
            let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey])
            let isDir = rv?.isDirectory ?? false
            let isPkg = rv?.isPackage ?? false
            let size = Int64(rv?.fileSize ?? 0)
            let mod = rv?.contentModificationDate ?? Date()
            return BrowserEntry(
                id: url.path,
                name: url.lastPathComponent,
                isDirectory: isDir,
                isPackage: isPkg,
                size: isDir && !isPkg ? 0 : size,
                modifiedDate: mod,
                isHidden: url.lastPathComponent.hasPrefix("."),
                location: .local(url)
            )
        }
    }

    private func enqueueTransfer(
        entries: [BrowserEntry],
        sourceEp: StorageEndpoint,
        sourceParent: RemoteLocation,
        destEp: StorageEndpoint,
        destDir: RemoteLocation,
        mode: TransferMode
    ) {
        let title = entries.count == 1
            ? entries[0].name
            : "\(entries[0].name) + \(entries.count - 1) more"

        let direction: TransferDirection = .bridge(from: sourceEp.name, to: destEp.name)
        let verifyEnabled = verifySHA256
        let job = TransferJob(
            title: title,
            direction: direction,
            mode: mode,
            sourceURLs: entries.compactMap(\.localURL),
            destinationDirectory: destDir.localURL,
            driveName: destEp.name,
            status: .preparing,
            totalFiles: entries.count,
            verifySHA256: verifyEnabled,
            currentFileName: entries.first?.name ?? ""
        )

        let control = TransferControl()
        controls[job.id] = control
        jobs.insert(job, at: 0)
        showTransferQueue = true

        let service = transferService
        let policy = conflictPolicy

        Task { [weak self] in
            guard let self else { return }
            do {
                let outcome = try await service.execute(
                    entries: entries,
                    from: sourceEp,
                    sourceParent: sourceParent,
                    to: destEp,
                    destinationDirectory: destDir,
                    mode: mode,
                    conflictPolicy: policy,
                    verifySHA256: verifyEnabled,
                    control: control,
                    onProgress: { [weak self] snapshot in
                        await MainActor.run {
                            self?.applyProgress(snapshot, to: job.id)
                        }
                    },
                    onConflict: { [weak self] prompt in
                        guard let self else { return (.cancelAll, false) }
                        return await self.askUserConflict(prompt: prompt)
                    }
                )

                await MainActor.run {
                    self.markJobCompleted(jobID: job.id, filesCompleted: outcome.filesCompleted, filesSkipped: outcome.filesSkipped)
                }
            } catch TransferError.cancelled, AndroidMTPError.cancelled, AndroidADBError.cancelled, IOSDeviceError.cancelled, WiFiLANError.cancelled {
                await MainActor.run {
                    self.markJobCancelled(jobID: job.id)
                }
            } catch {
                await MainActor.run {
                    self.markJobFailed(jobID: job.id, message: error.localizedDescription)
                }
            }
        }
    }

    public func togglePause(jobID: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }),
              let control = controls[jobID]
        else { return }

        if control.isPaused {
            control.resume()
            jobs[idx].status = .transferring
        } else if jobs[idx].status == .transferring || jobs[idx].status == .preparing {
            control.pause()
            jobs[idx].status = .paused
        }
    }

    public func cancelJob(jobID: UUID) {
        controls[jobID]?.cancel()
        if let idx = jobs.firstIndex(where: { $0.id == jobID }), jobs[idx].status.isActive {
            jobs[idx].status = .cancelled
            jobs[idx].finishedAt = Date()
        }
    }

    public func clearCompletedJobs() {
        jobs.removeAll { $0.status.isTerminal }
    }

    public func resolveConflict(resolution: ConflictResolution, applyToAll: Bool) {
        guard let pending = activeConflict else { return }
        activeConflict = nil
        conflictApplyToAll = false
        pending.continuation.resume(returning: (resolution, applyToAll))
    }

    // MARK: - Private Helpers

    private func applyProgress(_ snapshot: TransferProgressSnapshot, to jobID: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        if jobs[idx].status == .preparing {
            jobs[idx].status = (controls[jobID]?.isPaused == true) ? .paused : .transferring
        }
        jobs[idx].totalBytes = snapshot.totalBytes
        jobs[idx].bytesTransferred = snapshot.bytesTransferred
        jobs[idx].totalFiles = snapshot.totalFiles
        jobs[idx].filesCompleted = snapshot.filesCompleted
        jobs[idx].filesSkipped = snapshot.filesSkipped
        jobs[idx].filesVerified = snapshot.filesVerified
        if let hash = snapshot.lastVerifiedSHA256 {
            jobs[idx].lastVerifiedSHA256 = hash
        }
        jobs[idx].currentFileName = snapshot.currentFileName
        jobs[idx].speedBytesPerSecond = snapshot.speedBytesPerSecond
        jobs[idx].estimatedSecondsRemaining = snapshot.estimatedSecondsRemaining
    }

    private func markJobCompleted(jobID: UUID, filesCompleted: Int, filesSkipped: Int) {
        var driveName = "destination"
        var verifiedCount = 0
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            driveName = jobs[idx].driveName
            jobs[idx].filesCompleted = filesCompleted
            jobs[idx].filesSkipped = filesSkipped
            if jobs[idx].verifySHA256 {
                jobs[idx].filesVerified = max(jobs[idx].filesVerified, filesCompleted)
            }
            verifiedCount = jobs[idx].filesVerified
            jobs[idx].bytesTransferred = jobs[idx].totalBytes
            jobs[idx].speedBytesPerSecond = 0
            jobs[idx].estimatedSecondsRemaining = 0
            jobs[idx].finishedAt = Date()
            jobs[idx].status = filesSkipped > 0 ? .completedWithSkips(filesSkipped) : .completed
        }
        controls.removeValue(forKey: jobID)
        refreshPane(.left)
        refreshPane(.right)
        if filesSkipped > 0 {
            showToast(
                "Transfer Completed with Skips",
                subtitle: "\(filesCompleted) transferred, \(filesSkipped) skipped -> \(driveName)",
                icon: "exclamationmark.circle.fill",
                style: .warning
            )
        } else {
            let verifyNote = verifiedCount > 0 ? " (SHA-256 verified)" : ""
            showToast(
                "Transfer Complete",
                subtitle: "\(filesCompleted) file\(filesCompleted == 1 ? "" : "s") -> \(driveName)\(verifyNote)",
                icon: verifiedCount > 0 ? "checkmark.shield.fill" : "checkmark.circle.fill",
                style: .success
            )
        }
    }

    private func markJobCancelled(jobID: UUID) {
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            jobs[idx].status = .cancelled
            jobs[idx].speedBytesPerSecond = 0
            jobs[idx].estimatedSecondsRemaining = nil
            jobs[idx].finishedAt = Date()
        }
        controls.removeValue(forKey: jobID)
        refreshPane(.left)
        refreshPane(.right)
        showToast("Transfer Cancelled", icon: "slash.circle.fill", style: .info)
    }

    private func markJobFailed(jobID: UUID, message: String) {
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            jobs[idx].status = .failed(message)
            jobs[idx].speedBytesPerSecond = 0
            jobs[idx].estimatedSecondsRemaining = nil
            jobs[idx].finishedAt = Date()
        }
        controls.removeValue(forKey: jobID)
        refreshPane(.left)
        refreshPane(.right)
        showToast("Transfer Failed", subtitle: message, icon: "exclamationmark.triangle.fill", style: .error)
    }

    private func askUserConflict(prompt: ConflictPrompt) async -> (ConflictResolution, Bool) {
        await withCheckedContinuation { continuation in
            self.conflictApplyToAll = false
            self.activeConflict = ActiveConflictState(prompt: prompt, continuation: continuation)
        }
    }

    private func orderedSelection(in side: PaneSide) -> [BrowserEntry] {
        let model = pane(side)
        let visible = filteredEntries(for: side)
        return visible.filter { model.selection.contains($0.id) }
    }

    // MARK: - v3.0 SHA-256 Checksum Inspector

    public func computeInspectorSHA256(for entry: BrowserEntry) {
        checksumTask?.cancel()
        inspectorChecksumEntryID = entry.id
        inspectorChecksumValue = nil
        inspectorChecksumError = nil
        inspectorChecksumLoading = true

        let service = transferService
        checksumTask = Task { [weak self] in
            guard let self else { return }
            do {
                let digest = try await ChecksumService.computeSHA256(for: entry, transferService: service)
                await MainActor.run {
                    guard self.inspectorChecksumEntryID == entry.id else { return }
                    self.inspectorChecksumValue = digest
                    self.inspectorChecksumLoading = false
                }
            } catch {
                await MainActor.run {
                    guard self.inspectorChecksumEntryID == entry.id else { return }
                    self.inspectorChecksumError = error.localizedDescription
                    self.inspectorChecksumLoading = false
                }
            }
        }
    }

    // MARK: - v3.0 Deep Search

    public func toggleDeepSearch(in side: PaneSide) {
        activePane = side
        let nextState = !pane(side).isDeepSearchEnabled
        updatePane(side) {
            $0.isDeepSearchEnabled = nextState
            if !nextState {
                $0.deepSearchResults = nil
                $0.isDeepSearching = false
                $0.deepSearchScannedFolders = 0
            }
        }
        if nextState {
            triggerDeepSearch(in: side)
        } else {
            deepSearchTasks[side]?.cancel()
        }
    }

    public func updateSearchText(_ text: String, in side: PaneSide) {
        updatePane(side) { $0.searchText = text }
        if pane(side).isDeepSearchEnabled {
            triggerDeepSearch(in: side)
        }
    }

    public func triggerDeepSearch(in side: PaneSide) {
        deepSearchTasks[side]?.cancel()
        let query = pane(side).searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pane(side).isDeepSearchEnabled,
              !query.isEmpty,
              let root = pane(side).currentLocation
        else {
            updatePane(side) {
                $0.deepSearchResults = nil
                $0.isDeepSearching = false
                $0.deepSearchScannedFolders = 0
            }
            return
        }

        let showHidden = showHiddenFiles
        let searchService = deepSearchService
        updatePane(side) {
            $0.isDeepSearching = true
            $0.deepSearchScannedFolders = 0
            $0.deepSearchResults = []
        }

        deepSearchTasks[side] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard let self, !Task.isCancelled else { return }
            do {
                let results = try await searchService.search(
                    at: root,
                    query: query,
                    showHidden: showHidden,
                    maxResults: 350,
                    onProgress: { prog in
                        await MainActor.run {
                            guard self.pane(side).currentLocation == root,
                                  self.pane(side).searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query
                            else { return }
                            self.updatePane(side) {
                                $0.deepSearchScannedFolders = prog.scannedFolders
                            }
                        }
                    },
                    onPartialResults: { partial in
                        await MainActor.run {
                            guard self.pane(side).currentLocation == root,
                                  self.pane(side).searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query
                            else { return }
                            self.updatePane(side) {
                                $0.deepSearchResults = partial
                            }
                        }
                    }
                )
                await MainActor.run {
                    guard self.pane(side).currentLocation == root,
                          self.pane(side).searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query
                    else { return }
                    self.updatePane(side) {
                        $0.deepSearchResults = results
                        $0.isDeepSearching = false
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.updatePane(side) { $0.isDeepSearching = false }
                }
            } catch {
                await MainActor.run {
                    self.updatePane(side) { $0.isDeepSearching = false }
                    self.showToast("Deep Search Failed", subtitle: error.localizedDescription, icon: "exclamationmark.triangle.fill", style: .warning)
                }
            }
        }
    }

    public func cancelDeepSearch(in side: PaneSide) {
        deepSearchTasks[side]?.cancel()
        updatePane(side) { $0.isDeepSearching = false }
    }

    public func revealInContainingFolder(_ entry: BrowserEntry, in side: PaneSide) {
        let parentLoc = DeepSearchService.parentFolderLocation(for: entry)
        updatePane(side) {
            $0.isDeepSearchEnabled = false
            $0.deepSearchResults = nil
            $0.isDeepSearching = false
            $0.searchText = ""
            $0.pendingRevealSelectionID = entry.id
        }
        navigate(side: side, to: parentLoc, recordHistory: true)
    }

    // MARK: - v3.0 Wi-Fi / LAN & QR Pairing

    public func refreshLANInterfaces() {
        let list = LANPairingHelper.localIPv4Interfaces()
        availableLANInterfaces = list
        if !list.contains(where: { $0.address == selectedLANInterfaceIP }) {
            selectedLANInterfaceIP = list.first?.address ?? "127.0.0.1"
        }
    }

    public func toggleWiFiSharing() {
        let server = deviceManager.wifiServer
        if server.isRunning {
            server.stop()
            showToast("Wi-Fi Sharing Stopped", icon: "wifi.slash", style: .info)
            return
        }

        refreshLANInterfaces()
        Task {
            do {
                let boundPort = try await server.start()
                showToast(
                    "Wi-Fi Sharing Active",
                    subtitle: "Scan QR or open http://\(selectedLANInterfaceIP):\(boundPort)",
                    icon: "wifi",
                    style: .success
                )
            } catch {
                alertMessage = "Could not start Wi-Fi server: \(error.localizedDescription)"
            }
        }
    }

    public func chooseWiFiSharedFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Folder to Share Over Wi-Fi"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = deviceManager.wifiServer.sharedRootURL
        panel.prompt = "Share Folder"
        if panel.runModal() == .OK, let url = panel.url {
            deviceManager.wifiServer.updateSharedRoot(url)
            showToast("Wi-Fi Shared Folder Updated", subtitle: url.lastPathComponent, icon: "folder.fill", style: .info)
        }
    }

    public func pairWithLANPeer(urlString: String, manualToken: String? = nil) async throws -> PairedLANPeer {
        let peer = try await deviceManager.wifiDiscovery.pairWithURLString(urlString, manualToken: manualToken)
        await deviceManager.refreshNow()
        showToast("LAN Peer Connected", subtitle: peer.name, icon: "wifi", style: .success)
        return peer
    }

    public func removeLANPeer(_ peer: PairedLANPeer) {
        deviceManager.wifiDiscovery.removePairedPeer(peer)
        Task {
            await deviceManager.refreshNow()
        }
    }

    // MARK: - v3.0 Smart Incremental Folder Sync

    public func enqueueFolderSync(plan: SyncPlan, verifySHA256 syncVerifySHA256: Bool) {
        let title = "Sync: \(plan.sourceRoot.displayPath.split(separator: "/").last.map(String.init) ?? plan.sourceEndpoint.name)"
        let direction: TransferDirection = .bridge(from: plan.sourceEndpoint.name, to: plan.targetEndpoint.name)
        let job = TransferJob(
            title: title,
            direction: direction,
            mode: .sync,
            destinationDirectory: plan.targetRoot.localURL,
            driveName: plan.targetEndpoint.name,
            status: .preparing,
            totalBytes: plan.totalBytesToTransfer,
            totalFiles: plan.actionableCount,
            verifySHA256: syncVerifySHA256,
            currentFileName: "Starting smart sync..."
        )

        let control = TransferControl()
        controls[job.id] = control
        jobs.insert(job, at: 0)
        showTransferQueue = true

        let syncService = folderSyncService
        Task { [weak self] in
            guard let self else { return }
            do {
                let report = try await syncService.executeSync(
                    plan: plan,
                    verifySHA256: syncVerifySHA256,
                    control: control
                ) { [weak self] snapshot in
                    await MainActor.run {
                        self?.applyProgress(snapshot, to: job.id)
                    }
                }

                await MainActor.run {
                    let completed = report.filesCopied + report.filesUpdated + report.filesDeleted
                    if let idx = self.jobs.firstIndex(where: { $0.id == job.id }) {
                        self.jobs[idx].filesVerified = report.filesVerifiedSHA256
                    }
                    self.markJobCompleted(jobID: job.id, filesCompleted: completed, filesSkipped: report.filesSkippedUnchanged)
                    self.showToast(
                        "Smart Sync Complete",
                        subtitle: "\(report.filesCopied) copied, \(report.filesUpdated) updated, \(report.filesDeleted) deleted, \(report.filesSkippedUnchanged) unchanged",
                        icon: "arrow.triangle.2.circlepath.circle.fill",
                        style: .success
                    )
                }
            } catch TransferError.cancelled, AndroidMTPError.cancelled, AndroidADBError.cancelled, IOSDeviceError.cancelled, WiFiLANError.cancelled {
                await MainActor.run {
                    self.markJobCancelled(jobID: job.id)
                }
            } catch {
                await MainActor.run {
                    self.markJobFailed(jobID: job.id, message: error.localizedDescription)
                }
            }
        }
    }
}
