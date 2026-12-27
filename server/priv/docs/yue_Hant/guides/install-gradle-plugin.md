---
{
  "title": "安裝 Gradle 插件",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "了解如何喺你嘅專案入面安裝同設定 Tuist 嘅 Gradle 插件。"
}
---
# 安裝 Gradle 插件 {#install-the-gradle-plugin}

Tuist 提供咗一個 Gradle 插件，可以整合你嘅 Gradle 專案，啟用<.localized_link href="/guides/features/cache/gradle-cache">遠端建構快取</.localized_link>同<.localized_link href="/guides/features/build-insights/gradle">建構洞察</.localized_link>等功能。呢篇指南會帶你逐步安裝同設定呢個插件。

呢個插件需要 Gradle 8.12.1 或更高版本。

## 1. 初始化 Tuist {#initialize-tuist}

喺你嘅 Gradle 專案根目錄運行以下命令：

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

呢個命令會引導你完成認證、建立或選擇 Tuist 專案，以及為你嘅 Gradle 專案產生設定。

## 2. 套用插件 {#apply-the-plugin}

運行 `tuist init` 之後，你需要按照命令輸出嘅指示，將 Tuist 插件加入到你嘅 `settings.gradle.kts` 入面：

<!-- @snippet: ./_gradle-plugin-block -->

## 3. 為你嘅團隊同持續整合進行認證 {#authenticate}

雖然 `tuist init` 會喺本機為你進行認證，但你嘅隊友同<.localized_link href="/guides/integrations/continuous-integration">持續整合</.localized_link>環境需要獨立進行認證。

每個隊友都應該運行以下命令，以便喺佢哋嘅電腦上使用 Tuist 功能：

```bash
tuist auth login
```

當你使用自託管或本機 Tuist 伺服器時，請傳入喺 `tuist.toml` 設定嘅同一個 base URL:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

保持 hostname 拼寫一致。例如，儲存喺 `localhost` 嘅登入同儲存喺 `127.0.0.1` 嘅登入係分開嘅.

對於自動化 runner，請跟隨<.localized_link href="/guides/server/authentication#continuous-integration">持續整合認證指南</.localized_link>嚟為你嘅環境設定認證。

喺 GitHub Actions 同 CircleCI，以及設定咗 <.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link> 同 `TUIST_OIDC_ACCOUNT` 嘅 Bitrise 上，外掛程式會自動使用 CI 供應商嘅 <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect token</.localized_link> 進行認證，所以 CI 環境既唔需要 `TUIST_TOKEN` 密鑰，亦唔需要 Tuist CLI。喺 GitHub Actions 同 CircleCI，請將 repository 連接到你嘅 Tuist 項目，並為 job 提供 identity token。喺 GitHub Actions 入面，即係設定 `permissions: id-token: write`:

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

當既冇 `TUIST_TOKEN` 亦冇 `tuist auth login` 嘅登入時，插件會喺第一次向 Tuist 請求時交換 identity token，並將產生嘅 session 保留喺記憶體入面供建構使用。佢永遠唔會將嗰個 session 寫入磁碟。來自其他供應商嘅 workload identity 可以透過 `TUIST_OIDC_TOKEN` 同 `TUIST_OIDC_ACCOUNT` 傳入，詳情見<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">workload identity trust policies</.localized_link>.

## Configuration cache 同 Isolated Projects {#configuration-cache-and-isolated-projects}

呢個插件支援 Gradle 嘅 configuration cache 同 [Isolated Projects](https://docs.gradle.org/current/userguide/isolated_projects.html)。請將插件保留喺 `settings.gradle.kts`；你唔需要分別套用到每個 subproject。

Tuist 唔會自動啟用呢兩個功能。要啟用的話，請將以下內容加入 `gradle.properties`:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

你嘅建構腳本同其他插件都必須支援呢啲功能。Gradle 喺儲存 configuration cache 時會報告相容性問題。

## 發佈預覽 {#publish-previews}

對於 Android 應用程式模組，插件會註冊 `tuistShare<Variant>` tasks：

```bash
./gradlew :app:tuistShareDebug --track nightly
```

呢個 task 會建構並驗證單一簽名 APK，然後使用你現有嘅 Tuist 認證發佈佢。調用呢個 task 就係啟用：一般嘅 `assemble`, `build` 同 test tasks 唔會發佈預覽。唔需要 CLI 上傳步驟。請參閱 <.localized_link href="/guides/features/previews/gradle">Gradle 預覽</.localized_link> 了解資格、快取重播同失敗行為。

## 設定參考 {#configuration-reference}

以下選項可喺 `settings.gradle.kts` 嘅 `tuist` extension block 中使用:

| 選項 | 類型 | 預設值 | 描述 |
| --- | --- | --- | --- |
| `project` | `String?` | `null` (可選) | 格式為 `account/project` 嘅專案識別碼。如果未設定，插件會從 `tuist.toml` 讀取. |
| `url` | `String?` | `null` | Tuist 伺服器嘅基礎 URL。如果無設定，預設會係 `"https://tuist.dev"` 或者 `tuist.toml` 入面定義嘅值. |
| `uploadInBackground` | `Boolean?` | `null` | 是否喺背景上傳建構同測試洞察。當為 `null` (預設) 時，本機建構會喺背景上傳，而持續整合 runner 會喺前景上傳。 |
| `stressNewTests.mode` | `String?` | `null` | `"report"` 或 `"enforce"`。重新執行建構新增嘅測試案例，並標記任何證實為不穩定測試嘅項目；請參閱 <.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">壓力測試新測試</.localized_link>。未設定時會關閉。 |
| `coverage.enabled` | `Boolean?` | `null` | 使用 JaCoCo 測量測試覆蓋率，並喺每次測試執行時上傳。未設定時為關閉。`TUIST_TEST_COVERAGE` 環境變數會覆蓋此設定；請參閱 <.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 程式碼覆蓋率</.localized_link>. |

對於使用 `http://` URL 嘅本地伺服器，請只喺該本地設定中允許唔安全協定：

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

請勿為託管或其他 `https://` 伺服器啟用 `allowInsecureProtocol`。

> [注意]
> **Tuist.toml**
>
> 建議透過專案根目錄下嘅 `tuist.toml` 檔案嚟設定 `project`（以及可選嘅 `url`）。咁樣設定就可以喺 Tuist 命令列介面同 Gradle 外掛程式之間共用。如有需要，你仍然可以喺 `settings.gradle.kts` 中覆寫呢啲值。

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTP 代理 {#http-proxy}

如果你嘅網絡透過 HTTP 代理路由出站流量，請參閱 <.localized_link href="/guides/integrations/http-proxy">HTTP 代理指南</.localized_link>.

## 後續步驟 {#next-steps}

安裝並設定外掛程式後，你可以啟用以下功能：

- <.localized_link href="/guides/features/cache/gradle-cache">遠端建置快取</.localized_link>，用嚟喺你嘅團隊同持續整合執行器之間共用建置產物。
- <.localized_link href="/guides/features/build-insights/gradle">建置洞察</.localized_link>，用嚟喺 Tuist 儀表板追蹤工作時間同快取行為。
- <.localized_link href="/guides/features/test-insights/gradle">測試洞察</.localized_link>，用嚟追蹤測試效能同偵測不穩定測試。
- <.localized_link href="/guides/features/test-insights/flaky-tests">不穩定測試</.localized_link>，用嚟自動偵測、追蹤同隔離不穩定測試。
- <.localized_link href="/guides/features/test-code-coverage/gradle">程式碼覆蓋率</.localized_link>，用嚟追蹤每次提交、專案同檔案嘅測試覆蓋率。
