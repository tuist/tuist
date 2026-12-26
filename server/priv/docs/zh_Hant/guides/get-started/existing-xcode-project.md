---
{
  "title": "Xcode 專案",
  "titleTemplate": ":title · 快速入門 · 指南 · Tuist",
  "description": "將現有的 Xcode 專案連線至 Tuist，以使用 Xcode 編譯快取、建置與測試洞察、Bundle 大小追蹤及預覽連結，而無需採用專案生成功能。"
}
---
# Xcode 專案 {#existing-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/existing-xcode-project
```

:::

如果你想保持 `.xcodeproj` 或 `.xcworkspace` 原封不動，並引入 Tuist 的功能而不採用專案生成，請遵循此路徑。以下各節將先說明目前缺少的功能，然後逐步引導你了解填補這些缺口的功能。

## 先決條件

- macOS 搭配 **Xcode 26 或更新版本** （編譯快取與現代化洞察功能依賴於此）。
- <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>.

## 連線專案

若採用代理驅動設定，請遵循<.localized_link href="/guides/get-started#account-and-project">MCP 帳戶與專案建立</.localized_link>並使用 `build_system: "xcode"`。將回傳的 `account/project` 設為儲存庫 `Tuist.swift` 中的 `fullHandle`，保留其現有選項，並對現有的 Xcode 專案使用 `project: .xcode()`。若使用不同的 Tuist 伺服器，請在此處設定 `url`。提供授權的 `TUIST_TOKEN` 或支援的工作負載身分識別以進行原生建置驗證；MCP 驗證不會登入 CLI。此路徑需要 macOS 和 Tuist CLI，但在有建置憑證時不需要瀏覽器登入。

若改用互動式設定：

在儲存庫根目錄執行 `tuist init`。選擇 **整合 `<YourApp>`** 當 Tuist 偵測到你的工作區時選擇此選項，然後在瀏覽器中進行驗證並選擇應擁有該專案的帳戶。Tuist 會在根目錄寫入 `Tuist.swift` 以固定專案控制代碼，讓團隊成員與 CI 共用相同的連線。請將其提交。

若選擇 CLI 佈建而非 MCP，請先驗證 CLI，然後使用非互動式形式：

```bash
tuist init --build-system xcode --name <project-handle> --account <account>
```

以下所有內容皆為選用且各自獨立。

## Xcode 編譯快取

Xcode 26 內建了逐檔編譯快取，但其儲存區位於機器的 `DerivedData` 內。乾淨的建置會在本地端填充它；團隊成員和 CI 執行器因為看不到該儲存區，必須從頭重新建置。

`tuist setup cache` 會將 Xcode 的編譯快取指向共用的 Tuist 快取網路。任何開發者機器或 CI 執行上的快取命中，都能讓其他建置相同修訂版的機器獲益。

```bash
tuist setup cache
```

該命令會印出 Xcode 使用共用快取所需的建置設定。它不會編輯你的專案，因此請將它們新增至專案的建置設定或 `.xcconfig` 檔案中，如<.localized_link href="/guides/features/cache/xcode-cache#configure-xcode-build-settings">設定 Xcode 建置設定</.localized_link>中所述.

在 Xcode 中建置，然後在第二台機器或 CI 執行器上建置相同的修訂版。第二次建置只需極短的時間即可完成，且 Xcode 的建置報告會顯示編譯快取命中。

## 建置洞察

Xcode 會在日誌和建置報告中記錄每個建置目標的建置時間。兩者皆未跨執行或跨機器進行彙總。某個 PR 中發生的建置時間退化通常只會顯示為整體 CI 變慢，沒有明顯的訊號指出是哪個建置目標造成的或發生時間。

建置洞察會記錄每次建置的持續時間與階段耗時，讓趨勢在儀表板上清晰可見。只需在你的 scheme 中加入一行 post-action：

1. 在 Xcode 中： **Product → Scheme → Edit Scheme…**
2. 展開 **Build → Post-actions**, 點擊 **+**, 選擇 **New Run Script Action**.
3. 在 **Provide build settings from**, 中，選擇你的 App 建置目標。
4. 貼上符合你安裝 Tuist 方式的行：
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
   ```
   ```bash [Homebrew]
   tuist inspect build
   ```
   <!-- -->
   :::

   Xcode 的 scheme 指令稿不會繼承你 shell 的 `PATH`，因此 mise 的 shim 無法自行被找到。上方的 Mise 行會透過絕對路徑呼叫 mise，並要求它從 `$SRCROOT` 載入設定，以便選取專案中固定的版本。
5. 建置一次。該建置會出現在儀表板的 **建置** 秒內切換分頁

## 測試洞察

Xcode 的測試日誌每次執行僅列出單一測試的結果。它不會彙整你實際需要的跨執行信號：測試失敗的頻率、上週變慢了多少、是否只在特定模擬器上失敗。在十次 CI 執行中從可靠變得不穩定的測試，看起來與單次不幸的失敗並無二致。

測試洞察記錄每次測試的結果與耗時，並關聯跨次執行的結果。執行緩慢的測試、失敗與不穩定測試會顯示在儀表板的 **測試** 分頁。

1. **Product → Scheme → Edit Scheme…**
2. **Test → Post-actions → +** → **New Run Script Action**.
3. **Provide build settings from** your app target.
4. 貼上：
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
   ```
   ```bash [Homebrew]
   tuist inspect test
   ```
   <!-- -->
   :::
5. 執行一次測試動作。結果會顯示在儀表板的 **測試** 分頁。

## Bundle 洞察

IPA 的安裝與下載大小會隨著每個新增的資源和連結的符號而變化。Xcode 會在 **Product → Show Archive**, 中依需求回報大小，而非以序列方式呈現。在合併佇列中，新增大型資源的 PR 與其他 PR 並無區別。

Bundle 洞察記錄每次分析建置的安裝與下載大小，並在超過各分支閾值時使 PR 檢查失敗。請在建置步驟後立即將此新增至 CI：

```bash
tuist inspect bundle App.ipa
```

開啟 **Bundle 洞察** 在儀表板上以查看趨勢並設定閾值。

## Previews

TestFlight 在每次分享時都會增加建置與審查的往返流程。直接傳送簽章的 `.ipa` 需要在佈建設定檔中包含接收者的 UDID。對於只想嘗試目前分支的設計師或 QA 來說，這兩者都不夠便利。

Previews 能將建置轉換為可分享的連結，只需一個指令即可在模擬器或裝置上執行：

```bash
tuist xcodebuild build -scheme App -workspace App.xcworkspace -configuration Debug -sdk iphonesimulator
tuist share App
```

傳送連結。接收者可使用 `tuist run <url>` 或 Tuist macOS 應用程式來執行。

## 與團隊共同推進

快取與洞察的效益會隨著專案連接的人數增加而累積。從儀表板的帳號設定邀請隊友加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">單一簽入</.localized_link> (Google, Okta, Microsoft)，讓新成員上線只需點擊一下，而非逐人執行 `tuist auth login`.

## 後續步驟

如果你覺得這個流程已不敷使用，最大的變革是使用 Tuist 產生的專案。這是一個實質的改變 (以 Swift 資訊清單描述 target，而非使用 `.xcodeproj`)，但這正是解鎖模組快取與選擇性測試的關鍵。完整內容涵蓋於 <.localized_link href="/guides/get-started/generated-xcode-project">Generated Xcode project</.localized_link> 指南中。
