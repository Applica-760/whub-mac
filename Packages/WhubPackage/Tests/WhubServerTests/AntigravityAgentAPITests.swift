import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import WhubAgent
@testable import WhubClient
@testable import WhubServer

@Suite @MainActor
struct AntigravityAgentAPITests {
    // AG-F-019：WhubServer経由でリモートの作業ディレクトリにAntigravityセッションを開き、送信した回答を受け取れる。
    @Test(.timeLimit(.minutes(1)))
    func opensRemoteAntigravitySessionAndReceivesAnswerViaServerAPI() async throws {
        let remoteDirectory = "/remote/workspace"
        let sessionID = "remote-antigravity-session"
        var newSessionCWD: String?
        var sentPromptText: String?

        let runtime = AgentRuntime(makeAdapter: { kind in
            guard kind == .antigravity else {
                throw AgentError(.unsupported, "想定外のAgent種別: \(kind.rawValue)")
            }
            return AntigravityAdapter(request: { method, params, receive in
                switch method {
                case "initialize":
                    return ["protocolVersion": 1]
                case "session/new":
                    newSessionCWD = params["cwd"] as? String
                    return ["sessionId": sessionID]
                case "session/prompt":
                    let blocks = params["prompt"] as? [[String: Any]]
                    sentPromptText = blocks?.first?["text"] as? String
                    for chunk in ["# リモート回答\n", "完了"] {
                        let line = try JSONSerialization.data(withJSONObject: [
                            "jsonrpc": "2.0",
                            "method": "session/update",
                            "params": [
                                "sessionId": sessionID,
                                "update": ["sessionUpdate": "agent_message_chunk",
                                           "content": ["type": "text", "text": chunk]],
                            ],
                        ])
                        try receive(line)
                    }
                    return ["stopReason": "end_turn"]
                default:
                    throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
                }
            })
        })
        defer { runtime.shutdown() }

        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = ManagerConfiguration(
            environment: .dev, source: packageRoot, swift: "/usr/bin/swift",
            service: "fixture", healthURL: URL(string: "http://127.0.0.1/ping")!
        )
        let manager = ManagerAPI(
            manager: ServerManager(root: packageRoot.appendingPathComponent(".build/antigravity-api-tests")),
            configuration: configuration, executable: packageRoot, running: nil
        )
        let app = Application(router: makeRouter(files: FilesAPI(), manager: manager, agent: .init(runtime: runtime)))

        try await app.test(.live) { transport in
            let port = try #require(transport.port)
            let client = try WhubClient(baseURL: #require(URL(string: "http://localhost:\(port)")))

            let created = try await client.agent.create(kind: .antigravity, directory: remoteDirectory)
            #expect(created.kind == .antigravity)
            #expect(created.directory == remoteDirectory)

            let connection = try await client.agent.connect(sessionID: created.id)
            _ = try await client.agent.execute(
                sessionID: created.id,
                command: AgentCommand(action: .send([.text("リモートで確認して")]))
            )

            var state = try await connection.state()
            for _ in 0..<200 {
                if state.exchanges.first?.status == .completed { break }
                state = try await connection.update()
            }

            #expect(state.kind == .antigravity)
            #expect(state.directory == remoteDirectory)
            #expect(state.conversationID == sessionID)
            try #require(state.exchanges.count == 1)
            #expect(state.exchanges[0].input == [.text("リモートで確認して")])
            #expect(state.exchanges[0].status == .completed)

            let answers = state.exchanges[0].outputs.compactMap { output -> AgentMessage? in
                if case .message(let message) = output, message.role == .answer { return message }
                return nil
            }
            try #require(answers.count == 1)
            #expect(answers[0].status == .completed)
            #expect(answers[0].content == .markdown("# リモート回答\n完了"))

            try await connection.disconnect()
            try await client.agent.close(sessionID: created.id)
            #expect(try await client.agent.list().isEmpty)
        }

        #expect(newSessionCWD == remoteDirectory)
        #expect(sentPromptText == "リモートで確認して")
    }
}
