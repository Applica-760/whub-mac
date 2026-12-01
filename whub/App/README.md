AppCommands：キーボードショートカットなどの定義
AppLayout：画面の配置（sidebar・下部パネル・inspector・toolbar）の定義
AppToolbar：画面上部、ToolBarの定義
AppView：一番親のView定義
FeaturePageStore：表示中のFeatureページとその切り替えの管理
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