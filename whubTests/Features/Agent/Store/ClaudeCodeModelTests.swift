// テスト一覧:
// - optionsAddDefaultEffortBeforeSupportedLevels(): [CC-F-014]

import Testing
@testable import WhubAgent

@Suite @MainActor
struct ClaudeCodeModelTests {
    // ### モデルと状態
    //
    // #### CC-F-014：effortの選択肢に「指定なし」を含める
    // - 前提：モデルの一覧を取得している
    // - 操作：モデルの選択肢を表示する
    // - 期待結果：各モデルに「指定なし」が既定として含まれ、effortに対応するモデルだけに各effortが並ぶ
    // - 対応テスト：`whubTests/Features/Agent/Store/ClaudeCodeModelTests.swift / ClaudeCodeModelTests.optionsAddDefaultEffortBeforeSupportedLevels()`
    @Test func optionsAddDefaultEffortBeforeSupportedLevels() throws {
        let adjustable = try ClaudeCodeModel(["value": "opus", "displayName": "Opus", "description": "d",
                                              "supportsEffort": true, "supportedEffortLevels": ["low", "high"]])
        let fixed = try ClaudeCodeModel(["value": "haiku", "displayName": "Haiku",
                                         "supportsEffort": false, "supportedEffortLevels": ["low"]])

        #expect(adjustable.options.map(\.effort) == [nil, "low", "high"])
        #expect(adjustable.options.map(\.isDefaultEffort) == [true, false, false])
        #expect(Set(adjustable.options.map(\.id)).count == 3)
        #expect(fixed.options.map(\.effort) == [nil])
        #expect(throws: AgentError.self) { try ClaudeCodeModel(["displayName": "Missing value"]) }
    }
}
