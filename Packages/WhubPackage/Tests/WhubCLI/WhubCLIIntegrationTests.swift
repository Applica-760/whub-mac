import Foundation
import SwiftData
import Testing
import WhubCore

@Suite final class WhubCLIIntegrationTests {
    private let home: URL
    private let projectName = "fixture-project"
    private let issueNumber = "170"

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    @Test @MainActor func wtCreateLoadsWorkspaceStoreAndReportsError() throws {
        try registerProject(gitURL: "https://github.com/fixture-owner/fixture-repository.git")
        let result = try runCreate()

        #expect(result.exitedNormally && result.status == 1)
        #expect(result.standardError.contains("whub: Issue was not found: \(issueNumber)"))
    }

    @MainActor
    private func registerProject(gitURL: String) throws {
        let storeDirectory = home.appendingPathComponent("Library/Application Support/whub")
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(
            "WhubWorkspace",
            url: storeDirectory.appendingPathComponent("workspace.store"),
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(
            for: WhubCore.Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: configuration
        )
        let host = try HostStore(context: container.mainContext).addLocal(name: "local", basePath: home.path)
        _ = try ProjectStore(context: container.mainContext).add(name: projectName, gitURL: gitURL, host: host)
    }

    private func runCreate() throws -> (exitedNormally: Bool, status: Int32, standardError: String) {
        let gh = home.appendingPathComponent("gh")
        let script = #"""
        #!/bin/sh
        printf '%s\n' 'GraphQL: Could not resolve to an issue or pull request with the number of \#(issueNumber). (repository.issue)' >&2
        exit 1
        """#
        try script.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: gh.path)

        let products = Bundle(for: WhubCLIIntegrationTests.self).bundleURL.deletingLastPathComponent()
        let executable = products.appendingPathComponent("whub")
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "whub が見つかりません \(executable.path)")

        let process = Process()
        let stderr = Pipe()
        let exited = DispatchSemaphore(value: 0)
        process.executableURL = executable
        process.arguments = ["wt", "create", projectName, issueNumber]
        process.currentDirectoryURL = home
        process.environment = [
            "CFFIXED_USER_HOME": home.path,
            "PATH": "\(home.path):/usr/bin:/bin",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        let didExit = exited.wait(timeout: .now() + .seconds(10)) == .success
        if !didExit {
            process.terminate()
            process.waitUntilExit()
        }
        try #require(didExit, "whub wt create が10秒以内に終了しませんでした")
        let errorMessage = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationReason == .exit, process.terminationStatus, errorMessage)
    }
}
