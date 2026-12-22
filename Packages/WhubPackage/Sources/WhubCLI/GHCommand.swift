import Foundation

enum GHCommandError: LocalizedError, Equatable {
    case invalidIssueNumber(String)
    case issueNotFound(Int)
    case issueLookupFailed(String)
    case invalidOutput(String)

    var errorDescription: String? {
        switch self {
        case let .invalidIssueNumber(raw): "Issue number must be a positive integer: \(raw)"
        case let .issueNotFound(number): "Issue was not found: \(number)"
        case let .issueLookupFailed(reason): reason
        case let .invalidOutput(reason): reason
        }
    }
}

struct GHCommandResult {
    let status: Int32
    let standardOutput: String
    let standardError: String

    init(status: Int32, standardOutput: String = "", standardError: String = "") {
        self.status = status
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

enum GHCommand {
    typealias Runner = ([String]) throws -> GHCommandResult

    static func parseIssueNumber(_ raw: String) throws -> Int {
        guard let number = Int(raw), number > 0 else {
            throw GHCommandError.invalidIssueNumber(raw)
        }
        return number
    }

    static func verifyIssue(_ number: Int, repository: String, runGH: Runner = run) throws {
        _ = try runIssueView(number, repository: repository, fields: "number", runGH: runGH)
    }

    static func fetchIssueTitle(_ number: Int, repository: String, runGH: Runner = run) throws -> String {
        let output = try runIssueView(number, repository: repository, fields: "number,title", runGH: runGH)
        guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let title = json["title"] as? String, !title.isEmpty else {
            throw GHCommandError.invalidOutput("gh issue view did not return a title.")
        }
        return title
    }

    static func viewIssue(
        _ number: Int,
        repository: String,
        fields: String,
        runGH: Runner = run
    ) throws -> String {
        try runIssueView(number, repository: repository, fields: fields, runGH: runGH)
    }

    static func run(_ arguments: [String]) throws -> GHCommandResult {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["gh"] + arguments
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return GHCommandResult(
            status: process.terminationStatus,
            standardOutput: output,
            standardError: message
        )
    }

    private static func runIssueView(
        _ number: Int,
        repository: String,
        fields: String,
        runGH: Runner
    ) throws -> String {
        let result = try runGH(["issue", "view", String(number), "--repo", repository, "--json", fields])
        guard result.status == 0 else {
            let message = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("Could not resolve to an issue or pull request with the number of \(number). (repository.issue)") {
                throw GHCommandError.issueNotFound(number)
            }
            throw GHCommandError.issueLookupFailed(message)
        }
        return result.standardOutput
    }
}
