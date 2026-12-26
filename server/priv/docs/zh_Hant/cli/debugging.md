---
{
  "title": "除錯",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "學習如何透過日誌與網路錄製來排查 Tuist 的問題。"
}
---
# 偵錯 {#debugging}

Tuist 提供多種工具，協助你在指令未按預期運作時診斷問題。

> [!WARNING]
> 工作階段資料可能包含檔案路徑、專案名稱以及請求/回應主體等敏感資訊。雖然敏感標頭（如 Authorization）已被遮蔽，但在與他人分享工作階段資料時仍請留意。


## 工作階段資料 {#session-data}

如果指令執行未產生預期結果，你可以透過檢查 session 資料來診斷問題。CLI 會將日誌轉發至 [OSLog](https://developer.apple.com/documentation/os/oslog) 以及檔案系統。

每次執行時，它會在 `$XDG_STATE_HOME/tuist/sessions/{uuid}/` ，其中 `$XDG_STATE_HOME` 的值為 `~/.local/state` ，若未設定環境變數。你也可以使用 `$TUIST_XDG_STATE_HOME` 來設定 Tuist 專屬的狀態目錄，其優先級高於 `$XDG_STATE_HOME`.

每個工作階段目錄包含：
- **`logs.txt`** - 來自 CLI session 的文字日誌
- **`network.har`** - [HTTP Archive (HAR)](https://w3c.github.io/web-performance/specs/HAR/Overview.html) 包含 session 期間所有網路請求與回應的檔案

### 視覺化 HAR 檔案 {#visualizing-har-files}

HAR 檔案會記錄工作階段期間所有的 HTTP 請求與回應，這對於偵錯伺服器通訊問題非常有用。你可以使用多種工具開啟 HAR 檔案：

- **[Proxyman](https://proxyman.io/)**: 一款用於檢視和分析 HTTP 流量的原生 macOS 應用程式。請透過「檔案 > 匯入」匯入 HAR 檔案。
- **瀏覽器開發者工具**: Chrome、Firefox 和 Safari 皆支援在其「網路」分頁中匯入 HAR 檔案。
- **[HAR Viewer](http://www.softwareishard.com/har/viewer/)**: 網頁版 HAR 檔案檢視器。

> [!TIP]
> 如需進一步了解 Tuist 的目錄結構與自訂目錄設定方式，請參閱 <.localized_link href="/cli/directories">目錄文件</.localized_link>.


> [!TIP]
> **原始 xcodebuild 輸出**
>
> 執行 `xcodebuild` 的指令會使用 xcbeautify 格式化輸出。傳入 `--verbose` 以查看未格式化的輸出。請參閱 <.localized_link href="/guides/integrations/continuous-integration#xcodebuild-output-formatting">xcodebuild 輸出格式化</.localized_link>.

預設情況下，當執行意外結束時，CLI 會輸出工作階段路徑。如果沒有，你可以在上述路徑（即最新的工作階段目錄）中找到工作階段資料。

超過 5 天的 session 目錄會自動清理。Tuist 預設最多保留 50 個非活躍的 session 目錄，同時保留目前執行中 Tuist 程序所擁有的 session。在使用相同狀態目錄執行多個 Tuist 指令的 CI 環境中，你可以透過 `TUIST_SESSION_MAX_SESSIONS`，例如 `TUIST_SESSION_MAX_SESSIONS=200`. 無效值、零和負值會被忽略，Tuist 會回退到預設值 50。

### 持續整合 {#diagnose-issues-using-logs-ci}

在 CI 這種可拋棄的環境中，你可能需要設定 CI 管線來匯出 Tuist 工作階段資料。
匯出成品是各項 CI 服務的常見功能，具體設定取決於你使用的服務。
例如，在 GitHub Actions 中，你可以使用 `actions/upload-artifact` 動作將 session 資料上傳為 artifact：

```yaml
name: Node CI

on: [push]

env:
  TUIST_XDG_STATE_HOME: /tmp

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4
      # ... other steps
      - run: tuist generate
      # ... do something with the project
      - name: Export Tuist session data
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-sessions
          path: /tmp/tuist/sessions/
```

### Xcode 快取偵錯 {#cache-daemon-debugging}

若要除錯 Xcode 快取問題，請將 `TUIST_CAS_LOG` 設定為檔案路徑，無論是在執行 `tuist setup cache` 還是在建置時。Tuist 會將快取統計資訊與錯誤附加至該檔案：

```bash
export TUIST_CAS_LOG=$HOME/.local/state/tuist/cas.log
tuist setup cache
xcodebuild build -scheme YourScheme
```

在 CI 中，Tuist 會將此日誌寫入 `~/.local/state/tuist/cas.log` 無需任何設定。

Xcode 快取使用後量子金鑰交換 (X25519MLKEM768) 連線至 Tuist 快取，這會使首個 TLS 訊息大小約為 1.5 KB。若網路上的防火牆或代理伺服器攔截該訊息導致快取無法連線，請將其關閉並執行 `tuist setup cache` 再次：

```bash
export TUIST_CAS_CLASSICAL_KEY_EXCHANGE=1
tuist setup cache
```

取消設定變數並執行 `tuist setup cache` 再次以重新啟用它。

## 調整網路逾時與重試 {#tuning-network-timeouts}

Tuist 的所有 [超文字傳輸協定 (HTTP)](https://developer.mozilla.org/en-US/docs/Web/HTTP) 流量，包括伺服器呼叫、Registry、Previews 和快取 artifact 傳輸，皆透過共用的 `URLSession` 並具備合理的預設值。在緩慢或擁塞的網路路徑上（例如自架環境透過企業代理伺服器存取物件儲存），單一請求可能會因資源匱乏而在完成前觸發資源逾時。特別是針對快取下載，觸發逾時會使 Tuist 退回至從原始碼建置模組，其成本遠高於多等待片刻以取得快取的二進位檔。你可以透過環境變數調整底層設定，若未設定或設定為無效值則會套用預設值：

```bash
# Maximum time (in seconds) a single resource transfer can take before it's cancelled
# (default: 90, or 600 for whole-file transfers such as test-product shard artifacts)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE=600

# Maximum time (in seconds) to wait for new data on an existing request (default: 120)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST=300

# Maximum number of simultaneous connections per host (default: 20)
export TUIST_HTTP_MAXIMUM_CONNECTIONS_PER_HOST=40

# Maximum retries after the initial attempt (default: 3, maximum: 10)
export TUIST_HTTP_MAXIMUM_RETRY_COUNT=1

# Initial exponential backoff delay in milliseconds (default: 100, maximum: 30000)
export TUIST_HTTP_RETRY_BASE_DELAY_IN_MILLISECONDS=250
```

資源逾時是整個傳輸的實際時間上限，而非停滯保護機制，因此其設定值必須足以容納你傳輸的最大 artifact。整檔傳輸（例如 shard 下載的測試產品）預設為 10 分鐘而非 90 秒，且停滯的傳輸在 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST` 沒有新資料後仍會失敗。這些傳輸會讀取 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 僅用於提高其上限，絕不將其降低至 10 分鐘以下，因此為使快取請求快速失敗而選擇的值，不會同時取消 shard 下載其測試產品。提高 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 可讓可恢復但緩慢的下載順利完成，而非直接逾時。針對快取下載，這代表能獲得快取命中，而非退回至從原始碼建置，因此請謹慎調高此值：讓緩慢的快取下載維持連線的相同值，也會延遲退回至原始碼建置的時間。降低 `TUIST_HTTP_MAXIMUM_RETRY_COUNT` 可避免較長的逾時在多次嘗試中將最壞情況的等待時間倍增。重試延遲時間會在每次失敗後加倍，包含最多一個基礎延遲的隨機抖動，且永遠不超過 30 秒。

## 信任自訂 CA 憑證 {#trusting-a-custom-ca-certificate}

預設情況下，Tuist 會根據作業系統的根憑證存放區驗證 TLS 憑證。當你執行使用私人憑證授權單位的自建 Tuist 或 Kura 伺服器時，Tuist 也需要信任該 CA。將根憑證安裝到系統鑰匙圈（並標記為 SSL 信任）是標準做法，但在沒有 GUI 工作階段或行動裝置管理 (MDM) 來設定信任位元的無介面 CI 主機上，這通常不切實際。

在這些情況下，你可以直接讓 Tuist 指向 CA 憑證套件。該套件可以是 PEM（一個或多個串聯的 `-----BEGIN CERTIFICATE-----` 區塊）或單一 DER 檔案。系統根憑證儲存庫會與其一同保持受信任狀態，因此公開憑證仍能正常驗證，且憑證評估程序絕不會被繞過。

```bash
# Path to a PEM/DER CA bundle to trust on top of the system root store (default: unset)
export TUIST_CA_CERTIFICATE=/etc/ssl/certs/self-hosted-ca.pem
```

你也可以在你的 <.localized_link href="/references/tuist-toml">設定檔</.localized_link>:

```toml
[network]
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"
```

該 `TUIST_CA_CERTIFICATE` 環境變數的優先級高於設定檔，這讓你方便地將其作為 CI 秘密提供，而無需變更已提交的 manifest。
