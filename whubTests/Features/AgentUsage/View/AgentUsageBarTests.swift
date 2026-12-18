import Testing

// AU-F-019：同じ利用枠では残量率が高いほどバーが長くなる。
// AU-F-020：バーの色はCodexが緑、Claude Codeがオレンジ、Agyが青、Copilotが紫になる。
// AU-F-021：同じサービスの5時間枠と週間枠は、色の濃淡と配置で見分けられる。
// 未作成：AU-F-019〜AU-F-021
// 実機確認：AU-F-020〜AU-F-021はライト・ダーク両方と起動中の切り替え時に視認性を確認する。
@Suite
struct AgentUsageBarTests {}
