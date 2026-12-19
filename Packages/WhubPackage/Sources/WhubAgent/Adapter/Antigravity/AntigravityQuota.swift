import Foundation

public struct AntigravityQuota: Sendable {
    public enum Window: String, Sendable {
        case fiveHours = "5h"
        case weekly
    }

    public let window: Window
    public let remainingPercent: Double?
    public let resetsAt: Date?

    @MainActor
    public static func fetch(executable: String? = nil) async throws -> [Self] {
        let data = try await readUsage(executable: executable)
        let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let command = result?["command"] as? [String: Any]
        let payload = command?["data"] as? [String: Any]
        guard let groups = payload?["groups"] as? [[String: Any]],
              let group = groups.first(where: { $0["name"] as? String == "Gemini Models" }),
              let buckets = group["buckets"] as? [[String: Any]] else {
            throw AgentError(.adapterFailed, "AntigravityのGemini利用枠を取得できませんでした。")
        }
        let windows: [Self] = try buckets.compactMap { bucket in
            guard let rawWindow = bucket["window"] as? String, let window = Window(rawValue: rawWindow) else { return nil }
            if bucket["disabled"] as? Bool == true {
                return Self(window: window, remainingPercent: nil, resetsAt: nil)
            }
            guard let fraction = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue, fraction.isFinite else {
                throw AgentError(.adapterFailed, "AntigravityのGemini利用枠の残量比が不正です。")
            }
            return Self(window: window, remainingPercent: max(0, min(1, fraction)) * 100,
                        resetsAt: AgentJSON.iso8601Date(bucket["reset_time"]))
        }
        guard !windows.isEmpty else {
            throw AgentError(.adapterFailed, "AntigravityのGemini利用枠に5時間枠・週間枠がありません。")
        }
        return windows
    }

    @MainActor
    private static func readUsage(executable: String?) async throws -> Data {
        let process = AgentProcess(.init(name: "Antigravity", executableName: "agy", executable: executable,
                                         arguments: ["usage", "--json"]))
        let (output, continuation) = AsyncThrowingStream<Data, any Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        process.onLine = { continuation.yield($0) }
        process.onExit = { continuation.finish(throwing: AgentError(.adapterFailed, $0)) }
        defer { process.stop() }
        try await process.start(directory: FileManager.default.homeDirectoryForCurrentUser)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            continuation.finish(throwing: AgentError(.adapterFailed, "Antigravityの利用枠の応答が期限内に届きませんでした。"))
        }
        defer { timeout.cancel() }
        var iterator = output.makeAsyncIterator()
        guard let data = try await iterator.next() else { throw CancellationError() }
        return data
    }
}
