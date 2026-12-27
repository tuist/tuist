---
{
  "title": "생성된 Xcode 프로젝트",
  "titleTemplate": ":title · 시작하기 · 가이드 · Tuist",
  "description": "모듈식 Xcode 프로젝트를 선언적 Swift로 압축하여 모듈 캐싱, 선택적 테스팅, 패키지 레지스트리, 그리고 그래프 기반의 빌드 및 테스트 인사이트를 활용하세요."
}
---
# 생성된 Xcode 프로젝트 {#generated-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/generated-xcode-project
```

:::

Tuist가 Swift 매니페스트에서 Xcode 프로젝트를 설명하고 생성하도록 하려면 이 경로를 따르세요. 생성된 프로젝트는 모듈식 Xcode 프로젝트의 복잡성을 간결하고 선언적인 그래프 설명으로 압축합니다. 또한 모듈 캐시와 선택적 테스팅을 위한 엄격한 요구 사항이기도 합니다.

아래의 각 섹션은 현재 부족한 점으로 시작하여, 그 격차를 채워주는 기능을 안내합니다.

## 사전 준비 사항

- Xcode가 설치된 macOS.
- <.localized_link href="/guides/install-tuist">Tuist 명령줄 인터페이스</.localized_link>.

## 프로젝트 생성

에이전트 기반 설정의 경우, `build_system: "xcode"`를 사용하여 <.localized_link href="/guides/get-started#account-and-project">MCP 계정 및 프로젝트 생성</.localized_link>을 따르세요.; `generated-xcode`는 MCP 빌드 시스템 값이 아닌 CLI 스캐폴딩 선택 사항입니다. Mac에서는 빈 디렉터리에서 로컬 프로젝트를 별도로 스캐폴딩하세요:

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --no-server
```

반환된 `account/project`를 생성된 `Tuist.swift`의 `fullHandle`로 설정하고, `project: .tuist()` 및 다른 옵션은 유지하세요. 다른 Tuist 서버를 사용하려면 여기에 `url`을 설정하세요. 네이티브 빌드 인증을 위해 승인된 `TUIST_TOKEN` 또는 지원되는 워크로드 ID를 제공하세요. MCP 인증은 CLI에 로그인하지 않습니다. `tuist generate --no-open`과 리포지토리의 빌드/테스트 명령으로 계속 진행하세요. macOS와 Tuist CLI는 여전히 필요하지만, 빌드 자격 증명이 있으면 브라우저 로그인은 필요하지 않습니다.

대신 대화형 설정을 사용하려면:

가장 빠르게 작동하는 것을 확인하려면 새 프로젝트를 생성하세요. 빈 디렉터리에서 `tuist init`을 실행하고 다음을 선택하세요. **생성된 프로젝트 생성**, 플랫폼을 선택하고, 이름을 확인한 다음, 인증 후 프로젝트를 소유할 계정을 선택하세요.

```bash
mkdir MyApp && cd MyApp
tuist init
```

MCP 대신 CLI 프로비저닝을 선택하는 경우, 먼저 CLI를 인증한 다음 비대화형 양식을 사용하세요:

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --account <account>
```

init이 완료되면 `tuist generate`를 실행하세요. Tuist는 매니페스트 옆에 `.xcworkspace`를 작성하고 Xcode에서 엽니다. 타겟을 빌드하고 실행하세요. 시뮬레이터에서 예제 앱이 실행되는 것을 확인할 수 있습니다.

이것이 '연결됨 + 생성 중' 상태입니다. 아래의 모든 내용은 선택 사항이며 독립적입니다.

기존 앱을 이전하는 경우, 먼저 다음을 사용하여 연결하고 [Xcode 프로젝트 마이그레이션 가이드](https://tuist.dev/en/docs/guides/features/projects/adoption/migrate/xcode-project), 그런 다음 여기로 돌아와 문제에 맞는 섹션을 계속 진행하세요.

## 프로젝트 생성

`.xcodeproj`는 앱의 구조를 XML로 묶습니다. 파일 참조, 빌드 단계, 타겟 의존성, 스킴, 빌드 설정이 모두 같은 트리에 포함되어 있어 그래프를 그래프로 추론할 수 있는 기본 요소가 없습니다. 프로젝트가 커질수록 이 구조를 머릿속에 파악하기 어려워지며, Xcode는 변경 사항이 없을 때 해시하여 작업을 건너뛸 수 있도록 도구가 사용할 수 있는 안정적인 핸들을 제공하지 않습니다.

생성된 프로젝트는 그래프를 선언적 Swift로 압축합니다. `Project.swift`는 타겟, 종속성, 리소스를 직접 설명하며, Tuist는 그 이면에 그래프의 안정적인 모델을 유지합니다. 이 모델은 아래 섹션의 기능을 가능하게 합니다. 모듈 캐싱은 이를 해시하여 바이너리를 재사용하고, 선택적 테스팅은 이를 해시하여 입력이 변경되지 않은 테스트를 건너뜁니다.

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            sources: ["MyApp/Sources/**"],
            dependencies: []
        )
    ]
)
```

각 `tuist generate`는 매니페스트에서 결정론적 워크스페이스를 생성합니다. `.xcodeproj`와 `.xcworkspace`를 `.gitignore`에 추가하세요..

## 모듈 캐시

모듈식 Xcode 프로젝트를 처음부터 컴파일하는 것은 머신별 비용입니다. 각 팀원과 각 CI 러너는 동일한 오브젝트 파일의 사본을 각자 생성합니다. Xcode 컴파일 캐시는 내부 루프를 단축하지만 모든 타겟의 머신별 빌드를 제거하지는 못하며, 전체 프레임워크를 미리 빌드된 바이너리로 대체할 수도 없습니다.

모듈 캐시는 이를 수행합니다. 그래프의 모든 캐시 가능한 종속성(프레임워크, 라이브러리, 번들)을 한 번 빌드하고, 타겟 입력의 해시 값에 대해 결과 바이너리를 저장한 다음, 후속 생성에서 타겟을 해당 바이너리로 교체합니다. 변경되지 않은 모듈은 더 이상 컴파일되지 않습니다:

```bash
tuist cache
```

첫 번째 실행은 모든 것을 컴파일하고 바이너리를 계정에 업로드합니다. 다음 `tuist generate`에서 변경되지 않은 종속성은 캐시된 바이너리로 교체되며, Xcode는 소스에서 컴파일하는 대신 `.xcframework`에 대해 링크합니다.

## 선택적 테스팅

`xcodebuild test`는 변경 사항이 어떤 테스트에 영향을 미치는지 알지 못하므로, CI는 모든 푸시마다 전체 테스트 스위트를 실행합니다. 테스트 스위트가 커질수록 실제로 실행해야 하는 테스트와 실행되는 테스트 사이의 격차는 몇 분에서 수십 분으로 늘어납니다.

선택적 테스팅은 마지막 성공적인 테스트 실행 이후 변경된 사항의 영향을 받는 테스트만 실행합니다. 프로젝트 그래프와 모듈 캐시가 의존하는 동일한 해싱 알고리즘을 사용합니다:

```bash
tuist test
```

첫 번째 `tuist test`는 모든 것을 실행하고 타겟별 해시를 영구 저장합니다. 후속 실행은 입력이 변경되지 않은 타겟을 건너뜁니다. `xcodebuild test` 대신 `tuist test`를 CI로 이동하면 피드백이 몇 분 대신 몇 초 만에 전달됩니다.

## 패키지 레지스트리

Swift Package Manager는 패키지가 레지스트리가 아닌 URL로 주소 지정되기 때문에 각 패키지의 git 기록을 깊이 복제하여 종속성을 해결합니다. 수십 개의 전이적 패키지가 있는 프로젝트에서는 클린 체크아웃 시 해결에 몇 분씩 걸리며, 모든 CI 작업마다 반복됩니다.

Tuist Package Registry는 Swift Package Index가 추적하는 것과 동일한 패키지를 제공하지만, 실제 레지스트리로 작동하여 SwiftPM이 실제로 필요한 커밋만 가져옵니다. `Tuist.swift`에서 `registryEnabled: true`를 설정하여 한 번만 활성화하세요.:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

다시 생성하세요. 패키지 해결 시간이 몇 분에서 몇 초로 단축됩니다.

## 빌드 인사이트

Xcode는 로그와 빌드 보고서에 타겟별 빌드 소요 시간을 기록합니다. 이 중 어느 것도 실행 간 또는 머신 간에 집계되지 않으므로, 빌드 시간 저하는 보통 전체 CI 속도 저하로만 나타납니다.

빌드 인사이트는 생성된 스킴의 모든 빌드 소요 시간과 단계별 시간을 자동으로 기록합니다. 추가로 설정할 것이 없습니다. 대시보드의 **빌드** 탭에서 다음 `tuist generate` 및 빌드 사이클 결과를 확인하세요.

## 테스트 인사이트

Xcode는 테스트 실행마다 개별 테스트 결과를 한 번에 하나씩 보고합니다. 실제로 필요한 교차 실행 신호, 즉 불안정한 테스트 비율, 주별 소요 시간, 실패하는 시뮬레이터 변형 등은 집계하지 않습니다.

테스트 인사이트는 생성된 스킴의 모든 테스트 결과와 소요 시간을 자동으로 기록하고 실행 간 결과를 종합해 분석합니다. 불안정한 테스트, 느린 테스트, 실패는 대시보드의 **테스트** 탭에 표시됩니다. 불안정한 테스트가 누적되면 대시보드에서 격리하여 병합 차단을 방지하세요.

## 팀과 함께하기

모듈 캐시와 선택적 테스팅은 모든 팀원이 동일한 공유 환경에서 작업할 때 가장 큰 효과를 발휘합니다. 대시보드의 계정 설정에서 팀원을 조직에 초대하고, <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>(Google, Okta, Microsoft)을 설정하여 각자가 `tuist auth login`을 실행할 필요 없이 클릭 한 번으로 온보딩을 완료할 수 있도록 하세요..
