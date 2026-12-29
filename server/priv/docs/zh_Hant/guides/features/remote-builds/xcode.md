---
{
  "title": "Xcode",
  "titleTemplate": ":title · 遠端建置 · 功能 · 指南 · Tuist",
  "description": "從 Linux 或 Mac 使用 tuist xcodebuild --remote，在 Tuist 的 macOS runner 上建置與測試 Apple 專案，並將 App 以 Preview 形式取回，以便在雲端模擬器上執行。"
}
---
# Xcode 遠端建置 {#xcode-remote-builds}

`tuist xcodebuild build --remote` 會在您帳號的其中一個 Tuist macOS 執行器上建置 Xcode scheme，而 `tuist xcodebuild test --remote` 則會在該處執行測試。它會原封不動地傳送您的 checkout（包含未提交的變更），因此無需事先推送任何內容。該命令會將建置日誌串流至您的終端機。當 scheme 建置出 App 時，它會將該 App 作為私人 Preview 分享，讓您可以安裝在雲端模擬器上。

遠端建置不需要 Mac，因此您可以從以下環境執行：

- **Linux 機器和雲端代理程式。** Linux 容器中的代理程式可以變更程式碼、建置 iOS App 並在模擬器上進行測試，而無需擁有 Mac。
- **Mac。** 當您自己的機器缺少所需的 Xcode 版本或效能不足時，可以在執行器上建置，或者讓您的機器保持空閒以處理其他工作。

## 必要條件 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>，且帳號中至少有一個 macOS 執行器設定檔。
- 一個已連線至其 GitHub 儲存庫的 Tuist 專案。其完整 handle 會從 `tuist.toml` 中的 `project` 或 `Tuist.swift` 中的 `fullHandle` 讀取。.
- 在 Linux 或 macOS 上對儲存庫進行 Git checkout。
- 帳號管理員，或具有 `account:remote_builds:write` 或 `account:runners:write` 範圍且可存取該專案的帳號權杖。已連線的 Amp 工作區和 Claude Code 環境中的<.localized_link href="/guides/features/remote-builds#agents">代理程式</.localized_link>會具備此權杖。帳號的每位成員都可以讀取遠端建置的作業和日誌。

## 快速入門 {#quick-start}

從儲存庫根目錄建置 App 的 scheme：

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` 在 Linux 上是預設值，在 Mac 上則是必要選項，若在 Mac 上不使用它，`tuist xcodebuild` 會在本機建置。當儲存庫包含多個工作區或專案時，請傳遞相對於您執行命令位置的 `-workspace` 或 `-project` 路徑：

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

該命令會上傳 commit 和您的變更、將作業加入佇列、在執行時印出作業日誌，並在最後提供 Preview 和作業的連結：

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

使用 `tuist simulator install <simulator> --preview <id>` 將 Preview 安裝在雲端模擬器上。當作業失敗時，該命令會以非零狀態結束，且編譯器錯誤會指向本機 checkout 中的檔案。

以相同方式執行測試：

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

若不使用 `-destination`，測試會在執行器 Xcode 的第一個可用 iPhone 模擬器上執行。結果會顯示在<.localized_link href="/guides/features/test-insights">測試洞察</.localized_link>中，且命令會印出測試執行的連結。

## 執行器上執行的內容 {#what-runs}

每次遠端建置都會在全新的 macOS 執行器上作為作業執行：

1. **Checkout。** 作業會在 CI checkout 儲存庫的路徑上，checkout 您的 checkout 所在的 commit，並套用您未提交的變更（包含未追蹤的檔案）。執行器永遠不會複製儲存庫：CLI 會直接上傳 commit 本身，因此建置適用於私人儲存庫以及僅存在於您機器上的 commit。
2. **快取。** 作業會附加儲存庫的 Xcode 編譯快取和 Tuist 模組快取，以及 [您列出的快取磁碟區](#ci-caches)。它會讀取這些快取但不會儲存，因為您的變更尚未經過審查。
3. **設定。** 它會執行您的 [prepare 腳本](#prepare)，然後在工作區或專案目錄包含 `Tuist.swift` 時執行 `tuist install` 和 `tuist generate`, `Project.swift` 或 `Workspace.swift`. `tuist` 是儲存庫使用 mise 固定的版本，若未固定則使用執行器本身的版本。
4. **建置。** 它會使用您的 scheme、`Debug` 設定（除非您傳遞 `-configuration`），以及建置用的通用 iOS 模擬器目的地來執行 `tuist xcodebuild`。
5. **Preview。** 當建置產出 iOS 模擬器 App 時，系統會將其分享為 Preview。此 Preview 為私密狀態，且不會發送任何通知。

作業最多可執行 60 分鐘。上傳的原始碼會在建置完成約一天後刪除。

## 追蹤、中斷與取消 {#jobs}

按下 Ctrl-C 可在指令追蹤時取消作業。若要將作業排入佇列並立即返回，請傳遞 `--detach`:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

接著，你可以從任何機器使用 <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job` 指令</.localized_link>來追蹤或停止它.

## 透過程式碼代理使用遠端建置 {#agents}

給予程式碼代理類似以下的提示，以建置你的應用程式並在模擬器上顯示：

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

遠端建置無需設定即可運作。儲存庫根目錄的 `tuist.toml` 可選擇 Xcode 版本、準備執行器並附加 CI 快取。CLI 會在建置時一併傳送此檔案，因此對其的變更會在提交前生效。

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
| `[remote.macos] prepare` | 指令碼 [準備執行器](#prepare) |
| `[[remote.macos.caches]]` | [CI 快取](#ci-caches) 附加 |

建置會在帳戶的第一個 macOS 執行器設定檔上執行（依名稱），並使用鎖定的 Xcode 和 macOS 版本；若檔案未鎖定兩者，則在其第一個設定檔上執行。`prepare` 預設為 `[sandbox.macos] boot`，這也會準備<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>.

### 準備執行器 {#prepare}

準備指令碼會安裝建置所需且超出 Xcode 和 Tuist 範圍的工具，例如儲存庫的 mise 工具、Ruby gems、CocoaPods 或程式碼產生器。它會在快取附加後執行，且 mise 的 shims 會加入 `PATH` 中，因此 `mise install` 安裝的工具也會在後續步驟中執行：

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

提供相對於儲存庫根目錄的路徑，並使其可執行 (`chmod +x`)。指令碼失敗會導致建置失敗。

### 重複使用 CI 快取 {#ci-caches}

Xcode 編譯快取和 Tuist 模組快取會永遠附加。若要重複使用 CI 保留在 Tuist 執行器上的其他快取，請列出 CI 的<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>步驟所使用的相同鍵，以及每個鍵包含的路徑：最多 16 個快取，每個最多 8 個路徑。路徑相對於儲存庫根目錄或以 `~/` 開頭。鍵不能以 `tuist-` 開頭，這是 Tuist 自身快取所使用的。`size` 接受如 `"20gb"` 或 `"500mb"` 的值.

當你的 CI 使用 <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link> 安裝相依性時，請列出它使用的鍵，並將套件的 `.build` 目錄作為路徑，遠端建置會以 CI 的方式從中安裝套件。鍵為 `install-v1-<job>`，若套件目錄不是儲存庫根目錄，則在後面加上套件目錄，除非步驟設定了 `cache-key`:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

遠端建置只會讀取快取磁碟區而不會儲存，因此只有 CI 對儲存庫分支和拉取請求的建置會預熱它。快取問題永遠不會導致建置失敗：作業會記錄警告並在沒有快取的情況下建置。

> [!NOTE]
> macOS 27 上的執行器尚未附加快取磁碟區，因此該處的建置會在沒有快取的情況下開始。請使用 `[sandbox.macos]` 鎖定在 macOS 26 上執行的 Xcode 以使用它們。

### 建置機密 {#secrets}

私有 Swift 套件與 CocoaPods 儲存庫需要憑證。請將它們儲存為帳號的<.localized_link href="/guides/features/remote-builds#secrets">機密</.localized_link>，並讓專案的遠端建置使用。建置會透過環境變數接收這些憑證，準備腳本即可讀取，例如用來讓 Git 存取私有套件：

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## 指令參考 {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| 選項 | 說明 |
| --- | --- |
| `-scheme` | 要建置或測試的 Scheme。必填。 |
| `-workspace`, `-project` | 相對於目前目錄的工作區或專案。 |
| `-configuration` | 建置設定。預設為 `Debug`. |
| `-destination` | 目的地。預設為 iOS 模擬器。 |
| `-only-testing` | 要執行的測試，可重複。僅限測試。 |
| `--remote` | 在 Tuist 執行器上建置。Linux 上的預設值。 |
| `--detach` | 將作業排入佇列並返回，不進行追蹤。 |
| `--no-preview` | 不要將應用程式分享為預覽。 |
| `--path` | 包含 `tuist.toml` 的目錄。預設為目前目錄。 |

建置預設為 `generic/platform=iOS Simulator`，測試預設為第一個可用的 iPhone 模擬器。目前不支援其他 `xcodebuild` 選項，指令會停止並顯示列出這些選項的錯誤。
