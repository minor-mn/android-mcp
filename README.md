# android-emulator-mcp

macOS の Android シミュレータを Gemini から (AIから) 操作するための MCP サーバです。
外部依存パッケージはありません。`adb` と `emulator` コマンドを呼び出しています。
AIにこのREADME.mdを読ませればたぶん理解します。

## ビルド

macOS 13 以上、Swift 5.9 以上（Xcode 15 以上）が必要です。
Android SDK は `ANDROID_HOME` → `ANDROID_SDK_ROOT` → `~/Library/Android/sdk` の順で探します。

```bash
swift build -c release
```

実行ファイルは `.build/release/android-emulator-mcp` です。

## 登録

### Gemini(AntiGravity)

~/.gemini/config/mcp_config.jsonに以下を記述します。

```json
{
  "mcpServers": {
    "android-emulator": {
      "command": "/PATH/TO/android-mcp/.build/release/android-emulator-mcp"
    }
  }
}
```

### ClaudeCode

以下のコマンドを実行します。

```bash
claude mcp add --scope user android-emulator /PATH/TO/android-mcp/.build/release/android-emulator-mcp
```

## ツール

| ツール | 内容 |
| --- | --- |
| `list_avds` | AVD 一覧と起動状況 |
| `list_devices` | adb に接続中のデバイス一覧 |
| `start_emulator` | AVD を起動し、ブート完了まで待ってシリアルを返す |
| `stop_emulator` | エミュレータを終了 |
| `screenshot` | 画面キャプチャ（長辺 1280px に縮小、倍率をテキストで返す） |
| `get_ui_tree` | UI 階層（テキスト・ID・bounds・中心座標）を 1 要素 1 行で返す |
| `tap` | タップ／長押し |
| `swipe` | スワイプ・ドラッグ |
| `input_text` | フォーカス中の欄へ文字入力（ASCII のみ） |
| `press_key` | キーイベント（BACK, HOME, ENTER など） |
| `install_apk` | APK のインストール |
| `launch_app` / `stop_app` | アプリの起動／強制終了（データ消去も可） |
| `list_packages` | インストール済みパッケージ一覧 |
| `open_url` | URL・ディープリンクを開く |
| `logcat` | logcat の取得（パッケージ・優先度・文字列で絞り込み） |
| `shell` | 任意の `adb shell` コマンド |

各ツールの `serial` は起動中のデバイスが1台なら省略できます。

## 補足

- 座標はすべて端末のピクセル。`screenshot` の画像は縮小されているので、画像上の座標は返された倍率で割ります。`get_ui_tree` の座標はそのまま使えます。
- `input_text` は `adb shell input text` を使うため ASCII のみ。また端末のキーボードを経由するので、キーボードが日本語（ローマ字）モードだとかなに変換されます。
- `start_emulator` で起動したエミュレータは別セッションで動くので、サーバを終了しても残ります。
- MCP の実装は改行区切りの JSON-RPC 2.0（stdio）で、tools のみ対応。

## 構成

| ファイル | 内容 |
| --- | --- |
| `Sources/android-emulator-mcp/main.swift` | JSON-RPC の読み書きとメソッドの振り分け |
| `Sources/android-emulator-mcp/Tools.swift` | ツール定義 |
| `Sources/android-emulator-mcp/ADB.swift` | SDK の検出、adb 呼び出し、デバイス解決 |
| `Sources/android-emulator-mcp/Screen.swift` | スクリーンショットの縮小、UI 階層の整形 |
| `Sources/android-emulator-mcp/Process.swift` | 子プロセスの実行とエミュレータの切り離し起動 |

