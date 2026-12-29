---
{
  "title": "安裝 Gradle 外掛程式",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "瞭解如何在專案中安裝和設定 Tuist 的 Gradle 外掛程式。"
}
---
# 安裝 Gradle 外掛程式 {#install-the-gradle-plugin}

Tuist 提供了一個 Gradle 外掛程式，可與你的 Gradle 專案整合，以啟用<.localized_link href="/guides/features/cache/gradle-cache">遠端建置快取</.localized_link>和<.localized_link href="/guides/features/build-insights/gradle">建置洞察</.localized_link>等功能。本指南將引導你完成外掛程式的安裝與設定。

此外掛程式需要 Gradle 8.12.1 或更高版本。

## 1. 初始化 Tuist {#initialize-tuist}

在 Gradle 專案根目錄執行以下指令：

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

該指令將引導你完成驗證、建立或選取 Tuist 專案，以及為 Gradle 專案產生設定。

## 2. 套用外掛程式 {#apply-the-plugin}

執行 `tuist init` 後，你需要根據指令輸出的指示，將 Tuist 外掛程式新增至 `settings.gradle.kts` 中：

<!-- @snippet: ./_gradle-plugin-block -->

## 3. 驗證團隊與持續整合 {#authenticate}

`tuist init` 會在本地端驗證你的身份，但團隊成員和<.localized_link href="/guides/integrations/continuous-integration">持續整合</.localized_link>環境需要分別進行驗證。

每位團隊成員都應執行以下指令，以便在其機器上存取 Tuist 功能：

```bash
tuist auth login
```

使用自託管或本機 Tuist 伺服器時，請傳入 `tuist.toml` 中設定的相同基底 URL:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

請保持主機名稱拼寫一致。例如，為 `localhost` 儲存的登入憑證與為 `127.0.0.1` 儲存的憑證是分開的.

對於自動化的執行器，請遵循<.localized_link href="/guides/server/authentication#continuous-integration">持續整合驗證指南</.localized_link>來設定環境的驗證。

在 GitHub Actions 和 CircleCI 上，以及在設有<.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>與 `TUIST_OIDC_ACCOUNT` 的 Bitrise 上，外掛程式會自行透過 CI 服務提供者的<.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect 權杖</.localized_link>進行驗證，因此 CI 無需 `TUIST_TOKEN` 機密，也無需 Tuist CLI。在 GitHub Actions 和 CircleCI 上，請將儲存庫連結至你的 Tuist 專案，並為作業提供身分權杖。在 GitHub Actions 中，其設定為 `permissions: id-token: write`:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

當不存在 `TUIST_TOKEN` 或 `tuist auth login` 的登入狀態時，外掛程式會在首次向 Tuist 發出請求時交換身分權杖，並將產生的工作階段保留在記憶體中供建置使用。它永遠不會將該工作階段寫入磁碟。來自其他提供者的工作負載身分可以透過 `TUIST_OIDC_TOKEN` 連同 `TUIST_OIDC_ACCOUNT` 一起傳入，如<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">工作負載身分信任政策</.localized_link>中所述.

## 設定快取與隔離專案 {#configuration-cache-and-isolated-projects}

此外掛程式支援 Gradle 的設定快取和 [隔離專案](https://docs.gradle.org/current/userguide/isolated_projects.html)。請將外掛程式保留在 `settings.gradle.kts` 中；你不需要將其分別套用到每個子專案。

Tuist 不會自動啟用這兩項功能。若要啟用，請將以下內容新增至 `gradle.properties`:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

你的建置指令碼和其他外掛程式也必須支援這些功能。Gradle 會在儲存設定快取時回報相容性問題。

## 發布預覽 {#publish-previews}

對於 Android 應用程式模組，外掛程式會註冊 `tuistShare<Variant>` 任務：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

該任務會建置並驗證單一簽名 APK，然後使用你現有的 Tuist 驗證來發布它。呼叫此任務即表示選擇加入：一般的 `assemble`, `build` 和測試任務不會發布預覽。不需要 CLI 上傳步驟。請參閱<.localized_link href="/guides/features/previews/gradle">Gradle 預覽</.localized_link>以瞭解資格、快取重播和失敗行為。

## 設定參考 {#configuration-reference}

以下選項可在 `settings.gradle.kts` 的 `tuist` 擴充區塊中使用:

| 選項 | 類型 | 預設值 | 說明 |
| --- | --- | --- | --- |
| `project` | `String?` | `null`（選用） | 採用 `account/project` 格式的專案識別碼。若未設定，外掛程式會從 `tuist.toml` 讀取. |
| `url` | `String?` | `null` | Tuist 伺服器的基底 URL。若未設定，預設為 `"https://tuist.dev"` 或 `tuist.toml` 中定義的值. |
| `uploadInBackground` | `Boolean?` | `null` | 是否在背景上傳建置和測試洞察。當為 `null`（預設值）時，本機建置的上傳會在背景執行，而持續整合執行器的上傳會在前台執行。 |
| `stressNewTests.mode` | `String?` | `null` | `"report"` 或 `"enforce"`。重新執行建置新增的測試案例，並標記任何證明為不穩定的測試；請參閱<.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">壓力測試新測試</.localized_link>。未設定時為關閉。 |
| `coverage.enabled` | `Boolean?` | `null` | 使用 JaCoCo 測量測試涵蓋率，並在每次測試執行時上傳。未設定時為關閉。`TUIST_TEST_COVERAGE` 環境變數會覆寫此設定；請參閱<.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 程式碼涵蓋率</.localized_link>. |

對於使用 `http://` URL 的本地伺服器，僅在該本地設定中允許不安全的通訊協定：

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

請勿為託管伺服器或其他 `https://` 伺服器啟用 `allowInsecureProtocol`。

> [!NOTE]
> **Tuist.toml**
>
> 建議透過專案根目錄下的 `tuist.toml` 檔案來設定 `project`（以及可選的 `url`）。這樣一來，設定就能在 Tuist 命令列介面和 Gradle 外掛程式之間共用。如有需要，你仍然可以在 `settings.gradle.kts` 中覆寫這些值。

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTP proxy {#http-proxy}

如果你的網路透過 HTTP proxy 路由出站流量，請參閱 <.localized_link href="/guides/integrations/http-proxy">HTTP proxy 指南</.localized_link>.

## 後續步驟 {#next-steps}

安裝並設定外掛程式後，你可以啟用：

- <.localized_link href="/guides/features/cache/gradle-cache">遠端建置快取</.localized_link>，用於在團隊和持續整合執行器之間共用建置產物。
- <.localized_link href="/guides/features/build-insights/gradle">建置洞察</.localized_link>，用於在 Tuist 儀表板中追蹤任務耗時和快取行為。
- <.localized_link href="/guides/features/test-insights/gradle">測試洞察</.localized_link>，用於追蹤測試效能並偵測不穩定測試。
- <.localized_link href="/guides/features/test-insights/flaky-tests">不穩定測試</.localized_link>，用於自動偵測、追蹤和隔離不穩定測試。
- <.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link>，用於追蹤每次提交、專案和檔案的測試覆蓋率。
