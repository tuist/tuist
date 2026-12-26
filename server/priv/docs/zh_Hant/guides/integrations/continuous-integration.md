---
{
  "title": "持續整合 (CI)",
  "titleTemplate": ":title · 自動化 · 指南 · Tuist",
  "description": "了解如何在 CI 工作流程中使用 Tuist。"
}
---
# 持續整合 (CI) {#continuous-integration-ci}

要在你的 [持續整合](https://en.wikipedia.org/wiki/Continuous_integration) 工作流程中執行 Tuist 指令，你需要在 CI 環境中安裝它。 

驗證是選用的，但如果你想使用<.localized_link href="/guides/features/cache">快取</.localized_link>等伺服器端功能，則必須進行驗證。安裝 Tuist 後，若要縮短 CI 執行時間並降低成本，請參閱 [建置緩慢](https://tuist.dev/solutions/slow-builds) 和 [CI 成本](https://tuist.dev/solutions/ci-costs).

以下章節提供在不同 CI 平台上執行此操作的範例。Struo 透過其原生的 Tuist 提供者進行連線；它不需要 Tuist CLI。請參閱 [Struo](#struo) 以了解該工作流程。

## Struo {#struo}

<a id="once"></a>

提交來自<.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link>的提供者和快取綁定。使用以下方式在作業中安裝 Struo： [Struo 的安裝說明](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci)，然後在執行可快取的工作前進行驗證。

GitHub Actions 和 CircleCI 支援 Tuist 的無頭 OpenID Connect 登入。請按照 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link> 中的說明，將儲存庫連線至你的 Tuist 專案。在 GitHub Actions 上，請授予 identity-token 權限：

```yaml
permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: jdx/mise-action@v2
      # Pin Struo in your repository's mise.toml.
      - run: struo auth login --provider tuist --no-browser
      - run: struo build MyTarget
      - run: struo test
```

選擇包含你的目標所需工具鏈的作業系統。將 `MyTarget` 替換為你的目標，並透過現有的工具安裝工作流程固定 Struo 版本。產生的工作階段會在作業期間重複用於快取存取、報告和產物發布。

若使用其他提供者，請將 `TUIST_TOKEN` 設定為已獲授權執行所需操作的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>。請將其儲存於 CI 機密存放區，絕對不要放在 `struo.star` 或工作流程來源中。使用此權杖時無需互動式登入步驟。

對於多工作程式執行套件，請遵循<.localized_link href="/guides/features/test-sharding/struo">Struo 測試分片</.localized_link>。要發布應用程式，請新增明確的<.localized_link href="/guides/features/previews/struo">Struo 預覽發布</.localized_link>步驟。一般建置不會隱含發布預覽。

## 範例 {#examples}

> [!WARNING]
> **在單一 macOS 使用者下執行多個任務的自架 Mac**
>
> 當任務設定 `TUIST_TOKEN` 時，`tuist setup cache` 啟動的服務會持有該 token，而同一 macOS 使用者的其他任務可以讀取它。在自架的 GitHub Actions runner 上，從 Tuist 4.222.0 開始，該服務會在任務結束時停止，因此請在每個任務中執行 `tuist setup cache`。在其他提供者上，以及使用較早版本的 Tuist 時，請在每個任務結束時執行 `tuist teardown cache`，即使任務失敗也必須執行。請參閱<.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">在任務之間保留狀態的 Runner</.localized_link>.

### GitHub Actions {#github-actions}

在 [GitHub Actions](https://docs.github.com/en/actions) ，你可以使用<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link>來進行安全、無機密的驗證：

::: code-group
```yaml [OIDC (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [OIDC (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
```yaml [Account token (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [Account token (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **OIDC 設定**
>
> 在使用 OIDC 驗證前，你需要將<.localized_link href="/guides/integrations/gitforge/github">GitHub 儲存庫連線</.localized_link>到你的 Tuist 專案。OIDC 運作需要 `permissions: id-token: write`。從 Tuist 4.218.0 開始，CLI 會在第一次請求時交換身分權杖，因此工作流程不需要 `tuist auth login` 步驟；在較早的版本中，請在其他 Tuist 指令前執行 `tuist auth login`。或者，你可以將<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>與 `TUIST_TOKEN` 秘密搭配使用。


> [!TIP]
> 我們建議在你的 Tuist 專案中使用 `mise use --pin` 來固定跨環境的 Tuist 版本。該指令會將 Tuist 版本固定在 `mise.toml` 檔案中。


### Xcode Cloud {#xcode-cloud}

在 [Xcode Cloud](https://developer.apple.com/xcode-cloud/)中（以 Xcode 專案為單一真實來源），你需要新增 [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) 指令碼以安裝 Tuist 並執行你需要的指令，例如 `tuist generate`:

::: code-group

```bash [Mise]
#!/bin/sh

# Mise installation taken from https://mise.jdx.dev/continuous-integration.html#xcode-cloud
curl https://mise.run | sh # Install Mise
export PATH="$HOME/.local/bin:$PATH"

mise install # Installs the version from mise.toml

# Runs the version of Tuist indicated in the mise.toml file
mise exec -- tuist install --path ../ # `--path` needed as this is run from within the `ci_scripts` directory
mise exec -- tuist generate -p ../ --no-open # `-p` needed as this is run from within the `ci_scripts` directory
```
```bash [Homebrew]
#!/bin/sh
brew install --formula tuist@x.y.z

tuist generate
```
<!-- -->
:::

> [!NOTE]
> **驗證**
>
> 在 Xcode Cloud 工作流程設定中，透過設定 `TUIST_TOKEN` 環境變數來使用<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。


### CircleCI {#circleci}

在 [CircleCI](https://circleci.com) ，你可以使用<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link>來進行安全、無機密的驗證：

::: code-group
```yaml [OIDC (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    environment:
      TUIST_TOKEN: $TUIST_TOKEN
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **驗證**
>
> 在使用 OIDC 驗證前，你需要先將<.localized_link href="/guides/integrations/gitforge/github">GitHub 儲存庫</.localized_link>連線至你的 Tuist 專案。CircleCI OIDC 權杖包含你已連線的 GitHub 儲存庫，Tuist 會用它來授權存取你的專案。從 Tuist 4.218.0 開始，CLI 會在第一次請求時交換身分權杖，因此不需要 `tuist auth login` 步驟；在較舊的版本中，請在其他 Tuist 指令前執行 `mise exec -- tuist auth login`。或者，你也可以搭配 `TUIST_TOKEN` 環境變數使用<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。


### Bitrise {#bitrise}

在 [Bitrise](https://bitrise.io) 你可以使用 <.localized_link href="/guides/server/authentication#bitrise">Bitrise 信任政策</.localized_link> 來進行安全且無需機密的驗證：

::: code-group
```yaml [OIDC (Mise)]
app:
  envs:
    - TUIST_OIDC_ACCOUNT: <account-handle>
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - get-identity-token@0:
          inputs:
          - audience: tuist
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **驗證**
>
> 在使用 OIDC 驗證前，請建立一個 <.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link>，指定你的 Bitrise 工作區或應用程式，並將 `TUIST_OIDC_ACCOUNT` 設定為你的 Tuist 帳戶代號。Tuist 不會根據其權杖所命名的儲存庫來授權 Bitrise 建置，因為這是由 Bitrise 應用程式的設定所決定。從 Tuist 4.218.0 開始，CLI 會在第一次請求時交換身分權杖，因此不需要 `tuist auth login` 步驟；在較舊的版本中，請在其他 Tuist 指令前執行 `mise exec -- tuist auth login`。或者，你可以搭配 `TUIST_TOKEN` 環境變數使用 <.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。


### Codemagic {#codemagic}

在 [Codemagic](https://codemagic.io)中，你可以在工作流程中新增一個額外步驟來安裝 Tuist：

::: code-group
```yaml [Mise]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Mise
        script: |
          curl https://mise.jdx.dev/install.sh | sh
          mise install # Installs the version from mise.toml
      - name: Build
        script: mise exec -- tuist setup cache
```
```yaml [Homebrew]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Tuist
        script: |
          brew install --formula tuist@x.y.z
      - name: Build
        script: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **驗證**
>
> 建立一個<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並將其新增為名為 `TUIST_TOKEN` 的機密環境變數.

### Appcircle {#appcircle}

在 [Appcircle](https://appcircle.io)，你可以使用內建的 [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) 和 [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) 工作流程步驟，或新增一個 **自訂指令稿** 步驟，放在 **Git Clone** 步驟之後，自行安裝 Tuist：

::: code-group
```bash [Mise]
cd $AC_REPOSITORY_DIR
curl https://mise.jdx.dev/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
mise install
mise exec -- tuist setup cache
```
```bash [Homebrew]
cd $AC_REPOSITORY_DIR
brew install --formula tuist@x.y.z
tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **工作流程步驟**
>
> Tuist Install 步驟會透過 Homebrew 安裝 Tuist 並執行 `tuist generate`。請設定 **Tuist Version** 輸入以固定版本，接著新增 Tuist Commands 步驟來執行如 `tuist test` 或 `tuist build` 等命令.

> [!NOTE]
> **驗證**
>
> 建立<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，將其作為名為 `TUIST_TOKEN` 的變數新增至 [環境變數群組](https://docs.appcircle.io/build/build-environment-variables)，並在您的建置設定中選取該群組。使用鎖頭圖示將該變數標記為機密。

## xcodebuild 輸出格式化 {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build` 與 `tuist xcodebuild test` 會使用 `xcodebuild` 的格式化工具來格式化其輸出 [xcbeautify](https://github.com/cpisciotta/xcbeautify)，因此你不需要自己將這些指令透過 xcbeautify 進行管道傳輸。在 GitHub Actions 中，透過 `GITHUB_ACTIONS` 環境變數偵測到時，Tuist 會使用 xcbeautify 的 GitHub Actions 轉譯器，將編譯器警告、錯誤和測試失敗以註解形式顯示在執行摘要和拉取請求中。在其他地方，它會使用終端機轉譯器，除非輸出被管道傳輸或設定了 `NO_COLOR`，否則會帶有顏色。

傳遞 `--verbose` 以列印 `xcodebuild` 未格式化的輸出，例如在建置失敗且沒有明確錯誤時。

如果 job 直接呼叫 `xcodebuild` 而不是透過 Tuist，請自行將其透過管道傳遞給 xcbeautify，並設定 `pipefail`，以便失敗的建置仍然會使該步驟失敗：

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## 執行報告 {#run-report}

當 Tuist 上傳執行時，其儀表板 URL 會列印至日誌中。若要在不擷取日誌的情況下取得它們 — 例如在 job 失敗時將測試報告連結發佈至 Slack，或將執行傳遞至您自己的工具中 — 請將 `--run-report-path`（或設定 `TUIST_RUN_REPORT_PATH`）傳遞給 `tuist test`, `tuist xcodebuild test` 或 `tuist xcodebuild build`。一旦執行上傳完成，Tuist 就會將 JSON 報告寫入該路徑：

```json
{
  "runId": "0193f8c1-...",
  "status": "success",
  "runURL": "https://tuist.dev/acme/app/runs/0193f8c1-...",
  "testRunURL": "https://tuist.dev/acme/app/tests/test-runs/...",
  "buildRunURL": "https://tuist.dev/acme/app/builds/build-runs/...",
  "testRuns": [
    {
      "scheme": "App",
      "succeeded": true,
      "totalTests": 42,
      "skippedTests": 0,
      "ranTests": 42,
      "failedTestNames": [],
      "ranTestModules": 3,
      "skippedTestModules": 5
    }
  ],
  "buildRuns": [
    { "scheme": "App", "succeeded": true, "durationInSeconds": 12.3 }
  ]
}
```

| 欄位 | 類型 | 說明 |
| - | - | - |
| `runId` | string | 執行的唯一識別碼。 |
| `status` | string | `"success"` 或 `"failure"`. |
| `runURL` | string | 執行的儀表板 URL。一律存在。 |
| `testRunURL` | string? | 測試執行的儀表板 URL，在命令執行測試時存在。 |
| `buildRunURL` | string? | 建置執行的儀表板 URL，在命令執行建置時存在。 |
| `testRuns` | array | 每個 scheme 的測試結果：`scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, `ranTestModules` 和 `skippedTestModules`。測試計數為測試案例，而 `skippedTests` 計算結果 bundle 中報告為已跳過的案例。`skippedTestModules` 計算<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>跳過的測試模組，且在未套用選擇性測試或執行為測試分片時會省略。 |
| `buildRuns` | array | 每個 scheme 的建置結果：`scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL` 和 `buildRunURL` 是獨立的：同時執行建置和測試的命令會寫入兩者，而日誌無法做到這點 — 它們每次執行只會列印一個 URL。

> [!NOTE]
> **報告寫入時機**
>
> 報告僅針對上傳至伺服器的執行寫入，這需要驗證且在 CI 上會自動發生。路徑會在每次執行開始時清除，因此未產生報告的執行不會留下任何內容，避免留下前次執行的過時報告。

在 GitLab CI 上，常見的用法是透過 [`dotenv` 報告](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
