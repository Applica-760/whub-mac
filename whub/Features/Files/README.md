# Files

ローカル・リモートのファイル一覧、ファイル編集、Git差分表示を担当する。

## 構成と責務

```text
Files/
├── README.md
├── Model/
│   ├── DownloadRecord.swift       // ダウンロード履歴・進捗・失敗項目の状態を表す
│   ├── FileLocation.swift         // ローカル・リモートのファイル位置を表す
│   ├── FileKind.swift             // 拡張子とアイコン・ハイライト言語・Markdown判定の対応を保持
│   └── ExplorerItem.swift         // ツリーに表示する項目を表す
├── Store/
│   ├── FilesStore.swift           // Explorer・Git・Downloadと、ワークスペース別のEditorを保持
│   │                              // ファイルを開く処理・作成・改名・移動・ゴミ箱移動・ダウンロードを調整
│   ├── DownloadStore.swift        // ダウンロードの開始・進捗・履歴保持・一括停止を管理
│   ├── Operation/
│   │   ├── FileOperation.swift    // 名前検証と、ローカル・リモートの作成・改名・移動・ゴミ箱移動を実行
│   │   └── DownloadOperation.swift
│   │                              // 保存先解決・選択正規化・衝突連番・再帰列挙（リンク除外）・一時ファイル保存を実行
│   ├── Explorer/
│   │   ├── ExplorerStore.swift    // 選択場所・名前入力状態と、配下の4つのStoreを保持
│   │   ├── LocalWorkspaceStore.swift
│   │   │                          // ローカルのProject・worktree情報を保持
│   │   ├── RemoteWorkspaceStore.swift
│   │   │                          // リモートのワークスペース一覧・取得状態を保持
│   │   ├── LocalTreeStore.swift   // ローカルのツリー・取得結果を保持し、変更を監視
│   │   └── RemoteTreeStore.swift  // リモートのツリー・ディレクトリ別の取得状態を保持
│   ├── Editor/
│   │   ├── EditorStore.swift      // ファイル単位のタブ・選択・一時タブ・差分表示状態、開く準備・編集ロックと、Local／RemoteEditorを管理
│   │   ├── LocalEditorStore.swift // ファイル別のLocalFileStore・LocalDiffStoreを保持
│   │   ├── RemoteEditorStore.swift
│   │   │                          // ファイル別のRemoteFileStoreを保持
│   │   ├── LocalFileStore.swift   // EditContentStore・保存時のデータを保持し、読み書き・外部変更を管理
│   │   ├── LocalFileIO.swift      // ファイル別の直列キューで読み書き・比較・文字列変換を実行
│   │   ├── RemoteFileStore.swift  // EditContentStore・通信状態を保持し、読み書き・競合・切断を管理
│   │   ├── RemoteFileIO.swift     // 接続・Clientの取得、読み書きの通信、通信前後の接続・設定URLの確認
│   │   ├── EditContentStore.swift // 本文・保存済み本文・UndoとCodeEditorViewsを保持
│   │   └── FileEncoding.swift     // UTF-8の読み書きと、保存時の改行・BOMの保持を担当
│   ├── Git/
│   │   ├── GitStore.swift         // ローカルのGit変更一覧・更新判定と、ルート別RemoteGitStoreを管理
│   │   ├── LocalDiffStore.swift   // ファイル単位の差分・取得状態を保持し、変更を監視
│   │   └── RemoteGitStore.swift   // Hostとリポジトリ単位の監視・差分取得を管理
│   └── FileWatcher.swift          // ファイルシステムの変更を通知
└── View/
    ├── Download/
    │   └── DownloadToolbarView.swift
    │                              // ツールバーのダウンロードボタン・履歴一覧ポップオーバー・行表示を担当
    ├── Explorer/
    │   ├── ExplorerView.swift     // 選択UI・ツリー・変更一覧を組み合わせ、操作をStoreへ渡す
    │   ├── ExplorerTreeView.swift // ツリー表示とAppKitの選択・展開・名前入力を担当
    │   ├── ExplorerDiffView.swift // Git変更一覧を表示し、差分を開く操作を渡す
    │   └── …                     // 項目表示・選択メニュー・コンテキストメニュー
    └── Editor/
        ├── EditorView.swift       // ファイル・差分の表示を切り替え、フォーカスを復元
        ├── DiffContentView.swift  // ローカル・リモートの差分取得状態と比較結果を表示
        ├── EditorTabBarView.swift // 共通タブ部品に、ファイル名・変更状態・操作を接続
        ├── Text/
        │   ├── TextView.swift
        │   │                      // AppKitのテキスト編集UIを接続。CodeEditorViewsがView・表示位置を保持し、編集可否を反映
        │   ├── LocalFileView.swift
        │   │                      // ローカルファイルの読込状態・内容と行単位のGit差分を表示
        │   ├── RemoteFileView.swift
        │   │                      // リモート本文・画像・通信状態・行単位のGit差分を表示
        │   ├── DiffView.swift     // ファイルの差分を表示
        │   └── …
        └── Binary/
            └── BinaryView.swift   // バイナリファイルを表示
```


`FilesStore.activeEditor` は、選択中のワークスペースに対応する `EditorStore` を指す。ワークスペースを切り替えても、各EditorStoreのタブ状態は保持する。

AgentBookからローカルのファイルリンクを開くときは、`FilesStore.openLocalLink` がセッションのHostとパスを照合する。リンク先がExplorerに表示できるProjectやworktreeの配下なら、該当する場所を選択してから通常タブを開く。所属先がなければセッションのHostのBasePathを選び、ローカルHostが未登録なら現在のExplorerを使う。

リモートのファイルリンクは `FilesStore.openRemoteLink` で開く。セッションのHostでリンク先を含む最も深いワークスペースを選び、該当する場所がなければ同じHostのBasePathを選ぶ。ファイル取得のルートは、リンク先の親ディレクトリを使う。

リンク先をExplorerのツリーに表示できる場合は、親フォルダを展開して該当行を選択する。ツリーに表示できないファイルはEditorのタブで開く。

リモートファイルのダウンロードは `ExplorerView` から `FilesStore.downloadRemote` 経由で `DownloadStore` へ依頼し、保存ダイアログを出さずに `<ローカルBasePath>/downloads/<Project名またはBasePath>/<yyyy-MM-dd_HH-mm-ss>/` へ保存する。ワークスペースを切り替えても開始時のHost・取得元・保存先で継続し、アプリ終了まで履歴を保持する。進捗確認・一括停止・保存先のFinder表示は上部ツールバーの `DownloadToolbarView` から行う。

EditorはWorkspaceの左ペインに表示する。他のFeatureへ切り替えてもView・未保存内容・カーソル・スクロール位置を保持する。`ExplorerFocusNavigation` はExplorerとWorkspace間のフォーカス往復を管理する。

ローカルのUTF-8テキストは、開いているファイルの親ディレクトリを監視して外部変更を自動反映する。通知パスは標準化・シンボリックリンク解決後に対象を判定する。⌘⇧Rは監視の設定を再確認し、開いているローカル本文をディスクから再取得するため、通知を取り逃してもタブを閉じ直す必要はない。通常のリロードでは未保存編集を上書きせず、外部変更の警告を表示する。編集を破棄して最新内容へ切り替える場合は、本文へフォーカスを戻して⌘Sを押し、確認画面で「最新内容を採用」を選ぶ。IME変換中は採用を保留して入力確定後に再確認し、読込失敗時は直前の本文を保持する。リモート本文の自動監視とバイナリ表示の更新はこの仕組みの対象外。

リモート画像は拡張子から画像形式を判定し、Serverから最大8 MiBを取得して表示する。⌘⇧Rと再接続時に再取得し、取得失敗・切断時は前回の画像を保持する。画像は編集できない。

ローカル・リモートの `.md` は、ファイルタブまたはExplorerの右クリックから「Show Preview」を選ぶと、左にソース・右に描画結果を表示できる。ファイルタブの「Hide Preview」で閉じる。境界はドラッグで調整でき、未保存の編集内容も反映する。開閉状態は `EditorStore.markdownPreviews` がファイルごとに保持し、タブを閉じると破棄する。一時タブを表す既存の `temporaryTab` とは別の状態で、アプリ再起動後には復元しない。

プレビューは共通の [`MarkdownView`](../../Components/Markdown/MarkdownView.swift) を使う。表・コード・数式は既存の描画部品で表示し、コードは横スクロール・コピーできる。Mermaidはコードとして表示する。画像・相対リンクの解決は未対応。

⌘Dとタブの右クリック（「View Diffs」／「Hide Diffs」）は、同一タブのまま通常表示と差分表示を切り替える。差分表示中も未保存編集・Markdownプレビュー・一時タブ状態を保持し、通常ツリーからの選択は通常表示へ戻す。Diff Explorerからの選択は既存タブがあれば複製せず差分表示へ切り替え、未開ファイルは通常表示へ戻した時点で本文を読み込む。

`ExplorerView.swift` の `ExplorerFocusNavigation` は、ウィンドウ内のExplorer一覧とFeature領域への参照を保持する。⌘⇧Eでフォーカスを往復し、FileEditorでは表示中の本文を優先する。⌘⇧Dは通常／Diff Explorerを切り替える。一覧のJ/Kは一時タブ表示を伴う行移動、Enterはファイルの確定オープンまたはディレクトリの開閉で、一覧にフォーカスを残す。名前入力中はこれらの一覧操作を処理しない。

## 共通部品の参照先

- [TabBarContainer](../../Components/Tab/TabBar/TabBarContainer.swift)：タブの選択・閉じる操作の受付、並べ替えなどの共通動作。
- [TabBar](../../Components/Tab/TabBar/TabBar.swift)：タブの見た目。
- [WidgetFrame](../../Components/WidgetFrame.swift)：ヘッダーと本文を持つ領域の枠。

## 変更時に守る境界

- 拡張子とアイコン・ハイライト言語・Markdown判定の対応は `FileKind` に定義する。`FileLocation.kind` または `FileKind.resolve(path:)` から取得し、描画・読み書き・表示状態は各View・Storeで扱う。
- Store追加前に、管理する状態がワークスペース・タブ・ファイルのどれに属するかを確認し、既存Storeと同じ状態を別に持たせない。
- ファイルの新規作成・改名・移動・ゴミ箱移動は `FilesStore` を通し、`FileOperation` が実行する。FilesStoreは全ワークスペースの確認と操作後の更新を調整する。`EditorStore` は影響するタブの抽出と編集ロックを担当し、未保存・入力中・保存中の判定は `LocalFileStore`／`RemoteFileStore` に任せる。
- 読み書き・競合確認は `LocalFileStore`／`RemoteFileStore`、共通の編集状態は `EditContentStore` に置く。
- ローカル本文の読み書きは `LocalFileIO` に渡し、画面側で待機しない。外部変更通知は集約し、入力確定時の再判定には取得済み内容を使う。保存完了時は保存開始時の本文だけを保存済みにする。
- リモート接続・サーバー管理は、外部から渡される `RemoteConnectionStore`／`RemoteServerStore` を使う。
- 所有関係・操作の入口・共通部品の使い方を変更したら、このREADMEも更新する。
