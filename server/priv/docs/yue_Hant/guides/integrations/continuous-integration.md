---
{
  "title": "持續整合 (CI)",
  "titleTemplate": ":title · 自動化 · 指南 · Tuist",
  "description": "了解如何喺你嘅 CI 工作流程中使用 Tuist。"
}
---
# 持續整合 (CI) {#continuous-integration-ci}

要喺你嘅 [持續整合](https://en.wikipedia.org/wiki/Continuous_integration) 工作流程中執行 Tuist 指令，你需要喺你嘅 CI 環境中安裝佢。 

認證係可選嘅，但如果你想使用<.localized_link href="/guides/features/cache">快取</.localized_link>等伺服器端功能，就必須進行認證。安裝 Tuist 後，要縮短 CI 執行時間同降低成本，請參閱 [緩慢嘅建構](https://tuist.dev/solutions/slow-builds) 同 [CI 成本](https://tuist.dev/solutions/ci-costs).

以下章節提供咗喺唔同 CI 平台上進行設定嘅範例。Struo 透過佢自己嘅原生 Tuist provider 連接；唔需要 Tuist CLI。請參閱 [Struo](#struo) 了解該工作流程。

## Struo {#struo}

<a id="once"></a>

提交來自<.localized_link href="/guides/get-started/struo-project">開始使用 Struo</.localized_link>嘅 provider 同快取綁定。使用 [Struo 嘅安裝說明](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci)，然後喺執行可快取工作前進行認證。

GitHub Actions 同 CircleCI 支援 Tuist 嘅無頭 OpenID Connect 登入。按照 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link> 入面嘅說明，將儲存庫連接到你嘅 Tuist 專案。喺 GitHub Actions 上，請授予 identity-token 權限：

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

選擇具有你嘅 target 所需工具鏈嘅 OS。將 `MyTarget` 替換為你嘅 target，並透過你現有嘅工具安裝工作流程固定 Struo。產生嘅 session 會喺 job 期間重用，用於快取存取、報告同構建產物發佈。

喺其他供應商，請將 `TUIST_TOKEN` 設定為<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並確保佢擁有你需要嘅操作權限。請將佢儲存喺 CI 密鑰庫，切勿寫入 `struo.star` 或 workflow 原始碼。使用呢個權杖時無需互動式登入。

對於多 worker 套件，請遵循<.localized_link href="/guides/features/test-sharding/struo">Struo 測試分片</.localized_link>。要發佈應用程式，請新增明確嘅<.localized_link href="/guides/features/previews/struo">Struo 預覽發佈</.localized_link>步驟。一般建構唔會隱式發佈預覽。

## 範例 {#examples}

> [!WARNING]
> **執行多個作業嘅自託管 Mac**
>
> 當作業設定 `TUIST_TOKEN` 時，`tuist setup cache` 啟動嘅服務會持有該 token，令同一個 macOS 用戶嘅其他作業可以讀取佢。喺自託管嘅 GitHub Actions runner 上，由 Tuist 4.222.0 開始，服務會喺作業結束時停止，所以每個作業都要執行 `tuist setup cache`。喺其他供應商，以及較舊版本嘅 Tuist，請喺每個作業結束時執行 `tuist teardown cache`，即使作業失敗都要執行。請參閱<.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">喺作業之間保留狀態嘅 Runner</.localized_link>.

### GitHub Actions {#github-actions}

喺 [GitHub Actions](https://docs.github.com/en/actions) 你可以使用 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC authentication</.localized_link> 嚟進行安全、無密鑰嘅認證：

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
> 使用 OIDC 認證前，你需要<.localized_link href="/guides/integrations/gitforge/github">連接你嘅 GitHub 儲存庫</.localized_link>到你嘅 Tuist 專案。OIDC 運作需要 `permissions: id-token: write`。由 Tuist 4.218.0 開始，CLI 會喺第一次請求時交換身份權杖，因此工作流程唔需要 `tuist auth login` 步驟；喺較早版本中，請喺其他 Tuist 指令前執行 `tuist auth login`。或者，你可以使用帶有 `TUIST_TOKEN` 秘密嘅<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。


> [!TIP]
> 我哋建議喺你嘅 Tuist 專案中使用 `mise use --pin` 嚟固定跨環境嘅 Tuist 版本。該指令會將 Tuist 版本固定喺你嘅 `mise.toml` 檔案中。


### Xcode Cloud {#xcode-cloud}

喺 [Xcode Cloud](https://developer.apple.com/xcode-cloud/)中，由於使用 Xcode 專案作為單一真實來源，你需要新增一個 [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) 腳本嚟安裝 Tuist 並執行你所需嘅指令，例如 `tuist generate`:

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
> 喺 Xcode Cloud workflow 設定入面，設定 `TUIST_TOKEN` 環境變數以使用 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link>。


### CircleCI {#circleci}

喺 [CircleCI](https://circleci.com) 你可以使用 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC authentication</.localized_link> 嚟進行安全、無密鑰嘅認證：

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
> 使用 OIDC 認證前，你需要將 <.localized_link href="/guides/integrations/gitforge/github">GitHub repository</.localized_link> 連接到你嘅 Tuist 專案。CircleCI OIDC token 包含你已連接嘅 GitHub repository，Tuist 會用嚟授權存取你嘅專案。由 Tuist 4.218.0 開始，CLI 會喺第一個請求時交換身份 token，因此唔需要 `tuist auth login` 步驟；喺較舊版本，請喺其他 Tuist 指令前執行 `mise exec -- tuist auth login`。或者，你可以配合 `TUIST_TOKEN` 環境變數使用 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link>。


### Bitrise {#bitrise}

喺 [Bitrise](https://bitrise.io) 你可以使用 <.localized_link href="/guides/server/authentication#bitrise">Bitrise 信任政策</.localized_link> 進行安全、無需密鑰嘅驗證：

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
> 使用 OIDC 驗證前，請建立一個 <.localized_link href="/guides/server/authentication#bitrise">信任政策</.localized_link> 並指定你嘅 Bitrise 工作區或應用程式名稱，然後將 `TUIST_OIDC_ACCOUNT` 設定為你嘅 Tuist 帳戶代號。Tuist 唔會根據 token 所命名嘅儲存庫來授權 Bitrise 建置，因為 Bitrise 應用程式嘅設定會決定呢一點。由 Tuist 4.218.0 開始，CLI 會喺第一次請求時交換 identity token，所以唔需要 `tuist auth login` 步驟；喺較舊版本中，請喺執行其他 Tuist 指令前執行 `mise exec -- tuist auth login`。或者，你可以配合 `TUIST_TOKEN` 環境變數使用 <.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>。


### Codemagic {#codemagic}

喺 [Codemagic](https://codemagic.io)，你可以喺 workflow 加多一個步驟嚟安裝 Tuist：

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
> 建立一個 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link>，並將佢加做名為 `TUIST_TOKEN` 嘅秘密環境變數.

### Appcircle {#appcircle}

喺 [Appcircle](https://appcircle.io)，你可以使用內置嘅 [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) 同 [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) workflow 步驟，或者加一個 **Custom Script** 步驟喺 **Git Clone** 步驟之後嚟自己安裝 Tuist：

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
> **Workflow 步驟**
>
> Tuist Install 步驟會用 Homebrew 安裝 Tuist 並執行 `tuist generate`。設定 **Tuist 版本** 輸入嚟鎖定版本，然後加入 Tuist Commands 步驟嚟執行 `tuist test` 或 `tuist build` 等指令.

> [!NOTE]
> **驗證**
>
> 建立<.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，將佢加做名為 `TUIST_TOKEN` 嘅變數到 [環境變數群組](https://docs.appcircle.io/build/build-environment-variables)，然後喺你嘅建置設定入面揀選該群組。用鎖頭圖示將變數標記為機密。

## xcodebuild 輸出格式化 {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build` 同 `tuist xcodebuild test` 會用 `xcodebuild` 嘅格式化工具格式化輸出 [xcbeautify](https://github.com/cpisciotta/xcbeautify)，所以你唔使自己將呢啲指令 pipe 到 xcbeautify。喺 GitHub Actions 入面，如果偵測到 `GITHUB_ACTIONS` 環境變數，Tuist 會使用 xcbeautify 嘅 GitHub Actions 渲染器，將編譯器警告、錯誤同測試失敗以標註形式顯示喺執行摘要同 pull request 上。喺其他環境就會使用終端機渲染器，除非輸出被 pipe 或設定咗 `NO_COLOR`，否則會帶有顏色。

傳入 `--verbose` 嚟印出 `xcodebuild` 未格式化嘅輸出，例如當建置失敗但冇明確錯誤訊息時。

如果 job 直接呼叫 `xcodebuild` 而唔係透過 Tuist，請自己將佢 pipe 去 xcbeautify，並設定 `pipefail`，咁樣即使建置失敗都依然會令該步驟失敗：

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## 執行報告 {#run-report}

當 Tuist 上傳執行時，佢嘅 dashboard URL 會印喺日誌入面。要喺唔使翻查日誌嘅情況下攞到佢哋 - 例如當 job 失敗時將測試報告連結 post 到 Slack，或者將執行傳入你自己嘅工具 - 請將 `--run-report-path`（或設定 `TUIST_RUN_REPORT_PATH`）傳入 `tuist test`, `tuist xcodebuild test` 或 `tuist xcodebuild build`。一旦執行上傳完成，Tuist 就會將 JSON 報告寫入該路徑：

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

| 欄位 | 類型 | 描述 |
| - | - | - |
| `runId` | string | 執行嘅唯一識別碼。 |
| `status` | string | `"success"` 或 `"failure"`. |
| `runURL` | string | 執行嘅 dashboard URL。一定存在。 |
| `testRunURL` | string? | 測試執行嘅 dashboard URL，當指令執行咗測試時存在。 |
| `buildRunURL` | string? | 建置執行嘅 dashboard URL，當指令進行咗建置時存在。 |
| `testRuns` | array | 每個 scheme 嘅測試結果：`scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, `ranTestModules` 同 `skippedTestModules`。測試數量係測試案例，而 `skippedTests` 計算結果 bundle 報告為已跳過嘅數量。`skippedTestModules` 計算<.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link>跳過嘅測試模組數量，當選擇性測試唔適用或者執行係測試分片時會省略。 |
| `buildRuns` | array | 每個 scheme 嘅建置結果：`scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL` 同 `buildRunURL` 係獨立嘅：同時建置同測試嘅指令會寫入兩者，而日誌做唔到呢點 - 佢哋每次執行只印一個 URL。

> [!NOTE]
> **撰寫報告嘅時機**
>
> 報告只會為上傳到伺服器嘅執行撰寫，呢個需要驗證並會喺 CI 上自動發生。路徑會喺每次執行開始時清除，所以如果執行冇產生報告，就唔會留低任何嘢，而唔係留低上次執行嘅過時報告。

喺 GitLab CI 上，常見嘅用法係透過 [`dotenv` 報告](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
