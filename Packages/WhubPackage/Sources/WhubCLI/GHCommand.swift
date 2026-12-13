import Foundation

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
}
