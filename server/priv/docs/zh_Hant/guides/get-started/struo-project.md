---
{
  "title": "Struo 專案",
  "titleTemplate": ":title · 快速入門 · 指南 · Tuist",
  "description": "將 Struo 連線至 Tuist，以共用快取、即時檢視建置與測試洞察、測試分片以及應用程式預覽。"
}
---
# Struo 專案 {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 執行可快取的腳本與建置圖。將其連線至 Tuist，即可跨機器共用快取工作、即時追蹤執行狀況，並發布應用程式供團隊試用。保留現有的專案原始碼與建置定義；整合設定位於儲存庫根目錄的 `struo.star` 中。

## 前置需求

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 或更新版本，並具備工作區或可快取的腳本。請參閱 [安裝指南](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started)，或使用 mise 固定版本：

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- Tuist 帳號。Struo 整合不需要 Tuist CLI。

## 從 struo.toml 升級 {#upgrading-from-struo-toml}

Struo 4.4.0 已將 `struo.toml` 替換為儲存庫根目錄下的單一 `struo.star`。它會直接忽略 `struo.toml` 檔案且不會發出警告，因此若專案仍包含這些檔案，在更新後將會失去與 Tuist 的連線。在更新前，請將每個 `struo.toml` 中的設定與目標移至根目錄的 `struo.star`。請參閱 [整個儲存庫使用一個 struo.star](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 以了解如何在子資料夾中宣告目標。

## 從 Once 升級 {#upgrading-from-once}

Struo 是 Once 的新名稱。請將 `once.toml` 檔案中的設定與目標移至儲存庫根目錄的單一 `struo.star`，將 mise pins 從 `github:tuist/once` 更新為 `github:tuist/struo`，並將 `once` 指令替換為 `struo`。將腳本標頭從 `# once` 更新為 `# struo`，並將 shebang 更新為 `#!/usr/bin/env -S struo exec -- bash`。將 `ONCE_*` 環境變數重新命名為 `STRUO_*`，例如 `STRUO_CACHE_PROVIDER`；Tuist 憑證仍使用 `TUIST_TOKEN`.

將忽略檔案中的 `.once/` 項目變更為 `.struo/`。輸出內容現在位於 `.struo/out/` 下，共用的本機內容快取使用 `$XDG_CACHE_HOME/struo/cas`（預設為 `~/.cache/struo/cas`）。快取鍵與本機儲存空間使用新名稱，因此升級後本機快取將為冷啟動狀態，而不會移動舊的快取項目。請使用 `struo auth login --provider tuist` 重新登入.

重新命名不會變更 Tuist 的相容性端點：即時回報仍使用 `once.events.v1`，且現有的 `/api/.../once` 路由仍受支援。請參閱 [上游重新命名指南](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## 連線專案 {#connect-the-project}

若採用代理驅動設定，請遵循 <.localized_link href="/guides/get-started#account-and-project">MCP 帳號與專案建立</.localized_link>，並使用 `build_system: "once"`（Struo 的相容性值），然後使用下方的手動提供者繫結。提供已授權的 `TUIST_TOKEN` 或 Struo 支援的無頭 OIDC 驗證。MCP 驗證不會登入 Struo；當建置憑證已就緒時，不需要瀏覽器或 Tuist CLI。

若改用互動式設定，請在儲存庫根目錄執行：

```bash
struo connect --provider tuist --create
```

Struo 會在需要時自動為你登入，在你的個人帳戶下建立 Tuist 專案，並將提供者繫結寫入 `struo.star`。請參閱 [連線專案](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 以選擇其他帳號或現有專案。

若是現有的 Tuist 專案，請自行設定提供者與快取繫結：

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

將 `acme` 和 `app` 替換為你的帳號與專案代稱。提供已授權的建置憑證後，即可直接執行指令；否則請進行互動式驗證：

```bash
struo auth login --provider tuist
```

請提交 `struo.star`，讓團隊成員和 CI 共用目的地，而非你的憑證。每位開發人員都在自己的機器上登入。

## 共用快取

本機快取僅對填入它的機器有幫助。設定 Tuist 後，Struo 可以還原其他開發人員或 CI 產生的相符結果，而不需要重新執行相同的工作。

照常執行可快取的腳本或圖表目標：

```bash
struo build MyApplication
```

開啟 **Struo 快取** 在儀表板中檢查遠端快取活動。請參閱 <.localized_link href="/guides/features/cache/struo">Struo 快取</.localized_link> 了解設定與跨機器重用檢查。

## 建置洞察

Struo 會在執行開始時列印儀表板連結。開啟它即可在執行期間追蹤圖表、動作狀態與快取決策。使用 **建置** 以比較本機與 CI 效能並調查失敗的動作。保留 CI 日誌以取得完整的處理程序輸出；目前不支援原始動作日誌擷取。

請參閱 <.localized_link href="/guides/features/build-insights/struo">Struo 建置洞察</.localized_link>，了解記錄內容以及如何從程式碼代理或 Grafana 存取。

## 測試洞察與分片

執行你的 Struo 測試目標：

```bash
struo test
```

開啟 **測試** 檢查回報的測試套件、測試案例、執行時間與失敗項目。結果取決於測試目標的回報能力；執行測試處理程序的動作不會自動產生逐案例的測試報告。

當測試套件規模超出單台機器的負荷時，請建立託管分片計畫，並將批次分散至 CI 工作節點。請參閱 <.localized_link href="/guides/features/test-insights/struo">Struo 測試洞察</.localized_link> 與 <.localized_link href="/guides/features/test-sharding/struo">Struo 測試分片</.localized_link>.

## 預覽與 Bundle 大小

將產物繫結新增至相同的提供者，以發布支援的 Android、Apple 模擬器和 macOS 應用程式。Struo 只接受一次 `use_infrastructure` 呼叫，因此請將 `artifacts` 新增至現有的呼叫中：

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

回傳的連結會開啟專案的預覽；處理可能需要一點時間。請參閱 <.localized_link href="/guides/features/previews/struo">Struo 預覽</.localized_link> 以了解簽章需求及建置後的可選發布功能。

若要追蹤 Bundle 大小，請針對已建置的 `.app` 單獨使用 Tuist CLI, `.ipa`, `.xcarchive`, `.apk` 或 `.aab`。請遵循 <.localized_link href="/guides/features/bundle-insights">Apple 或 Android Bundle 洞察指南</.localized_link>；發布 Struo 產出物不會自動上傳 Bundle 大小報告。

## 持續整合

在 `TUIST_TOKEN` 中使用已獲授權執行專案操作的帳戶權杖，或透過支援的 CI 提供者的 OpenID Connect 身分進行驗證：

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

在 GitHub Actions 上，請授予作業 `id-token: write` 與 `contents: read` 權限。請參閱 <.localized_link href="/guides/integrations/continuous-integration#struo">持續整合上的 Struo</.localized_link> 以了解範例。個人開發者登入憑證並非 CI 憑證。

## 遠端執行

啟用遠端執行的帳戶也可以在 Tuist 的 Linux 工作節點上執行符合條件的圖形指令動作。這與分享快取結果及執行整個 CI 工作流程是分開的。請參閱 <.localized_link href="/guides/features/runners/struo">Struo 遠端執行</.localized_link> 以了解工作節點需求與設定。
