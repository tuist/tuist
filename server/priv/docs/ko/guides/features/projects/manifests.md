---
{
  "title": "매니페스트",
  "titleTemplate": ":title · 프로젝트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 프로젝트, 워크스페이스 및 생성 구성을 정의하는 매니페스트 파일입니다."
}
---
# 매니페스트 {#manifests}

Tuist는 기본적으로 Swift 파일을 사용하여 프로젝트와 워크스페이스를 정의하고 생성 프로세스를 구성합니다. 이 파일들은 **매니페스트 파일** 이라고 문서 전체에서 부릅니다.

Swift를 사용하기로 한 결정은 [Swift Package Manager](https://www.swift.org/documentation/package-manager/)의 영향을 받았습니다. 이 역시 Swift 파일을 사용하여 패키지를 정의합니다. Swift를 사용하면 컴파일러를 활용해 내용의 정확성을 검증하고 여러 매니페스트 파일 간에 코드를 재사용할 수 있으며, 구문 강조, 자동 완성, 유효성 검사를 통해 Xcode에서 최상의 편집 환경을 제공할 수 있습니다.

> [!NOTE]
> **캐싱**
>
> 매니페스트 파일은 컴파일해야 하는 Swift 파일이므로, Tuist는 파싱 프로세스의 속도를 높이기 위해 컴파일 결과를 캐시합니다. 따라서 Tuist를 처음 실행할 때는 프로젝트 생성에 시간이 조금 더 걸릴 수 있습니다. 이후 실행부터는 더 빨라집니다.


## Project.swift {#projectswift}

해당 [`Project.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/project) 매니페스트는 Xcode 프로젝트를 선언합니다. 프로젝트는 매니페스트 파일이 위치한 동일한 디렉터리에 `name` 속성에 명시된 이름으로 생성됩니다.

```swift
// Project.swift
let project = Project(
    name: "App",
    targets: [
        // ....
    ]
)
```


> [!WARNING]
> **루트 변수**
>
> 매니페스트의 루트에 위치할 수 있는 유일한 변수는 `let project = Project(...)`입니다. 매니페스트의 여러 부분에서 코드를 재사용해야 하는 경우 Swift 함수를 사용할 수 있습니다.


## Workspace.swift {#workspaceswift}

기본적으로 Tuist는 [Xcode Workspace를](https://developer.apple.com/documentation/xcode/projects-and-workspaces) 생성하며, 여기에는 생성 중인 프로젝트와 해당 의존성의 프로젝트가 포함됩니다. 어떤 이유로든 워크스페이스를 커스터마이징하여 추가 프로젝트를 포함하거나 파일과 그룹을 추가하려면 [`Workspace.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/workspace) 매니페스트를 정의하면 됩니다.

```swift
// Workspace.swift
import ProjectDescription

let workspace = Workspace(
    name: "App-Workspace",
    projects: [
        "./App", // Path to directory containing the Project.swift file
    ]
)
```

> [!NOTE]
> Tuist는 의존성 그래프를 해결하고 워크스페이스에 의존성의 프로젝트를 포함합니다. 수동으로 포함할 필요가 없습니다. 이는 빌드 시스템이 의존성을 올바르게 해결하는 데 필요합니다.


### 멀티 프로젝트 또는 모노 프로젝트 {#multi-or-monoproject}

워크스페이스에서 단일 프로젝트를 사용할지 여러 프로젝트를 사용할지에 대한 질문이 자주 제기됩니다. Tuist가 없는 세계에서는 모노 프로젝트 설정이 빈번한 Git 충돌을 유발할 수 있으므로 워크스페이스 사용이 권장됩니다. 그러나 Tuist로 생성된 Xcode 프로젝트를 Git 저장소에 포함하는 것은 권장하지 않으므로 Git 충돌은 문제가 되지 않습니다. 따라서 워크스페이스에서 단일 프로젝트를 사용할지 여러 프로젝트를 사용할지는 여러분의 선택에 달려 있습니다.

Tuist 프로젝트에서는 콜드 생성 시간이 더 빠르고(컴파일해야 할 매니페스트 파일이 적음) <.localized_link href="/guides/features/projects/code-sharing">프로젝트 설명 헬퍼</.localized_link>를 캡슐화 단위로 활용하기 때문에 모노 프로젝트를 선호합니다. 하지만 애플리케이션의 서로 다른 도메인을 표현하기 위해 Xcode 프로젝트를 캡슐화 단위로 사용하고 싶을 수 있으며, 이는 Xcode의 권장 프로젝트 구조와 더 밀접하게 일치합니다.

## Tuist.swift {#tuistswift}

Tuist는 프로젝트 구성을 간소화하기 위해 <.localized_link href="/contributors/principles#default-to-conventions">합리적인 기본값</.localized_link>을 제공합니다. 하지만 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 프로젝트 루트에 매니페스트를 정의하여 구성을 커스터마이징할 수 있으며, 이는 Tuist가 프로젝트의 루트를 결정하는 데 사용됩니다.

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(generationOptions: .options(registryEnabled: true))
)
```
