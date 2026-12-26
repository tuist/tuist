---
{
  "title": "Struo 快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 的遠端快取，在開發者機器和 CI 之間共用 Struo 動作結果。"
}
---
# Struo 快取 {#struo-cache}

<a id="once-cache"></a>

Struo 可以在本機重複使用結果，但開發者的本機快取無法與團隊成員或全新的 CI 工作節點共用。Tuist 提供共用的遠端快取，讓相同的工作只需在一台機器上執行一次。

## 設定 {#setup}

完成<.localized_link href="/guides/get-started/struo-project#connect-the-project">開始使用 Struo</.localized_link>，然後檢查專案根目錄 `struo.star` 中的快取綁定：

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

透過 `struo auth login --provider tuist`。不需要 Tuist 執行檔或額外的快取外掛程式。相同的提供者支援 [可快取的指令碼](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) 和 [圖形目標](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

只有 Struo 宣告為可快取的工作才能被重複使用。請宣告該工作所相依的輸入、輸出和環境；設定遠端快取並不會讓任意指令變得可重現。

## 驗證共用重用 {#verify-shared-reuse}

在兩台具有相符輸入和設定的機器上，執行相同的可快取指令碼或圖形目標：

```bash
struo build MyApplication
```

第一台機器會填入共用快取。在第二台本機快取尚未見過該結果的機器上，快取命中和還原的輸出可確認遠端重用。僅在第一台機器上重複執行該指令，只能證明本機命中，並不能證明是 Tuist 提供了該結果。

## 檢查快取活動 {#inspect-cache-activity}

開啟 **Struo 快取** 頁面，以檢查你的 Tuist 專案中的動作快取命中、傳輸、延遲和吞吐量。開啟執行的 **快取** 檢視，以檢查其回報的動作決策和內容物件活動。

動作結果和內容物件回答不同的問題：缺少動作結果表示 Struo 必須執行該工作，而內容物件請求則會傳輸輸入或輸出。請勿將 blob 下載視為已執行的動作或動作快取命中。

如需執行的動作圖形和結構化錯誤，請參閱 <.localized_link href="/guides/features/build-insights/struo">Struo 建置洞察</.localized_link>.

## 持續整合 {#continuous-integration}

使用 `TUIST_TOKEN` 或 Struo 的無頭 OIDC 登入，如 <.localized_link href="/guides/integrations/continuous-integration#struo">持續整合中的 Struo</.localized_link>中所述。請確保憑證不會外洩至 `struo.star`.

帳號的 <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">快取上傳政策</.localized_link> 決定誰可以發布結果。唯讀開發者可以取用 CI 產生的項目，而無需成為快取寫入者。

請參閱 [Struo 的 Tuist 整合](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) 以了解連線重試和疑難排解。重試無法讓中斷的上傳恢復執行。
