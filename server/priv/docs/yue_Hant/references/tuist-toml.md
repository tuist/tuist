---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · 參考資料 · Tuist",
  "description": "tuist.toml 設定檔格式嘅參考資料。"
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` 係一個獨立於建構系統嘅設定檔，亦係 `Tuist.swift` 嘅進化版。同 `Tuist.swift` 唔同，佢唔需要 Swift，因此可以喺任何平台同建構系統使用。對於 Swift 唔可用嘅環境，例如基於 Linux 嘅 CI runner，或者只需要設定伺服器相關選項而唔需要完整 `Tuist.swift` manifest 嘅情況，佢係理想之選。

Tuist 會由目前工作目錄向上遍歷目錄結構嚟搵 `tuist.toml`，並喺搵到第一個符合嘅檔案時停止。即係話，你可以將佢放喺專案根目錄，然後喺任何子目錄入面執行 Tuist 指令。

## 支援嘅設定鍵 {#supported-keys}

| 鍵 | 類型 | 必填 | 預設值 | 說明 |
| --- | --- | --- | --- | --- |
| `project` | `String` | 是 | — | 你專案嘅完整 handle（例如 `"tuist/tuist"`). |
| `url` | `String` | 否 | `https://tuist.dev` | Tuist 伺服器嘅 URL。 |

### 網絡 {#network}

`[network]` 設定表用於配置 Tuist 嘅對外 HTTP 連線。

| 鍵 | 類型 | 必填 | 預設值 | 說明 |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | 否 | `true` | 當設為 `true` 時，Tuist 會使用 `HTTPS_PROXY` 定義嘅 proxy/若存在則使用 `HTTP_PROXY`。請參閱 <.localized_link href="/guides/integrations/http-proxy">HTTP proxy 指南</.localized_link>. |
| `ca_certificate` | `String` | 否 | — | PEM 或 DER CA 憑證包嘅路徑，用於喺系統根憑證庫之外增加信任，例如使用私有 CA 嘅自架伺服器。`TUIST_CA_CERTIFICATE` 環境變數會優先生效。請參閱 <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">信任自訂 CA 憑證</.localized_link>. |

### 沙盒 {#sandbox}

`[sandbox.macos]` 設定表用於準備 agents 為專案庫建立嘅 <.localized_link href="/guides/features/sandboxes#ready-macs">ready Macs</.localized_link>。Tuist 會從 GitHub 或 GitLab 上專案庫預設分支根目錄嘅 `tuist.toml` 讀取此設定，因此合併後即會生效。

| 鍵 | 類型 | 必填 | 預設值 | 說明 |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | 否 | — | 可執行檔（相對於專案庫根目錄），builder Mac 會喺預設分支嘅 clone 中執行佢，然後先儲存供專案庫 Macs 開機使用嘅 snapshot。 |
| `boot` | `String` | 否 | — | 可執行檔（相對於專案庫根目錄），專案庫嘅每部 Mac 喺冷開機後執行首個指令前，都會以其使用者身份執行此檔案。 |
| `xcode` | `String` | 否 | — | 精確嘅 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> 版本（例如 `"27.2"`），當專案庫嘅 Macs 同 prebuilds 未指定版本時會使用。若無設定，佢哋將使用預設 Xcode。 |
| `os` | `String` | 否 | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOS 版本</.localized_link>，例如 `"macos-26"`，當儲存庫嘅 Mac 同 prebuild 未指定版本時就會使用。若無指定，佢哋會運行 Xcode 映像檔所搭載嘅 macOS。 |

若 `xcode` 同 `os` 嘅組合並非 Tuist 所提供，當為儲存庫建立 Mac 或 prebuild 時會被<.localized_link href="/guides/features/sandboxes#repository-toolchain">拒絕</.localized_link>。Tuist 幾耐執行一次新 prebuild 並非喺度設定：由於每個 prebuild 均會計費，帳戶需喺<.localized_link href="/guides/features/sandboxes#prebuild-schedule">專案設定中選擇排程</.localized_link>.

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

## 設定優先順序 {#configuration-precedence}

當同一個設定喺多個地方定義時，Tuist 會按照以下優先順序（由高至低）嚟解析：

1. **CLI 旗標**
2. **環境變數**
3. **Tuist.swift**
4. **tuist.toml**
5. **預設值**

