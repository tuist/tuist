---
{
  "title": "Xcode 專案",
  "titleTemplate": ":title · 開始使用 · 指南 · Tuist",
  "description": "將現有 Xcode 專案連接至 Tuist，以使用 Xcode 編譯快取、建置與測試洞察、Bundle 大小追蹤及預覽連結，而無需採用專案生成。"
}
---
# Xcode 專案 {#existing-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/existing-xcode-project
```

:::

如果你想完全保留 `.xcodeproj` 或 `.xcworkspace` 原樣，並引入 Tuist 嘅功能而唔採用專案生成，請遵循此路徑。以下每個章節都會先說明目前欠缺嘅部分，然後逐步介紹填補呢個缺口嘅功能。

## 先決條件

- macOS 需配備 **Xcode 26 或之後版本** （編譯快取同現代化洞察功能依賴此版本）。
- <.localized_link href="/guides/install-tuist">Tuist 命令列介面</.localized_link>.

## 連接專案

對於由 agent 驅動嘅設定，請跟隨 <.localized_link href="/guides/get-started#account-and-project">MCP 帳戶同專案建立</.localized_link> 並使用 `build_system: "xcode"`。將返回嘅 `account/project` 設為儲存庫 `Tuist.swift` 中嘅 `fullHandle`，保留現有選項並對現有 Xcode 專案使用 `project: .xcode()`。如果使用唔同嘅 Tuist 伺服器，請喺該處設定 `url`。提供授權嘅 `TUIST_TOKEN` 或受支援嘅工作負載身份以進行原生建置驗證；MCP 驗證唔會登入 CLI。呢條路徑需要 macOS 同 Tuist CLI，但如果有建置憑證，就唔需要瀏覽器登入。

或者使用互動式設定：

喺儲存庫根目錄執行 `tuist init`。選擇 **整合 `<YourApp>`** 當 Tuist 偵測到你嘅工作區時，然後喺瀏覽器中驗證並選擇應該擁有該專案嘅帳戶。Tuist 會喺根目錄寫入一個 `Tuist.swift` 以固定專案 handle，令你嘅團隊成員同 CI 共用同一個連接。將其 commit。

如果選擇 CLI 配置而唔係 MCP，請先驗證 CLI，然後使用非互動形式：

```bash
tuist init --build-system xcode --name <project-handle> --account <account>
```

以下所有內容均為可選且獨立。

## Xcode 編譯快取

Xcode 26 內建逐檔編譯快取，但其儲存空間位於機器嘅 `DerivedData` 內。乾淨嘅建置會喺本機填充佢；團隊成員同 CI runner 會從頭重新建置，因為佢哋睇唔到該儲存空間。

`tuist setup cache` 將 Xcode 嘅編譯快取指向共用嘅 Tuist 快取網絡。任何開發者機器或 CI 執行嘅快取命中，都會令其他建置相同修訂版本嘅機器受惠。

```bash
tuist setup cache
```

該命令會印出 Xcode 使用共用快取所需嘅建置設定。佢唔會編輯你嘅專案，因此請將佢哋加入你專案嘅建置設定或 `.xcconfig` 檔案中，如 <.localized_link href="/guides/features/cache/xcode-cache#configure-xcode-build-settings">設定 Xcode 建置設定</.localized_link> 所述.

喺 Xcode 中建置，然後喺第二部機器或 CI runner 上建置相同嘅修訂版本。第二次建置只需極短時間即可完成，而且 Xcode 嘅建置報告會顯示編譯快取命中情況。

## 建置洞察

Xcode 會喺日誌同建置報告中記錄每個 target 嘅建置時間。兩者都唔會跨執行或跨機器匯總。某個 PR 引入嘅建置時間倒退，通常只會顯示為整體 CI 變慢，而冇明顯信號指出係邊個 target 導致或何時發生。

建置洞察會記錄每次建置嘅持續時間同階段時間，令趨勢喺 dashboard 上清晰可見。佢係你 scheme 上嘅一行 post-action：

1. 喺 Xcode 中： **Product → Scheme → Edit Scheme…**
2. 展開 **Build → Post-actions**, 點擊 **+**, 選擇 **New Run Script Action**.
3. 喺 **Provide build settings from**, 選擇你嘅 app target。
4. 貼上符合你安裝 Tuist 方式嘅行：
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
   ```
   ```bash [Homebrew]
   tuist inspect build
   ```
   <!-- -->
   :::

   Xcode 嘅 scheme 腳本唔會繼承你 shell 嘅 `PATH`，所以 mise 嘅 shim 無法單獨被找到。上面嘅 Mise 行透過絕對路徑呼叫 mise，並要求佢從 `$SRCROOT` 載入設定，以便佢選擇你專案中固定嘅版本。
5. 建置一次。該建置會出現喺 dashboard 嘅 **建置** 幾秒內切換到標籤頁。

## 測試洞察

Xcode 嘅測試日誌每次只會列出單次執行嘅逐個測試結果，無法聚合你真正需要嘅跨執行數據：測試失敗嘅頻率、上星期慢咗幾多、會否只喺特定模擬器上失敗。一個測試喺十次 CI 執行中由穩定變成不穩定，喺日誌入面睇落同一個偶然失敗嘅單次執行冇分別。

測試洞察會記錄每個測試嘅結果同執行時間，並關聯跨執行嘅數據。慢測試、失敗同不穩定測試都會顯示喺 Dashboard 嘅 **測試** 標籤頁。

1. **Product → Scheme → Edit Scheme…**
2. **Test → Post-actions → +** → **New Run Script Action**.
3. **Provide build settings from** 你嘅 app target。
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
5. 執行一次測試動作。結果會顯示喺 Dashboard 嘅 **測試** 標籤頁。

## Bundle 洞察

IPA 嘅安裝同下載大小會隨住每個加入嘅資源同連結嘅符號而改變。Xcode 會喺 **Product → Show Archive**, 入面按需報告大小，而唔係作為一系列數據。一個加入咗大型資源嘅 PR，喺 merge queue 入面同其他 PR 冇分別。

Bundle 洞察會記錄每個已分析 build 嘅安裝同下載大小，並可以喺超出每個 branch 嘅閾值時令 PR check 失敗。將以下內容加入你嘅 CI，放喺 build 步驟之後：

```bash
tuist inspect bundle App.ipa
```

開啟 **Bundle 洞察** 喺 Dashboard 查看趨勢同設定閾值。

## Previews

TestFlight 喺每次分享時都會增加 build 同 review 嘅往返時間。直接發送簽名嘅 `.ipa` 需要喺 provisioning profile 入面包含接收者嘅 UDID。對於只想試下當前 branch 嘅設計師或 QA 嚟講，兩者都唔夠方便。

Previews 可以將 build 轉換為可分享嘅連結，只需一個指令即可喺模擬器或裝置上運行：

```bash
tuist xcodebuild build -scheme App -workspace App.xcworkspace -configuration Debug -sdk iphonesimulator
tuist share App
```

發送連結。接收者可以使用 `tuist run <url>` 或 Tuist macOS app 運行。

## 帶埋團隊一齊用

快取同洞察嘅效用會隨住連接項目嘅人數增加而複合增長。喺 Dashboard 嘅帳戶設定邀請隊友加入組織，並設定 <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>（Google、Okta、Microsoft），令 onboarding 只需點擊一下，而唔係每個人都要執行 `tuist auth login`.

## 下一步去邊

如果你覺得呢個流程唔夠用，最大嘅一步係使用 Tuist 生成嘅項目。呢個係一個實質嘅改變（用 Swift manifest 描述 target，而唔係 `.xcodeproj`），但佢可以解鎖 module cache 同選擇性測試。詳細嘅端到端教學可以參考 <.localized_link href="/guides/get-started/generated-xcode-project">Generated Xcode project</.localized_link> 指南。
