---
{
  "title": "Struo 遠端執行",
  "titleTemplate": ":title · 執行器 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 嘅 Linux 遠端執行 worker 上執行符合條件嘅 Struo graph 指令動作。"
}
---
# Struo 遠端執行 {#struo-remote-execution}

<a id="once-remote-execution"></a>

共享快取可以避免重複其他機器已完成嘅工作。遠端執行仲可以將符合條件嘅快取未命中轉移到你部電腦之外：Struo 會將 graph 指令動作排程到 Tuist 嘅一次性 Linux worker 上，並透過同一個專案快取取得佢哋嘅輸出。

> [!NOTE]
> 遠端執行目前只限邀請使用。 [聯絡我哋](mailto:contact@tuist.dev) 以申請你帳戶嘅使用權限。

> [!IMPORTANT]
> **要求**
>
> - 已啟用遠端執行並有可用執行容量嘅 Tuist 帳戶。
> - Struo 4.4.0 或以上版本。
> - 相容嘅伺服器需公開 worker image、快取端點、並行數同絕對執行目錄。省略目錄嘅伺服器與目前嘅 Struo 客戶端不相容；Struo 會喺上傳工作前停止。
> - 可以喺公開嘅 worker image 入面嘅 `linux/amd64` 環境運行嘅指令同工具鏈。

呢個係執行 graph 動作，而唔係成個 CI 作業。設定 Struo 並唔會安裝 GitHub 或 GitLab 嘅工作流程編排。

## 設定 {#setup}

完成<.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link>。為快取同執行選擇同一個 Tuist provider，並喺 `struo.star` 中鎖定服務所提供嘅 worker image。:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    execution_image = "sha-REPLACE_WITH_THE_IMAGE_TAG",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    execution = {"provider": "tuist"},
)
```

使用可以讀寫專案快取嘅憑證進行驗證，然後請求遠端執行：

```bash
struo build --remote MyTarget
```

將 target 同 image tag 替換為你嘅設定。Struo 會喺上傳工作前檢查公開嘅 image、執行目錄、快取目的地同帳戶容量。快取同執行必須指向同一個專案。

## 為 worker 準備動作 {#prepare-actions-for-workers}

- 宣告輸入同輸出。輸出必須保留喺動作嘅工作目錄之下。
- 喺 worker image 內部解析工具，而唔係喺發起電腦嘅絕對路徑。
- 使用可以安全重複嘅動作：worker 故障或服務重新啟動可能會導致另一次執行。
- 將超時時間保持在服務嘅十分鐘動作限制內。唔支援嘅要求（包括網絡拒絕）會直接失敗，而唔係靜默喺本機運行。

Struo 會遵守帳戶公開嘅動作並行數，並喺服務佇列滿載時退讓。更改 image 會分隔組建設定同快取結果，防止喺不相容嘅 worker image 之間重用。

## 檢查遠端執行 {#inspect-remote-execution}

專案側邊欄有一個 **遠端執行** 頁面。佢嘅 **分析** 卡片會顯示所選時段嘅執行次數同總執行時間，詳情見 <.localized_link href="/guides/features/cache/bazel-cache#running-actions-and-usage">執行動作與使用量</.localized_link>。喺 2.19.0 之後嘅 Struo 版本中，每個遠端動作都會命名其所屬嘅 Struo 執行，因此該頁面仲會繪製佇列同執行時間嘅圖表，並列出執行及其遠端動作、結果同時間，優先顯示執行中嘅項目。點擊執行會喺 **組建執行**. 來自較舊客戶端嘅執行，以及從遠端快取回應嘅動作，唔會計入其中。目前運行同排入佇列嘅遠端動作可以透過 `get_remote_execution_activity` MCP 工具及其 REST 端點取得。兩者都來自執行服務，而唔係來自 worker 通道。

請參閱 [Struo 嘅遠端執行指南](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-runners#run-actions-on-tuist-workers) 以了解佇列、驗證刷新同快取端點覆寫。並透過 <.localized_link href="/guides/features/build-insights/struo">Struo 組建洞察</.localized_link> 檢查產生嘅執行。
