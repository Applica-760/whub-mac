import Foundation
import SwiftData
import Testing
@testable import WhubCore
@testable import whub

@Suite @MainActor
struct RemoteConnectionToolbarViewTests {
    private struct ConnectionFailure: LocalizedError {
        var errorDescription: String? { "接続失敗" }
    }

    @Test func connectsAllRemoteHostsAndRetriesFailures() async {
        let first = RemoteHost(name: "first", basePath: "/", hostname: "unused", user: "test", identityFile: "")
        let second = RemoteHost(name: "second", basePath: "/", hostname: "unused", user: "test", identityFile: "")
        let local = LocalHost(name: "local", basePath: "/")
        var attempts: [String: Int] = [:]
        let connections = RemoteConnectionStore(open: { host in
            attempts[host.name, default: 0] += 1
            throw ConnectionFailure()
        })
        await RemoteConnectionToolbarView.connectAll([local, first, second], using: connections)
        #expect(attempts == ["first": 1, "second": 1])
        await RemoteConnectionToolbarView.connectAll([local, first, second], using: connections)
        #expect(attempts == ["first": 2, "second": 2])
    }
}
