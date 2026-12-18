import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct CopilotModelTests {
    private static let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path
    private static let sessionID = "copilot-model-session"
    private static let gpt5 = (id: "gpt-5", name: "GPT-5")
    private static let sonnet = (id: "claude-sonnet-4", name: "Claude Sonnet 4")

    // CP-F-031：モデル一覧で利用できる候補と現在のモデルを確認できる。
    @Test(.timeLimit(.minutes(1)))
    func loadsModelOptionsAndPublishesCurrentSelection() async throws {
        let acp = CopilotTestACP()
        let adapter = Self.makeAdapter(acp: acp)
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let options = try await adapter.loadModelOptions()

        // CP-F-031 基準：CLIの応答に一致するモデル候補が重複しないIDで返り、選択中のモデルが通知される。
        #expect(Set(options.map(\.id)).count == options.count)
        #expect(options.map(\.modelID) == [Self.gpt5.id, Self.gpt5.id, Self.gpt5.id, Self.sonnet.id])
        #expect(options.map(\.displayName) == [Self.gpt5.name, Self.gpt5.name, Self.gpt5.name, Self.sonnet.name])
        #expect(options.map(\.effort) == ["low", "medium", "high", nil])
        #expect(options.map(\.isDefaultEffort) == [false, true, false, true])

        let published = await Self.collectModelOptions(closing: adapter)
        #expect(published.count == 1)
        let current = try #require(published.first)
        #expect(current.modelID == Self.gpt5.id)
        #expect(current.effort == "medium")
        #expect(acp.requests.map(\.method) == ["initialize", "session/new"])
        #expect(acp.requests.last?.params["cwd"] as? String == Self.workspace)
    }

    // CP-F-032：モデルを変更すると同じ会話に反映され、変更だけでは新しい依頼が始まらない。
    @Test(.timeLimit(.minutes(1)))
    func changesModelWithoutStartingInference() async throws {
        let acp = CopilotTestACP()
        var setCalls: [(sessionID: String?, configID: String?, value: String?)] = []
        let adapter = Self.makeAdapter(acp: acp) { sessionID, configID, value in
            setCalls.append((sessionID, configID, value))
            return Self.configOptions(model: Self.sonnet.id, effort: nil)
        }
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let options = try await adapter.loadModelOptions()
        let target = try #require(options.first { $0.modelID == Self.sonnet.id })
        try await adapter.changeModel(target)

        // CP-F-032 基準：同じセッションへモデル変更だけを送り、新規セッション作成やprompt送信を行わない。
        #expect(acp.requests.filter { $0.method == "session/new" }.count == 1)
        #expect(!acp.requests.contains { $0.method == "session/prompt" })
        #expect(setCalls.count == 1)
        #expect(setCalls[0].sessionID == Self.sessionID)
        #expect(setCalls[0].configID == "model")
        #expect(setCalls[0].value == Self.sonnet.id)

        let published = await Self.collectModelOptions(closing: adapter)
        #expect(published.count == 2)
        #expect(published[1] == target)
    }

    // CP-F-033：選択中のモデルが対応する推論レベルと現在値を確認でき、変更後の値が反映される。
    @Test(.timeLimit(.minutes(1)))
    func changesReasoningEffortAndPublishesSelection() async throws {
        let acp = CopilotTestACP()
        var setCalls: [(sessionID: String?, configID: String?, value: String?)] = []
        let adapter = Self.makeAdapter(acp: acp) { sessionID, configID, value in
            setCalls.append((sessionID, configID, value))
            return Self.configOptions(model: Self.gpt5.id, effort: "high")
        }
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let options = try await adapter.loadModelOptions()
        let gpt5Options = options.filter { $0.modelID == Self.gpt5.id }
        #expect(gpt5Options.map(\.effort) == ["low", "medium", "high"])
        let target = try #require(gpt5Options.first { $0.effort == "high" })
        try await adapter.changeModel(target)

        // CP-F-033 基準：推論レベルだけを更新し、モデル変更もprompt送信も送らず新しい値が通知される。
        #expect(acp.requests.filter { $0.method == "session/new" }.count == 1)
        #expect(!acp.requests.contains { $0.method == "session/prompt" })
        #expect(setCalls.count == 1)
        #expect(setCalls[0].sessionID == Self.sessionID)
        #expect(setCalls[0].configID == "reasoning_effort")
        #expect(setCalls[0].value == "high")

        let published = await Self.collectModelOptions(closing: adapter)
        #expect(published.count == 2)
        #expect(published[0].modelID == Self.gpt5.id && published[0].effort == "medium")
        #expect(published[1] == target)
    }

    // CP-F-034：モデルや推論レベルの変更を拒否されると、失敗が分かり、画面上だけ設定が切り替わることはない。
    // - 前提：未合意の案。
    @Test(.disabled("未作成"))
    func preservesCurrentSelectionWhenChangeIsRejected() async throws {
        // CLIがモデルまたは推論レベルの変更を拒否した場合、エラーが返り、変更後の値を現在値として通知しないことを確認する。
    }

    private static func makeAdapter(
        acp: CopilotTestACP,
        onSetConfig: (@MainActor (String?, String?, String?) -> [[String: Any]])? = nil
    ) -> CopilotAdapter {
        acp.makeAdapter { method, _ in
            switch method {
            case "initialize":
                return .result(["protocolVersion": 1])
            case "session/new":
                return .result([
                    "sessionId": sessionID,
                    "models": [
                        "availableModels": [
                            ["modelId": gpt5.id, "name": gpt5.name, "description": "GPT-5"],
                            ["modelId": sonnet.id, "name": sonnet.name, "description": "Sonnet"],
                        ],
                        "currentModelId": gpt5.id,
                    ],
                    "configOptions": configOptions(model: gpt5.id, effort: "medium"),
                ])
            case "session/set_config_option":
                guard let onSetConfig else {
                    throw AgentError(.unsupported, "想定外のACP要求: \(method)")
                }
                let params = try #require(acp.requests.last?.params)
                let updated = onSetConfig(
                    params["sessionId"] as? String,
                    params["configId"] as? String,
                    params["value"] as? String
                )
                return .result(["configOptions": updated])
            default:
                throw AgentError(.unsupported, "想定外のACP要求: \(method)")
            }
        }
    }

    private static func collectModelOptions(closing adapter: CopilotAdapter) async -> [AgentModelOption] {
        adapter.close()
        var options: [AgentModelOption] = []
        for await event in adapter.events {
            guard case .modelOptionChanged(let option) = event else {
                Issue.record("想定外のイベントを受信した: \(event)")
                continue
            }
            options.append(option)
        }
        return options
    }

    private static func configOptions(model: String, effort: String?) -> [[String: Any]] {
        var options: [[String: Any]] = [[
            "type": "select",
            "id": "model",
            "name": "Model",
            "category": "model",
            "currentValue": model,
            "options": [
                ["value": gpt5.id, "name": gpt5.name, "description": "GPT-5"],
                ["value": sonnet.id, "name": sonnet.name, "description": "Sonnet"],
            ],
        ]]
        if let effort {
            options.append([
                "type": "select",
                "id": "reasoning_effort",
                "name": "Reasoning Effort",
                "category": "thought_level",
                "currentValue": effort,
                "options": [
                    ["value": "low", "name": "low", "description": "Minimal reasoning"],
                    ["value": "medium", "name": "medium", "description": "Balanced reasoning"],
                    ["value": "high", "name": "high", "description": "More thorough reasoning"],
                ],
            ])
        }
        return options
    }
}
