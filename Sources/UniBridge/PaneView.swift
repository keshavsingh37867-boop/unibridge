import AppKit
import SwiftUI
import UniBridgeCore
import UniformTypeIdentifiers

struct DevicePaneView: View {
    @ObservedObject var state: AppState
    let side: PaneSide

    private var model: PaneModel {
        state.pane(side)
    }

    private var selectedEndpoint: StorageEndpoint? {
        state.endpoint(for: side)
    }

    private var isActivePane: Bool {
        state.activePane == side
    }

    private var entries: [BrowserEntry] {
        state.filteredEntries(for: side)
    }

    private var dropTargetedBinding: Binding<Bool> {
        side == .left ? $state.leftPane.isDropTargeted : $state.rightPane.isDropTargeted
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { state.pane(side).searchText },
            set: { state.updateSearchText($0, in: side) }
        )
    }

    private var paneAccent: Color {
        side == .left ? .blue : .teal
    }

    var body: some View {
        VStack(spacing: 0) {
            paneHeader
            Divider()

            if let ep = selectedEndpoint {
                if ep.platform == .macOS {
                    macQuickBar
                    Divider()
                } else {
                    deviceStatusBanner(endpoint: ep)
                    Divider()
                }

                if ep.requiresAttention {
                    attentionStateView(endpoint: ep)
                } else {
                    navigationAndSearchBar
                    Divider()
                    if model.isDeepSearchEnabled && !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        deepSearchStatusBar
                        Divider()
                    }
                    categoryFilterBar
                    Divider()
                    if model.viewMode == .list {
                        columnHeaderBar
                        Divider()
                    }
                    ZStack(alignment: .bottom) {
                        fileBrowserBody
                        if !model.selection.isEmpty {
                            selectionActionBar(endpoint: ep)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 8)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.24, dampingFraction: 0.85), value: model.selection.isEmpty)
                    Divider()
                    paneFooter(endpoint: ep)
                }
            } else {
                noDeviceEmptyState
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    model.isDropTargeted
                        ? Color.accentColor
                        : (isActivePane ? paneAccent.opacity(0.65) : Color.secondary.opacity(0.22)),
                    lineWidth: model.isDropTargeted ? 2.5 : (isActivePane ? 1.5 : 1)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .center) {
            if model.isDropTargeted {
                dropOverlayBadge
            }
        }
        .onDrop(of: [.fileURL, .text], isTargeted: dropTargetedBinding) { providers in
            handleDrop(providers: providers, destinationOverride: nil)
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                state.setActivePane(side)
            }
        )
    }

    // MARK: - Header & Device Selector

    private var paneHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: selectedEndpoint?.platform.sfSymbolName ?? "externaldrive.badge.plus")
                .font(.title3.weight(.semibold))
                .foregroundStyle(platformColor(selectedEndpoint?.platform))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Menu {
                        endpointPickerMenuItems
                    } label: {
                        HStack(spacing: 5) {
                            Text(selectedEndpoint?.name ?? "Choose Device...")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: false, vertical: true)

                    if isActivePane {
                        Text("ACTIVE")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(paneAccent.opacity(0.18))
                            .foregroundStyle(paneAccent)
                            .clipShape(Capsule())
                    }
                }

                if let ep = selectedEndpoint {
                    Text(ep.platform == .macOS ? (model.currentLocation?.displayPath ?? ep.subtitle) : ep.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Click any device chip above or drop files here")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            // List / Grid View Switcher
            HStack(spacing: 2) {
                Button {
                    state.setViewMode(.list, in: side)
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.caption.weight(.semibold))
                        .padding(5)
                        .background(model.viewMode == .list ? Color.accentColor.opacity(0.2) : Color.clear)
                        .foregroundStyle(model.viewMode == .list ? Color.accentColor : Color.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("List View (Cmd+1)")

                Button {
                    state.setViewMode(.grid, in: side)
                } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.caption.weight(.semibold))
                        .padding(5)
                        .background(model.viewMode == .grid ? Color.accentColor.opacity(0.2) : Color.clear)
                        .foregroundStyle(model.viewMode == .grid ? Color.accentColor : Color.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Grid View with Thumbnails (Cmd+2)")
            }
            .padding(2)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 7))

            if let ep = selectedEndpoint {
                if ep.platform == .macOS {
                    Button {
                        state.chooseMacFolder(in: side)
                    } label: {
                        Label("Folder...", systemImage: "folder.badge.gearshape")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if ep.platform == .pendrive, ep.driveInfo != nil {
                    Button {
                        state.ejectPendrive(in: side)
                    } label: {
                        if state.isEjecting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(ep.driveInfo?.isCustomFolder == true ? "Disconnect" : "Safe Eject", systemImage: "eject.fill")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(state.isEjecting)
                } else {
                    Text(ep.detailBadge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(platformColor(ep.platform).opacity(0.15))
                        .foregroundStyle(platformColor(ep.platform))
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var endpointPickerMenuItems: some View {
        let macs = state.endpoints.filter { $0.platform == .macOS }
        let pendrives = state.endpoints.filter { $0.platform == .pendrive }
        let androids = state.endpoints.filter { $0.platform == .androidMTP || $0.platform == .androidADB }
        let iosDevices = state.endpoints.filter { $0.platform == .iosMedia || $0.platform == .iosApp }
        let wifiPeers = state.endpoints.filter { $0.platform == .wifiLAN }

        if !macs.isEmpty {
            Section("macOS") {
                ForEach(macs) { ep in endpointButton(ep) }
            }
        }
        if !pendrives.isEmpty {
            Section("USB / OTG Pendrives") {
                ForEach(pendrives) { ep in endpointButton(ep) }
            }
        }
        if !androids.isEmpty {
            Section("Android Devices") {
                ForEach(androids) { ep in endpointButton(ep) }
            }
        }
        if !iosDevices.isEmpty {
            Section("iPhone & iPad (iOS)") {
                ForEach(iosDevices) { ep in endpointButton(ep) }
            }
        }
        if !wifiPeers.isEmpty {
            Section("Wi-Fi / LAN Peers") {
                ForEach(wifiPeers) { ep in endpointButton(ep) }
            }
        }

        Divider()
        Button {
            state.showWiFiPairingSheet = true
        } label: {
            Label("Wi-Fi / LAN & QR Pairing...", systemImage: "wifi")
        }
        Button {
            state.chooseCustomFolderEndpoint(in: side)
        } label: {
            Label("Open Custom Folder as Target...", systemImage: "folder.badge.plus")
        }
        Button {
            state.rescanDevices()
        } label: {
            Label("Rescan All Connected Devices", systemImage: "arrow.clockwise")
        }
    }

    private func endpointButton(_ ep: StorageEndpoint) -> some View {
        Button {
            state.selectEndpoint(ep, in: side)
        } label: {
            HStack {
                Label("\(ep.name) (\(ep.detailBadge))", systemImage: ep.platform.sfSymbolName)
                if ep.id == selectedEndpoint?.id {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private var macQuickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(state.macQuickLocations, id: \.url) { loc in
                    let isActive = model.currentLocation == .local(loc.url)
                    Button {
                        state.setActivePane(side)
                        state.navigate(side: side, to: .local(loc.url))
                    } label: {
                        Label(loc.label, systemImage: loc.icon)
                            .font(.caption.weight(isActive ? .semibold : .regular))
                    }
                    .buttonStyle(.bordered)
                    .tint(isActive ? .accentColor : .secondary)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    private var deepSearchStatusBar: some View {
        HStack(spacing: 8) {
            if model.isDeepSearching {
                ProgressView().controlSize(.small)
                Text("Deep searching subfolders (\(model.deepSearchScannedFolders) folders, \(entries.count) matches)...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Stop") {
                    state.cancelDeepSearch(in: side)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text("Deep search: \(entries.count) recursive match\(entries.count == 1 ? "" : "es") under \(model.currentLocation?.displayPath ?? "/")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Clear Deep") {
                    state.toggleDeepSearch(in: side)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08))
    }

    private func deviceStatusBanner(endpoint: StorageEndpoint) -> some View {
        HStack(spacing: 8) {
            if endpoint.totalBytes > 0 {
                ProgressView(value: endpoint.usageFraction)
                    .tint(endpoint.usageFraction > 0.9 ? .red : platformColor(endpoint.platform))
                    .frame(maxWidth: 140)
                Text("\(FormattingHelpers.formatByteCount(endpoint.availableBytes)) free of \(FormattingHelpers.formatByteCount(endpoint.totalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(endpoint.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let note = endpoint.statusMessage {
                Label(note, systemImage: endpoint.isReadOnly ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(endpoint.isReadOnly ? Color.orange : Color.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    private var navigationAndSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Button {
                    state.setActivePane(side)
                    state.goBack(side)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!state.canGoBack(side))
                .help("Back")

                Button {
                    state.setActivePane(side)
                    state.goForward(side)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!state.canGoForward(side))
                .help("Forward")

                Button {
                    state.setActivePane(side)
                    state.goUp(side)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .disabled(!state.canGoUp(side))
                .help("Parent Folder (Backspace)")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            breadcrumbBar

            HStack(spacing: 4) {
                Image(systemName: model.isDeepSearchEnabled ? "sparkle.magnifyingglass" : "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(model.isDeepSearchEnabled ? Color.accentColor : Color.secondary)
                TextField(model.isDeepSearchEnabled ? "Deep search..." : "Filter...", text: searchTextBinding)
                    .textFieldStyle(.plain)
                    .font(.caption)
                if !searchTextBinding.wrappedValue.isEmpty {
                    Button {
                        searchTextBinding.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(model.isDeepSearchEnabled ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .frame(width: 145)

            Button {
                state.toggleDeepSearch(in: side)
            } label: {
                Text("Deep")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(model.isDeepSearchEnabled ? .accentColor : .secondary)
            .controlSize(.small)
            .help("Toggle recursive Deep Search across subfolders and connected devices")

            Button {
                state.setActivePane(side)
                state.promptNewFolder(in: side)
            } label: {
                Image(systemName: "folder.badge.plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(selectedEndpoint?.isReadOnly == true)
            .help("New Folder (Cmd+N)")

            Button {
                state.setActivePane(side)
                state.refreshPane(side)
            } label: {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Refresh Folder")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(EntryCategory.allCases) { category in
                    let count = state.categoryCount(category, in: side)
                    let isSelected = model.categoryFilter == category
                    if category == .all || count > 0 || isSelected {
                        Button {
                            state.setCategoryFilter(category, in: side)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: category.sfSymbolName)
                                    .font(.system(size: 10))
                                Text(category.rawValue)
                                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                                if category != .all && count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(isSelected ? paneAccent : Color(nsColor: .windowBackgroundColor))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(isSelected ? Color.clear : Color.secondary.opacity(0.22), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.32))
    }

    private var breadcrumbBar: some View {
        let crumbs = buildBreadcrumbs()
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(crumbs.indices, id: \.self) { idx in
                    let crumb = crumbs[idx]
                    let isLast = idx == crumbs.count - 1
                    Button {
                        state.setActivePane(side)
                        state.navigate(side: side, to: crumb.location)
                    } label: {
                        Text(crumb.label)
                            .font(.caption.weight(isLast ? .semibold : .regular))
                            .foregroundStyle(isLast ? Color.primary : Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(isLast ? Color.secondary.opacity(0.14) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)

                    if !isLast {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var columnHeaderBar: some View {
        HStack(spacing: 8) {
            sortHeader("Name", field: .name)
                .frame(maxWidth: .infinity, alignment: .leading)
            sortHeader("Size", field: .size)
                .frame(width: 78, alignment: .trailing)
            sortHeader("Modified", field: .dateModified)
                .frame(width: 122, alignment: .trailing)
            Spacer()
                .frame(width: 48)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))
    }

    private func sortHeader(_ title: String, field: SortField) -> some View {
        Button {
            state.setActivePane(side)
            state.toggleSort(side: side, field: field)
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if model.sortField == field {
                    Image(systemName: model.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - List / Grid & Empty States

    private var fileBrowserBody: some View {
        Group {
            if let errorMessage = model.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Retry") {
                        state.refreshPane(side)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else if entries.isEmpty && !model.isLoading {
                VStack(spacing: 10) {
                    Image(systemName: model.searchText.isEmpty && model.categoryFilter == .all ? "folder" : "magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text(emptyStateHeading)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    if model.categoryFilter != .all || !model.searchText.isEmpty {
                        Button("Reset Filters") {
                            searchTextBinding.wrappedValue = ""
                            state.setCategoryFilter(.all, in: side)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Text("Drag files from Finder or the opposite pane, or click New Folder")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { state.clearSelection(side) }
            } else if model.viewMode == .grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 146), spacing: 10)], spacing: 10) {
                        ForEach(entries) { entry in
                            let isDropFolder = entry.isDirectory && !entry.isPackage && model.dropTargetFolderID == entry.id
                            BrowserGridCardView(
                                entry: entry,
                                side: side,
                                isSelected: model.selection.contains(entry.id),
                                isDropTarget: isDropFolder,
                                canQuickCopy: canQuickCopyToOppositePane,
                                thumbnailService: state.thumbnailService,
                                onClick: { modifiers in
                                    state.handleRowClick(entry: entry, side: side, modifiers: modifiers)
                                },
                                onDoubleClick: {
                                    state.openEntry(entry, in: side)
                                },
                                onQuickCopy: {
                                    state.transfer(entries: [entry], from: side, to: side.other, mode: .copy)
                                }
                            )
                            .onDrag { makeDragProvider(for: entry) }
                            .if(entry.isDirectory && !entry.isPackage) { view in
                                view.onDrop(of: [.fileURL, .text], isTargeted: folderDropTargetedBinding(for: entry)) { providers in
                                    handleDrop(providers: providers, destinationOverride: entry.location)
                                }
                            }
                            .contextMenu {
                                entryContextMenu(for: entry)
                            }
                        }
                    }
                    .padding(10)
                    .padding(.bottom, model.selection.isEmpty ? 4 : 52)
                }
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { state.clearSelection(side) }
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(entries) { entry in
                            let isDropFolder = entry.isDirectory && !entry.isPackage && model.dropTargetFolderID == entry.id
                            BrowserRowView(
                                entry: entry,
                                side: side,
                                isSelected: model.selection.contains(entry.id),
                                isDropTarget: isDropFolder,
                                canQuickCopy: canQuickCopyToOppositePane,
                                thumbnailService: state.thumbnailService,
                                onClick: { modifiers in
                                    state.handleRowClick(entry: entry, side: side, modifiers: modifiers)
                                },
                                onDoubleClick: {
                                    state.openEntry(entry, in: side)
                                },
                                onQuickCopy: {
                                    state.transfer(entries: [entry], from: side, to: side.other, mode: .copy)
                                },
                                onQuickInspect: {
                                    state.handleRowClick(entry: entry, side: side, modifiers: [])
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        state.showInspector = true
                                    }
                                }
                            )
                            .onDrag { makeDragProvider(for: entry) }
                            .if(entry.isDirectory && !entry.isPackage) { view in
                                view.onDrop(of: [.fileURL, .text], isTargeted: folderDropTargetedBinding(for: entry)) { providers in
                                    handleDrop(providers: providers, destinationOverride: entry.location)
                                }
                            }
                            .contextMenu {
                                entryContextMenu(for: entry)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .padding(.bottom, model.selection.isEmpty ? 4 : 52)
                }
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { state.clearSelection(side) }
                )
            }
        }
    }

    private var emptyStateHeading: String {
        if !model.searchText.isEmpty {
            return "No items matching \"\(model.searchText)\""
        }
        if model.categoryFilter != .all {
            return "No \(model.categoryFilter.rawValue.lowercased()) in this folder"
        }
        return "This folder is empty"
    }

    private var canQuickCopyToOppositePane: Bool {
        guard let other = state.endpoint(for: side.other),
              state.pane(side.other).currentLocation != nil
        else { return false }
        return !other.isReadOnly && !other.requiresAttention
    }

    private func folderDropTargetedBinding(for entry: BrowserEntry) -> Binding<Bool> {
        Binding(
            get: { model.dropTargetFolderID == entry.id },
            set: { targeted in
                state.setDropTargetFolder(targeted ? entry.id : (model.dropTargetFolderID == entry.id ? nil : model.dropTargetFolderID), in: side)
            }
        )
    }

    private func makeDragProvider(for entry: BrowserEntry) -> NSItemProvider {
        let dragged: [BrowserEntry]
        if model.selection.contains(entry.id) {
            dragged = entries.filter { model.selection.contains($0.id) }
        } else {
            dragged = [entry]
        }
        state.activeInternalDrag = (side, dragged)
        if let localURL = entry.localURL {
            return NSItemProvider(object: localURL as NSURL)
        }
        return NSItemProvider(object: entry.id as NSString)
    }

    // MARK: - Floating Selection Action Bar

    private func selectionActionBar(endpoint: StorageEndpoint) -> some View {
        let selectedItems = entries.filter { model.selection.contains($0.id) }
        let selectedBytes = selectedItems.reduce(Int64(0)) { $0 + ($1.isDirectory && !$1.isPackage ? 0 : $1.size) }
        let otherName = state.endpoint(for: side.other)?.name ?? "Other"

        return HStack(spacing: 8) {
            Text("\(selectedItems.count) selected • \(FormattingHelpers.formatByteCount(selectedBytes))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer()

            Button {
                state.transfer(entries: selectedItems, from: side, to: side.other, mode: .copy)
            } label: {
                Label("Copy to \(otherName)", systemImage: side == .left ? "arrow.right.circle.fill" : "arrow.left.circle.fill")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(paneAccent)
            .controlSize(.small)
            .disabled(!canQuickCopyToOppositePane)

            Button {
                state.transfer(entries: selectedItems, from: side, to: side.other, mode: .move)
            } label: {
                Label("Move", systemImage: side == .left ? "arrow.right.square" : "arrow.left.square")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!canQuickCopyToOppositePane || endpoint.isReadOnly)

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    state.showInspector = true
                }
            } label: {
                Image(systemName: "eye.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Inspect Selection (Space)")

            if selectedItems.count == 1, let single = selectedItems.first, !single.isDirectory || single.isPackage {
                Button {
                    state.openQuickReview(single, in: side)
                } label: {
                    Label("Review", systemImage: "play.rectangle")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open & Review Content")
            }

            if selectedItems.count == 1, let single = selectedItems.first {
                Button {
                    state.promptRename(entry: single, in: side)
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(endpoint.isReadOnly)
                .help("Rename")
            }

            Button(role: .destructive) {
                state.requestDelete(entries: selectedItems, in: side)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(endpoint.isReadOnly)
            .help("Delete Selected (Backspace)")

            Button {
                state.clearSelection(side)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Clear Selection (Esc)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(paneAccent.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
    }

    private func paneFooter(endpoint: StorageEndpoint) -> some View {
        HStack(spacing: 8) {
            Text("\(entries.count) item\(entries.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !entries.isEmpty {
                Button("Select All") {
                    state.selectAll(in: side)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            }

            Spacer()

            if endpoint.availableBytes > 0 {
                Text("\(FormattingHelpers.formatByteCount(endpoint.availableBytes)) available")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    }

    private func attentionStateView(endpoint: StorageEndpoint) -> some View {
        let isIOS = endpoint.platform == .iosMedia || endpoint.platform == .iosApp
        let isWiFi = endpoint.platform == .wifiLAN
        let steps: [String] = isWiFi
            ? [
                "1. Ensure both devices are connected to the same Wi-Fi / LAN network.",
                "2. Check that Wi-Fi Sharing is started on the remote UniBridge peer.",
                "3. Click Rescan below or open Wi-Fi / QR to re-pair."
            ]
            : (isIOS
               ? [
                "1. Unlock your iPhone/iPad with your passcode.",
                "2. Tap \"Trust This Computer\" when the prompt appears.",
                "3. Keep the screen awake and click Retry below."
               ]
               : [
                "1. Unlock your Android phone screen.",
                "2. Swipe down Notifications -> tap \"Charging this device via USB\" -> select \"File Transfer (MTP)\".",
                "3. Or enable Developer Options -> USB Debugging for fast ADB mode."
               ])

        return VStack(spacing: 14) {
            Image(systemName: isWiFi ? "wifi.exclamationmark" : (isIOS ? "iphone.and.arrow.forward" : "lock.shield.fill"))
                .font(.system(size: 42))
                .foregroundStyle(.orange)
                .symbolEffect(.pulse)

            Text(endpoint.name)
                .font(.title3.weight(.semibold))

            Text(endpoint.statusMessage ?? "Approve USB access on your device to continue.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(steps, id: \.self) { step in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.top, 2)
                        Text(step)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.28), lineWidth: 1))
            .frame(maxWidth: 400)

            Button {
                state.rescanDevices()
            } label: {
                Label("Retry / Rescan Devices", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var noDeviceEmptyState: some View {
        VStack(spacing: 14) {
            HStack(spacing: 16) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                Image(systemName: "smartphone")
                    .font(.system(size: 28))
                    .foregroundStyle(.green)
                Image(systemName: "iphone")
                    .font(.system(size: 28))
                    .foregroundStyle(.indigo)
            }

            Text("Connect a Pendrive, Android, or iPhone/iPad")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 6) {
                Label("USB / OTG Pendrives & SD Cards mount automatically", systemImage: "checkmark.circle.fill")
                Label("Android: plug via USB and pick 'File Transfer (MTP)' or enable USB Debugging (ADB)", systemImage: "checkmark.circle.fill")
                Label("iOS: plug via USB, unlock, and tap 'Trust This Computer' for Media & App Documents", systemImage: "checkmark.circle.fill")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    state.rescanDevices()
                } label: {
                    Label("Rescan Devices", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    state.chooseCustomFolderEndpoint(in: side)
                } label: {
                    Label("Pick Mac Folder...", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var dropOverlayBadge: some View {
        let name = selectedEndpoint?.name ?? "Destination"
        let folderName = model.currentLocation?.displayPath
        let isCommandMove = NSEvent.modifierFlags.contains(.command) && !NSEvent.modifierFlags.contains(.option)

        return VStack(spacing: 6) {
            Image(systemName: isCommandMove ? "arrow.right.square.fill" : "arrow.down.doc.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(isCommandMove ? Color.orange : Color.accentColor)
            Text("Drop to \(isCommandMove ? "Move" : "Copy") into \(name)")
                .font(.headline)
            if let folderName, !folderName.isEmpty {
                Text(folderName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("Hold Cmd while dropping to Move")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(.ultraThickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 12)
    }

    @ViewBuilder
    private func entryContextMenu(for entry: BrowserEntry) -> some View {
        let targets: [BrowserEntry] = model.selection.contains(entry.id)
            ? entries.filter { model.selection.contains($0.id) }
            : [entry]
        let otherName = state.endpoint(for: side.other)?.name ?? "Other Pane"
        let otherReady = canQuickCopyToOppositePane

        Button {
            state.transfer(entries: targets, from: side, to: side.other, mode: .copy)
        } label: {
            Label("Copy to \(otherName)", systemImage: side == .left ? "arrow.right.circle" : "arrow.left.circle")
        }
        .disabled(!otherReady)

        Button {
            state.transfer(entries: targets, from: side, to: side.other, mode: .move)
        } label: {
            Label("Move to \(otherName)", systemImage: side == .left ? "arrow.right.square" : "arrow.left.square")
        }
        .disabled(!otherReady || selectedEndpoint?.isReadOnly == true)

        Divider()

        Button {
            state.handleRowClick(entry: entry, side: side, modifiers: [])
            state.showInspector = true
        } label: {
            Label("Quick Preview / Inspector", systemImage: "eye")
        }

        if entry.isDirectory && !entry.isPackage {
            Button {
                state.openEntry(entry, in: side)
            } label: {
                Label("Open Folder", systemImage: "folder")
            }
        } else {
            Button {
                state.openQuickReview(entry, in: side)
            } label: {
                Label("Review Content", systemImage: "play.rectangle")
            }

            Button {
                state.openInDefaultApp(entry, in: side)
            } label: {
                Label("Open in Default App", systemImage: "arrow.up.forward.app")
            }
        }

        if targets.count == 1 && entry.relativeSearchPath != nil {
            Button {
                state.revealInContainingFolder(entry, in: side)
            } label: {
                Label("Reveal in Containing Folder", systemImage: "folder.badge.magnifyingglass")
            }
        }

        if targets.count == 1 {
            Button {
                state.copyPathToClipboard(entry)
            } label: {
                Label("Copy Path", systemImage: "doc.on.clipboard")
            }
        }

        if targets.contains(where: { $0.localURL != nil }) {
            Button {
                state.revealInFinder(targets)
            } label: {
                Label("Reveal in Finder", systemImage: "finder")
            }
        }

        if targets.count == 1 {
            Button {
                state.promptRename(entry: entry, in: side)
            } label: {
                Label("Rename...", systemImage: "pencil")
            }
            .disabled(selectedEndpoint?.isReadOnly == true)
        }

        Divider()

        Button(role: .destructive) {
            state.requestDelete(entries: targets, in: side)
        } label: {
            Label("Delete...", systemImage: "trash")
        }
        .disabled(selectedEndpoint?.isReadOnly == true)
    }

    // MARK: - Helpers

    private func platformColor(_ platform: EndpointPlatform?) -> Color {
        switch platform {
        case .macOS: return .blue
        case .pendrive: return .orange
        case .androidMTP, .androidADB: return .green
        case .iosMedia, .iosApp: return .indigo
        case .wifiLAN: return .cyan
        case nil: return .secondary
        }
    }

    private func buildBreadcrumbs() -> [(label: String, location: RemoteLocation)] {
        guard let loc = model.currentLocation, let ep = selectedEndpoint else { return [] }

        switch loc {
        case .local(let url):
            if case .local(let root) = ep.rootLocation, ep.platform != .macOS {
                let rootPath = root.standardizedFileURL.path
                let curPath = url.standardizedFileURL.path
                guard curPath.hasPrefix(rootPath) else {
                    return [(url.lastPathComponent, loc)]
                }
                var out: [(String, RemoteLocation)] = [(ep.name, .local(root))]
                let comps = String(curPath.dropFirst(rootPath.count)).split(separator: "/").map(String.init)
                var rolling = root
                for c in comps {
                    rolling = rolling.appendingPathComponent(c)
                    out.append((c, .local(rolling)))
                }
                return out
            }
            var out: [(String, RemoteLocation)] = []
            var cursor = url.standardizedFileURL
            while cursor.path != "/" {
                out.append((cursor.lastPathComponent, .local(cursor)))
                cursor = cursor.deletingLastPathComponent()
            }
            out.append(("Macintosh HD", .local(URL(fileURLWithPath: "/"))))
            return Array(out.reversed().suffix(5))

        case .mtp(let bus, let dev, let storageID, _, let trail):
            var out: [(String, RemoteLocation)] = [
                (ep.name, .mtp(busLocation: bus, devNum: dev, storageID: storageID, folderID: 0, trail: []))
            ]
            for i in trail.indices {
                let prefix = Array(trail.prefix(i + 1))
                out.append((
                    trail[i].name,
                    .mtp(busLocation: bus, devNum: dev, storageID: storageID, folderID: trail[i].folderID, trail: prefix)
                ))
            }
            return out

        case .adb(let serial, let path):
            let rootPath = ep.rootLocation.displayPath
            var out: [(String, RemoteLocation)] = [(ep.name, .adb(serial: serial, path: rootPath))]
            if path.hasPrefix(rootPath), path != rootPath {
                let comps = String(path.dropFirst(rootPath.count)).split(separator: "/").map(String.init)
                var rolling = rootPath
                for c in comps {
                    rolling = rolling == "/" ? "/\(c)" : "\(rolling)/\(c)"
                    out.append((c, .adb(serial: serial, path: rolling)))
                }
            }
            return out

        case .ios(let udid, let bundleID, let path):
            let rootPath = ep.rootLocation.displayPath
            var out: [(String, RemoteLocation)] = [(ep.name, .ios(udid: udid, appBundleID: bundleID, path: rootPath))]
            if path.hasPrefix(rootPath), path != rootPath {
                let comps = String(path.dropFirst(rootPath.count)).split(separator: "/").map(String.init)
                var rolling = rootPath
                for c in comps {
                    rolling = rolling == "/" ? "/\(c)" : "\(rolling)/\(c)"
                    out.append((c, .ios(udid: udid, appBundleID: bundleID, path: rolling)))
                }
            }
            return out

        case .wifi(let peerID, let baseURL, let token, let path):
            var out: [(String, RemoteLocation)] = [(ep.name, .wifi(peerID: peerID, baseURL: baseURL, token: token, path: "/"))]
            let comps = path.split(separator: "/").map(String.init)
            var rolling = ""
            for c in comps {
                rolling += "/\(c)"
                out.append((c, .wifi(peerID: peerID, baseURL: baseURL, token: token, path: rolling)))
            }
            return out
        }
    }

    private func handleDrop(providers: [NSItemProvider], destinationOverride: RemoteLocation?) -> Bool {
        state.setDropTargetFolder(nil, in: side)
        let capturedDrag = state.activeInternalDrag
        state.activeInternalDrag = nil
        let isCommandMove = NSEvent.modifierFlags.contains(.command) && !NSEvent.modifierFlags.contains(.option)

        if let internalDrag = capturedDrag {
            if internalDrag.pane == side && destinationOverride == nil {
                return false
            }
            let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
            if !fileProviders.isEmpty {
                loadFileURLs(from: fileProviders) { urls in
                    let matchesInternal = urls.contains { dropped in
                        internalDrag.entries.contains { $0.localURL?.standardizedFileURL == dropped.standardizedFileURL }
                    }
                    if matchesInternal {
                        state.transfer(
                            entries: internalDrag.entries,
                            from: internalDrag.pane,
                            to: side,
                            destinationOverride: destinationOverride,
                            mode: isCommandMove ? .move : .copy
                        )
                    } else {
                        state.handleFinderDrop(urls: urls, onto: side, destinationOverride: destinationOverride)
                    }
                }
                return true
            }

            state.transfer(
                entries: internalDrag.entries,
                from: internalDrag.pane,
                to: side,
                destinationOverride: destinationOverride,
                mode: isCommandMove ? .move : .copy
            )
            return true
        }

        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        loadFileURLs(from: fileProviders) { urls in
            if !urls.isEmpty {
                state.handleFinderDrop(urls: urls, onto: side, destinationOverride: destinationOverride)
            }
        }
        return true
    }

    private func loadFileURLs(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let collector = DropURLCollector()
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil)
                {
                    collector.add(url)
                } else if let url = item as? URL {
                    collector.add(url)
                }
            }
        }
        group.notify(queue: .main) {
            Task { @MainActor in
                completion(collector.urls)
            }
        }
    }
}

private final class DropURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func add(_ url: URL) {
        lock.withLock { storage.append(url) }
    }

    var urls: [URL] {
        lock.withLock { storage }
    }
}

private extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}

private struct BrowserRowView: View {
    let entry: BrowserEntry
    let side: PaneSide
    let isSelected: Bool
    let isDropTarget: Bool
    let canQuickCopy: Bool
    let thumbnailService: ThumbnailService
    let onClick: (NSEvent.ModifierFlags) -> Void
    let onDoubleClick: () -> Void
    let onQuickCopy: () -> Void
    let onQuickInspect: () -> Void

    @StateObject private var hoverState = UIStateBox(false)
    @StateObject private var thumbState = UIStateBox<NSImage?>(nil)
    private var isHovered: Bool { hoverState.value }
    private var thumbnail: NSImage? { thumbState.value }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short
        return df
    }()

    private func iconForEntry() -> NSImage {
        if let local = entry.localURL {
            return NSWorkspace.shared.icon(forFile: local.path)
        }
        if entry.isDirectory && !entry.isPackage {
            return NSWorkspace.shared.icon(for: .folder)
        }
        let ext = entry.fileExtension
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            return NSWorkspace.shared.icon(for: utType)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 24, height: 24)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                } else {
                    Image(nsImage: iconForEntry())
                        .resizable()
                        .frame(width: 22, height: 22)
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(entry.isHidden ? 0.65 : 1.0)
                if let relPath = entry.relativeSearchPath {
                    Text(relPath)
                        .font(.system(size: 10))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !entry.isDirectory, !entry.fileExtension.isEmpty {
                Text(entry.fileExtension.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(isSelected ? Color.white.opacity(0.22) : Color.secondary.opacity(0.14))
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            Text(entry.isDirectory && !entry.isPackage ? "--" : FormattingHelpers.formatByteCount(entry.size))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                .frame(width: 72, alignment: .trailing)

            Text(entry.modifiedDate == .distantPast ? "--" : Self.dateFormatter.string(from: entry.modifiedDate))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                .frame(width: 118, alignment: .trailing)

            HStack(spacing: 4) {
                if isHovered || isSelected {
                    Button(action: onQuickInspect) {
                        Image(systemName: "eye")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .help("Quick Preview / Inspector")

                    if canQuickCopy {
                        Button(action: onQuickCopy) {
                            Image(systemName: side == .left ? "arrow.right.circle.fill" : "arrow.left.circle.fill")
                                .font(.system(size: 13))
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                        .help("Copy directly to other pane")
                    }
                }
            }
            .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(
                    isDropTarget
                        ? Color.accentColor.opacity(0.28)
                        : (isSelected ? Color.accentColor : (isHovered ? Color.secondary.opacity(0.12) : Color.clear))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isDropTarget ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoverState.value = hovering
        }
        .onTapGesture(count: 2) {
            onDoubleClick()
        }
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                onClick(flags)
            }
        )
        .task(id: entry.id) {
            guard thumbnail == nil,
                  ThumbnailGenerator.supportsThumbnail(fileName: entry.name, isDirectory: entry.isDirectory && !entry.isPackage)
            else { return }
            let loaded = await thumbnailService.thumbnail(for: entry, maxPixelSize: 96)
            if !Task.isCancelled {
                thumbState.value = loaded
            }
        }
    }
}

private struct BrowserGridCardView: View {
    let entry: BrowserEntry
    let side: PaneSide
    let isSelected: Bool
    let isDropTarget: Bool
    let canQuickCopy: Bool
    let thumbnailService: ThumbnailService
    let onClick: (NSEvent.ModifierFlags) -> Void
    let onDoubleClick: () -> Void
    let onQuickCopy: () -> Void

    @StateObject private var hoverState = UIStateBox(false)
    @StateObject private var thumbState = UIStateBox<NSImage?>(nil)
    private var isHovered: Bool { hoverState.value }
    private var thumbnail: NSImage? { thumbState.value }

    private func iconForEntry() -> NSImage {
        if let local = entry.localURL {
            return NSWorkspace.shared.icon(forFile: local.path)
        }
        if entry.isDirectory && !entry.isPackage {
            return NSWorkspace.shared.icon(for: .folder)
        }
        let ext = entry.fileExtension
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            return NSWorkspace.shared.icon(for: utType)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.7))
                    .frame(height: 68)
                    .overlay {
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(height: 68)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        } else {
                            Image(nsImage: iconForEntry())
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 42, height: 42)
                        }
                    }

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.white, Color.accentColor)
                        .padding(4)
                } else if isHovered && canQuickCopy {
                    Button(action: onQuickCopy) {
                        Image(systemName: side == .left ? "arrow.right.circle.fill" : "arrow.left.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Color.accentColor)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                    }
                    .buttonStyle(.plain)
                    .padding(4)
                    .help("Quick Copy")
                }
            }

            Text(entry.name)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(height: 30, alignment: .top)
                .opacity(entry.isHidden ? 0.65 : 1.0)

            Text(entry.isDirectory && !entry.isPackage ? "Folder" : FormattingHelpers.formatByteCount(entry.size))
                .font(.system(size: 10))
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
        }
        .padding(8)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(
                    isDropTarget
                        ? Color.accentColor.opacity(0.28)
                        : (isSelected ? Color.accentColor : (isHovered ? Color.secondary.opacity(0.12) : Color(nsColor: .windowBackgroundColor).opacity(0.5)))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isDropTarget ? Color.accentColor : (isSelected ? Color.accentColor : Color.secondary.opacity(0.18)),
                    lineWidth: isDropTarget ? 2 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hoverState.value = $0 }
        .onTapGesture(count: 2, perform: onDoubleClick)
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                onClick(flags)
            }
        )
        .task(id: entry.id) {
            guard thumbnail == nil,
                  ThumbnailGenerator.supportsThumbnail(fileName: entry.name, isDirectory: entry.isDirectory && !entry.isPackage)
            else { return }
            let loaded = await thumbnailService.thumbnail(for: entry, maxPixelSize: 240)
            if !Task.isCancelled {
                thumbState.value = loaded
            }
        }
        .help(entry.relativeSearchPath ?? entry.name)
    }
}
