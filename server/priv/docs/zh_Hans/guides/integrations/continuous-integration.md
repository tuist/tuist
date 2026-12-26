---
{
  "title": "持续集成 (CI)",
  "titleTemplate": ":title · 自动化 · 指南 · Tuist",
  "description": "了解如何在 CI 工作流中使用 Tuist。"
}
---
# 持续集成 (CI) {#continuous-integration-ci}

要在你的 [持续集成](https://en.wikipedia.org/wiki/Continuous_integration) 工作流中运行 Tuist 命令，你需要在 CI 环境中安装它。 

身份验证是可选的，但如果你想使用<.localized_link href="/guides/features/cache">缓存</.localized_link>等服务器端功能，则需要进行身份验证。安装 Tuist 后，若要缩短 CI 运行时间并降低成本，请参阅 [缓慢的构建](https://tuist.dev/solutions/slow-builds) 和 [CI 成本](https://tuist.dev/solutions/ci-costs).

以下部分提供了在不同 CI 平台上执行此操作的示例。Struo 通过其原生的 Tuist provider 进行连接；它不需要 Tuist CLI。请参阅 [Struo](#struo) 了解该工作流。

## Struo {#struo}

<a id="once"></a>

提交来自<.localized_link href="/guides/get-started/struo-project">开始使用 Struo</.localized_link>的 provider 和缓存绑定。使用 [Struo 的安装说明](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci)，然后在运行可缓存工作之前进行身份验证。

GitHub Actions 和 CircleCI 支持 Struo 的无头 OpenID Connect 登录。请按照 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 身份验证</.localized_link> 中的说明将仓库连接到你的 Tuist 项目。在 GitHub Actions 中，授予 identity-token 权限：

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

选择包含目标所需工具链的操作系统。将 `MyTarget` 替换为你的目标，并通过现有的工具安装工作流固定 Struo。生成的会话将在作业期间重用于缓存访问、报告和产物发布。

在其他提供商处，请将 `TUIST_TOKEN` 设置为具有所需操作权限的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>。请将其存储在 CI 密钥库中，切勿存储在 `struo.star` 或工作流源文件中。使用该令牌时无需执行交互式登录步骤。

对于多 worker 套件，请遵循<.localized_link href="/guides/features/test-sharding/struo">Struo 测试分片</.localized_link>。要发布应用程序，请添加显式的<.localized_link href="/guides/features/previews/struo">Struo 预览发布</.localized_link>步骤。普通构建不会隐式发布预览。

## 示例 {#examples}

> [!WARNING]
> **运行多个作业的自托管 Mac**
>
> 当作业设置 `TUIST_TOKEN` 时，`tuist setup cache` 启动的服务会持有该令牌，同一 macOS 用户的其他作业可以读取它。在自托管的 GitHub Actions 运行器上，从 Tuist 4.222.0 开始，该服务会在作业结束时停止，因此需要在每个作业中运行 `tuist setup cache`。在其他提供商上，以及使用较早版本的 Tuist 时，请在每个此类作业结束时运行 `tuist teardown cache`，即使作业失败也要执行。请参阅<.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">在作业之间保留状态的运行器</.localized_link>。.

### GitHub Actions {#github-actions}

在 [GitHub Actions](https://docs.github.com/en/actions) ，你可以使用<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 身份验证</.localized_link>进行安全、无密钥的身份验证：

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
> **OIDC 设置**
>
> 在使用 OIDC 身份验证之前，你需要将<.localized_link href="/guides/integrations/gitforge/github">GitHub 存储库</.localized_link>连接到你的 Tuist 项目。OIDC 正常工作需要 `permissions: id-token: write`。从 Tuist 4.218.0 开始，CLI 会在首次请求时交换身份令牌，因此工作流无需 `tuist auth login` 步骤；在早期版本中，请在其他 Tuist 命令之前运行 `tuist auth login`。或者，你可以使用带有 `TUIST_TOKEN` 密钥的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>。


> [!TIP]
> 我们建议在 Tuist 项目中使用 `mise use --pin` 来固定跨环境的 Tuist 版本。该命令会将 Tuist 版本固定在你的 `mise.toml` 文件中。


### Xcode Cloud {#xcode-cloud}

在 [Xcode Cloud](https://developer.apple.com/xcode-cloud/)中，由于使用 Xcode 项目作为真实来源，你需要添加一个 [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) 脚本来安装 Tuist 并运行所需的命令，例如 `tuist generate`:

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
> **身份验证**
>
> 通过在 Xcode Cloud 工作流设置中设置 `TUIST_TOKEN` 环境变量来使用<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>。


### CircleCI {#circleci}

在 [CircleCI](https://circleci.com) ，你可以使用<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 身份验证</.localized_link>进行安全、无密钥的身份验证：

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
> **身份验证**
>
> 在使用 OIDC 身份验证之前，你需要将<.localized_link href="/guides/integrations/gitforge/github">GitHub 仓库</.localized_link>连接到 Tuist 项目。CircleCI OIDC 令牌包含已连接的 GitHub 仓库，Tuist 会用它来授权访问你的项目。从 Tuist 4.218.0 开始，CLI 会在首次请求时交换身份令牌，因此无需 `tuist auth login` 步骤；在早期版本中，请在执行其他 Tuist 命令前运行 `mise exec -- tuist auth login`。或者，你可以使用带有 `TUIST_TOKEN` 环境变量的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>。


### Bitrise {#bitrise}

在 [Bitrise](https://bitrise.io) 你可以使用 <.localized_link href="/guides/server/authentication#bitrise">Bitrise 信任策略</.localized_link> 进行安全、免密钥的身份验证：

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
> **身份验证**
>
> 在使用 OIDC 身份验证之前，请创建一个 <.localized_link href="/guides/server/authentication#bitrise">信任策略</.localized_link>，指定你的 Bitrise 工作区或应用，并将 `TUIST_OIDC_ACCOUNT` 设置为你的 Tuist 账户标识。Tuist 不会根据令牌名称中的仓库来授权 Bitrise 构建，因为 Bitrise 应用的设置会决定这一点。从 Tuist 4.218.0 开始，CLI 会在首次请求时换取身份令牌，因此无需执行 `tuist auth login` 步骤；在较早版本中，请在执行其他 Tuist 命令之前运行 `mise exec -- tuist auth login`。或者，你可以结合 `TUIST_TOKEN` 环境变量使用 <.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>。


### Codemagic {#codemagic}

在 [Codemagic](https://codemagic.io)中，你可以向工作流添加一个额外步骤来安装 Tuist：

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
> **身份验证**
>
> 创建一个<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，并将其添加为名为 `TUIST_TOKEN` 的密钥环境变量.

### Appcircle {#appcircle}

在 [Appcircle](https://appcircle.io)中，你可以使用内置的 [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) 和 [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) 工作流步骤，或者在 **自定义脚本** 步骤后添加一个 **Git Clone** 步骤来自行安装 Tuist：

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
> **工作流步骤**
>
> Tuist Install 步骤通过 Homebrew 安装 Tuist 并运行 `tuist generate`。设置 **Tuist 版本** 输入以固定版本，然后添加 Tuist Commands 步骤来运行 `tuist test` 或 `tuist build` 等命令.

> [!NOTE]
> **身份验证**
>
> 创建<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，将其作为名为 `TUIST_TOKEN` 的变量添加到 [环境变量组](https://docs.appcircle.io/build/build-environment-variables)，并在构建配置中选择该组。使用锁图标将该变量标记为机密。

## xcodebuild 输出格式化 {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build` 和 `tuist xcodebuild test` 使用……的格式化工具格式化 `xcodebuild` 的输出 [xcbeautify](https://github.com/cpisciotta/xcbeautify), 这样你就不需要自己将这些命令通过管道传给 xcbeautify 了。在 GitHub Actions 中，通过 `GITHUB_ACTIONS` 环境变量进行检测时，Tuist 会使用 xcbeautify 的 GitHub Actions 渲染器，它会将编译器警告、错误和测试失败作为注释显示在运行摘要和拉取请求中。在其他环境中，它使用终端渲染器，除非输出被重定向到管道或设置了 `NO_COLOR`，否则输出会带有颜色。

传递 `--verbose` 以打印 `xcodebuild` 的未格式化输出，例如在构建失败但没有明确错误时。

如果作业直接调用 `xcodebuild` 而不是通过 Tuist，请自行将其通过管道传递给 xcbeautify，并设置 `pipefail`，以便失败的构建仍会使该步骤失败：

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## 运行报告 {#run-report}

当 Tuist 上传一次运行时，其仪表板 URL 会打印到日志中。要在不抓取日志的情况下获取它们（例如，在作业失败时将测试报告链接发布到 Slack，或将运行输入到你自己的工具中），请将 `--run-report-path`（或设置 `TUIST_RUN_REPORT_PATH`）传递给 `tuist test`, `tuist xcodebuild test` 或 `tuist xcodebuild build`。运行上传完成后，Tuist 会将 JSON 报告写入该路径：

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

| 字段 | 类型 | 描述 |
| - | - | - |
| `runId` | string | 该运行的唯一标识符。 |
| `status` | string | `"success"` 或 `"failure"`. |
| `runURL` | string | 该运行的仪表板 URL。始终存在。 |
| `testRunURL` | string? | 测试运行的仪表板 URL，在命令执行测试时存在。 |
| `buildRunURL` | string? | 构建运行的仪表板 URL，在命令执行构建时存在。 |
| `testRuns` | array | 每个 scheme 的测试结果：`scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, `ranTestModules` 和 `skippedTestModules`。测试计数为测试用例，`skippedTests` 计算结果包中报告为跳过的用例。`skippedTestModules` 计算<.localized_link href="/guides/features/selective-testing">选择性测试</.localized_link>跳过的测试模块，当未应用选择性测试或该运行是测试分片时，此字段会被省略。 |
| `buildRuns` | array | 每个 scheme 的构建结果：`scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL` 和 `buildRunURL` 是独立的：同时执行构建和测试的命令会写入两者，而日志无法做到这一点 - 它们每次运行只打印一个 URL。

> [!NOTE]
> **报告写入时机**
>
> 该报告仅为上传到服务器的运行写入，这需要身份验证并在 CI 上自动发生。该路径在每次运行开始时都会清除，因此未生成报告的运行不会留下任何内容，而不是留下前一次运行的陈旧报告。

在 GitLab CI 上，一种常见用法是通过 [`dotenv` 报告](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
