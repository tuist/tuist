---
{
  "title": "캐시 볼륨",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "GitHub Actions, Buildkite, GitLab CI와 함께 Tuist Linux 또는 macOS 러너 작업 간에 Xcode, 모듈, Gradle 캐시 및 기타 디렉터리를 유지합니다."
}
---
# 캐시 볼륨 {#cache-volumes}

Tuist 러너는 작업 간 캐시를 유지할 수 있어 새 러너도 즉시 준비된 상태로 시작합니다.
각 작업은 최신 저장 콘텐츠의 비공개 쓰기 가능한 복사본을 할당받습니다.

- **관리되는 캐시** Xcode 컴파일 캐시, Tuist의 모듈 캐시 및
  Gradle 캐시를 각 한 단계로 유지합니다. Tuist는 각 캐시의 위치를 파악하여
  자체 스토리지 내에 보관합니다.
- **사용자 정의 볼륨** 패키지 관리자의
  다운로드 캐시 등 기타 디렉터리를 지정한 키로 유지합니다.

캐시를 사용하는 명령어 전에 체크아웃 후 단계를 추가합니다. Tuist 러너가 아닌
러너에서는 아무 작업도 수행하지 않으며, 캐시 문제로 인해
작업이 실패하는 일도 없습니다. 단계에서 경고를 기록하고 작업은 빈
캐시로 계속 진행됩니다.

> [!NOTE]
> macOS 27 러너는 아직 캐시 볼륨이나 캐시된 체크아웃을 연결하지 않습니다. 해당
> 캐시 단계에서 경고를 기록하고 작업은 빈 캐시로 계속 진행되며,
> `actions/checkout`는 평소와 같이 저장소를 복제합니다.

## 관리되는 캐시 {#managed-caches}

이 단계는 캐시의 위치만 결정합니다. 기존 캐시 설정을 유지하세요.
`tuist setup cache` 또는 컴파일 캐싱을 켜는 빌드 설정을 확인하세요(
<.localized_link href="/guides/features/cache/xcode-cache">Xcode 캐시 가이드</.localized_link>,),
모듈 캐시 인증 및
Gradle의 원격 빌드 캐시를 위한 <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 플러그인</.localized_link>
GitLab CI에서 `!reference`를 사용하여 스니펫을 결합하세요. `extends`는 덮어쓰기 때문에
`before_script`.

### Xcode 캐시 {#xcode-cache}

macOS 러너에서 Xcode 컴파일 캐시 저장소를 유지합니다.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - run: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [Buildkite]
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

build:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```
<!-- -->
:::

#### 원격 캐시를 통해 공유하기 {#xcode-remote-cache}

볼륨은 러너에 컴파일 출력을 유지하므로, 
워밍된 볼륨을 복원한 작업만 이를 재사용합니다. 러너 간 및 개발자 
머신과 이를 공유하려면 Tuist의 
<.localized_link href="/guides/features/cache/xcode-cache">원격 Xcode 캐시</.localized_link>:
를 켜고, `Tuist.swift`에 `enableCaching`을 설정한 후 빌드 전에 `tuist setup cache`를 
실행하세요. `tuist generate`는 캐시 설정을 추가합니다. Tuist가 생성하지 않는 
프로젝트의 경우, `tuist setup cache`가 출력하는 설정을 직접 추가하세요.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist setup cache
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist setup cache
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist setup cache
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

스토어는 볼륨에 유지됩니다. 워밍된 볼륨을 복원하는 작업은 이를 
로컬에서 재사용하며, 빈 볼륨으로 시작하는 작업은 원격 캐시에서 출력을 
가져옵니다. 볼륨이 저장되기 전에 러너는 작업의 업로드가 원격 캐시에 도달할 때까지 최대 2분간 
대기하므로 저장된 스토어는 원격 캐시에 없는 출력을 참조하지 
않습니다. 업로드가 시간 내에 완료되지 않으면 
작업의 볼륨 변경 사항은 폐기됩니다. CI에서만 업로드하려면 다음을 참조하세요
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">캐시 업로드 정책</.localized_link>.

### 모듈 캐시 {#module-cache}

macOS 러너에서 Tuist의 로컬 캐시를 유지합니다.
<.localized_link href="/guides/features/cache/module-cache">모듈 캐시</.localized_link> 바이너리, 컴파일된 매니페스트, 플러그인 및 선택적 테스팅 결과.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/module-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist install
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/module-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist install
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/module-cache-gitlab/v1/module-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-module-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist install
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

### 앱별 캐시 분리 {#separate-caches-per-app}

하나의 저장소 작업은 해당 Xcode 캐시와 모듈 캐시를 공유합니다. 작업이
서로 다른 앱을 빌드할 때는 `key`를 사용해 각 앱에 자체 캐시를 할당하여, 작업이
해당 앱이 채운 캐시를 복원할 수 있도록 합니다. 각 키는 `tuist-xcode-<key>` 또는
`tuist-module-<key>`라는 별도의 볼륨이며, 고유한 용량, 저장 및 보존 정책을 가집니다. 키는 최대
64자의 영문, 숫자, `.`, `_` 또는 `-`를 사용할 수 있으며, 키가 없는 작업은 기존 캐시를 계속 공유합니다.
기본 캐시.

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    key: rider
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      key: rider
```

```yaml [GitLab CI]
build-rider:
  variables:
    TUIST_XCODE_CACHE_KEY: rider
```
<!-- -->
:::

모듈 캐시는 동일한 입력을 사용합니다(GitLab CI의 `TUIST_MODULE_CACHE_KEY`).
키를 지원하지 않는 러너 이미지는 경고를 표시하고 공유 캐시를 사용합니다.

### Gradle 캐시 {#gradle-cache}

Gradle 사용자 홈의 `caches` 및 `wrapper` 디렉터리를 Linux 및 
macOS 러너에서 유지합니다. 여기에는 종속성, 변환된 jar, 컴파일된 빌드 스크립트 및 
Gradle 배포판이 포함됩니다. 사용하는 경우 단계 전에 `GRADLE_USER_HOME`을 설정하고,
해당 디렉터리에 대한 `cache: gradle`과 같은 다른 캐싱을 
`actions/setup-java`.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: tuist/gradle-cache@v1
      - run: ./gradlew test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/gradle-cache#v1: ~
    command: ./gradlew test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/gradle-cache-gitlab/v1/gradle-cache.yml

test:
  tags: [tuist-linux]
  before_script:
    - !reference [.tuist-gradle-cache, before_script]
  script:
    - ./gradlew test
```
<!-- -->
:::

Gradle 캐시 역시 `key`를 사용하며(GitLab CI에서는 `TUIST_GRADLE_CACHE_KEY`), 따라서
동일 저장소의 프로젝트는 별도의 캐시를 유지합니다(`tuist-gradle-<key>`). Gradle은
데몬이 중지될 때만 사용자 홈을 정리하므로, 이 단계에서는 해당 작업의
첫 빌드가 대신 정리하도록 하고 이후 빌드는 그대로 둡니다.

## 사용자 정의 볼륨 {#custom-volumes}

안정적인 `key`와 `path`를 선택한 다음, 설치 전에 
종속성을 설치합니다. 경로는 비어 있거나 존재하지 않아야 합니다. 아카이브 캐시나 
동일한 디렉터리에 기록하는 아티팩트 복원을 제거하세요. 여러 디렉터리를 
하나의 볼륨에 유지하려면 다음을 참조하세요.
[하나의 볼륨에 여러 디렉터리](#several-directories-in-one-volume).

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: npm
          path: ~/.npm
      - run: npm ci
      - run: npm test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: npm
              path: ~/.npm
    command: |
      npm ci
      npm test
```

```yaml [GitLab CI]
test:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key npm --path ~/.npm
  script:
    - npm ci
    - npm test
```
<!-- -->
:::

### 하나의 볼륨에 여러 디렉터리 {#several-directories-in-one-volume}

볼륨에는 여러 디렉터리를 포함할 수 있습니다. GitHub Actions에서는 경로당 하나씩 
줄에 나열하고, Buildkite에서는 `path`를 목록으로 설정하며, GitLab CI에서는 디렉터리당 한 번씩 `--path`를 
전달합니다. 빈 줄과 주변 공백은 무시됩니다.

::: code-group

```yaml [GitHub Actions]
jobs:
  lint:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: python-tools
          path: |
            ~/.cache/pip
            ~/.cache/pre-commit
      - run: pip install pre-commit
      - run: pre-commit run --all-files
```

```yaml [Buildkite]
steps:
  - label: Lint
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: python-tools
              path:
                - ~/.cache/pip
                - ~/.cache/pre-commit
    command: |
      pip install pre-commit
      pre-commit run --all-files
```

```yaml [GitLab CI]
lint:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key python-tools --path ~/.cache/pip --path ~/.cache/pre-commit
  script:
    - pip install pre-commit
    - pre-commit run --all-files
```
<!-- -->
:::

- **공유 용량.** 모든 경로는 볼륨의 용량을 공유하며, 
  함께 복원되고 저장됩니다.
- **작고 관련된 디렉터리는 그룹화하세요.** 크거나 자주 변경되는 디렉터리에는 
  고유 볼륨을 할당하세요.
- **중첩 금지.** 하나의 볼륨에 있는 경로는 서로 포함할 수 없습니다.
- **목록을 변경하면 캐시 미스 상태로 시작합니다.** 각 경로는 볼륨 내부의 자체 디렉터리에 저장되며, 
  경로 작성 방식에 따라 식별됩니다. 
  하나의 경로와 여러 경로 간 전환, 또는 경로 추가, 제거, 재작성은 해당 
  레이아웃을 변경합니다. 변경 후 첫 번째 작업은 영향을 받는 경로에 대해 캐시 미스 상태로 시작합니다.
  더 이상 목록에 없는 경로의 콘텐츠는 
  삭제할 때까지 볼륨에 남아 있습니다.

### 키 작동 방식 {#how-keys-work}

키는 시간이 지남에 따라 변경되는 볼륨의 이름이며, 고정된 
스냅샷(`actions/cache` 키 등)의 이름이 아닙니다.

- **키당 하나의 볼륨** 각 키는 리포지토리(Buildkite의 경우,
  파이프라인, GitLab CI의 경우 프로젝트), 플랫폼, CPU 아키텍처 및 사용자로 범위가 지정됩니다.
  이를 마운트하는 모든 작업은 마지막으로 저장된 내용으로 시작하며, 조건을 충족하는
  작업은 변경 사항을 동일한 볼륨에 다시 저장합니다.
- **키를 안정적으로 유지** 키에 버전이나 잠금 파일 해시를 포함하지 마세요. 
  `actions/cache`에서 `deps-${{ hashFiles('Package.resolved') }}`와 같은 키는
  변경될 때마다 새 항목을 생성하며, `restore-keys`는 이전
  항목으로 대체됩니다. 여기서 새 키는 비어 있는 새 볼륨을 의미하므로, 변경 후 첫 번째 작업은
  콜드 스타트 상태가 되고 이전 볼륨은 만료될 때까지 유지됩니다. 키를 유지하고
  도구가 내용을 업데이트하도록 하세요. 패키지 매니저는 여전히 유효한 내용을
  재사용합니다.
- **부분 일치 없음** 복원 키는 없습니다. 아직 저장되지 않은
  키는 비어 있는 상태로 시작합니다.
- **`tuist-`로 시작하는 키는** Tuist 자체 캐시를 위해 예약되어 있으며,
  볼륨이 마운트되기 전에 거부됩니다.
- **의도적으로 초기화** 작업을 빈 상태로 시작하려면 키를 변경하거나
  볼륨을 삭제하세요.
- **`tuist-` 키는 Tuist에 할당** 관리되는 캐시는 다음으로 시작하는 키를 사용합니다
  `tuist-`이므로, 자체 볼륨에는 다른 이름을 선택하세요.

Linux에서는 경로가 일반 디렉터리로 마운트되므로, 도구는 일반적인 위치인
`deps`,, `_build`, `node_modules` 등을 사용할 수 있습니다. 일반적인 `.gitignore` 규칙을 유지하세요.
macOS에서는 경로가 심볼릭 링크입니다. `~/.npm`과 같은 다운로드 캐시를 사용하거나,;
`node_modules` 및 캐시 디렉터리를 대체하는 도구는
지원되지 않습니다. `.gitignore`에서 슬래시로 끝나지 않는 워크스페이스 링크는 무시하세요..

## 변경 사항 저장 {#saving-changes}

관리되는 캐시 및 사용자 지정 볼륨은 다음 리포지토리의 성공적인 작업 변경 사항을
모든 브랜치에 대해 저장합니다:

| 제공 업체 | 변경 사항을 저장하는 작업 |
| --- | --- |
| GitHub Actions | 리포지토리 자체의 푸시, 예약, 수동 디스패치, 풀 리퀘스트 및 머지 큐 작업 |
| Buildkite | 풀 리퀘스트를 포함한 파이프라인 리포지토리의 웹훅 및 예약 빌드 |
| GitLab CI | 프로젝트의 푸시, 스케줄 및 웹 파이프라인, 그리고 연결에 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">API 액세스 토큰</.localized_link>이 있는 경우 자체 병합 요청의 파이프라인 |

다른 작업도 캐시를 사용할 수 있지만 변경 사항은 폐기됩니다. 여기에는 다음이 포함됩니다.
포크 풀 리퀘스트, 포크의 풀 리퀘스트를 빌드하는 머지 큐 작업,
`pull_request_target` 작업, 다음에서 시작된 Buildkite 빌드
API 또는 대시보드, 포크의 GitLab 머지 리퀘스트, 머지 트레인
이를 빌드하는 파이프라인, API 액세스 토큰이 없는 GitLab 머지 리퀘스트, 그리고 Buildkite 및 GitLab 태그 빌드. GitHub Actions에서,
태그 푸시의 작업은 브랜치 푸시의 작업처럼 저장됩니다. 볼륨을 변경하지 않는 작업은 저장된
버전을 그대로 유지합니다. 러너 프로필에서 저장할 브랜치를 제한할 수 있습니다. 다음을 참조하세요.
[저장할 브랜치 선택](#choose-which-branches-save).

동시 실행되는 작업은 독립적으로 작동하며, 서로 다른 작업의 변경 사항은 병합되지 않습니다.
자격 증명이나 대체 불가능한 데이터를 절대 캐시하지 마세요.

### 저장할 브랜치 선택 {#choose-which-branches-save}

관리 캐시 및 사용자 지정 볼륨을 저장할 브랜치를 변경할 수 있습니다. 다음을 엽니다.
**Runners → Profiles**, 작업에서 사용하는 프로필을 편집하고 다음을 펼칩니다. **캐시 저장
다음에서**. 작업은 요청한 프로필을 사용합니다. GitHub Actions의 `runs-on:`,
Buildkite의 큐, 또는 GitLab CI의 `tags:`. 설정은 해당 프로필의
볼륨에 적용되며, 이후에 생성된 볼륨도 포함됩니다.

![캐시 저장 위치 섹션이 펼쳐진 러너 프로필 양식. Default branch가 켜져 있고 develop 및 release/* 가 추가 브랜치로 추가된 상태](/images/guides/features/runners/save-cache-from.png)

기본적으로 리포지토리의 모든 성공적인 작업은 변경 사항을 저장합니다. 다음에서만 저장하려면
일부 브랜치에서만 저장하려면 다음을 켭니다. **특정 브랜치로 제한**:

- **기본 브랜치** 을(를) 켜면 각 리포지토리의 기본 브랜치에 있는 작업이 저장됩니다. 다음을
  을(를) 끄면 추가 브랜치에서만 저장됩니다.
- 다음 아래 **추가 브랜치**, 에 저장할 브랜치 이름을 최대 20개까지 추가합니다. 다음을
  `*`를 와일드카드로 사용하세요. `release/*`는 `release/1.0`과 일치합니다..

다음에 나열된 작업은 [변경 사항 저장](#saving-changes) 다음 조건이 충족될 때 변경 사항을 저장합니다.
브랜치가 일치하는 경우. GitHub Actions 푸시 및 수동 디스패치 실행에서 이름이 일치하는 태그도
일치하는 것으로 간주됩니다.

다음과 함께 **특정 브랜치로 제한** 실행 시, GitHub Actions 병합 대기열 작업은 오직
추가 브랜치가 `gh-readonly-queue/*`과 같이 대기열을 지정할 때이며, `*`
만으로는 포함되지 않습니다. 빌드할 대기열의 풀 리퀘스트 중 하나라도
포크에서 온 경우, 또는 Tuist가 GitHub에서
포크에서 온 것이 없음을 확인할 수 없는 경우에는 아무것도 저장하지 않습니다.

다른 브랜치의 작업도 캐시를 사용할 수 있지만 변경 사항은
폐기됩니다. 포크 풀 리퀘스트와 같이 절대 저장하지 않는 작업은 일치하는 브랜치에서도 저장하지
않습니다. 이러한 설정을 제한하거나 프로필을 삭제하면
더 이상 허용하지 않는 대기 중인 변경사항을 폐기하며, 삭제된 프로필은
모든 브랜치에서 저장하는 방식으로 폴백합니다.

## 용량 및 보존 {#capacity-and-retention}

Xcode 캐시의 초기 용량은 **30GB**. 모듈 캐시, Gradle 캐시 및
각 커스텀 볼륨의 초기 용량은 **20GB**. 캐시나 볼륨에 크기를 설정하여
다른 용량을 지정할 수 있으며, `1gb`에서 `100gb` 사이의 정수 GB 단위여야 합니다.:

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    size: 50gb
- uses: tuist/module-cache@v1
  with:
    size: 40gb
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      size: 50gb
  - tuist/module-cache#v1:
      size: 40gb
```

```yaml [GitLab CI]
build:
  variables:
    TUIST_XCODE_CACHE_SIZE: 50gb
    TUIST_MODULE_CACHE_SIZE: 40gb
```
<!-- -->
:::

Gradle 캐시와 커스텀 볼륨은 동일한 `size` 입력을 받습니다.
(GitLab CI에서 `TUIST_GRADLE_CACHE_SIZE` 및 `TUIST_VOLUME_SIZE`, `--size`는
`tuist-cache-volume`).
더 큰 크기는 다음 작업부터 볼륨의 내용을 유지하면서 볼륨을 확장합니다.
더 작은 크기는 볼륨이 다음에 삭제되거나 만료된 후 적용됩니다. 작업에서
동일한 캐시에 대해 서로 다른 크기를 요청하면 가장 큰 크기가 적용되므로, 각 크기를
한 곳에서 선언하세요.

모두 **작업 마운트 없이 7일**, 경과 후 만료되며, 다음 작업은
만료 후 빈 볼륨으로 시작합니다. Tuist는 Xcode 및 모듈
캐시를 용량에 맞게 정리하며, Gradle 캐시 단계에서는 Gradle이
각 작업의 첫 빌드 이후 7일 동안 사용되지 않은 항목

커스텀 볼륨은 오래된 의존성을 자동으로 정리하지 않습니다. 도구의 정리 설정을 사용하여
볼륨을 작게 유지하세요. 가득 찬 볼륨에 대한 쓰기는 작업을 실패시킬 수 있습니다. 저장된
내용이 **80%** 에 도달하고 작업에서 공간이 부족해지면,
다음 작업은 빈 볼륨으로 시작하며 해당 변경사항은 새로운
저장 상태로 시작됩니다.

## 볼륨 검사 및 삭제 {#inspecting-and-clearing-volumes}

열기 **러너 → 볼륨** 사용된 공간, 캐시 히트율 및 작업 기록을 확인하세요.
Xcode, 모듈 및 Gradle 캐시도 여기에 표시됩니다.

계정 관리자는 **볼륨 삭제** 를 선택하여 볼륨과 해당
저장된 내용을 제거할 수 있습니다. 실행 중인 작업은 자체 사본을 유지하지만 이를 다시 저장할 수는 없으며,
동일한 키를 사용하는 다음 작업은 빈 볼륨으로 시작합니다.
삭제된 볼륨은 더 이상 목록에 표시되지 않습니다.

터미널이나 워크플로에서 볼륨을 삭제하려면 해당 ID를 조회하여 다음에 전달합니다.
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

같은 작업은 다음을 통해서도 수행할 수 있습니다.
[API](https://tuist.dev/api/docs#tag/runners) `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}`로
그리고 [MCP 서버](/guides/features/agentic-coding/mcp) 다음으로
`delete_runner_volume`. 이 모든 방법에는 계정 관리 권한이나 토큰이
`account:runners:write` 스코프가 필요합니다.
