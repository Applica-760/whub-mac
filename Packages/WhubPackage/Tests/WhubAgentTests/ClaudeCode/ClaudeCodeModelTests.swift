import Testing
@testable import WhubAgent

@Suite @MainActor
struct ClaudeCodeModelTests {
    // CC-F-014：各モデルの選択肢に「指定なし」が既定で含まれ、effort対応モデルだけ各effortが並ぶ。
    @Test func optionsAddDefaultEffortBeforeSupportedLevels() throws {
        let adjustable = try ClaudeCodeModel(["value": "opus", "displayName": "Opus", "description": "d",
                                              "supportsEffort": true, "supportedEffortLevels": ["low", "high"]])
        let fixed = try ClaudeCodeModel(["value": "haiku", "displayName": "Haiku",
                                         "supportsEffort": false, "supportedEffortLevels": ["low"]])

        // CC-F-014 基準：effort対応モデルは nil・low・high が重複しないIDで並び、非対応は nil のみ、value欠損はエラーになる。
        #expect(adjustable.options.map(\.effort) == [nil, "low", "high"])
        #expect(adjustable.options.map(\.isDefaultEffort) == [true, false, false])
        #expect(Set(adjustable.options.map(\.id)).count == 3)
        #expect(fixed.options.map(\.effort) == [nil])
        #expect(throws: AgentError.self) { try ClaudeCodeModel(["displayName": "Missing value"]) }
    }
}
