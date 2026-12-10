import Foundation

public enum SyncDirectionMode: String, CaseIterable, Identifiable, Sendable {
    case oneWayIncremental = "Incremental (Source → Target)"
    case oneWayMirror = "Mirror (Source → Target)"
    case twoWayMerge = "Two-Way Smart Sync (↔)"

    public var id: String { rawValue }

    public var shortDescription: String {
        switch self {
        case .oneWayIncremental:
            return "Copies new & updated files from Source to Target. Never deletes."
        case .oneWayMirror:
            return "Makes Target match Source, optionally removing extra files at Target."
        case .twoWayMerge:
            return "Synchronizes new & newer files across both folders in either direction."
        }
    }
}

public enum SyncComparisonMethod: String, CaseIterable, Identifiable, Sendable {
    case sizeAndTimestamp = "Size & Modified Date"
    case sha256Checksum = "Exact SHA-256 Checksum"

    public var id: String { rawValue }
}

public enum SyncActionKind: String, Sendable {
    case copyToTarget = "New → Target"
    case updateTarget = "Update Target"
    case copyToSource = "New → Source"
    case updateSource = "Update Source"
    case deleteOnTarget = "Delete Extra"
    case unchanged = "Up to Date"
}

public struct SyncAction: Identifiable, Hashable, Sendable {
    public let id: String
    public let relativePath: String
    public let parentComponents: [String]
    public let kind: SyncActionKind
    public let sourceEntry: BrowserEntry?
    public let sourceParentLocation: RemoteLocation?
    public let targetEntry: BrowserEntry?
    public let targetParentLocation: RemoteLocation?
    public let bytesToTransfer: Int64
    public let reason: String
    public var isIncluded: Bool

    public var isActionable: Bool {
        kind != .unchanged
    }
}

public struct SyncAnalysisProgress: Sendable {
    public let phase: String
    public let scannedCount: Int
    public let currentPath: String
}

public struct SyncPlan: Sendable {
    public let sourceEndpoint: StorageEndpoint
    public let sourceRoot: RemoteLocation
    public let targetEndpoint: StorageEndpoint
    public let targetRoot: RemoteLocation
    public let mode: SyncDirectionMode
    public let comparisonMethod: SyncComparisonMethod
    public let emptySourceDirectories: [[String]]
    public var actions: [SyncAction]

    public var actionableCount: Int {
        actions.filter { $0.isActionable && $0.isIncluded }.count
    }

    public var copyCount: Int {
        actions.filter { ($0.kind == .copyToTarget || $0.kind == .copyToSource) && $0.isIncluded }.count
    }

    public var updateCount: Int {
        actions.filter { ($0.kind == .updateTarget || $0.kind == .updateSource) && $0.isIncluded }.count
    }

    public var deleteCount: Int {
        actions.filter { $0.kind == .deleteOnTarget && $0.isIncluded }.count
    }

    public var unchangedCount: Int {
        actions.filter { $0.kind == .unchanged }.count
    }

    public var totalBytesToTransfer: Int64 {
        actions.filter { $0.isActionable && $0.isIncluded }.reduce(0) { $0 + $1.bytesToTransfer }
    }

    public var bytesSavedBySkipping: Int64 {
        actions.filter { $0.kind == .unchanged }.reduce(0) { $0 + ($1.sourceEntry?.size ?? $1.targetEntry?.size ?? 0) }
    }
}

public struct SyncExecutionReport: Sendable {
    public let filesCopied: Int
    public let filesUpdated: Int
    public let filesDeleted: Int
    public let filesSkippedUnchanged: Int
    public let filesVerifiedSHA256: Int
    public let bytesTransferred: Int64
}

/// Smart incremental folder comparison and bidirectional/unidirectional sync engine across any endpoints.
public final class FolderSyncService: Sendable {
    private static let ignoredNames: Set<String> = [".DS_Store", "Thumbs.db", "desktop.ini"]
    private let transferService: UnifiedTransferService

    public init(transferService: UnifiedTransferService) {
        self.transferService = transferService
    }

    public func analyzeSync(
        sourceEndpoint: StorageEndpoint,
        sourceRoot: RemoteLocation,
        targetEndpoint: StorageEndpoint,
        targetRoot: RemoteLocation,
        mode: SyncDirectionMode,
        comparisonMethod: SyncComparisonMethod,
        deleteExtraneousOnMirror: Bool = false,
        includeHidden: Bool = false,
        timestampToleranceSeconds: TimeInterval = 2.0,
        onProgress: @escaping @Sendable (SyncAnalysisProgress) async -> Void = { _ in }
    ) async throws -> SyncPlan {
        if sourceRoot == targetRoot {
            throw TransferError.destinationInsideSource(sourceRoot.displayPath)
        }

        let sourceIndex = try await indexFolderTree(
            root: sourceRoot,
            includeHidden: includeHidden,
            phaseLabel: "Scanning Source",
            onProgress: onProgress
        )
        let targetIndex = try await indexFolderTree(
            root: targetRoot,
            includeHidden: includeHidden,
            phaseLabel: "Scanning Target",
            onProgress: onProgress
        )

        let allPaths = Set(sourceIndex.files.keys).union(targetIndex.files.keys).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        var actions: [SyncAction] = []
        var compared = 0

        for relPath in allPaths {
            try Task.checkCancellation()
            compared += 1
            let src = sourceIndex.files[relPath]
            let dst = targetIndex.files[relPath]

            if let src, dst == nil {
                actions.append(
                    SyncAction(
                        id: relPath,
                        relativePath: relPath,
                        parentComponents: src.parentComponents,
                        kind: .copyToTarget,
                        sourceEntry: src.entry,
                        sourceParentLocation: src.parentLocation,
                        targetEntry: nil,
                        targetParentLocation: nil,
                        bytesToTransfer: src.entry.size,
                        reason: "Missing on target",
                        isIncluded: true
                    )
                )
            } else if src == nil, let dst {
                switch mode {
                case .oneWayIncremental:
                    actions.append(
                        SyncAction(
                            id: relPath,
                            relativePath: relPath,
                            parentComponents: dst.parentComponents,
                            kind: .unchanged,
                            sourceEntry: nil,
                            sourceParentLocation: nil,
                            targetEntry: dst.entry,
                            targetParentLocation: dst.parentLocation,
                            bytesToTransfer: 0,
                            reason: "Target-only (kept)",
                            isIncluded: false
                        )
                    )
                case .oneWayMirror:
                    if deleteExtraneousOnMirror {
                        actions.append(
                            SyncAction(
                                id: relPath,
                                relativePath: relPath,
                                parentComponents: dst.parentComponents,
                                kind: .deleteOnTarget,
                                sourceEntry: nil,
                                sourceParentLocation: nil,
                                targetEntry: dst.entry,
                                targetParentLocation: dst.parentLocation,
                                bytesToTransfer: 0,
                                reason: "Extra on target (mirror delete)",
                                isIncluded: true
                            )
                        )
                    } else {
                        actions.append(
                            SyncAction(
                                id: relPath,
                                relativePath: relPath,
                                parentComponents: dst.parentComponents,
                                kind: .unchanged,
                                sourceEntry: nil,
                                sourceParentLocation: nil,
                                targetEntry: dst.entry,
                                targetParentLocation: dst.parentLocation,
                                bytesToTransfer: 0,
                                reason: "Extra on target (kept)",
                                isIncluded: false
                            )
                        )
                    }
                case .twoWayMerge:
                    actions.append(
                        SyncAction(
                            id: relPath,
                            relativePath: relPath,
                            parentComponents: dst.parentComponents,
                            kind: .copyToSource,
                            sourceEntry: nil,
                            sourceParentLocation: nil,
                            targetEntry: dst.entry,
                            targetParentLocation: dst.parentLocation,
                            bytesToTransfer: dst.entry.size,
                            reason: "New on right side",
                            isIncluded: true
                        )
                    )
                }
            } else if let src, let dst {
                let outcome = try await compareMatchingEntries(
                    src: src.entry,
                    dst: dst.entry,
                    mode: mode,
                    comparisonMethod: comparisonMethod,
                    tolerance: timestampToleranceSeconds
                )
                if comparisonMethod == .sha256Checksum && (compared % 5 == 0) {
                    await onProgress(SyncAnalysisProgress(phase: "Comparing SHA-256", scannedCount: compared, currentPath: relPath))
                }
                actions.append(
                    SyncAction(
                        id: relPath,
                        relativePath: relPath,
                        parentComponents: src.parentComponents,
                        kind: outcome.kind,
                        sourceEntry: src.entry,
                        sourceParentLocation: src.parentLocation,
                        targetEntry: dst.entry,
                        targetParentLocation: dst.parentLocation,
                        bytesToTransfer: outcome.bytes,
                        reason: outcome.reason,
                        isIncluded: outcome.kind != .unchanged
                    )
                )
            }
        }

        actions.sort { lhs, rhs in
            if lhs.isActionable != rhs.isActionable {
                return lhs.isActionable && !rhs.isActionable
            }
            return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
        }

        let missingDirs = sourceIndex.directories.filter { !targetIndex.directories.contains($0) }
            .map { $0.split(separator: "/").map(String.init) }

        return SyncPlan(
            sourceEndpoint: sourceEndpoint,
            sourceRoot: sourceRoot,
            targetEndpoint: targetEndpoint,
            targetRoot: targetRoot,
            mode: mode,
            comparisonMethod: comparisonMethod,
            emptySourceDirectories: missingDirs,
            actions: actions
        )
    }

    public func executeSync(
        plan: SyncPlan,
        verifySHA256: Bool = true,
        control: TransferControl = TransferControl(),
        onProgress: @escaping @Sendable (TransferProgressSnapshot) async -> Void
    ) async throws -> SyncExecutionReport {
        let selected = plan.actions.filter { $0.isActionable && $0.isIncluded }
        let unchangedCount = plan.actions.filter { !$0.isActionable || !$0.isIncluded }.count

        for dirComps in plan.emptySourceDirectories {
            try await control.waitIfPaused()
            _ = try await transferService.ensureSubdirectory(relativeComponents: dirComps, under: plan.targetRoot)
        }

        let totalBytes = selected.reduce(Int64(0)) { $0 + $1.bytesToTransfer }
        let totalFiles = selected.count
        var bytesDone: Int64 = 0
        var copied = 0
        var updated = 0
        var deleted = 0
        var verified = 0

        await onProgress(TransferProgressSnapshot(
            totalBytes: totalBytes,
            bytesTransferred: 0,
            totalFiles: totalFiles,
            filesCompleted: 0,
            filesSkipped: unchangedCount,
            filesVerified: 0,
            currentFileName: selected.first?.relativePath ?? "Sync ready",
            speedBytesPerSecond: 0,
            estimatedSecondsRemaining: nil
        ))

        var targetDirCache: [String: RemoteLocation] = ["": plan.targetRoot]
        var sourceDirCache: [String: RemoteLocation] = ["": plan.sourceRoot]

        let progressBox = SyncSHAState()

        for action in selected {
            try await control.waitIfPaused()

            switch action.kind {
            case .copyToTarget, .updateTarget:
                guard let entry = action.sourceEntry, let srcParent = action.sourceParentLocation else { continue }
                if plan.targetEndpoint.isReadOnly {
                    throw TransferError.readOnlyDestination(plan.targetEndpoint.name)
                }
                let destFolder = try await resolveCachedSubdir(
                    components: action.parentComponents,
                    root: plan.targetRoot,
                    cache: &targetDirCache
                )
                try await runSingleSyncTransfer(
                    entry: entry,
                    relativePath: action.relativePath,
                    from: plan.sourceEndpoint,
                    sourceParent: srcParent,
                    to: plan.targetEndpoint,
                    destFolder: destFolder,
                    baseBytes: bytesDone,
                    totalBytes: totalBytes,
                    totalFiles: totalFiles,
                    completedBefore: copied + updated + deleted,
                    unchangedCount: unchangedCount,
                    verifiedBefore: verified,
                    verifySHA256: verifySHA256,
                    control: control,
                    progressBox: progressBox,
                    onProgress: onProgress
                )
                bytesDone += entry.size
                if verifySHA256 { verified += 1 }
                if action.kind == .copyToTarget { copied += 1 } else { updated += 1 }

            case .copyToSource, .updateSource:
                guard let entry = action.targetEntry, let tgtParent = action.targetParentLocation else { continue }
                if plan.sourceEndpoint.isReadOnly {
                    throw TransferError.readOnlyDestination(plan.sourceEndpoint.name)
                }
                let destFolder = try await resolveCachedSubdir(
                    components: action.parentComponents,
                    root: plan.sourceRoot,
                    cache: &sourceDirCache
                )
                try await runSingleSyncTransfer(
                    entry: entry,
                    relativePath: action.relativePath,
                    from: plan.targetEndpoint,
                    sourceParent: tgtParent,
                    to: plan.sourceEndpoint,
                    destFolder: destFolder,
                    baseBytes: bytesDone,
                    totalBytes: totalBytes,
                    totalFiles: totalFiles,
                    completedBefore: copied + updated + deleted,
                    unchangedCount: unchangedCount,
                    verifiedBefore: verified,
                    verifySHA256: verifySHA256,
                    control: control,
                    progressBox: progressBox,
                    onProgress: onProgress
                )
                bytesDone += entry.size
                if verifySHA256 { verified += 1 }
                if action.kind == .copyToSource { copied += 1 } else { updated += 1 }

            case .deleteOnTarget:
                guard let entry = action.targetEntry, let tgtParent = action.targetParentLocation else { continue }
                if plan.targetEndpoint.isReadOnly {
                    throw TransferError.readOnlyDestination(plan.targetEndpoint.name)
                }
                try await transferService.delete(entries: [entry], from: tgtParent, permanentlyIfTrashUnavailable: true)
                deleted += 1

            case .unchanged:
                break
            }

            await onProgress(TransferProgressSnapshot(
                totalBytes: totalBytes,
                bytesTransferred: bytesDone,
                totalFiles: totalFiles,
                filesCompleted: copied + updated + deleted,
                filesSkipped: unchangedCount,
                filesVerified: verified,
                currentFileName: action.relativePath,
                speedBytesPerSecond: 0,
                estimatedSecondsRemaining: nil,
                lastVerifiedSHA256: progressBox.latestSHA
            ))
        }

        return SyncExecutionReport(
            filesCopied: copied,
            filesUpdated: updated,
            filesDeleted: deleted,
            filesSkippedUnchanged: unchangedCount,
            filesVerifiedSHA256: verified,
            bytesTransferred: bytesDone
        )
    }

    // MARK: - Private Helpers

    private struct IndexedSyncNode: Sendable {
        let entry: BrowserEntry
        let parentLocation: RemoteLocation
        let parentComponents: [String]
    }

    private func indexFolderTree(
        root: RemoteLocation,
        includeHidden: Bool,
        phaseLabel: String,
        onProgress: @escaping @Sendable (SyncAnalysisProgress) async -> Void
    ) async throws -> (files: [String: IndexedSyncNode], directories: Set<String>) {
        var files: [String: IndexedSyncNode] = [:]
        var dirs: Set<String> = []
        var scanned = 0

        func walk(location: RemoteLocation, parentComponents: [String]) async throws {
            try Task.checkCancellation()
            let children = try await transferService.listEntries(
                at: location,
                showHidden: includeHidden,
                sortBy: .name,
                ascending: true
            )
            for child in children {
                if Self.ignoredNames.contains(child.name) { continue }
                if child.name.hasPrefix("._") || (child.name.hasPrefix(".unibridge.") && child.name.hasSuffix(".part")) {
                    continue
                }
                let relComponents = parentComponents + [child.name]
                let relPath = relComponents.joined(separator: "/")

                if child.isDirectory && !child.isPackage {
                    dirs.insert(relPath)
                    try await walk(location: child.location, parentComponents: relComponents)
                } else {
                    files[relPath] = IndexedSyncNode(
                        entry: child,
                        parentLocation: location,
                        parentComponents: parentComponents
                    )
                }

                scanned += 1
                if scanned % 25 == 0 {
                    await onProgress(SyncAnalysisProgress(phase: phaseLabel, scannedCount: scanned, currentPath: relPath))
                }
            }
        }

        try await walk(location: root, parentComponents: [])
        await onProgress(SyncAnalysisProgress(phase: phaseLabel, scannedCount: scanned, currentPath: root.displayPath))
        return (files, dirs)
    }

    private func compareMatchingEntries(
        src: BrowserEntry,
        dst: BrowserEntry,
        mode: SyncDirectionMode,
        comparisonMethod: SyncComparisonMethod,
        tolerance: TimeInterval
    ) async throws -> (kind: SyncActionKind, bytes: Int64, reason: String) {
        if comparisonMethod == .sha256Checksum {
            if src.size == dst.size {
                let srcHash = try await ChecksumService.computeSHA256(for: src, transferService: transferService)
                let dstHash = try await ChecksumService.computeSHA256(for: dst, transferService: transferService)
                if srcHash.caseInsensitiveCompare(dstHash) == .orderedSame {
                    return (.unchanged, 0, "Identical SHA-256")
                }
            }
            if mode == .twoWayMerge {
                if dst.modifiedDate.timeIntervalSince(src.modifiedDate) > tolerance {
                    return (.updateSource, dst.size, "Right has newer SHA-256 content")
                }
                return (.updateTarget, src.size, "Left differs / newer SHA-256")
            }
            return (.updateTarget, src.size, "SHA-256 / size mismatch")
        }

        // Fast size + timestamp comparison
        let sizeSame = src.size == dst.size
        let srcTime = src.modifiedDate.timeIntervalSince1970
        let dstTime = dst.modifiedDate.timeIntervalSince1970
        let hasValidDates = src.modifiedDate != .distantPast && dst.modifiedDate != .distantPast
        let dt = srcTime - dstTime

        if sizeSame && (!hasValidDates || abs(dt) <= tolerance) {
            return (.unchanged, 0, "Same size & timestamp")
        }

        switch mode {
        case .oneWayIncremental:
            if !sizeSame && (!hasValidDates || dt >= -tolerance) {
                return (.updateTarget, src.size, "Size changed")
            }
            if dt > tolerance {
                return (.updateTarget, src.size, "Source is newer")
            }
            return (.unchanged, 0, "Target is newer or same")

        case .oneWayMirror:
            if !sizeSame {
                return (.updateTarget, src.size, "Size differs from source")
            }
            if abs(dt) > tolerance {
                return (.updateTarget, src.size, "Timestamp differs from source")
            }
            return (.unchanged, 0, "Identical")

        case .twoWayMerge:
            if hasValidDates && dt < -tolerance {
                return (.updateSource, dst.size, "Right is newer")
            }
            if hasValidDates && dt > tolerance {
                return (.updateTarget, src.size, "Left is newer")
            }
            // Different size with equal timestamp -> prefer larger / left
            return (.updateTarget, src.size, "Size differs (Left wins)")
        }
    }

    private func runSingleSyncTransfer(
        entry: BrowserEntry,
        relativePath: String,
        from sourceEndpoint: StorageEndpoint,
        sourceParent: RemoteLocation,
        to destEndpoint: StorageEndpoint,
        destFolder: RemoteLocation,
        baseBytes: Int64,
        totalBytes: Int64,
        totalFiles: Int,
        completedBefore: Int,
        unchangedCount: Int,
        verifiedBefore: Int,
        verifySHA256: Bool,
        control: TransferControl,
        progressBox: SyncSHAState,
        onProgress: @escaping @Sendable (TransferProgressSnapshot) async -> Void
    ) async throws {
        _ = try await transferService.execute(
            entries: [entry],
            from: sourceEndpoint,
            sourceParent: sourceParent,
            to: destEndpoint,
            destinationDirectory: destFolder,
            mode: .copy,
            conflictPolicy: .replace,
            verifySHA256: verifySHA256,
            control: control,
            onProgress: { snap in
                let latest = progressBox.update(snap.lastVerifiedSHA256)
                let overall = TransferProgressSnapshot(
                    totalBytes: totalBytes,
                    bytesTransferred: min(totalBytes, baseBytes + snap.bytesTransferred),
                    totalFiles: totalFiles,
                    filesCompleted: completedBefore,
                    filesSkipped: unchangedCount,
                    filesVerified: verifiedBefore + snap.filesVerified,
                    currentFileName: relativePath,
                    speedBytesPerSecond: snap.speedBytesPerSecond,
                    estimatedSecondsRemaining: snap.speedBytesPerSecond > 1024
                        ? Double(max(0, totalBytes - (baseBytes + snap.bytesTransferred))) / snap.speedBytesPerSecond
                        : nil,
                    lastVerifiedSHA256: latest
                )
                await onProgress(overall)
            },
            onConflict: { _ in (.replace, true) }
        )
    }

    private func resolveCachedSubdir(
        components: [String],
        root: RemoteLocation,
        cache: inout [String: RemoteLocation]
    ) async throws -> RemoteLocation {
        let key = components.joined(separator: "/")
        if let hit = cache[key] {
            return hit
        }
        let resolved = try await transferService.ensureSubdirectory(relativeComponents: components, under: root)
        cache[key] = resolved
        return resolved
    }
}

private final class SyncSHAState: @unchecked Sendable {
    private let lock = NSLock()
    private var sha: String?

    var latestSHA: String? {
        lock.withLock { sha }
    }

    func update(_ candidate: String?) -> String? {
        lock.withLock {
            if let candidate { sha = candidate }
            return sha
        }
    }
}
