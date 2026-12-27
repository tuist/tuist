---
{
  "title": "모범 사례",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuist로 생성된 프로젝트를 다룰 때의 모범 사례를 알아봅니다."
}
---
# 모범 사례 {#best-practices}

다양한 팀과 프로젝트를 진행하며 Tuist와 Xcode 프로젝트 작업 시 따르는 것을 권장하는 모범 사례를 정리했습니다. 이 사례들은 필수는 아니지만, 프로젝트를 더 쉽게 유지보수하고 확장할 수 있도록 구조를 잡는 데 도움이 됩니다.

## Xcode {#xcode}

### 권장하지 않는 패턴 {#discouraged-patterns}

#### 원격 환경을 모델링하기 위한 구성 {#configurations-to-model-remote-environments}

많은 조직에서 다양한 원격 환경을 모델링하기 위해 빌드 구성을 사용하지만(예: `Debug-Production` 또는 `Release-Canary`), 이 방식에는 몇 가지 단점이 있습니다.

- **불일치:** 그래프 전체에 구성 불일치가 존재하면, 빌드 시스템이 일부 타겟에 대해 잘못된 구성을 사용할 수 있습니다.
- **복잡성:** 프로젝트에 추론하고 유지보수하기 어려운 긴 로컬 구성 및 원격 환경 목록이 남을 수 있습니다.

빌드 구성은 다양한 빌드 설정을 반영하도록 설계되었으며, 프로젝트는 보통 `Debug`와 `Release` 이상을 필요로 하지 않습니다. 다양한 환경을 모델링해야 하는 필요성은 다음과 같이 다른 방법으로 해결할 수 있습니다.

- **Debug 빌드:** 개발 중에 접근해야 하는 모든 구성(예: 엔드포인트)을 앱에 포함하고 런타임에 전환할 수 있습니다. 전환은 스키마 실행 환경 변수를 사용하거나 앱 내 UI를 통해 이루어질 수 있습니다.
- **Release 빌드:** Release의 경우, 해당 Release 빌드에 바인딩된 구성만 포함하고 컴파일러 지시문을 사용하여 구성을 전환하는 런타임 로직은 포함하지 않을 수 있습니다.

> [!NOTE]
> **비표준 구성**
>
> Tuist는 비표준 구성을 지원하며 기본 Xcode 프로젝트보다 쉽게 관리할 수 있게 해주지만, 의존성 그래프 전체에서 구성이 일관되지 않으면 경고가 발생합니다. 이는 빌드 안정성을 보장하고 구성 관련 문제를 방지하는 데 도움이 됩니다.


## 생성된 프로젝트

### 빌드 가능한 폴더

Tuist 4.62.0에서 다음에 대한 지원을 추가했습니다 **빌드 가능한 폴더** (Xcode의 동기화된 그룹)는 병합 충돌을 줄이기 위해 Xcode 16에 도입된 기능입니다.

Tuist의 와일드카드 패턴(예: `Sources/**/*.swift`)은 이미 생성된 프로젝트에서 병합 충돌을 제거하지만, 빌드 가능한 폴더는 다음과 같은 추가 이점을 제공합니다.

- **자동 동기화**: 프로젝트 구조가 파일 시스템과 동기화 상태로 유지되어 파일을 추가하거나 제거할 때 다시 생성할 필요가 없습니다.
- **AI 친화적 워크플로**: 코딩 어시스턴트와 에이전트가 프로젝트 재생성을 트리거하지 않고도 코드베이스를 수정할 수 있습니다.
- **더 단순한 구성**: 명시적인 파일 목록을 관리하는 대신 폴더 경로를 정의합니다.

보다 간소화된 개발 환경을 위해 기존의 `Target.sources` 및 `Target.resources` 속성 대신 빌드 가능한 폴더를 도입하는 것을 권장합니다.

::: code-group

```swift [With buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  buildableFolders: ["App/Sources", "App/Resources"]
)
```

```swift [Without buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  sources: ["App/Sources/**"],
  resources: ["App/Resources/**"]
)
```
<!-- -->
:::

### 의존성

#### CI에서 해결된 버전 강제

CI에서 Swift Package Manager 의존성을 설치할 때, 결정론적 빌드를 보장하기 위해 `--force-resolved-versions` 플래그를 사용하는 것을 권장합니다.

```bash
tuist install --force-resolved-versions
```

이 플래그는 `Package.resolved`에 고정된 정확한 버전을 사용하여 의존성이 해결되도록 보장하며, 의존성 해결의 비결정론성으로 인한 문제를 제거합니다. 이는 재현 가능한 빌드가 중요한 CI 환경에서 특히 중요합니다.

#### GitHub Actions에서 캐시된 의존성 설치 {#dependency-cache-volumes}

생성된 프로젝트의 경우 다음을 사용하세요. [tuist/install](https://github.com/tuist/install) `Package.resolved`에 고정된 의존성을 설치하고 실행 간에 캐시합니다. Tuist Runner에서는 <.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link>을, 다른 runner에서는 GitHub 캐시를 자동으로 사용합니다.

```yaml
name: Generate project
on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  generate:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v4
      - uses: tuist/install@v1
      - run: tuist generate --no-open
```

하위 디렉터리에 있는 프로젝트의 경우, 체크아웃 기준 상대 경로를 전달합니다:

```yaml
- uses: tuist/install@v1
  with:
    path: apps/ios
```

자세한 내용은 [액션 레퍼런스](https://github.com/tuist/install#usage) 에서 추가 옵션을 확인하세요.

### 에이전트 코딩과 Worktree {#agentic-coding-and-worktrees}

코딩 에이전트와 인간 기여자가 점점 더 병렬로 작업합니다. 개발자는 리뷰 중인 기능에 대해 Worktree를 열어두고, 하나 이상의 에이전트는 형제 Worktree에서 각자의 브랜치로 반복 작업을 수행합니다. 몇 가지 프로젝트 설정을 통해 이 과정을 훨씬 원활하게 만들 수 있습니다.

#### 에이전트 기반 편집에 빌드 가능한 폴더 사용 {#worktrees-buildable-folders}

에이전트가 파일을 추가하거나 제거할 때, `Project.swift`의 파일 목록에 의존하는 모든 항목은 프로젝트가 다시 빌드되기 전에 `tuist generate`를 실행해야 합니다. [빌드 가능한 폴더](#buildable-folders) 는 이 책임을 Xcode의 동기화된 그룹으로 위임하여 파일 트리 편집 시 재생성이 트리거되지 않도록 합니다.

이를 `generated-projects` <.localized_link href="/guides/features/agentic-coding/skills">스킬</.localized_link>과 함께 사용하면, 에이전트가 Tuist 프로젝트의 실무 워크플로를 학습할 수 있습니다.

#### Worktree별로 캐시를 격리하지 않기 {#worktrees-shared-cache}

Tuist는 <.localized_link href="/cli/directories">XDG Base Directory Specification</.localized_link>을 따르므로, 기본적으로 동일한 머신의 모든 워크트리가 `~/.cache/tuist`와 `~/.local/state/tuist`를 공유합니다. 이것이 바로 원하는 동작입니다. 한 워크트리에서 컴파일된 헬퍼, 다른 워크트리에서 다운로드된 플러그인, 세 번째 워크트리에서 가져온 모듈 캐시 바이너리 모두 재사용할 수 있습니다.

여러 Worktree에서 `tuist`를 동시에 호출해도 병렬로 안전하게 실행할 수 있습니다. 격리가 특별히 필요한 경우가 아니라면 `TUIST_XDG_CACHE_HOME`을 Worktree 로컬 경로로 지정하지 마세요. 그렇게 하면 모든 Worktree에서 헬퍼, 플러그인, 바이너리를 다시 워밍업해야 합니다.

#### Worktree별로 SwiftPM scratch 유지 {#worktrees-swiftpm-scratch}

Swift Package Manager에는 자체 경로 제어 기능이 있습니다. `--scratch-path`는 변경 가능한 작업 상태이며 기본값은 `.build`인 반면, `--cache-path`는 공유 캐시 디렉터리입니다. 여러 Worktree가 활성화된 경우 이 두 경로를 동일하게 취급해서는 안 됩니다.

Tuist의 기본 `tuist install` 동작은 이미 SwiftPM scratch를 패키지 디렉터리 아래에 유지하므로, 각 Worktree는 자체 `.build`를 갖게 됩니다. 이러한 격리를 유지하세요. 단일 공유 SwiftPM scratch 디렉터리는 관련 없는 브랜치의 체크아웃, 빌드 중간 파일, 플러그인, 매크로 및 잠금 파일을 혼합할 수 있습니다.

`tuist install -- ...` 또는 `Tuist.swift`의 `installOptions`를 통해 SwiftPM 인수를 전달하는 경우, 더 빠른 의존성 가져오기를 원한다면 `--cache-path`를 공유하되 `--scratch-path`는 설정하지 않거나 Worktree 로컬 디렉터리를 가리키도록 설정하세요:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        installOptions: .options(
            passthroughSwiftPackageManagerArguments: [
                "--cache-path",
                "/Users/Shared/swiftpm/cache/xcode-16-macos",
            ]
        )
    )
)
```

캐시 경로가 Xcode, Swift 툴체인 또는 플랫폼에 따라 달라져야 하는 경우 래퍼 또는 CI 환경 변수를 사용하세요. 공유 `--scratch-path`를 저장소에 커밋하지 마세요.

단일 Worktree에서만 의존성 상태가 손상된 것처럼 보인다면 해당 Worktree의 `.build` 디렉터리를 삭제하고 `tuist install`을 다시 실행하세요. 공유 SwiftPM 캐시 자체가 여러 Worktree에서 의심스러워 보인다면, 의존성을 다시 설치하기 전에 `swift package purge-cache`를 사용하세요.

#### 모듈 캐시 활용 {#worktrees-module-cache}

<.localized_link href="/guides/features/cache/module-cache">모듈 캐시</.localized_link> 덕분에 병렬 워크트리를 효율적으로 활용할 수 있습니다. Tuist는 각 타겟에 대해 결정론적인 <.localized_link href="/guides/features/projects/hashing">해시</.localized_link>를 계산하므로, 대부분의 히스토리를 공유하는 브랜치를 가리키는 두 워크트리는 동일한 바이너리를 캐시 히트하게 됩니다. CI에서 `main` 브랜치에 커밋할 때마다 `tuist cache`를 실행하세요. 로컬에서는 각 워크트리에서 `tuist generate`를 실행해 캐시에서 가져올 수 있는 모든 것을 가져오고, 현재 브랜치에서 실제로 변경한 부분만 빌드합니다.

캐시 히트를 기대했음에도 Worktree가 소스 빌드로 폴백하는 경우, <.localized_link href="/guides/features/projects/hashing#debugging">해싱 디버깅 단계</.localized_link>를 따르세요. 결정론적이지 않은 해시(일반적으로 프로젝트의 절대 경로로 인해 발생)가 가장 흔한 원인이며, 두 Worktree를 비교할 때 명확하게 드러납니다.

#### 레지스트리로 Swift Package 의존성 해결 속도 향상 {#worktrees-registry}

각 Worktree는 Swift 패키지를 독립적으로 해결합니다. 의존성 그래프가 큰 프로젝트에서는 이 시간이 빠르게 누적됩니다. 다음으로 전환하면 <.localized_link href="/guides/features/package-registries/swift">Tuist Registry</.localized_link> 를 사용하면 git 히스토리를 다시 복제하지 않아도 되어 의존성 해결 시간을 몇 분에서 몇 초로 단축할 수 있습니다.

#### 에이전트에게 프로젝트 인사이트 제공 {#worktrees-mcp}

여러 워크트리에서 빌드와 테스트가 실행될 때, 에이전트가 수행할 수 있는 가장 유용한 작업은 추론하는 것입니다 *어떤* 실행이 회귀했는지, 어떤 테스트가 불안정한지, 또는 번들 크기가 어떻게 변경되었는지입니다. Tuist는 이 데이터를 다음을 통해 제공합니다 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 서버</.localized_link> 및 <.localized_link href="/guides/features/agentic-coding/skills">Skills</.localized_link> 패키지를 활용하세요. 워크플로당 하나만 선택해 일관되게 사용해야 합니다. 동일한 작업에 둘을 혼용하면 에이전트의 동작이 일관되지 않을 수 있습니다.

## 관련 {#related}

읽어보기 [Monzo가 Tuist로 성장하는 모듈형 프로젝트를 일관되게 유지하는 방법](https://tuist.dev/customers/monzo) 대규모로 생성된 프로젝트를 적용한 팀의 경험에 대해 알아보세요.
