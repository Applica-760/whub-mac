AppCommands：キーボードショートカットなどの定義
AppToolBar：画面上部、ToolBarの定義
AppView：一番親のView定義
whubApp：アプリそのもののエントリーポイント、AppViewの呼び出し

という責務を守る


---

最終ゴール理想
```
AppLayout {
	Editor(とかFeatureメイン画面)
} sidebar: {
	ExplorerView()
} bottom: {
	TerminalView()
} inspector: {
	AgentBook()
} toolbar: {
	AppToolBar()
}

```