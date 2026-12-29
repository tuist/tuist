---
{
  "title": "除錯",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "了解如何透過日誌同網絡記錄嚟除錯 Tuist 嘅問題。"
}
---
# 除錯 {#debugging}

Tuist 提供多個工具，幫你喺指令未按預期運作時排查問題。

> [!WARNING]
> Session 數據可能包含敏感資訊，例如檔案路徑、專案名稱，以及請求/回應內容。雖然敏感標頭（如 Authorization）會被遮蔽，但同其他人分享 session 數據時仍請留意。


## Session 數據 {#session-data}

如果指令執行無達到預期結果，你可以透過檢查 session 資料嚟診斷問題。CLI 會將日誌轉發到 [OSLog](https://developer.apple.com/documentation/os/oslog) 同檔案系統。

每次執行時，佢會喺以下位置建立一個 session 目錄： `$XDG_STATE_HOME/tuist/sessions/{uuid}/` 其中 `$XDG_STATE_HOME` 嘅值為 `~/.local/state` （如果環境變數未設定）。你亦可以用 `$TUIST_XDG_STATE_HOME` 嚟設定 Tuist 專屬嘅狀態目錄，佢嘅優先級高於 `$XDG_STATE_HOME`.

每個 session 目錄包含：
- **`logs.txt`** - 嚟自 CLI session 嘅文字日誌
- **`network.har`** - [HTTP Archive (HAR)](https://w3c.github.io/web-performance/specs/HAR/Overview.html) 包含 session 期間所有網絡請求同回應嘅檔案

### 視覺化 HAR 檔案 {#visualizing-har-files}

HAR 檔案記錄咗 session 期間所有 HTTP 請求同回應，對排查伺服器通訊問題好有用。你可以用以下幾個工具開啟 HAR 檔案：

- **[Proxyman](https://proxyman.io/)**: 一款用於查看同分析 HTTP 流量嘅原生 macOS 應用程式。透過 File > Import 匯入 HAR 檔案。
- **瀏覽器開發者工具**: Chrome、Firefox 同 Safari 均支援喺 Network 分頁匯入 HAR 檔案。
- **[HAR Viewer](http://www.softwareishard.com/har/viewer/)**: 網頁版 HAR 檔案檢視器

> [!TIP]
> 喺以下文件了解更多關於 Tuist 嘅目錄組織同埋點樣設定自訂目錄： <.localized_link href="/cli/directories">目錄文件</.localized_link>.


> [!TIP]
> **原始 xcodebuild 輸出**
>
> 執行 `xcodebuild` 嘅指令會用 xcbeautify 格式化輸出。傳遞 `--verbose` 嚟查看未格式化嘅輸出。請參閱 <.localized_link href="/guides/integrations/continuous-integration#xcodebuild-output-formatting">xcodebuild 輸出格式化</.localized_link>.

預設情況下，CLI 會喺執行意外結束時輸出 session 路徑。如果冇，你可以喺上述路徑（即係最新嘅 session 目錄）搵到 session 數據。

超過 5 日嘅 session 目錄會自動清理。Tuist 預設亦會保留最多 50 個非活躍 session 目錄，同時保留目前運行中 Tuist 進程擁有嘅 session。喺使用同一個狀態目錄執行大量 Tuist 指令嘅 CI 環境中，你可以用以下方法提高非活躍 session 嘅上限： `TUIST_SESSION_MAX_SESSIONS`，例如 `TUIST_SESSION_MAX_SESSIONS=200`. 無效值、零同負值會被忽略，Tuist 會回退至預設值 50。

### 持續整合 {#diagnose-issues-using-logs-ci}

喺 CI 環境中，由於環境係即用即棄嘅，你可能需要設定 CI 流水線嚟匯出 Tuist 工作階段資料。
匯出產物係各項 CI 服務嘅常見功能，具體設定取決於你使用嘅服務。
例如，喺 GitHub Actions 中，你可以使用 `actions/upload-artifact` action 將 session 資料上傳為 artifact：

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

### Xcode 快取除錯 {#cache-daemon-debugging}

要除錯 Xcode 快取問題，請將 `TUIST_CAS_LOG` 設定為檔案路徑，無論係執行 `tuist setup cache` 定係建構時都一樣。Tuist 會將快取統計資料同錯誤附加到該檔案：

```bash
export TUIST_CAS_LOG=$HOME/.local/state/tuist/cas.log
tuist setup cache
xcodebuild build -scheme YourScheme
```

喺 CI 上，Tuist 會將呢個日誌寫入 `~/.local/state/tuist/cas.log` ，無需任何設定。

Xcode 快取會透過後量子密鑰交換 (X25519MLKEM768) 連接 Tuist 快取，令第一個 TLS 訊息大約為 1.5 KB。如果你網絡上嘅防火牆或代理伺服器丟棄咗該訊息導致快取無法連接，請將其關閉並執行 `tuist setup cache` 再試一次：

```bash
export TUIST_CAS_CLASSICAL_KEY_EXCHANGE=1
tuist setup cache
```

取消設定該變數並執行 `tuist setup cache` 以重新開啟。

## 調整網絡逾時同重試 {#tuning-network-timeouts}

Tuist 所有嘅 [超文本傳輸協定 (HTTP)](https://developer.mozilla.org/en-US/docs/Web/HTTP) 流量，包括伺服器呼叫、registry、previews 同快取 artifact 傳輸，都會經過共享嘅 `URLSession` ，並具有合理嘅預設值。喺緩慢或擠塞嘅網絡路徑上（例如，自託管設定透過企業代理伺服器存取物件儲存），單個請求可能會饑渴並喺完成前觸發資源逾時。特別係快取下載，觸發逾時會令 Tuist 退回到從原始碼建構模組，呢個成本遠高於等待稍長時間嚟獲取快取 binary。你可以透過環境變數調整底層設定，當未設定或設定為無效值時會套用預設值：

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

資源逾時係整個傳輸嘅實際時間上限，而唔係停滯保護，所以佢必須足夠大以應付你傳輸嘅最大 artifact。因此，整個檔案傳輸（例如 shard 下載嘅測試產品）預設為 10 分鐘而唔係 90 秒，並且停滯嘅傳輸喺 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST` 內無新數據後仍然會失敗。呢啲傳輸會讀取 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 僅用於提高佢哋嘅上限，絕不會將其降低到 10 分鐘以下，所以為令快取請求快速失敗而選擇嘅值，亦唔會取消 shard 下載其測試產品。提高 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 可令可恢復但緩慢嘅下載完成，而唔係逾時。對於快取下載，呢個意味著快取命中，而唔係退回到從原始碼建構，所以請刻意提高佢：保持緩慢快取下載存活嘅同一個值，亦會延遲退回到從原始碼建構。降低 `TUIST_HTTP_MAXIMUM_RETRY_COUNT` 可以防止較長嘅逾時喺多次嘗試中將最壞情況嘅等待時間成倍增加。重試延遲會喺每次失敗後翻倍，包含最多一個隨機抖動嘅基本延遲，並且永遠唔會超過 30 秒。

## 信任自訂 CA 憑證 {#trusting-a-custom-ca-certificate}

預設情況下，Tuist 會根據操作系統嘅根儲存區驗證 TLS 憑證。當你運行使用私人憑證機構嘅自託管 Tuist 或 Kura 伺服器時，Tuist 都需要信任該 CA。將根憑證安裝到系統鑰匙圈（並標記為信任 SSL）係標準做法，但喺無頭 CI 主機上通常唔切實際，因為呢啲主機無 GUI 工作階段或流動裝置管理 (MDM) 嚟設定信任位元。

喺呢啲情況下，你可以直接將 Tuist 指向 CA 憑證包。該包可以係 PEM（一個或多個連接嘅 `-----BEGIN CERTIFICATE-----` 區塊）或單個 DER 檔案。系統根儲存庫會同佢一起保持受信任，所以公共憑證會繼續正常驗證，並且憑證評估永遠唔會被繞過。

```bash
# Path to a PEM/DER CA bundle to trust on top of the system root store (default: unset)
export TUIST_CA_CERTIFICATE=/etc/ssl/certs/self-hosted-ca.pem
```

你亦可以喺你嘅 <.localized_link href="/references/tuist-toml">設定檔</.localized_link>:

```toml
[network]
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"
```

該 `TUIST_CA_CERTIFICATE` 環境變數優先於設定檔案，呢個令佢方便作為 CI secret 提供，而無需更改已提交嘅 manifest。
