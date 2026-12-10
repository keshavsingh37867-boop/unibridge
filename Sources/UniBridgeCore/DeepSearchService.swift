import Foundation

public struct DeepSearchProgress: Sendable {
    public let scannedFolders: Int
    public let matchesFound: Int
    public let currentFolder: String

    public init(scannedFolders: Int, matchesFound: Int, currentFolder: String) {
        self.scannedFolders = scannedFolders
        self.matchesFound = matchesFound
        self.currentFolder = currentFolder
    }
}

/// Recursive deep search across local volumes, pendrives, Android (MTP/ADB), iOS, and Wi-Fi/LAN peers.
public final class DeepSearchService: Sendable {
    private let transferService: UnifiedTransferService

    public init(transferService: UnifiedTransferService) {
        self.transferService = transferService
    }

    public func search(
        at root: RemoteLocation,
        query: String,
        showHidden: Bool,
        maxResults: Int = 350,
        onProgress: @escaping @Sendable (DeepSearchProgress) async -> Void = { _ in },
        onPartialResults: @escaping @Sendable ([BrowserEntry]) async -> Void = { _ in }
    ) async throws -> [BrowserEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        switch root {
        case .local(let url):
            return try await searchLocal(
                rootURL: url,
                query: trimmed,
                showHidden: showHidden,
                maxResults: maxResults,
                onProgress: onProgress,
                onPartialResults: onPartialResults
            )

        case .wifi(let peerID, let baseURL, let token, let path):
            await onProgress(DeepSearchProgress(scannedFolders: 1, matchesFound: 0, currentFolder: path))
            let results = try await transferService.wifiClient.deepSearch(
                peerID: peerID,
                baseURL: baseURL,
                token: token,
                rootPath: path,
                query: trimmed,
                showHidden: showHidden,
                maxResults: maxResults
            )
            await onProgress(DeepSearchProgress(scannedFolders: 1, matchesFound: results.count, currentFolder: path))
            return results

        case .adb(let serial, let path):
            await onProgress(DeepSearchProgress(scannedFolders: 1, matchesFound: 0, currentFolder: path))
            let results = try await transferService.adbService.deepSearch(
                serial: serial,
                rootPath: path,
                query: trimmed,
                showHidden: showHidden,
                maxResults: maxResults
            )
            await onProgress(DeepSearchProgress(scannedFolders: 1, matchesFound: results.count, currentFolder: path))
            return results

        case .mtp, .ios:
            return try await searchRemoteBFS(
                root: root,
                query: trimmed,
                showHidden: showHidden,
                maxResults: maxResults,
                onProgress: onProgress,
                onPartialResults: onPartialResults
            )
        }
    }

    public static func parentFolderLocation(for entry: BrowserEntry) -> RemoteLocation {
        switch entry.location {
        case .local(let url):
            return .local(url.deletingLastPathComponent())

        case .mtp(let bus, let dev, let storageID, _, let trail):
            if entry.isDirectory && !entry.isPackage {
                let parentTrail = Array(trail.dropLast())
                let parentID = parentTrail.last?.folderID ?? 0
                return .mtp(busLocation: bus, devNum: dev, storageID: storageID, folderID: parentID, trail: parentTrail)
            }
            return entry.location

        case .adb(let serial, let path):
            let full = entry.remotePath ?? path
            return .adb(serial: serial, path: unixParentPath(of: full))

        case .ios(let udid, let bundleID, let path):
            let full = entry.remotePath ?? path
            return .ios(udid: udid, appBundleID: bundleID, path: unixParentPath(of: full))

        case .wifi(let peerID, let baseURL, let token, let path):
            let full = entry.remotePath ?? path
            return .wifi(peerID: peerID, baseURL: baseURL, token: token, path: unixParentPath(of: full))
        }
    }

    private static func unixParentPath(of path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    private func searchLocal(
        rootURL: URL,
        query: String,
        showHidden: Bool,
        maxResults: Int,
        onProgress: @escaping @Sendable (DeepSearchProgress) async -> Void,
        onPartialResults: @escaping @Sendable ([BrowserEntry]) async -> Void
    ) async throws -> [BrowserEntry] {
        let stdRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let basePath = stdRoot.path
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .fileSizeKey,
            .totalFileSizeKey,
            .contentModificationDateKey,
            .isHiddenKey
        ]

        let collector = try await Task.detached(priority: .userInitiated) { () -> [BrowserEntry] in
            let fm = FileManager.default
            let opts: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            guard let enumerator = fm.enumerator(
                at: stdRoot,
                includingPropertiesForKeys: keys,
                options: opts
            ) else {
                throw FileBrowserError.directoryUnreadable(stdRoot.path)
            }

            var matches: [BrowserEntry] = []
            var scannedFolders = 1
            var lastReport = Date()

            while let nextObj = enumerator.nextObject() {
                if Task.isCancelled {
                    throw CancellationError()
                }
                guard let url = nextObj as? URL else { continue }
                let name = url.lastPathComponent
                if name.hasPrefix(".unibridge.") && name.hasSuffix(".part") { continue }

                let rv = try? url.resourceValues(forKeys: Set(keys))
                let isDir = (rv?.isDirectory ?? false)
                let isPkg = (rv?.isPackage ?? false)
                if isDir && !isPkg {
                    scannedFolders += 1
                }

                if name.localizedCaseInsensitiveContains(query) {
                    let size = (isDir && !isPkg) ? 0 : Int64(rv?.fileSize ?? rv?.totalFileSize ?? 0)
                    let modified = rv?.contentModificationDate ?? .distantPast
                    let hidden = rv?.isHidden ?? name.hasPrefix(".")
                    let urlPath = url.standardizedFileURL.path
                    let rel = urlPath.hasPrefix(basePath + "/")
                        ? String(urlPath.dropFirst(basePath.count + 1))
                        : name

                    matches.append(
                        BrowserEntry(
                            id: urlPath,
                            name: name,
                            isDirectory: isDir,
                            isPackage: isPkg,
                            size: size,
                            modifiedDate: modified,
                            isHidden: hidden,
                            location: .local(url),
                            relativeSearchPath: rel
                        )
                    )
                    if matches.count >= maxResults {
                        break
                    }
                }

                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.18 {
                    lastReport = now
                    let snap = matches
                    let folders = scannedFolders
                    let folderName = url.deletingLastPathComponent().lastPathComponent
                    await onProgress(DeepSearchProgress(scannedFolders: folders, matchesFound: snap.count, currentFolder: folderName))
                    await onPartialResults(snap)
                }
            }

            await onProgress(DeepSearchProgress(scannedFolders: scannedFolders, matchesFound: matches.count, currentFolder: stdRoot.lastPathComponent))
            return matches
        }.value

        return collector
    }

    private func searchRemoteBFS(
        root: RemoteLocation,
        query: String,
        showHidden: Bool,
        maxResults: Int,
        onProgress: @escaping @Sendable (DeepSearchProgress) async -> Void,
        onPartialResults: @escaping @Sendable ([BrowserEntry]) async -> Void
    ) async throws -> [BrowserEntry] {
        var queue: [(location: RemoteLocation, relPrefix: String)] = [(root, "")]
        var matches: [BrowserEntry] = []
        var scannedFolders = 0

        while !queue.isEmpty && matches.count < maxResults {
            try Task.checkCancellation()
            let (folderLoc, relPrefix) = queue.removeFirst()
            scannedFolders += 1

            let children = try await transferService.listEntries(
                at: folderLoc,
                showHidden: showHidden,
                sortBy: .name,
                ascending: true
            )

            for child in children {
                let relPath = relPrefix.isEmpty ? child.name : "\(relPrefix)/\(child.name)"
                if child.isDirectory && !child.isPackage {
                    queue.append((child.location, relPath))
                }
                if child.name.localizedCaseInsensitiveContains(query) {
                    let decorated = BrowserEntry(
                        id: child.id,
                        name: child.name,
                        isDirectory: child.isDirectory,
                        isPackage: child.isPackage,
                        size: child.size,
                        modifiedDate: child.modifiedDate,
                        isHidden: child.isHidden,
                        location: child.location,
                        mtpObjectID: child.mtpObjectID,
                        remotePath: child.remotePath,
                        relativeSearchPath: relPath
                    )
                    matches.append(decorated)
                    if matches.count >= maxResults {
                        break
                    }
                }
            }

            await onProgress(DeepSearchProgress(
                scannedFolders: scannedFolders,
                matchesFound: matches.count,
                currentFolder: folderLoc.displayPath
            ))
            await onPartialResults(matches)
        }

        return matches
    }
}
