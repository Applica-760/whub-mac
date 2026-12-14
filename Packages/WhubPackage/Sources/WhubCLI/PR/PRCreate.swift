import Foundation
import SwiftData
import WhubCore

struct PRCreateResult: Equatable {
    let url: String
    let warning: String?

    init(url: String, warning: String? = nil) {
        self.url = url
        self.warning = warning
    }
}

enum PRCreateError: LocalizedError, Equatable {
    case notImplemented

    var errorDescription: String? {
        switch self {
        case .notImplemented: "whub pr create is not implemented yet."
        }
    }
}

@MainActor
enum PRCreate {
    static func run(
        projectName: String,
        issueNumber: String,
        makeContainer: () throws -> ModelContainer = Container.make,
        runGH: GHCommand.Runner = GHCommand.run
    ) throws -> PRCreateResult {
        _ = (projectName, issueNumber, makeContainer, runGH)
        throw PRCreateError.notImplemented
    }
}
