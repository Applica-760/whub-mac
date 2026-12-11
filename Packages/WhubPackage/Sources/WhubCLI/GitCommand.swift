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

    @discardableResult
    static func run(_ arguments: [String], at directory: String) throws -> String {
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
        guard process.terminationStatus == 0 else {
            throw GitCommandError(
                message: errorMessage.isEmpty
                    ? "git \(arguments.joined(separator: " ")) failed with status \(process.terminationStatus)."
                    : errorMessage
            )
        }
        return output
    }
}
