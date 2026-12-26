---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · 參考手冊 · Tuist",
  "description": "tuist.toml 設定檔案格式的參考手冊。"
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` 是不依賴建置系統的設定檔，也是 `Tuist.swift` 的演進版本。與 `Tuist.swift` 不同，它不需要 Swift，因此可用於任何平台與建置系統。它非常適合無法使用 Swift 的環境，例如基於 Linux 的 CI runner，或是只需設定伺服器相關選項而無需完整 `Tuist.swift` manifest 的情境。

Tuist 會從目前的工作目錄向上遍歷目錄結構來尋找 `tuist.toml`，並在找到第一個相符檔案時停止。這代表你可以將它放在專案根目錄，並從任何子目錄執行 Tuist 指令。

## 支援的鍵 {#supported-keys}

| 鍵 | 類型 | 必填 | 預設值 | 說明 |
| --- | --- | --- | --- | --- |
| `project` | `String` | 是 | — | 專案的完整 handle (例如 `"tuist/tuist"`). |
| `url` | `String` | 否 | `https://tuist.dev` | Tuist 伺服器的 URL。 |

### 網路 {#network}

`[network]` 區塊用於設定 Tuist 如何建立出站 HTTP 連線。

| 鍵 | 類型 | 必填 | 預設值 | 說明 |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | 否 | `true` | 當為 `true` 時，Tuist 會使用 `HTTPS_PROXY` 定義的 proxy/存在時使用 `HTTP_PROXY`。請參閱 <.localized_link href="/guides/integrations/http-proxy">HTTP proxy 指南</.localized_link>. |
| `ca_certificate` | `String` | 否 | — | 在系統根憑證儲存庫之上信任的 PEM 或 DER CA 憑證 bundle 路徑，例如使用私人 CA 的自架伺服器。`TUIST_CA_CERTIFICATE` 環境變數具有優先權。請參閱<.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">信任自訂 CA 憑證</.localized_link>. |

### 沙箱 {#sandbox}

`[sandbox.macos]` 區塊用於準備 agents 為儲存庫建立的<.localized_link href="/guides/features/sandboxes#ready-macs">就緒 Mac</.localized_link>。Tuist 會從 GitHub 或 GitLab 上儲存庫預設分支根目錄的 `tuist.toml` 讀取此設定，因此在合併後即可生效。

| 鍵 | 類型 | 必填 | 預設值 | 說明 |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | 否 | — | 相對於儲存庫根目錄的執行檔，builder Mac 會在預設分支的 clone 中執行此檔案，以儲存儲存庫中 Mac 所啟動的快照。 |
| `boot` | `String` | 否 | — | 相對於儲存庫根目錄的執行檔，儲存庫中的每台 Mac 都會以其使用者身分在冷啟動後的第一個指令前執行它。 |
| `xcode` | `String` | 否 | — | 精確的<.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>版本，例如 `"27.2"`，當儲存庫的 Mac 和 prebuilds 未指定時會使用此版本。若未指定，則會使用預設的 Xcode。 |
| `os` | `String` | 否 | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOS 版本</.localized_link>，例如 `"macos-26"`，為儲存庫的 Mac 與預建置未指定時所執行的版本。若未指定，則執行 Xcode 映像檔所在的 macOS 版本。 |

當為儲存庫建立 Mac 或預建置時，若 Tuist 不提供該 `xcode` 與 `os` 組合，將會被<.localized_link href="/guides/features/sandboxes#repository-toolchain">拒絕</.localized_link>。Tuist 執行新預建置的頻率不在此處設定：由於每次預建置皆會計費，因此帳戶會在<.localized_link href="/guides/features/sandboxes#prebuild-schedule">專案設定中選擇排程</.localized_link>。.

## 範例 {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## 組態優先順序 {#configuration-precedence}

當同一設定在多處定義時，Tuist 會依照下列優先順序（由高到低）進行解析：

1. **CLI 旗標**
2. **環境變數**
3. **Tuist.swift**
4. **tuist.toml**
5. **預設值**

