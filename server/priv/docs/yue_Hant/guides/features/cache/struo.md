---
{
  "title": "Struo 快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 遠端快取，喺開發者機器同 CI 之間共用 Struo action 結果。"
}
---
# Struo 快取 {#struo-cache}

<a id="once-cache"></a>

Struo 可以喺本機重用結果，但開發者嘅本機快取無法分享俾隊友或者全新嘅 CI worker。Tuist 提供共用遠端快取，等相同嘅工作只需要喺一部機器上執行一次。

## 設定 {#setup}

完成<.localized_link href="/guides/get-started/struo-project#connect-the-project">開始使用 Struo</.localized_link>，然後檢查你儲存庫根目錄下 `struo.star` 入面嘅快取綁定：

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

驗證身份 `struo auth login --provider tuist`。唔需要 Tuist 執行檔或額外嘅快取插件。同一個 provider 同時支援 [可快取 script](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) 同 [graph target](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

只有被 Struo 宣告為可快取嘅工作先可以被重用。請宣告該工作依賴嘅輸入、輸出同環境；設定遠端快取並唔會令任意指令變得可重現。

## 確認共用重用 {#verify-shared-reuse}

喺兩部機器上執行相同嘅可快取 script 或 graph target，並確保輸入同設定一致：

```bash
struo build MyApplication
```

第一部機器會填充共用快取。喺第二部本機快取尚未有該結果嘅機器上，快取命中並還原輸出即可確認遠端重用。僅喺第一部機器上重複執行指令只能證明本機快取命中，並唔代表結果係由 Tuist 提供。

## 檢查快取活動 {#inspect-cache-activity}

開啟 **Struo 快取** 喺你嘅 Tuist 專案中，檢查 action-cache 命中、傳輸、延遲同吞吐量。開啟執行嘅 **快取** 檢視畫面，以檢查所報告嘅 action 決策同 content-object 活動。

Action 結果同 content-object 解答唔同嘅問題：缺少 action 結果表示 Struo 必須執行該工作，而 content-object 請求則係傳輸輸入或輸出。唔好將 blob 下載視為已執行嘅 action 或 action-cache 命中。

如需了解該執行嘅 action graph 同結構化錯誤，請參閱 <.localized_link href="/guides/features/build-insights/struo">Struo 建構洞察</.localized_link>.

## 持續整合 {#continuous-integration}

使用 `TUIST_TOKEN` 或 Struo 嘅無頭 OIDC 登入，詳情請見 <.localized_link href="/guides/integrations/continuous-integration#struo">持續整合中嘅 Struo</.localized_link>。請避免將憑證放入 `struo.star`.

帳戶嘅 <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">快取上傳政策</.localized_link> 決定邊個可以發佈結果。唯讀開發者可以使用 CI 產生嘅條目，而唔需要成為快取寫入者。

請參閱 [Struo 嘅 Tuist 整合](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) 了解連線重試同疑難排解。重試並唔會令中斷嘅上傳變為可恢復。
