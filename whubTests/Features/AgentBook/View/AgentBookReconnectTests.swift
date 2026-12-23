import Testing
@testable import whub

// AGENTBOOK-F-007：リモート接続が切断から接続済みへ復帰したとき、選択中タブだけでなく非選択タブのリモートAgentBookタブも自動で再接続し、回収済み（404）でも自動復旧して会話へ再アタッチされる。
// AGENTBOOK-F-008：特定のリモートホストが接続済みへ復帰しても、ローカルタブや別ホストのリモートタブへは不要な再接続を行わない。
// 未作成：AGENTBOOK-F-007〜AGENTBOOK-F-008
@Suite @MainActor
struct AgentBookReconnectTests {}
