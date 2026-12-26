import Foundation

enum GitTestError: Error {
    case gitFailed
}

private struct GitEmptyRepositoryTemplate: Sendable {
    let repository: URL

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cached: Result<GitEmptyRepositoryTemplate, Error>?

    static func shared() throws -> GitEmptyRepositoryTemplate {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return try cached.get() }
        let result = Result { try create() }
        cached = result
        return try result.get()
    }

    private static func create() throws -> GitEmptyRepositoryTemplate {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whub-git-test-template-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["init", "--quiet", directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: directory)
            throw GitTestError.gitFailed
        }
        return GitEmptyRepositoryTemplate(repository: directory)
    }
}

nonisolated struct GitTestFixture: Sendable {
    let directory: URL
    let first: URL
    let second: URL
    let firstFile: URL
    let secondFile: URL

    func git(_ arguments: [String], at directory: URL) async throws {
        try await Self.runGit(
            ["-C", directory.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
             "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments
        )
    }

    init(includeSecond: Bool = false) async throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        directory = project.appendingPathComponent("DerivedData/GitStoreTests/" + UUID().uuidString)
        first = directory.appendingPathComponent("first")
        second = directory.appendingPathComponent("second")
        firstFile = first.appendingPathComponent("first.swift")
        secondFile = second.appendingPathComponent("second.swift")
        do {
            let template = try GitEmptyRepositoryTemplate.shared()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: template.repository, to: first)
            try "original\n".write(to: firstFile, atomically: true, encoding: .utf8)
            if includeSecond {
                try FileManager.default.copyItem(at: template.repository, to: second)
                try "second\n".write(to: secondFile, atomically: true, encoding: .utf8)
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func runGit(_ arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: GitTestError.gitFailed)
                }
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
