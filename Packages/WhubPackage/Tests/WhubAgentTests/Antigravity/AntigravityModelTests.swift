import Foundation
import Testing
@testable import WhubAgent

@Suite @MainActor
struct AntigravityModelTests {
    private static let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path
    private static let alpha = (id: "model-alpha", name: "Model Alpha")
    private static let beta = (id: "model-beta", name: "Model Beta")

    // AG-F-009：選択できるモデルの一覧を取得でき、現在選択中のモデルを確認できる。
    @Test(.timeLimit(.minutes(1)))
    func loadsModelOptionsAndPublishesCurrentSelection() async throws {
        let adapter = Self.makeAdapter()
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let options = try await adapter.loadModelOptions()

        #expect(Set(options.map(\.id)).count == options.count)
        #expect(options.map(\.modelID) == [Self.alpha.id, Self.alpha.id, Self.beta.id])
        #expect(options.map(\.displayName) == [Self.alpha.name, Self.alpha.name, Self.beta.name])
        #expect(options.map(\.effort) == ["high", "low", nil])
        #expect(options.map(\.isDefaultEffort) == [true, false, true])

        let published = await Self.collectModelOptions(closing: adapter)
        #expect(published.count == 1)
        let current = try #require(published.first)
        #expect(current.modelID == Self.alpha.id)
        #expect(current.effort == "high")
    }

    // AG-F-010：モデルを変更すると、選んだモデルが現在のモデルとして返る。
    @Test(.timeLimit(.minutes(1)))
    func changesModelViaConfigOptionAndPublishesSelection() async throws {
        var configCalls: [(configID: String?, value: String?)] = []
        let adapter = Self.makeAdapter { configID, value in
            configCalls.append((configID, value))
            switch (configID, value) {
            case ("model", Self.beta.id):
                return Self.configOptions(model: Self.beta.id, thoughtLevel: nil)
            case ("model", Self.alpha.id):
                return Self.configOptions(model: Self.alpha.id, thoughtLevel: "high")
            case ("thought_level", "low"):
                return Self.configOptions(model: Self.alpha.id, thoughtLevel: "low")
            default:
                Issue.record("想定外のconfig変更要求を受け取った: \(configID ?? "nil")=\(value ?? "nil")")
                return []
            }
        }
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let options = try await adapter.loadModelOptions()
        let betaOption = try #require(options.first { $0.modelID == Self.beta.id })
        let alphaLow = try #require(options.first { $0.modelID == Self.alpha.id && $0.effort == "low" })

        try await adapter.changeModel(betaOption)
        try await adapter.changeModel(alphaLow)

        #expect(configCalls.map(\.configID) == ["model", "model", "thought_level"])
        #expect(configCalls.map(\.value) == [Self.beta.id, Self.alpha.id, "low"])

        let published = await Self.collectModelOptions(closing: adapter)
        #expect(published.count == 3)
        #expect(published[1] == betaOption)
        #expect(published[2] == alphaLow)
    }

    // AG-F-011：推論レベルを変更すると、選んだ値が現在の推論レベルとして返る。
    // - 前提：複数の推論レベルに対応するモデルを選択している。
    @Test(.timeLimit(.minutes(1)))
    func changesReasoningEffortViaThoughtLevelConfigOption() async throws {
        var configCalls: [(configID: String?, value: String?)] = []
        let adapter = Self.makeAdapter { configID, value in
            configCalls.append((configID, value))
            return Self.configOptions(model: Self.alpha.id, thoughtLevel: "low")
        }
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        let options = try await adapter.loadModelOptions()
        let target = try #require(options.first { $0.modelID == Self.alpha.id && $0.effort == "low" })
        try await adapter.changeModel(target)

        #expect(configCalls.count == 1)
        #expect(configCalls[0].configID == "thought_level")
        #expect(configCalls[0].value == "low")

        let published = await Self.collectModelOptions(closing: adapter)
        #expect(published.count == 2)
        #expect(published[1] == target)
    }

    // AG-F-010/011 境界条件：一覧外のモデル指定はRPCを送らず .invalidInput で拒否する。
    @Test(.timeLimit(.minutes(1)))
    func rejectsUnknownModelOptionWithoutSendingRPC() async throws {
        var setCalls = 0
        let adapter = Self.makeAdapter { _, _ in
            setCalls += 1
            return []
        }
        defer { adapter.close() }

        try await adapter.connect(directory: Self.workspace)
        _ = try await adapter.loadModelOptions()
        let unknown = AgentModelOption(id: "unknown", modelID: "unknown", displayName: "Unknown",
                                       description: "", effort: nil, isDefaultEffort: true)
        do {
            try await adapter.changeModel(unknown)
            Issue.record("一覧外のモデル変更が成功した")
        } catch let error as AgentError {
            #expect(error.code == .invalidInput)
        }
        #expect(setCalls == 0)
    }

    private static func makeAdapter(
        onSetConfig: (@MainActor (String?, String?) -> [[String: Any]])? = nil
    ) -> AntigravityAdapter {
        AntigravityAdapter(request: { method, params, _ in
            switch method {
            case "initialize":
                return ["protocolVersion": 1]
            case "session/new":
                #expect(params["cwd"] as? String == workspace)
                #expect(params["mcpServers"] is [Any])
                return [
                    "sessionId": "model-session",
                    "models": [
                        "availableModels": [
                            ["modelId": "\(alpha.id)-high", "name": "\(alpha.name) (High)"],
                            ["modelId": "\(alpha.id)-low", "name": "\(alpha.name) (Low)"],
                            ["modelId": beta.id, "name": beta.name],
                        ],
                        "currentModelId": "\(alpha.id)-high",
                    ],
                    "configOptions": configOptions(model: alpha.id, thoughtLevel: "high"),
                ]
            case "session/set_config_option":
                guard let onSetConfig else {
                    throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
                }
                #expect(params["sessionId"] as? String == "model-session")
                return ["configOptions": onSetConfig(params["configId"] as? String, params["value"] as? String)]
            default:
                throw AgentError(.unsupported, "想定外のACP要求を受け取った。\(method)")
            }
        })
    }

    private static func collectModelOptions(closing adapter: AntigravityAdapter) async -> [AgentModelOption] {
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

    private static func configOptions(model: String, thoughtLevel: String?) -> [[String: Any]] {
        var options: [[String: Any]] = [[
            "id": "model",
            "category": "model",
            "type": "select",
            "currentValue": model,
            "options": [
                ["value": alpha.id, "name": alpha.name],
                ["value": beta.id, "name": beta.name],
            ],
        ]]
        if let thoughtLevel {
            options.append([
                "id": "thought_level",
                "category": "thought_level",
                "type": "select",
                "currentValue": thoughtLevel,
                "options": [
                    ["value": "low", "name": "Low"],
                    ["value": "high", "name": "High"],
                ],
            ])
        }
        return options
    }
}
