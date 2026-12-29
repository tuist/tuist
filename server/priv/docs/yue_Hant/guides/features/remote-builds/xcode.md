---
{
  "title": "Xcode",
  "titleTemplate": ":title · 遠端建構 · 功能 · 指南 · Tuist",
  "description": "喺 Linux 或 Mac 上使用 tuist xcodebuild --remote 喺 Tuist 嘅 macOS runners 建構同測試 Apple 專案，並攞返個 app 作為 Preview 喺雲端 simulator 度運行。"
}
---
# Xcode 遠端建構 {#xcode-remote-builds}

`tuist xcodebuild build --remote` 會喺你帳戶嘅其中一個 Tuist macOS runner 上建構 Xcode scheme，而 `tuist xcodebuild test --remote` 則會喺嗰度運行測試。佢會原封不動咁發送你嘅 checkout，包括未 commit 嘅改動，所以唔使事先 push。個指令會將建構 log 串流到你嘅終端機。當 scheme 建構出 app 時，佢會將個 app 分享為私密 Preview，你可以安裝喺雲端 simulator 上。

遠端建構唔需要 Mac，所以你可以喺以下環境運行：

- **Linux 機器同雲端 agent。** Linux container 入面嘅 agent 可以修改 code、建構 iOS app 同喺 simulator 上測試，完全唔需要擁有 Mac。
- **Mac。** 當你嘅機器欠缺所需嘅 Xcode 版本或效能時，可以喺 runner 上建構，或者將你嘅機器留空做其他工作。

## 要求 {#requirements}

- 帳戶上至少有一個 macOS runner profile 嘅 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>。
- 已連接至 GitHub repository 嘅 Tuist 專案。佢嘅完整 handle 會從 `tuist.toml` 入面嘅 `project` 或 `Tuist.swift` 入面嘅 `fullHandle` 讀取。.
- 喺 Linux 或 macOS 上嘅 repository Git checkout。
- 帳戶管理員，或者具有 `account:remote_builds:write` 或 `account:runners:write` scope 並可以存取專案嘅帳戶 token。已連接嘅 Amp workspaces 同 Claude Code 環境中嘅 <.localized_link href="/guides/features/remote-builds#agents">Agents</.localized_link> 會有一個。帳戶嘅每個成員都可以讀取遠端建構嘅 jobs 同 logs。

## 快速開始 {#quick-start}

從 repository 嘅根目錄，建構 app 嘅 scheme：

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` 喺 Linux 上係預設值，喺 Mac 上則係必須嘅，因為喺 Mac 上唔加佢嘅話 `tuist xcodebuild` 會喺本機建構。當 repository 包含多於一個 workspace 或 project 時，請傳遞 `-workspace` 或 `-project` 並加上相對於你運行指令位置嘅路徑：

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

個指令會上傳 commit 同你嘅改動，將 job 排入隊列，喺運行時印出 job 嘅 log，並喺最後顯示 Preview 同 job 嘅連結：

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

使用 `tuist simulator install <simulator> --preview <id>` 將 Preview 安裝喺雲端 simulator 上。當 job 失敗時，指令會以非零狀態結束，而編譯器錯誤會指向你本機 checkout 入面嘅檔案。

用同樣嘅方式運行測試：

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

如果冇指定 `-destination`，測試會喺 runner 嘅 Xcode 中首個可用嘅 iPhone simulator 上運行。結果會顯示喺 <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>，而指令會印出 test run 嘅連結。

## Runner 上嘅運行內容 {#what-runs}

每個遠端建構都會作為 job 喺全新嘅 macOS runner 上運行：

1. **Checkout。** Job 會喺 CI checkout repository 嘅路徑，checkout 你嘅 checkout 所在嘅 commit，並套用你未 commit 嘅改動，包括 untracked 檔案。Runner 永遠唔會 clone repository：CLI 會直接上傳 commit 本身，所以建構適用於私有 repository 同只存在於你機器上嘅 commit。
2. **快取。** Job 會掛載 repository 嘅 Xcode 編譯快取同 Tuist module 快取，加上 [你列出嘅快取 volume](#ci-caches)。佢會讀取佢哋但永遠唔會儲存，因為你嘅改動仲未經過審查。
3. **設定。** 佢會運行你嘅 [prepare script](#prepare)，然後當 workspace 或 project 嘅目錄包含 `Tuist.swift` 時，運行 `tuist install` 同 `tuist generate`, `Project.swift` 或 `Workspace.swift`. `tuist` 係 repository 用 mise 固定嘅版本，如果冇固定則使用 runner 自身嘅版本。
4. **建構。** 佢會使用你嘅 scheme、`Debug` configuration（除非你傳遞 `-configuration`），以及建構用嘅通用 iOS Simulator destination 來運行 `tuist xcodebuild`。
5. **Preview。** 當構建產生 iOS 模擬器應用程式時，系統會將該應用程式分享為 Preview。該 Preview 屬私有，不會發送任何通知。

Job 最多可以運行 60 分鐘。上傳嘅 source 會喺建構完成約一日後刪除。

## 跟蹤、分離同取消 {#jobs}

喺命令跟隨作業時按 Ctrl-C 取消作業。要將作業排入佇列並即時返回，請傳入 `--detach`:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

之後可以喺任何機器使用 <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job` 命令</.localized_link> 嚟跟隨或停止佢.

## 從 agent 使用遠端構建 {#agents}

向 coding agent 發出類似以下嘅 prompt，構建你嘅 app 並喺模擬器顯示俾你睇：

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## 設定 {#configuration}

遠端構建無需設定即可運作。儲存庫根目錄嘅 `tuist.toml` 可以指定 Xcode 版本、準備 runner 同掛接 CI 快取。CLI 會隨構建發送呢個檔案，因此修改會喺你 commit 之前生效。

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| 鍵 | 說明 |
| --- | --- |
| `[sandbox.macos] xcode` | Xcode 版本，例如 `"26.3"` |
| `[sandbox.macos] os` | macOS 版本，例如 `"macos-26"` |
| `[remote.macos] prepare` | 一個用嚟 [準備 runner](#prepare) |
| `[[remote.macos.caches]]` | [CI 快取](#ci-caches) 嚟掛接 |

構建會喺帳戶首個 macOS runner profile 上執行，使用指定名稱、鎖定嘅 Xcode 同 macOS 版本；若檔案無鎖定兩者，則喺首個 profile 執行。`prepare` 預設為 `[sandbox.macos] boot`，同時會準備 <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>.

### 準備 runner {#prepare}

prepare 腳本會安裝構建所需嘅 Xcode 同 Tuist 以外嘅工具，例如儲存庫嘅 mise 工具、Ruby gems、CocoaPods 或程式碼產生器。佢會喺快取掛接後執行，並將 mise 嘅 shims 加入 `PATH`，因此 `mise install` 安裝嘅工具亦會喺後續步驟中執行：

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

請提供相對於儲存庫根目錄嘅路徑，並將其設為可執行 (`chmod +x`)。腳本失敗會導致構建失敗。

### 重用 CI 快取 {#ci-caches}

Xcode 編譯快取同 Tuist 模組快取會一直被掛接。要重用 CI 喺 Tuist Runners 保留嘅其他快取，請列出 CI 嘅 <.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link> 步驟所用嘅相同鍵，連同每個鍵包含嘅路徑：最多 16 個快取，每個最多 8 個路徑。路徑需相對於儲存庫根目錄或以 `~/` 開頭。鍵不可用 `tuist-` 開頭，因為呢個係 Tuist 內部快取使用嘅前綴。`size` 可接受例如 `"20gb"` 或 `"500mb"` 嘅值.

若你嘅 CI 使用 <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link> 安裝相依性，請列出佢使用嘅鍵，並將套件嘅 `.build` 目錄作為路徑，遠端構建會以同 CI 一樣嘅方式從中安裝套件。鍵為 `install-v1-<job>`，若套件目錄唔係儲存庫根目錄，則其後跟住套件目錄，除非步驟設定咗 `cache-key`:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

遠端構建只會讀取快取磁碟區而唔會寫入，所以只有 CI 構建儲存庫嘅分支同 pull request 時會預熱佢。快取問題絕對唔會導致構建失敗：作業會記錄警告並喺無快取嘅情況下繼續構建。

> [!NOTE]
> macOS 27 嘅 Runner 暫時仲未掛接快取磁碟區，因此嗰度嘅構建會喺無快取嘅情況下開始。請使用 `[sandbox.macos]` 鎖定喺 macOS 26 運行嘅 Xcode 以使用快取。

### 構建密鑰 {#secrets}

私有 Swift 套件同 CocoaPods 儲存庫需要憑證。將佢哋儲存為帳戶嘅<.localized_link href="/guides/features/remote-builds#secrets">機密</.localized_link>，等專案嘅遠端建置可以使用。建置會以環境變數嘅形式接收佢哋，準備腳本可以讀取呢啲變數，例如用嚟讓 Git 存取私有套件：

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## 命令參考 {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| 選項 | 說明 |
| --- | --- |
| `-scheme` | 要構建或測試嘅 scheme。必填。 |
| `-workspace`, `-project` | 相對於目前目錄嘅 workspace 或 project。 |
| `-configuration` | 構建設定。預設為 `Debug`. |
| `-destination` | 目的地。預設為 iOS 模擬器。 |
| `-only-testing` | 要運行嘅測試，可重複。僅適用於測試。 |
| `--remote` | 喺 Tuist 嘅 runner 上構建。Linux 上嘅預設值。 |
| `--detach` | 將作業排入佇列並即時返回，唔跟隨佢。 |
| `--no-preview` | 唔將 app 分享為 Preview。 |
| `--path` | 包含 `tuist.toml` 嘅目錄。預設為目前目錄。 |

構建預設為 `generic/platform=iOS Simulator`，測試預設為首個可用嘅 iPhone 模擬器。其他 `xcodebuild` 選項暫時未獲支援，命令會停止並顯示錯誤訊息列出呢啲選項。
