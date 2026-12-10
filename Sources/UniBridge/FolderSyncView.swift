import SwiftUI
import UniBridgeCore

@MainActor
private final class FolderSyncSheetModel: ObservableObject {
    enum DiffFilter: String, CaseIterable {
        case changesOnly = "Changes Only"
        case all = "All Items"
    }

    @Published var sourceOnLeft: Bool = true
    @Published var syncMode: SyncDirectionMode = .oneWayIncremental
    @Published var comparisonMethod: SyncComparisonMethod = .sizeAndTimestamp
    @Published var deleteExtraneous: Bool = false
    @Published var verifySHA256: Bool = true
    @Published var includeHidden: Bool = false

    @Published var isAnalyzing: Bool = false
    @Published var analysisStatus: String = ""
    @Published var analysisError: String?
    @Published var syncPlan: SyncPlan?
    @Published var filterScope: DiffFilter = .changesOnly
}

struct FolderSyncSheet: View {
    @ObservedObject var state: AppState
    @StateObject private var model = FolderSyncSheetModel()

    private var sourceSide: PaneSide { model.sourceOnLeft ? .left : .right }
    private var targetSide: PaneSide { model.sourceOnLeft ? .right : .left }
    private var sourceEndpoint: StorageEndpoint? { state.endpoint(for: sourceSide) }
    private var targetEndpoint: StorageEndpoint? { state.endpoint(for: targetSide) }
    private var sourceLocation: RemoteLocation? { state.pane(sourceSide).currentLocation }
    private var targetLocation: RemoteLocation? { state.pane(targetSide).currentLocation }

    private var canAnalyze: Bool {
        guard let srcEp = sourceEndpoint,
              let dstEp = targetEndpoint,
              let srcLoc = sourceLocation,
              let dstLoc = targetLocation
        else { return false }
        return !srcEp.requiresAttention && !dstEp.requiresAttention && srcLoc != dstLoc
    }

    private var filteredActions: [SyncAction] {
        guard let plan = model.syncPlan else { return [] }
        switch model.filterScope {
        case .changesOnly:
            return plan.actions.filter { $0.isActionable }
        case .all:
            return plan.actions
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            VStack(alignment: .leading, spacing: 12) {
                endpointsComparisonCard
                optionsRow

                if let error = model.analysisError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if model.isAnalyzing {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(model.analysisStatus.isEmpty ? "Scanning folders..." : model.analysisStatus)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if let plan = model.syncPlan {
                    planResultsSection(plan: plan)
                } else {
                    emptyAnalysisPlaceholder
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(width: 820, height: 640)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 9)
                .fill(Color.accentColor.opacity(0.16))
                .frame(width: 34, height: 34)
                .overlay {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }

            VStack(alignment: .leading, spacing: 2) {
                Text("Smart Incremental Folder Sync")
                    .font(.headline)
                Text("Compare folders incrementally, skip identical files, and verify transfers with SHA-256")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                state.showFolderSyncSheet = false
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

    private var endpointsComparisonCard: some View {
        HStack(spacing: 12) {
            endpointBadge(title: "SOURCE", endpoint: sourceEndpoint, location: sourceLocation, tint: .blue)

            Button {
                model.sourceOnLeft.toggle()
                model.syncPlan = nil
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.callout.weight(.bold))
                    .padding(8)
            }
            .buttonStyle(.bordered)
            .help("Swap Source & Target direction")

            endpointBadge(title: "TARGET", endpoint: targetEndpoint, location: targetLocation, tint: .teal)
        }
    }

    private func endpointBadge(title: String, endpoint: StorageEndpoint?, location: RemoteLocation?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tint)
                Spacer()
                if let ep = endpoint {
                    Text(ep.detailBadge)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            Text(endpoint?.name ?? "No Device Selected")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            Text(location?.displayPath ?? "--")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tint.opacity(0.32), lineWidth: 1))
    }

    private var optionsRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SYNC MODE")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $model.syncMode) {
                        ForEach(SyncDirectionMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: model.syncMode) { _, _ in model.syncPlan = nil }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("COMPARE BY")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $model.comparisonMethod) {
                        ForEach(SyncComparisonMethod.allCases) { method in
                            Text(method.rawValue).tag(method)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: model.comparisonMethod) { _, _ in model.syncPlan = nil }
                }

                Spacer()

                Button {
                    analyzeNow()
                } label: {
                    Label("Analyze Differences", systemImage: "sparkle.magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canAnalyze || model.isAnalyzing)
            }

            HStack(spacing: 16) {
                Toggle("Verify synced files with SHA-256", isOn: $model.verifySHA256)
                Toggle("Include hidden files", isOn: $model.includeHidden)
                    .onChange(of: model.includeHidden) { _, _ in model.syncPlan = nil }
                if model.syncMode == .oneWayMirror {
                    Toggle("Delete extra files on Target", isOn: $model.deleteExtraneous)
                        .foregroundStyle(model.deleteExtraneous ? .orange : .primary)
                        .onChange(of: model.deleteExtraneous) { _, _ in model.syncPlan = nil }
                }
            }
            .font(.caption)

            Text(model.syncMode.shortDescription)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
    }

    private var emptyAnalysisPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.doc.on.clipboard")
                .font(.system(size: 38))
                .foregroundStyle(.tertiary)
            Text("Click 'Analyze Differences' to preview changes before syncing")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text("Only new or changed files will be transferred — identical files are skipped automatically.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func planResultsSection(plan: SyncPlan) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                statChip("Copy: \(plan.copyCount)", color: .blue)
                statChip("Update: \(plan.updateCount)", color: .orange)
                if plan.deleteCount > 0 {
                    statChip("Delete: \(plan.deleteCount)", color: .red)
                }
                statChip("Skipped (Identical): \(plan.unchangedCount)", color: .green)

                Spacer()

                Text("Transfer: \(FormattingHelpers.formatByteCount(plan.totalBytesToTransfer)) • Saved: \(FormattingHelpers.formatByteCount(plan.bytesSavedBySkipping))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Picker("", selection: $model.filterScope) {
                    ForEach(FolderSyncSheetModel.DiffFilter.allCases, id: \.self) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 190)
            }

            if filteredActions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.green)
                    Text("Folders are already in sync!")
                        .font(.headline)
                    Text("\(plan.unchangedCount) identical files checked (\(FormattingHelpers.formatByteCount(plan.bytesSavedBySkipping)) skipped).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(filteredActions) { action in
                            HStack(spacing: 8) {
                                if action.isActionable {
                                    Toggle("", isOn: Binding(
                                        get: { action.isIncluded },
                                        set: { newValue in toggleAction(id: action.id, included: newValue) }
                                    ))
                                    .labelsHidden()
                                } else {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                }

                                Text(action.kind.rawValue)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(actionColor(action.kind).opacity(0.16))
                                    .foregroundStyle(actionColor(action.kind))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                    .frame(width: 96, alignment: .leading)

                                Text(action.relativePath)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text(action.reason)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                Text(action.bytesToTransfer > 0 ? FormattingHelpers.formatByteCount(action.bytesToTransfer) : "--")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 68, alignment: .trailing)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(nsColor: .windowBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(6)
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func statChip(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func actionColor(_ kind: SyncActionKind) -> Color {
        switch kind {
        case .copyToTarget, .copyToSource: return .blue
        case .updateTarget, .updateSource: return .orange
        case .deleteOnTarget: return .red
        case .unchanged: return .green
        }
    }

    private var footerBar: some View {
        HStack {
            if let plan = model.syncPlan {
                Text("\(plan.actionableCount) action\(plan.actionableCount == 1 ? "" : "s") queued (\(FormattingHelpers.formatByteCount(plan.totalBytesToTransfer)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close", role: .cancel) {
                state.showFolderSyncSheet = false
            }
            Button {
                if let plan = model.syncPlan {
                    state.enqueueFolderSync(plan: plan, verifySHA256: model.verifySHA256)
                    state.showFolderSyncSheet = false
                }
            } label: {
                Label("Start Incremental Sync", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled((model.syncPlan?.actionableCount ?? 0) == 0 || model.isAnalyzing)
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func toggleAction(id: String, included: Bool) {
        guard var plan = model.syncPlan,
              let idx = plan.actions.firstIndex(where: { $0.id == id })
        else { return }
        plan.actions[idx].isIncluded = included
        model.syncPlan = plan
    }

    private func analyzeNow() {
        guard let srcEp = sourceEndpoint,
              let dstEp = targetEndpoint,
              let srcLoc = sourceLocation,
              let dstLoc = targetLocation
        else { return }

        model.analysisError = nil
        model.isAnalyzing = true
        model.analysisStatus = "Indexing source & target folders..."

        let syncService = state.folderSyncService
        let mode = model.syncMode
        let cmp = model.comparisonMethod
        let delExtra = model.deleteExtraneous
        let hidden = model.includeHidden

        Task {
            defer { model.isAnalyzing = false }
            do {
                let plan = try await syncService.analyzeSync(
                    sourceEndpoint: srcEp,
                    sourceRoot: srcLoc,
                    targetEndpoint: dstEp,
                    targetRoot: dstLoc,
                    mode: mode,
                    comparisonMethod: cmp,
                    deleteExtraneousOnMirror: delExtra,
                    includeHidden: hidden
                ) { prog in
                    await MainActor.run {
                        model.analysisStatus = "\(prog.phase): \(prog.scannedCount) items (\(prog.currentPath))"
                    }
                }
                model.syncPlan = plan
            } catch {
                model.analysisError = error.localizedDescription
            }
        }
    }
}
