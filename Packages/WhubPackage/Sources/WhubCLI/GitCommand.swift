import Foundation

enum MainSyncDifference: Equatable {
    case behind
    case ahead
    case diverged
}

struct GitCommandError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? { message }
}

enum GitCommand {
    static func mainSyncDifference(at directory: String) throws -> MainSyncDifference? {
        try run(["fetch", "origin"], at: directory)
        let output = try run(
            ["rev-list", "--left-right", "--count", "refs/heads/main...refs/remotes/origin/main"],
            at: directory
        )
        let counts = output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else {
            throw GitCommandError(message: "Unexpected git rev-list output: \(output)")
        }
        switch (counts[0] > 0, counts[1] > 0) {
        case (false, false): return nil
        case (false, true): return .behind
        case (true, false): return .ahead
        case (true, true): return .diverged
        }
    }

    static func refExists(_ ref: String, at directory: String) throws -> Bool {
        let result = try execute(["show-ref", "--verify", "--quiet", ref], at: directory)
        if result.status == 0 { return true }
        if result.status == 1 { return false }
        throw GitCommandError(
            message: result.standardError.isEmpty
                ? "git show-ref --verify \(ref) failed with status \(result.status)."
                : result.standardError
        )
    }

    static func isAncestor(_ commit: String, of target: String, at directory: String) throws -> Bool {
        let result = try execute(["merge-base", "--is-ancestor", commit, target], at: directory)
        if result.status == 0 { return true }
        if result.status == 1 { return false }
        throw GitCommandError(
            message: result.standardError.isEmpty
                ? "git merge-base --is-ancestor \(commit) \(target) failed with status \(result.status)."
                : result.standardError
        )
    }

    @discardableResult
    static func run(_ arguments: [String], at directory: String) throws -> String {
        let result = try execute(arguments, at: directory)
        guard result.status == 0 else {
            throw GitCommandError(
                message: result.standardError.isEmpty
                    ? "git \(arguments.joined(separator: " ")) failed with status \(result.status)."
                    : result.standardError
            )
        }
        return result.standardOutput
    }

    private static func execute(
        _ arguments: [String],
        at directory: String
    ) throws -> (status: Int32, standardOutput: String, standardError: String) {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory] + arguments
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errorMessage = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        return (process.terminationStatus, output, errorMessage)
    }
}
