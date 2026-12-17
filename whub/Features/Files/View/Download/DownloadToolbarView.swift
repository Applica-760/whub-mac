import AppKit
import SwiftUI

struct DownloadToolbarView: View {
    @EnvironmentObject private var downloads: DownloadStore
    @State private var isPresented = false

    var body: some View {
        Button("Downloads", systemImage: "arrow.down.circle") {
            isPresented.toggle()
        }
        .accessibilityIdentifier("downloads.toolbar")
        .help("Downloads")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            DownloadListView(
                records: downloads.records,
                onCancel: { downloads.cancel(id: $0) },
                onRevealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
            )
        }
    }
}

nonisolated struct DownloadRowPresentation: Equatable, Sendable {
    enum Progress: Equatable, Sendable {
        case indeterminate
        case determinate(Double)
        case none
    }

    enum StatusTone: Equatable, Sendable {
        case secondary
        case error
    }

    let id: UUID
    let projectName: String
    let timeText: String
    let statusText: String
    let statusTone: StatusTone
    let countText: String?
    let progress: Progress
    let failures: [DownloadRecord.Failure]
    let canCancel: Bool
    let canRevealInFinder: Bool
    let destinationURL: URL

    init(record: DownloadRecord, timeZone: TimeZone = .current) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm:ss"

        id = record.id
        projectName = record.projectName
        timeText = formatter.string(from: record.startedAt)
        failures = record.failures
        canCancel = record.isActive
        canRevealInFinder = record.status == .completed
        destinationURL = record.destinationURL

        switch record.status {
        case .discovering:
            statusText = "探索中…"
            statusTone = .secondary
            countText = nil
            progress = .indeterminate
        case .downloading:
            statusText = record.progressPercent.map { "\($0)%" } ?? ""
            statusTone = .secondary
            countText = record.totalCount.map { "\(record.completedCount) / \($0) ファイル" }
            progress = record.progressFraction.map(Progress.determinate) ?? .none
        case .completed:
            if record.failures.isEmpty {
                statusText = "完了"
                statusTone = .secondary
            } else {
                statusText = "\(record.failures.count)件失敗"
                statusTone = .error
            }
            countText = record.totalCount.map { "\(record.completedCount) / \($0) ファイル" }
            progress = .none
        case .cancelled:
            statusText = "停止済み"
            statusTone = .secondary
            countText = record.totalCount.map { "\(record.completedCount) / \($0) ファイル" }
            progress = .none
        }
    }
}

struct DownloadListView: View {
    let records: [DownloadRecord]
    var onCancel: (UUID) -> Void = { _ in }
    var onRevealInFinder: (URL) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Downloads")
                .font(.headline)
            if records.isEmpty {
                Text("ダウンロードはありません")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                            if index > 0 { Divider() }
                            let row = DownloadRowPresentation(record: record)
                            DownloadRowView(
                                row: row,
                                onCancel: { onCancel(row.id) },
                                onRevealInFinder: { onRevealInFinder(row.destinationURL) }
                            )
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 340, alignment: .leading)
        .padding(16)
    }
}

private struct DownloadRowView: View {
    let row: DownloadRowPresentation
    let onCancel: () -> Void
    let onRevealInFinder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if row.canRevealInFinder {
                Button(action: onRevealInFinder) {
                    summary
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityIdentifier("downloads.row.reveal.\(row.id.uuidString)")
            } else {
                summary
            }
            failuresSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(row.projectName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(row.timeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Text(row.statusText)
                    .font(.caption)
                    .foregroundStyle(row.statusTone == .error ? Color.red : Color.secondary)
                    .monospacedDigit()
                if row.canCancel {
                    Button("停止", action: onCancel)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .accessibilityIdentifier("downloads.row.cancel.\(row.id.uuidString)")
                }
            }
            progressSection
        }
    }

    @ViewBuilder
    private var progressSection: some View {
        switch row.progress {
        case .indeterminate:
            ProgressView()
                .progressViewStyle(.linear)
                .controlSize(.small)
        case let .determinate(fraction):
            HStack(spacing: 8) {
                if let countText = row.countText {
                    Text(countText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
            }
        case .none:
            if let countText = row.countText {
                Text(countText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private var failuresSection: some View {
        if !row.failures.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(row.failures) { failure in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(failure.path)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Text(failure.reason)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
            }
        }
    }
}
