import Foundation

nonisolated struct DownloadRecord: Identifiable, Equatable, Sendable {
    struct Failure: Identifiable, Equatable, Sendable {
        let id: UUID
        let path: String
        let reason: String
    }

    enum Status: Equatable, Sendable {
        case discovering
        case downloading
        case completed
        case cancelled
    }

    let id: UUID
    let projectName: String
    let startedAt: Date
    let destinationURL: URL
    let status: Status
    let completedCount: Int
    let totalCount: Int?
    let failures: [Failure]

    var isActive: Bool {
        status == .discovering || status == .downloading
    }

    var progressFraction: Double? {
        guard status == .downloading, let totalCount, totalCount > 0 else { return nil }
        return min(1, max(0, Double(completedCount) / Double(totalCount)))
    }

    var progressPercent: Int? {
        guard status == .downloading, let totalCount, totalCount > 0 else { return nil }
        return min(100, max(0, completedCount * 100 / totalCount))
    }
}
