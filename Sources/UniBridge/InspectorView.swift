import AppKit
import SwiftUI
import UniBridgeCore
import UniformTypeIdentifiers

struct InspectorView: View {
    @ObservedObject var state: AppState

    private var activeSide: PaneSide { state.activePane }
    private var endpoint: StorageEndpoint? { state.endpoint(for: activeSide) }
    private var selected: [BrowserEntry] { state.selectedEntries(for: activeSide) }
    private var otherSide: PaneSide { activeSide.other }
    private var otherEndpoint: StorageEndpoint? { state.endpoint(for: otherSide) }

    private var canCopyToOther: Bool {
        guard !selected.isEmpty,
              let other = otherEndpoint,
              state.pane(otherSide).currentLocation != nil
        else { return false }
        return !other.isReadOnly && !other.requiresAttention
    }

    private var canMoveToOther: Bool {
        canCopyToOther && endpoint?.isReadOnly != true
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Inspector", systemImage: "sidebar.right")
                    .font(.headline)
                Spacer()
                Text(activeSide == .left ? "Left Pane" : "Right Pane")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((activeSide == .left ? Color.blue : Color.teal).opacity(0.16))
                    .foregroundStyle(activeSide == .left ? Color.blue : Color.teal)
                    .clipShape(Capsule())

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.showInspector = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close Inspector (Esc or Cmd+I)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if selected.isEmpty {
                        endpointOverview
                    } else if selected.count == 1, let item = selected.first {
                        singleItemInspector(item)
                    } else {
                        multiItemInspector(selected)
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 278)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var endpointOverview: some View {
        if let ep = endpoint {
            VStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 64, height: 64)
                    .overlay {
                        Image(systemName: ep.platform.sfSymbolName)
                            .font(.system(size: 28))
                            .foregroundStyle(Color.accentColor)
                    }

                VStack(spacing: 4) {
                    Text(ep.name)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text(ep.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    metaRow("Folder", state.pane(activeSide).currentLocation?.displayPath ?? "/")
                    metaRow("Items", "\(state.filteredEntries(for: activeSide).count)")
                    if ep.totalBytes > 0 {
                        metaRow("Free Space", FormattingHelpers.formatByteCount(ep.availableBytes))
                        metaRow("Capacity", FormattingHelpers.formatByteCount(ep.totalBytes))
                    }
                    metaRow("Access", ep.isReadOnly ? "Read-Only" : "Read & Write")
                }

                Text("Select any file or folder to preview details, image thumbnails, and quick actions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
        } else {
            Text("No device selected in \(activeSide == .left ? "Left" : "Right") Pane.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func singleItemInspector(_ entry: BrowserEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            previewHero(for: entry)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(.headline)
                    .textSelection(.enabled)
                Text(entry.kindDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 7) {
                metaRow("Size", entry.isDirectory && !entry.isPackage ? "--" : FormattingHelpers.formatByteCount(entry.size))
                if entry.modifiedDate != .distantPast {
                    metaRow("Modified", Self.dateFormatter.string(from: entry.modifiedDate))
                }
                metaRow("Path", entry.localURL?.path ?? entry.location.displayPath)
            }

            Divider()

            Text("Quick Actions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 7) {
                Button {
                    state.transfer(entries: [entry], from: activeSide, to: otherSide, mode: .copy)
                } label: {
                    Label("Copy to \(otherEndpoint?.name ?? "Other Pane")", systemImage: activeSide == .left ? "arrow.right.circle.fill" : "arrow.left.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCopyToOther)

                Button {
                    state.transfer(entries: [entry], from: activeSide, to: otherSide, mode: .move)
                } label: {
                    Label("Move to \(otherEndpoint?.name ?? "Other Pane")", systemImage: activeSide == .left ? "arrow.right.square" : "arrow.left.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!canMoveToOther)

                HStack(spacing: 6) {
                    Button {
                        state.copyPathToClipboard(entry)
                    } label: {
                        Label("Copy Path", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    if entry.localURL != nil {
                        Button {
                            state.revealInFinder([entry])
                        } label: {
                            Label("Finder", systemImage: "finder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        state.promptRename(entry: entry, in: activeSide)
                    } label: {
                        Label("Rename", systemImage: "pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(endpoint?.isReadOnly == true)

                    Button(role: .destructive) {
                        state.requestDelete(entries: [entry], in: activeSide)
                    } label: {
                        Label("Delete", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(endpoint?.isReadOnly == true)
                }
            }
        }
    }

    private func multiItemInspector(_ items: [BrowserEntry]) -> some View {
        let dirCount = items.filter { $0.isDirectory && !$0.isPackage }.count
        let fileCount = items.count - dirCount
        let totalBytes = items.reduce(Int64(0)) { $0 + ($1.isDirectory && !$1.isPackage ? 0 : $1.size) }

        return VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.accentColor.opacity(0.12))
                .frame(maxWidth: .infinity)
                .frame(height: 110)
                .overlay {
                    VStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(Color.accentColor)
                        Text("\(items.count) items selected")
                            .font(.headline)
                    }
                }

            VStack(alignment: .leading, spacing: 7) {
                metaRow("Files", "\(fileCount)")
                metaRow("Folders", "\(dirCount)")
                metaRow("Combined Size", FormattingHelpers.formatByteCount(totalBytes))
            }

            Divider()

            VStack(spacing: 7) {
                Button {
                    state.transfer(entries: items, from: activeSide, to: otherSide, mode: .copy)
                } label: {
                    Label("Copy All to \(otherEndpoint?.name ?? "Other Pane")", systemImage: activeSide == .left ? "arrow.right.circle.fill" : "arrow.left.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCopyToOther)

                Button {
                    state.transfer(entries: items, from: activeSide, to: otherSide, mode: .move)
                } label: {
                    Label("Move All to \(otherEndpoint?.name ?? "Other Pane")", systemImage: activeSide == .left ? "arrow.right.square" : "arrow.left.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!canMoveToOther)

                Button(role: .destructive) {
                    state.requestDelete(entries: items, in: activeSide)
                } label: {
                    Label("Delete Selected...", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(endpoint?.isReadOnly == true)
            }
        }
    }

    @ViewBuilder
    private func previewHero(for entry: BrowserEntry) -> some View {
        if let url = entry.localURL, !entry.isDirectory, EntryCategory.images.matches(entry),
           let image = NSImage(contentsOf: url)
        {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity)
                .frame(maxHeight: 168)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                )
        } else {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .windowBackgroundColor))
                .frame(maxWidth: .infinity)
                .frame(height: 118)
                .overlay {
                    VStack(spacing: 8) {
                        Image(nsImage: iconForEntry(entry))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 56, height: 56)
                        if entry.localURL == nil && !entry.isDirectory {
                            Text("Preview after copying to Mac")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                )
        }
    }

    private func iconForEntry(_ entry: BrowserEntry) -> NSImage {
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

    private func metaRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()
}
