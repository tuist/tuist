---
{
  "title": "Struo 遠端執行",
  "titleTemplate": ":title · 執行器 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 的 Linux 遠端執行 worker 上執行符合條件的 Struo 圖形指令動作。"
}
---
# Struo 遠端執行 {#struo-remote-execution}

<a id="once-remote-execution"></a>

共用快取可避免重複其他機器已完成的工作。遠端執行還能將符合條件的快取未命中任務從你的電腦轉移出去：Struo 會在 Tuist 的一次性 Linux worker 上排程圖形指令動作，並透過相同的專案快取擷取其輸出。

> [!NOTE]
> 遠端執行目前僅限邀請。 [聯絡我們](mailto:contact@tuist.dev) 以申請你的帳戶存取權限。

> [!IMPORTANT]
> **必要條件**
>
> - 已啟用遠端執行並具有可用執行容量的 Tuist 帳戶。
> - Struo 4.4.0 或更新版本。
> - 相容的伺服器需公開 worker 映像檔、快取端點、並行數以及絕對執行目錄。省略目錄的伺服器與目前的 Struo 用戶端不相容；Struo 會在上傳工作前停止。
> - 可在公開的 worker 映像檔內的 `linux/amd64` 環境中執行的指令與工具鏈。

這會執行圖形動作，而非整個 CI 作業。設定 Struo 並不會安裝 GitHub 或 GitLab 工作流程編排。

## 設定 {#setup}

完成 <.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link>。為快取與執行選取相同的 Tuist 提供者，並在 `struo.star` 中固定服務所公告的 worker 映像檔。:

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

使用可讀寫專案快取的憑證進行驗證，然後要求遠端執行：

```bash
struo build --remote MyTarget
```

將目標和映像檔標籤替換為你自己的。Struo 會在上傳工作前檢查公開的映像檔、執行目錄、快取目的地和帳戶容量。快取和執行必須指向同一個專案。

## 為 worker 準備動作 {#prepare-actions-for-workers}

- 宣告輸入和輸出。輸出必須保留在動作的工作目錄之下。
- 在 worker 映像檔內解析工具，而非在發起電腦上的絕對路徑。
- 使用可安全重複執行的動作：worker 故障或服務重新啟動可能會導致再次執行。
- 將逾時控制在服務的十分鐘動作限制內。不支援的需求（包括網路拒絕）會直接失敗，而不會在本地端靜默執行。

Struo 會遵循帳戶公開的動作並行數，並在服務佇列已滿時退讓。變更映像檔可區隔建置組態與快取結果，防止在不相容的 worker 映像檔之間重複使用。

## 檢視遠端執行 {#inspect-remote-execution}

專案側邊欄有一個 **遠端執行** 頁面。其 **分析** 卡片會顯示所選時期的執行次數與總執行時間，如 <.localized_link href="/guides/features/cache/bazel-cache#running-actions-and-usage">執行動作與使用量</.localized_link> 中所述。在 2.19.0 之後發布的 Struo 版本中，每個遠端動作都會命名其所屬的 Struo 執行，因此該頁面還會繪製佇列與執行時間圖表，並列出執行及其遠端動作、結果與時間，優先顯示正在執行的執行項目。執行項目會在其頁面中開啟 **建置執行**. 來自較舊用戶端的執行，以及從遠端快取回應的動作，不會計入其中。目前正在執行和排隊的遠端動作可透過 `get_remote_execution_activity` MCP 工具及其 REST 端點取得。兩者皆來自執行服務，而非 worker 通道。

請參閱 [Struo 的遠端執行指南](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-runners#run-actions-on-tuist-workers) 以了解佇列、驗證重新整理和快取端點覆寫。請遵循 <.localized_link href="/guides/features/build-insights/struo">Struo 建置洞察</.localized_link> 來檢視產生的執行。
