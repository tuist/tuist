---
{
  "title": "지속적 통합(CI)",
  "titleTemplate": ":title · 자동화 · 가이드 · Tuist",
  "description": "CI 워크플로에서 Tuist를 사용하는 방법을 알아보세요."
}
---
# 지속적 통합(CI) {#continuous-integration-ci}

Tuist 명령을 [지속적 통합](https://en.wikipedia.org/wiki/Continuous_integration) 워크플로에서 실행하려면 CI 환경에 설치해야 합니다. 

인증은 선택 사항이지만, <.localized_link href="/guides/features/cache">캐시</.localized_link>와 같은 서버 측 기능을 사용하려면 필요합니다. Tuist 설치 후 CI 실행 시간을 단축하고 비용을 절감하려면 다음을 참조하세요. [느린 빌드](https://tuist.dev/solutions/slow-builds) 및 [CI 비용](https://tuist.dev/solutions/ci-costs).

다음 섹션에서는 다양한 CI 플랫폼에서 이 작업을 수행하는 방법을 예시로 보여줍니다. Struo는 자체 네이티브 Tuist 제공자를 통해 연결되므로 Tuist CLI가 필요하지 않습니다. 해당 워크플로에 대해서는 [Struo](#struo) 를 참조하세요.

## Struo {#struo}

<a id="once"></a>

<.localized_link href="/guides/get-started/struo-project">Struo 시작하기</.localized_link>의 제공자 및 캐시 바인딩을 커밋하세요. 그런 다음 [Struo 설치 지침](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci)을 사용하여 작업에 Struo를 설치한 후, 캐시 가능한 작업을 실행하기 전에 인증하세요.

GitHub Actions와 CircleCI는 Struo의 헤드리스 OpenID Connect 로그인을 지원합니다. <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 인증</.localized_link>에 설명된 대로 리포지토리를 Tuist 프로젝트에 연결하세요. GitHub Actions를 사용할 경우 identity-token 권한을 부여하세요:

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

타겟에 필요한 툴체인이 포함된 OS를 선택하세요. `MyTarget`을 실제 타겟으로 바꾸고, 기존 도구 설치 워크플로를 통해 Struo 버전을 고정하세요. 생성된 세션은 작업 중 캐시 접근, 보고, 아티팩트 게시를 위해 재사용됩니다.

다른 제공업체를 사용하는 경우, 필요한 작업에 대해 권한이 부여된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 `TUIST_TOKEN`으로 설정하세요. 토큰은 CI 비밀 저장소에 저장하고, `struo.star`나 워크플로 소스에는 절대 포함하지 마세요. 이 토큰을 사용하면 대화형 로그인 단계가 필요 없습니다.

멀티 워커 스위트의 경우 <.localized_link href="/guides/features/test-sharding/struo">Struo 테스트 샤딩</.localized_link>을 따르세요. 애플리케이션을 게시하려면 명시적인 <.localized_link href="/guides/features/previews/struo">Struo 프리뷰 게시</.localized_link> 단계를 추가하세요. 일반 빌드는 프리뷰를 암시적으로 게시하지 않습니다.

## 예시 {#examples}

> [경고]
> **두 개 이상의 작업을 실행하는 자체 호스팅 Mac**
>
> 작업에서 `TUIST_TOKEN`을 설정하면 `tuist setup cache`로 시작된 서비스가 토큰을 유지하므로 동일한 macOS 사용자의 다른 작업에서 이를 읽을 수 있습니다. 자체 호스팅 GitHub Actions 러너에서는 Tuist 4.222.0부터 작업 종료 시 서비스가 중지되므로 매 작업마다 `tuist setup cache`를 실행해야 합니다. 다른 제공업체를 사용하거나 Tuist 이전 버전을 사용하는 경우, 작업이 실패하더라도 각 작업 끝에 `tuist teardown cache`를 실행하세요. 자세한 내용은 <.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">작업 간 상태를 유지하는 러너</.localized_link>를 참조하세요..

### GitHub Actions에서는 {#github-actions}

On [GitHub Actions에서는](https://docs.github.com/en/actions) 안전하고 비밀 없는 인증을 위해 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 인증</.localized_link>을 사용할 수 있습니다:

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
> **OIDC 설정**
>
> OIDC 인증을 사용하기 전에 <.localized_link href="/guides/integrations/gitforge/github">GitHub 리포지토리를</.localized_link> Tuist 프로젝트에 연결해야 합니다. OIDC가 작동하려면 `permissions: id-token: write`가 필요합니다. Tuist 4.218.0부터는 CLI가 첫 요청 시 ID 토큰을 교환하므로 워크플로에 `tuist auth login` 단계가 필요하지 않습니다. 이전 버전에서는 다른 Tuist 명령을 실행하기 전에 `tuist auth login`을 실행하세요. 또는 `TUIST_TOKEN` 비밀 값과 함께 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 사용할 수도 있습니다.


> [!TIP]
> 환경 전반에 걸쳐 Tuist 버전을 고정하려면 Tuist 프로젝트에서 `mise use --pin`을 사용하는 것이 좋습니다. 이 명령은 `mise.toml` 파일에 Tuist 버전을 고정합니다.


### Xcode Cloud {#xcode-cloud}

In [Xcode Cloud](https://developer.apple.com/xcode-cloud/)는 Xcode 프로젝트를 단일 진실 공급원으로 사용하므로, [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script)  스크립트를 추가하여 Tuist를 설치하고 `tuist generate`와 같은 필요한 명령을 실행해야 합니다.:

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
> **인증**
>
> Xcode Cloud 워크플로 설정에서 `TUIST_TOKEN` 환경 변수를 설정하여 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 사용합니다.


### CircleCI {#circleci}

On [CircleCI](https://circleci.com) 안전하고 비밀 없는 인증을 위해 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 인증</.localized_link>을 사용할 수 있습니다:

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
> **인증**
>
> OIDC 인증을 사용하기 전에 <.localized_link href="/guides/integrations/gitforge/github">GitHub 저장소를 Tuist 프로젝트에 연결</.localized_link>해야 합니다. CircleCI OIDC 토큰에는 연결된 GitHub 저장소가 포함되며, Tuist는 이를 사용하여 프로젝트에 대한 액세스를 승인합니다. Tuist 4.218.0부터는 CLI가 첫 요청 시 ID 토큰을 교환하므로 `tuist auth login` 단계가 필요하지 않습니다. 이전 버전에서는 다른 Tuist 명령을 실행하기 전에 `mise exec -- tuist auth login`을 실행하세요. 또는 `TUIST_TOKEN` 환경 변수와 함께 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 사용할 수도 있습니다.


### Bitrise {#bitrise}

On [Bitrise](https://bitrise.io) <.localized_link href="/guides/server/authentication#bitrise">Bitrise 신뢰 정책</.localized_link>을 사용하여 시크릿 없이 안전한 인증을 수행할 수 있습니다:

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
> **인증**
>
> OIDC 인증을 사용하기 전에 Bitrise 워크스페이스 또는 앱을 지정하는 <.localized_link href="/guides/server/authentication#bitrise">신뢰 정책</.localized_link>을 생성하고, `TUIST_OIDC_ACCOUNT`를 Tuist 계정 핸들로 설정하세요. Tuist는 토큰에 명시된 리포지토리가 아닌 Bitrise 앱 설정에 따라 빌드를 인증합니다. Tuist 4.218.0부터는 CLI가 첫 요청 시 ID 토큰을 교환하므로 `tuist auth login` 단계가 필요하지 않습니다. 이전 버전에서는 다른 Tuist 명령어 실행 전에 `mise exec -- tuist auth login`을 실행하세요. 대안으로, `TUIST_TOKEN` 환경 변수와 함께 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 사용할 수도 있습니다.


### Codemagic {#codemagic}

In [Codemagic](https://codemagic.io), 워크플로에 Tuist를 설치하는 추가 단계를 추가할 수 있습니다:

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
> **인증**
>
> <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고 `TUIST_TOKEN`이라는 이름의 비밀 환경 변수로 추가합니다..

### Appcircle {#appcircle}

In [Appcircle](https://appcircle.io), 기본 제공 [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) 및 [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) 워크플로 단계를 사용하거나,  **Custom Script** 단계 이후에 **Git Clone** 단계를 추가하여 Tuist를 직접 설치할 수 있습니다:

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
> **워크플로 단계**
>
> Tuist Install 단계는 Homebrew를 사용해 Tuist를 설치하고 `tuist generate`를 실행합니다.  **Tuist Version** 입력해 버전을 고정하고, Tuist Commands 단계를 추가해 `tuist test`나 `tuist build`와 같은 명령을 실행하세요..

> [!NOTE]
> **인증**
>
> <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고, `TUIST_TOKEN`이라는 이름의 변수로  [환경 변수 그룹](https://docs.appcircle.io/build/build-environment-variables)에 추가한 다음 빌드 구성에서 해당 그룹을 선택하세요. 자물쇠 아이콘을 사용해 변수를 비밀값으로 표시하세요.

## xcodebuild 출력 형식 지정 {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build` 및 `tuist xcodebuild test`에서 `xcodebuild`의 출력을 다음 포매터로 포맷: [xcbeautify](https://github.com/cpisciotta/xcbeautify)의 포매터를 사용하므로 이러한 명령을 xcbeautify로 직접 파이프할 필요가 없습니다. `GITHUB_ACTIONS` 환경 변수를 통해 감지되는 GitHub Actions에서는 Tuist가 xcbeautify의 GitHub Actions 렌더러를 사용하여 컴파일러 경고, 오류, 테스트 실패를 실행 요약 및 풀 리퀘스트의 주석으로 표시합니다. 다른 모든 환경에서는 터미널 렌더러를 사용하며, 출력이 파이프되거나 `NO_COLOR`가 설정되지 않는 한 색상으로 표시됩니다.

명확한 오류 없이 빌드가 실패하는 경우와 같이 `xcodebuild`의 형식 지정되지 않은 출력을 출력하려면 `--verbose`를 전달하세요.

작업에서 Tuist를 거치지 않고 `xcodebuild`를 직접 호출하는 경우, 직접 xcbeautify로 파이프하고 `pipefail`을 설정해 빌드가 실패해도 단계가 실패하도록 하세요:

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## 실행 보고서 {#run-report}

Tuist가 실행을 업로드하면 대시보드 URL이 로그에 출력됩니다. 로그를 파싱하지 않고 URL을 가져오려면(예: 작업 실패 시 Slack에 테스트 보고서 링크를 게시하거나 자체 툴링에 실행을 전달하려는 경우) `--run-report-path`을(를) `tuist test`에 전달하거나 `TUIST_RUN_REPORT_PATH`을(를) 설정하세요., `tuist xcodebuild test` 또는 `tuist xcodebuild build` 명령어와 함께 사용합니다. Tuist는 실행 결과가 업로드되면 해당 경로에 JSON 보고서를 작성합니다:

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

| 필드 | 유형 | 설명 |
| - | - | - |
| `runId` | string | 실행의 고유 식별자입니다. |
| `status` | string | `"success"` 또는 `"failure"`. |
| `runURL` | string | 실행의 대시보드 URL입니다. 항상 존재합니다. |
| `testRunURL` | string? | 테스트 실행의 대시보드 URL로, 명령어가 테스트를 실행했을 때 존재합니다. |
| `buildRunURL` | string? | 빌드 실행의 대시보드 URL로, 명령어가 빌드를 수행했을 때 존재합니다. |
| `testRuns` | array | 스키마별 테스트 결과: `scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, , `ranTestModules`, `skippedTestModules`. 테스트 개수는 테스트 케이스 수이며, `skippedTests`는 결과 번들에서 건너뛴 것으로 보고된 개수를 셉니다. `skippedTestModules`는 <.localized_link href="/guides/features/selective-testing">선택적 테스팅</.localized_link>에 의해 건너뛴 테스트 모듈의 개수를 세며, 선택적 테스팅이 적용되지 않았거나 실행이 테스트 샤드인 경우 생략됩니다. |
| `buildRuns` | array | 스키마별 빌드 결과: `scheme`, `succeeded`, `durationInSeconds`. |

`testRunURL`과 `buildRunURL`은 독립적입니다. 빌드와 테스트를 모두 수행하는 명령은 두 URL을 모두 기록하지만, 로그는 실행당 하나의 URL만 출력할 수 있습니다.

> [!NOTE]
> **보고서 작성 시점**
>
> 보고서는 인증이 필요하며 CI에서 자동으로 수행되는 서버 업로드가 이루어진 실행에 대해서만 작성됩니다. 경로는 매 실행 시작 시 초기화되므로, 보고서를 생성하지 않는 실행은 이전 실행의 오래된 보고서를 남기지 않고 아무것도 남기지 않습니다.

GitLab CI에서는 이후 작업에 URL을 노출하기 위해  [`dotenv` 보고서](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
