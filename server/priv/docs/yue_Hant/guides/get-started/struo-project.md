---
{
  "title": "Struo 專案",
  "titleTemplate": ":title · 開始使用 · 指南 · Tuist",
  "description": "將 Struo 連接至 Tuist，實現共享快取、即時建置與測試洞察、測試分片，以及應用程式預覽。"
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

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 執行可快取嘅腳本同建置圖。將佢連接至 Tuist，就可以跨機器共享快取工作、實時追蹤執行進度，並發佈應用程式俾團隊試用。保留現有嘅專案原始碼同建置定義；整合設定位於儲存庫根目錄嘅 `struo.star` 入面。

## 前置需求

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 或更新版本，並擁有工作區或可快取的腳本。請遵循 [安裝指南](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started)，或使用 mise 固定版本：

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- 一個 Tuist 帳號。Struo 整合不需要 Tuist CLI。

## 從 struo.toml 升級 {#upgrading-from-struo-toml}

Struo 4.4.0 已將 `struo.toml` 取代為儲存庫根目錄下嘅單一 `struo.star`。佢會忽略 `struo.toml` 檔案而唔會發出警告，因此仲保留呢啲檔案嘅專案喺更新時會失去同 Tuist 嘅連接。更新前，請將每個 `struo.toml` 嘅設定同目標移至根目錄嘅 `struo.star`。請參閱 [整個儲存庫使用一個 struo.star](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 了解如何喺子資料夾中宣告目標。

## 從 Once 升級 {#upgrading-from-once}

Struo 係 Once 嘅新名稱。將你 `once.toml` 檔案嘅設定同目標移至儲存庫根目錄嘅單一 `struo.star`，將 mise pins 由 `github:tuist/once` 更新為 `github:tuist/struo`，並將 `once` 指令替換為 `struo`。將腳本標頭由 `# once` 更新為 `# struo`，shebang 更新為 `#!/usr/bin/env -S struo exec -- bash`。將 `ONCE_*` 環境變數重新命名為 `STRUO_*`，例如 `STRUO_CACHE_PROVIDER`；Tuist 憑證仍然使用 `TUIST_TOKEN`.

將忽略檔案中的 `.once/` 條目改為 `.struo/`。輸出現在位於 `.struo/out/` 下，共享的本機內容快取使用 `$XDG_CACHE_HOME/struo/cas`（預設為 `~/.cache/struo/cas`）。快取鍵與本機儲存空間使用新名稱，因此升級後預期會是本機快取未命中，而不是移動舊的快取條目。請使用 `struo auth login --provider tuist` 重新登入.

重新命名不會改變 Tuist 的相容性端點：即時報告仍使用 `once.events.v1`，現有的 `/api/.../once` 路由仍受支援。請參閱 [上游重新命名指南](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## 連接專案 {#connect-the-project}

若使用代理驅動設定，請遵循 <.localized_link href="/guides/get-started#account-and-project">MCP 帳號與專案建立</.localized_link>，並設定 `build_system: "once"`（Struo 的相容性值），然後使用下方的手動提供者綁定。提供已授權的 `TUIST_TOKEN` 或 Struo 支援的無頭 OIDC 驗證。MCP 驗證不會登入 Struo；當建置憑證已可用時，不需要瀏覽器或 Tuist CLI。

若改用互動式設定，請從儲存庫根目錄執行：

```bash
struo connect --provider tuist --create
```

Struo 會喺需要時幫你登入，喺你嘅個人帳號下建立 Tuist 專案，並將 provider 綁定寫入 `struo.star`。請參閱 [連接專案](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) 以選擇其他帳號或現有專案。

對於現有的 Tuist 專案，請自行設定提供者與快取綁定：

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

將 `acme` 和 `app` 替換為你的帳號與專案代號。提供已授權的建置憑證後，即可直接執行指令；否則請進行互動式驗證：

```bash
struo auth login --provider tuist
```

提交 `struo.star`，讓團隊成員同 CI 共享目標設定，而唔係共享你嘅憑證。每位開發者都需要喺自己嘅機器上登入。

## 共享快取

本機快取只對填入它的機器有幫助。設定 Tuist 後，Struo 可以還原其他開發人員或 CI 產生的相符結果，而不是再次執行相同的工作。

如常執行可快取的腳本或圖譜目標：

```bash
struo build MyApplication
```

開啟 **Struo 快取** 在儀表板中檢查遠端快取活動。請參閱 <.localized_link href="/guides/features/cache/struo">Struo 快取</.localized_link> 以了解設定及跨機器重用檢查。

## 建置洞察

Struo 會在執行開始時列印儀表板連結。開啟它即可在執行期間追蹤圖譜、動作狀態與快取決策。使用 **建置** 以比較本機與 CI 效能並調查失敗的動作。保留 CI 日誌以獲取完整的處理程序輸出；目前不支援原始動作日誌擷取。

請參閱 <.localized_link href="/guides/features/build-insights/struo">Struo 建置洞察</.localized_link>，了解記錄的內容以及如何從程式碼代理或 Grafana 存取。

## 測試洞察與分片

執行你的 Struo 測試目標：

```bash
struo test
```

開啟 **測試** 檢查所報告嘅測試套件、案例、執行時間同失敗情況。結果取決於測試目標嘅報告能力；執行測試程序嘅動作唔會自動變成逐個案例嘅測試報告。

當測試套件規模大到一部機器應付唔到時，請建立託管分片計劃，並將批次分發到 CI 工作器。請參閱 <.localized_link href="/guides/features/test-insights/struo">Struo 測試洞察</.localized_link> 同 <.localized_link href="/guides/features/test-sharding/struo">Struo 測試分片</.localized_link>.

## 預覽同套件大小

將 artifact 綁定加入同一個 provider，以發佈支援嘅 Android、Apple 模擬器同 macOS 應用程式。Struo 只接受一個 `use_infrastructure` 呼叫，因此請將 `artifacts` 加入你現有嘅呼叫中：

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

返回嘅連結會開啟你項目嘅預覽；處理可能需要少少時間。請參閱 <.localized_link href="/guides/features/previews/struo">Struo 預覽</.localized_link> 了解簽名要求以及建構後嘅選用發佈。

要追蹤套件大小，請單獨使用 Tuist CLI 針對已建構嘅 `.app`, `.ipa`, `.xcarchive`, 、`.apk` 或 `.aab`。請遵循 <.localized_link href="/guides/features/bundle-insights">Apple 或 Android 套件洞察指南</.localized_link>；發佈 Struo artifact 唔會自動上傳套件大小報告。

## 持續整合

喺 `TUIST_TOKEN` 中使用獲授權執行項目操作嘅帳戶 token，或者透過支援嘅 CI provider 嘅 OpenID Connect 身份進行驗證：

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

喺 GitHub Actions 上，授予 job `id-token: write` 同 `contents: read` 權限。請參閱 <.localized_link href="/guides/integrations/continuous-integration#struo">Struo 持續整合</.localized_link> 了解示例。個人開發者登入唔係 CI 憑證。

## 遠端執行

啟用遠端執行嘅帳戶亦可以喺 Tuist 嘅 Linux 工作器上執行符合資格嘅 graph command 操作。呢個與分享快取結果及執行整個 CI 工作流係獨立嘅。請參閱 <.localized_link href="/guides/features/runners/struo">Struo 遠端執行</.localized_link> 了解工作器要求同設定。
