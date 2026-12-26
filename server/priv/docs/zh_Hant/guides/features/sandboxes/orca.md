---
{
  "title": "Orca",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist macOS 沙盒上執行 Orca 工作區，並將 Xcode 與 iOS 模擬器串流至 Orca。"
}
---
# Orca {#orca}

執行 [Orca](https://orca.dev) 工作區於 Tuist macOS <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>。Orca 透過 SSH 連線至沙盒，並在其中執行終端機、檔案樹與代理程式，讓代理程式能使用 Xcode 進行建置，並從任何電腦使用 iOS 模擬器。Orca 的模擬器面板會將沙盒的模擬器畫面串流至你的桌面，你與代理程式皆可控制它。

每個工作區都有自己的沙盒。當你暫停工作區時，Orca 會暫停沙盒並保留其檔案。恢復工作區會重新啟動沙盒，而刪除工作區則會刪除沙盒。

## 需求 {#requirements}

- Orca 1.4.305 或更新版本，並啟用 **Cloud VM** 在 Settings → Experimental 中開啟。
- 執行 Orca 的電腦需安裝 Node.js 22.19 或更新版本。
- 儲存庫需推送至具有 HTTPS 或 GitHub 遠端的 Git 主機。沙盒會複製該儲存庫並檢出工作區起始的提交；你本機的檢出及其未提交的變更不會被複製。
- 具有沙盒權限的 Tuist 帳號。使用 `tuist auth login` 登入，或將 `TUIST_TOKEN` 設定為具有 `account:sandboxes:write` 範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>。

## 新增配方 {#setup}

將此內容新增至儲存庫根目錄的 `orca.yaml` 並提交，讓所有參與此儲存庫的人員都能使用此選項：

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

如果你屬於多個 Tuist 帳號，請在 `create` 指令中加入 `--account <handle>` 或設定 `TUIST_ACCOUNT_HANDLE`。若要選擇 Xcode 版本或 macOS 版本，請在 `create` 中加入 `--xcode <version>` 或 `--os <macos-NN>`。Orca 的 `orca vm recipe doctor` 會警告這些指令不是儲存庫指令碼。你可以忽略該警告。

## 建立工作區 {#workspace}

建立工作區並選擇 **Tuist macOS 沙盒** 於 **執行於**. 首次執行時，Orca 會詢問是否信任該儲存庫的配方。建立沙盒、複製儲存庫及連線大約需要一分鐘。

配方會執行以下操作：

- 建立 macOS 沙盒並將儲存庫複製到其中的 `~/work/<name>`。
- 授權它保留在你電腦上 `~/.local/state/tuist-orca-sandbox` 的 SSH 金鑰。Orca 會使用你的 Tuist 憑證透過 Tuist 的 API 連線，因此沙盒不需要公開位址。
- 對於 GitHub 儲存庫，複製時僅會將 GitHub 權杖傳遞給該次複製作業。系統會依序使用 `GH_TOKEN`, 、`GITHUB_TOKEN` 或 GitHub CLI 的權杖，且絕不將其傳送至其他主機。僅當帳號啟用 **僅限建立者存取** 「(組織設定 → 沙盒)」時，才會將權杖儲存至沙盒中 github.com 的 Git 憑證存放區，以便代理程式進行推送：否則，任何快取存取權涵蓋該沙盒的成員都能在沙盒內執行指令、建立快照並讀取權杖。若未啟用此功能，請在代理程式推送前，自行在沙盒內登入 GitHub，理想情況下應使用僅限該儲存庫的權杖。
- 安裝 [serve-sim](https://www.npmjs.com/package/serve-sim) 用於 Orca 的模擬器面板。

## 在沙盒中執行代理程式 {#agents}

代理程式在沙盒中執行，而非你的電腦上，因此每個代理程式都需要在該處安裝並登入。在工作區中開啟新分頁，並選擇 **安裝** 緊鄰 Claude 或 Codex 旁邊，然後從代理程式的終端機登入。沙盒會儲存代理程式的憑證，以及 GitHub 權杖 (若有儲存的話)，直到你刪除工作區為止。

## 使用 iOS 模擬器 {#simulator}

開啟新分頁並選擇手機圖示以開啟 Orca 的模擬器面板。選擇裝置後，Orca 會在沙盒中啟動它並串流至你的桌面。代理程式使用 `orca emulator tap` 和 `orca emulator ax` 等 `orca emulator` 指令來控制同一個模擬器，讓你可以觀察它們的操作。

## 限制 {#limits}

- 僅支援 macOS 沙盒。Linux 沙盒不接受 Orca 所需的 SSH 連線。
- Tuist 會在一小時後結束每個 SSH 連線，屆時 Orca 必須重新連線至工作區。
- 沙盒的生命週期為 24 小時，在工作區連線期間會自動更新。到期後，Tuist 會暫停並封存沙盒，同時保留其檔案。
