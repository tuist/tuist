---
{
  "title": "Orca",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist macOS 沙盒運行 Orca workspace，並將 Xcode 同 iOS 模擬器串流到 Orca。"
}
---
# Orca {#orca}

運行 [Orca](https://orca.dev) workspace 喺 Tuist macOS <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>。Orca 透過 SSH 連接沙盒，並喺入面運行終端機、檔案樹同 agents，等 agents 可以用 Xcode 編譯同埋喺任何電腦使用 iOS 模擬器。Orca 嘅模擬器面板會將沙盒嘅模擬器畫面串流到你嘅桌面，你同 agents 都可以控制佢。

每個 workspace 都有自己嘅沙盒。當你暫停 workspace 時，Orca 會暫停沙盒並保留佢嘅檔案。恢復 workspace 會重新啟動沙盒，而刪除 workspace 就會刪除沙盒。

## 系統要求 {#requirements}

- Orca 1.4.305 或之後版本，並開啟 **Cloud VM** 喺 Settings → Experimental 開啟。
- 運行 Orca 嘅電腦需要 Node.js 22.19 或之後版本。
- Repository 已推送到設有 HTTPS 或 GitHub remote 嘅 Git host。沙盒會 clone 佢並 checkout workspace 開始時嘅 commit；你本地嘅 checkout 同未 commit 嘅改動唔會被複製。
- 擁有沙盒權限嘅 Tuist 帳號。使用 `tuist auth login` 登入，或者將 `TUIST_TOKEN` 設定為帶有 `account:sandboxes:write` scope 嘅 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link>。

## 新增 recipe {#setup}

將以下內容加到 repository 根目錄嘅 `orca.yaml` 並 commit，等所有參與 repository 嘅人都可以使用呢個選項：

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

如果你屬於多過一個 Tuist 帳號，請喺 `create` 指令加上 `--account <handle>` 或者設定 `TUIST_ACCOUNT_HANDLE`。要選擇 Xcode 版本或 macOS 版本，請喺 `create` 加上 `--xcode <version>` 或 `--os <macos-NN>`。Orca 嘅 `orca vm recipe doctor` 會警告呢啲指令唔係 repository scripts。你可以忽略嗰個警告。

## 建立 workspace {#workspace}

建立 workspace 並選擇 **Tuist macOS 沙盒** 喺 **運行於**. 第一次運行時，Orca 會詢問是否信任 repository 嘅 recipe。建立沙盒、clone repository 同連接大約需要一分鐘。

Recipe 會執行以下操作：

- 建立 macOS 沙盒並將 repository clone 到入面嘅 `~/work/<name>`。
- 授權一個儲存喺你電腦 `~/.local/state/tuist-orca-sandbox` 嘅 SSH key。Orca 透過 Tuist API 使用你嘅 Tuist 憑證連接，所以沙盒唔需要公開位址。
- 對於 GitHub 儲存庫，clone 時只會將 GitHub token 傳遞俾該次 clone。佢會使用 `GH_TOKEN`, 、`GITHUB_TOKEN` 或 GitHub CLI 嘅 token，並絕不會傳送到其他主機。只有當帳戶開啟 **僅限建立者存取** （組織設定 → Sandboxes）時，先會將 token 儲存喺 sandbox 嘅 Git 憑證儲存區以供 github.com 使用，令 agent 可以 push：否則任何快取權限涵蓋該 sandbox 嘅成員都可以喺入面執行指令、製作快照，甚至讀取 token。如果冇開啟呢個設定，喺 agent push 之前，你要自己喺 sandbox 入面登入 GitHub，最好使用僅限該儲存庫嘅 token。
- 安裝 [serve-sim](https://www.npmjs.com/package/serve-sim) 用於 Orca 嘅模擬器面板。

## 喺沙盒運行 agents {#agents}

Agents 喺沙盒運行，而唔係你嘅電腦，所以每個都需要喺入面安裝同登入。喺 workspace 開啟新分頁並選擇 **Install** 喺 Claude 或 Codex 旁邊，然後喺 agent 嘅 terminal 登入。sandbox 會儲存 agent 嘅憑證，同埋佢儲存咗嘅 GitHub token（如果有嘅話），直到你刪除 workspace 為止。

## 使用 iOS 模擬器 {#simulator}

開啟新分頁並選擇手機圖示以開啟 Orca 嘅模擬器面板。選擇一部裝置，Orca 會喺沙盒啟動佢並串流到你嘅桌面。Agents 使用 `orca emulator` 指令（例如 `orca emulator tap` 同 `orca emulator ax`）控制同一個模擬器，等你可以觀察佢哋嘅操作。

## 限制 {#limits}

- 只支援 macOS 沙盒。Linux 沙盒唔會接受 Orca 需要嘅 SSH 連接。
- Tuist 會喺一小時後斷開每個 SSH 連接，Orca 其後需要重新連接 workspace。
- 沙盒嘅生命週期為 24 小時，喺 workspace 連接期間會自動續期。當時間用盡時，Tuist 會暫停並封存沙盒，同時保留佢嘅檔案。
