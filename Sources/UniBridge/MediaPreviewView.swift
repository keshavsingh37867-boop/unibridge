import AppKit
import AVKit
import PDFKit
import SwiftUI
import UniBridgeCore
import UniformTypeIdentifiers

struct MediaContentPreviewView: View {
    let entry: BrowserEntry
    let resolvedURL: URL?
    let isLoading: Bool
    let progress: Double
    let downloadedBytes: Int64
    let totalBytes: Int64
    let errorMessage: String?
    let isCompact: Bool
    let onRequestFetch: () -> Void
    let onCancelFetch: () -> Void
    let onOpenExternal: () -> Void
    let onCopyText: (String) -> Void

    @StateObject private var loadedTextBox = UIStateBox<TextPreviewPayload?>(nil)
    @StateObject private var zipEntriesBox = UIStateBox<[ZipPreviewItem]?>(nil)
    @StateObject private var imagePreviewBox = UIStateBox<(NSImage, String)?>(nil)
    @StateObject private var pdfPageCountBox = UIStateBox<Int?>(nil)

    private var previewHeight: CGFloat {
        isCompact ? 190 : 460
    }

    var body: some View {
        Group {
            if isLoading {
                loadingCard
            } else if let errorMessage {
                errorCard(errorMessage)
            } else if let url = resolvedURL {
                resolvedContentView(url: url)
            } else if entry.isDirectory && !entry.isPackage {
                folderHero
            } else {
                needsFetchCard
            }
        }
        .task(id: resolvedURL) {
            await loadDerivedContentIfNeeded(url: resolvedURL)
        }
    }

    private var loadingCard: some View {
        VStack(spacing: 10) {
            if progress > 0 {
                ProgressView(value: progress)
                    .frame(maxWidth: isCompact ? 180 : 280)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text("Fetching content from device...")
                .font(.caption.weight(.medium))
            if totalBytes > 0 {
                Text("\(FormattingHelpers.formatByteCount(downloadedBytes)) / \(FormattingHelpers.formatByteCount(totalBytes))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button("Cancel Preview", role: .cancel, action: onCancelFetch)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .frame(height: previewHeight)
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            Text("Preview unavailable")
                .font(.caption.weight(.semibold))
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(isCompact ? 3 : 6)
            HStack(spacing: 8) {
                Button("Retry Fetch", action: onRequestFetch)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("Open Externally", action: onOpenExternal)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: previewHeight)
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var needsFetchCard: some View {
        VStack(spacing: 10) {
            Image(nsImage: iconForEntry(entry))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 52, height: 52)
            Text(entry.size > 0
                 ? "File on connected device (\(FormattingHelpers.formatByteCount(entry.size)))"
                 : "File on connected device")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button {
                    onRequestFetch()
                } label: {
                    Label("Preview Content", systemImage: "eye.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(isCompact ? .small : .regular)

                Button {
                    onOpenExternal()
                } label: {
                    Label("Open App", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.bordered)
                .controlSize(isCompact ? .small : .regular)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: previewHeight)
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
    }

    private var folderHero: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Color(nsColor: .windowBackgroundColor))
            .frame(maxWidth: .infinity)
            .frame(height: isCompact ? 110 : 220)
            .overlay {
                VStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(for: .folder))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 54, height: 54)
                    Text("Folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
    }

    @ViewBuilder
    private func resolvedContentView(url: URL) -> some View {
        let ext = entry.fileExtension.lowercased()
        if EntryCategory.images.matches(entry) {
            imageViewer(url: url)
        } else if EntryCategory.videos.matches(entry) || EntryCategory.audio.matches(entry) {
            mediaPlayerViewer(url: url, isAudioOnly: EntryCategory.audio.matches(entry))
        } else if ext == "pdf" {
            pdfViewer(url: url)
        } else if Self.isTextExtension(ext) {
            textViewer()
        } else if ext == "zip" {
            zipViewer()
        } else {
            unsupportedBinaryCard(url: url)
        }
    }

    @ViewBuilder
    private func imageViewer(url: URL) -> some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .windowBackgroundColor))
                if let (img, _) = imagePreviewBox.value {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: previewHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )

            if let (_, dims) = imagePreviewBox.value, !dims.isEmpty {
                HStack {
                    Text(dims)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if entry.localURL == nil {
                        Label("Temp Cached", systemImage: "bolt.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func mediaPlayerViewer(url: URL, isAudioOnly: Bool) -> some View {
        VStack(spacing: 8) {
            if isAudioOnly {
                HStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.title2)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(FormattingHelpers.formatByteCount(entry.size))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            AVPlayerContainerView(url: url)
                .frame(maxWidth: .infinity)
                .frame(height: isAudioOnly ? (isCompact ? 68 : 96) : previewHeight)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                )
        }
    }

    private func pdfViewer(url: URL) -> some View {
        VStack(spacing: 6) {
            PDFKitContainerView(url: url, onLoadedPageCount: { count in
                pdfPageCountBox.value = count
            })
            .frame(maxWidth: .infinity)
            .frame(height: previewHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )

            if let pages = pdfPageCountBox.value {
                HStack {
                    Text("\(pages) page\(pages == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open in Preview App", action: onOpenExternal)
                        .buttonStyle(.link)
                        .font(.caption2)
                }
            }
        }
    }

    @ViewBuilder
    private func textViewer() -> some View {
        VStack(spacing: 6) {
            if let payload = loadedTextBox.value {
                ScrollView([.vertical, .horizontal]) {
                    Text(payload.text)
                        .font(.system(size: isCompact ? 11 : 12.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxWidth: .infinity)
                .frame(height: previewHeight)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
                )

                HStack {
                    Text(payload.truncated ? "Showing first 512 KB" : "\(payload.lineCount) lines")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy Text") {
                        onCopyText(payload.text)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: previewHeight)
            }
        }
    }

    @ViewBuilder
    private func zipViewer() -> some View {
        VStack(spacing: 6) {
            if let items = zipEntriesBox.value {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(items) { item in
                            HStack {
                                Image(systemName: item.isDir ? "folder.fill" : "doc")
                                    .font(.caption2)
                                    .foregroundStyle(item.isDir ? .blue : .secondary)
                                Text(item.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(item.sizeText)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity)
                .frame(height: previewHeight)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
                )
            } else {
                ProgressView("Reading archive contents...")
                    .frame(maxWidth: .infinity)
                    .frame(height: previewHeight)
            }
        }
    }

    private func unsupportedBinaryCard(url: URL) -> some View {
        VStack(spacing: 10) {
            Image(nsImage: iconForEntry(entry))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
            Text(entry.kindDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                onOpenExternal()
            } label: {
                Label("Open in Default App", systemImage: "arrow.up.forward.app.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(isCompact ? .small : .regular)
        }
        .frame(maxWidth: .infinity)
        .frame(height: previewHeight)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
    }

    private func loadDerivedContentIfNeeded(url: URL?) async {
        loadedTextBox.value = nil
        zipEntriesBox.value = nil
        imagePreviewBox.value = nil
        pdfPageCountBox.value = nil

        guard let url else { return }
        let ext = entry.fileExtension.lowercased()

        if EntryCategory.images.matches(entry) {
            let loaded: (NSImage, String)? = await Task.detached(priority: .userInitiated) {
                guard let img = NSImage(contentsOf: url) else { return nil }
                if let rep = img.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                    return (img, "\(rep.pixelsWide) × \(rep.pixelsHigh) px")
                }
                let sz = img.size
                return (img, sz.width > 0 ? "\(Int(sz.width)) × \(Int(sz.height))" : "")
            }.value
            if !Task.isCancelled {
                imagePreviewBox.value = loaded
            }
        } else if Self.isTextExtension(ext) {
            let payload: TextPreviewPayload = await Task.detached(priority: .userInitiated) {
                Self.readTextPreview(from: url)
            }.value
            if !Task.isCancelled {
                loadedTextBox.value = payload
            }
        } else if ext == "zip" {
            let items: [ZipPreviewItem] = await Task.detached(priority: .userInitiated) {
                Self.readZipContents(from: url)
            }.value
            if !Task.isCancelled {
                zipEntriesBox.value = items
            }
        }
    }

    private static let extraTextExts: Set<String> = [
        "txt", "md", "markdown", "log", "json", "xml", "yaml", "yml", "csv", "tsv",
        "swift", "c", "h", "cpp", "hpp", "cs", "py", "js", "ts", "tsx", "jsx",
        "html", "htm", "css", "scss", "sh", "zsh", "bash", "ps1", "bat",
        "java", "kt", "go", "rs", "rb", "php", "sql", "ini", "conf", "toml", "plist", "rtf"
    ]

    static func isTextExtension(_ ext: String) -> Bool {
        extraTextExts.contains(ext.lowercased())
    }

    nonisolated private static func readTextPreview(from url: URL) -> TextPreviewPayload {
        let maxBytes = 512 * 1024
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            return TextPreviewPayload(text: "Unable to open file for reading.", lineCount: 1, truncated: false)
        }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: maxBytes + 1)) ?? Data()
        let truncated = data.count > maxBytes
        let slice = truncated ? data.prefix(maxBytes) : data

        let text = String(data: slice, encoding: .utf8)
            ?? String(data: slice, encoding: .utf16)
            ?? String(data: slice, encoding: .isoLatin1)
            ?? "Binary or unsupported text encoding (\(slice.count) bytes)."
        let lines = text.components(separatedBy: .newlines).count
        return TextPreviewPayload(text: text, lineCount: lines, truncated: truncated)
    }

    nonisolated private static func readZipContents(from url: URL) -> [ZipPreviewItem] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-l", url.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return [] }
            var results: [ZipPreviewItem] = []
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
                guard parts.count == 4, let size = Int64(parts[0]), parts[1].contains("-") || parts[1].contains("/") else {
                    continue
                }
                let name = String(parts[3])
                if name.isEmpty { continue }
                let isDir = name.hasSuffix("/")
                results.append(ZipPreviewItem(
                    name: name,
                    isDir: isDir,
                    sizeText: isDir ? "Folder" : FormattingHelpers.formatByteCount(size)
                ))
                if results.count >= 250 { break }
            }
            return results
        } catch {
            return []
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
}

private struct TextPreviewPayload: Sendable {
    let text: String
    let lineCount: Int
    let truncated: Bool
}

private struct ZipPreviewItem: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let isDir: Bool
    let sizeText: String
}

private struct AVPlayerContainerView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.player = AVPlayer(url: url)
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if (nsView.player?.currentItem?.asset as? AVURLAsset)?.url != url {
            nsView.player?.pause()
            nsView.player = AVPlayer(url: url)
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player?.replaceCurrentItem(with: nil)
    }
}

private struct PDFKitContainerView: NSViewRepresentable {
    let url: URL
    let onLoadedPageCount: @MainActor (Int) -> Void

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        loadDocument(into: view)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            loadDocument(into: nsView)
        }
    }

    private func loadDocument(into view: PDFView) {
        if let doc = PDFDocument(url: url) {
            view.document = doc
            let count = doc.pageCount
            Task { @MainActor in
                onLoadedPageCount(count)
            }
        }
    }
}

struct QuickReviewSheet: View {
    @ObservedObject var state: AppState
    let review: QuickReviewState

    private var resolvedURL: URL? {
        state.previewEntryID == review.entry.id ? state.previewResolvedURL : state.previewCache.existingReadableURL(for: review.entry)
    }

    private var isLoading: Bool {
        state.previewEntryID == review.entry.id && state.previewIsLoading
    }

    private var canSaveToOpposite: Bool {
        guard let other = state.endpoint(for: review.pane.other),
              state.pane(review.pane.other).currentLocation != nil
        else { return false }
        return !other.isReadOnly && !other.requiresAttention
    }

    private var otherEndpointName: String {
        state.endpoint(for: review.pane.other)?.name ?? "Other Pane"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    state.stepQuickReview(delta: -1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.bordered)
                .disabled(!state.canStepQuickReview(delta: -1))
                .help("Previous File")

                Button {
                    state.stepQuickReview(delta: 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.bordered)
                .disabled(!state.canStepQuickReview(delta: 1))
                .help("Next File")

                VStack(alignment: .leading, spacing: 2) {
                    Text(review.entry.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(review.sourceEndpointName) • \(review.entry.kindDescription) • \(FormattingHelpers.formatByteCount(review.entry.size))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    state.openInDefaultApp(review.entry, in: review.pane)
                } label: {
                    Label("Open in App", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.bordered)

                Button {
                    state.transfer(entries: [review.entry], from: review.pane, to: review.pane.other, mode: .copy)
                    state.closeQuickReview()
                } label: {
                    Label("Save Copy to \(otherEndpointName)", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSaveToOpposite)

                Button {
                    state.closeQuickReview()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(14)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            MediaContentPreviewView(
                entry: review.entry,
                resolvedURL: resolvedURL,
                isLoading: isLoading,
                progress: state.previewProgress,
                downloadedBytes: state.previewDownloadedBytes,
                totalBytes: state.previewTotalBytes,
                errorMessage: state.previewEntryID == review.entry.id ? state.previewErrorMessage : nil,
                isCompact: false,
                onRequestFetch: {
                    state.loadPreviewContent(for: review.entry, forceDownload: true)
                },
                onCancelFetch: {
                    state.cancelActivePreviewLoad()
                },
                onOpenExternal: {
                    state.openInDefaultApp(review.entry, in: review.pane)
                },
                onCopyText: { text in
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    state.showToast("Text Copied", icon: "doc.on.clipboard.fill", style: .info)
                }
            )
            .padding(16)
        }
        .frame(width: 780, height: 610)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}
