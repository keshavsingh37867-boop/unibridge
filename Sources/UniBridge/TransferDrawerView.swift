import UniBridgeCore
import SwiftUI

struct TransferDrawerView: View {
    @ObservedObject var state: AppState

    private var hasRunningOrPaused: Bool {
        state.jobs.contains { $0.status.isActive }
    }

    private var hasActiveTransferring: Bool {
        state.jobs.contains { $0.status == .transferring || $0.status == .preparing }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        state.showTransferQueue.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: state.showTransferQueue ? "chevron.down" : "chevron.up")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                        Image(systemName: state.activeJobCount > 0 ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.left.arrow.right.circle.fill")
                            .foregroundStyle(state.activeJobCount > 0 ? Color.accentColor : Color.secondary)
                            .symbolEffect(.pulse, isActive: state.activeJobCount > 0)
                        Text("Transfers")
                            .font(.subheadline.weight(.semibold))

                        if state.activeJobCount > 0 {
                            Text("\(state.activeJobCount) active")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18))
                                .foregroundStyle(Color.accentColor)
                                .clipShape(Capsule())
                        } else if !state.jobs.isEmpty {
                            Text("\(state.jobs.count)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.16))
                                .foregroundStyle(.secondary)
                                .clipShape(Capsule())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if hasActiveTransferring {
                    Button {
                        state.pauseAllJobs()
                    } label: {
                        Label("Pause All", systemImage: "pause.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if hasRunningOrPaused {
                    Button(role: .destructive) {
                        state.cancelAllJobs()
                    } label: {
                        Label("Cancel All", systemImage: "xmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if state.jobs.contains(where: { $0.status.isTerminal }) {
                    Button("Clear Finished") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            state.clearCompletedJobs()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))

            if state.showTransferQueue {
                Divider()
                if state.jobs.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "tray")
                            .foregroundStyle(.tertiary)
                        Text("Drag files onto a pane, folder, or device chip above — or select items and press Copy / Move.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(state.jobs) { job in
                                TransferJobRow(
                                    job: job,
                                    onTogglePause: { state.togglePause(jobID: job.id) },
                                    onCancel: { state.cancelJob(jobID: job.id) },
                                    onRevealDestination: {
                                        if let dest = job.destinationDirectory {
                                            NSWorkspace.shared.activateFileViewerSelecting([dest])
                                        }
                                    }
                                )
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 172)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.22), lineWidth: 1)
        )
    }
}

private struct TransferJobRow: View {
    let job: TransferJob
    let onTogglePause: () -> Void
    let onCancel: () -> Void
    let onRevealDestination: () -> Void

    @StateObject private var hoverState = UIStateBox(false)
    private var isHovered: Bool { hoverState.value }

    private var modeBadgeColor: Color {
        switch job.mode {
        case .copy: return .blue
        case .move: return .orange
        case .sync: return .purple
        }
    }

    private var accentColor: Color {
        switch job.status {
        case .completed: return .green
        case .completedWithSkips, .paused: return .orange
        case .failed: return .red
        case .cancelled: return .secondary
        default: return .accentColor
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: job.status.isActive ? "arrow.right.circle.fill" : (job.status == .completed ? "checkmark.circle.fill" : "exclamationmark.circle.fill"))
                    .foregroundStyle(accentColor)

                Text(job.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)

                Text(job.mode.rawValue.uppercased())
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(modeBadgeColor.opacity(0.18))
                    .foregroundStyle(modeBadgeColor)
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                if job.verifySHA256 && (job.filesVerified > 0 || job.status == .completed) {
                    Label("SHA-256", systemImage: "checkmark.shield.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                        .help(job.lastVerifiedSHA256.map { "Verified SHA-256: \($0)" } ?? "Verified with SHA-256")
                }

                Text(job.direction.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                statusText

                if job.status.isActive {
                    Button {
                        onTogglePause()
                    } label: {
                        Image(systemName: job.status == .paused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(job.status == .paused ? "Resume Transfer" : "Pause Transfer")

                    Button(role: .destructive) {
                        onCancel()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Cancel Transfer")
                } else if job.destinationDirectory != nil {
                    Button {
                        onRevealDestination()
                    } label: {
                        Label("Show", systemImage: "folder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Show Destination Folder in Finder")
                }
            }

            if job.status.isActive {
                ProgressView(value: job.progress)
                    .tint(job.status == .paused ? .orange : .accentColor)

                HStack(spacing: 12) {
                    Text(job.currentFileName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Text("\(job.filesCompleted)/\(max(job.totalFiles, 1)) files")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Text("\(FormattingHelpers.formatByteCount(job.bytesTransferred)) / \(FormattingHelpers.formatByteCount(job.totalBytes))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Text(job.status == .paused ? "Paused" : FormattingHelpers.formatSpeed(job.speedBytesPerSecond))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(job.status == .paused ? Color.orange : Color.primary)

                    if job.status != .paused, let eta = job.estimatedSecondsRemaining {
                        Text("\(FormattingHelpers.formatDuration(eta)) left")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(accentColor.opacity(isHovered ? 0.35 : 0.16), lineWidth: 1)
        )
        .onHover { hoverState.value = $0 }
    }

    @ViewBuilder
    private var statusText: some View {
        switch job.status {
        case .completed:
            Label("Done (\(job.filesCompleted) files)", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .completedWithSkips(let skipped):
            Label("Done (\(skipped) skipped)", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.orange)
        case .cancelled:
            Label("Cancelled", systemImage: "slash.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        default:
            Text("\(Int((job.progress * 100).rounded()))%")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}
