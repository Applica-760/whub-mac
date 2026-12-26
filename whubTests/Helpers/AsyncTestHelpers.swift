import Foundation

enum TestWaitError: Error {
    case timedOut
}

@MainActor
func waitUntil(
    timeout: Duration = .seconds(10),
    poll: Duration = .milliseconds(10),
    _ condition: () -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TestWaitError.timedOut }
        try await Task.sleep(for: poll)
    }
}

@MainActor
func testEventually(
    timeout: Duration = .seconds(5),
    poll: Duration = .milliseconds(5),
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: poll)
    }
    return true
}
