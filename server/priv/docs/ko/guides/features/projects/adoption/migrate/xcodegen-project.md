---
{
  "title": "XcodeGen 프로젝트 마이그레이션",
  "titleTemplate": ":title · 마이그레이션 · 도입 · 프로젝트 · 기능 · 가이드 · Tuist",
  "description": "XcodeGen에서 Tuist로 프로젝트를 마이그레이션하는 방법을 알아보세요."
}
---
# XcodeGen 프로젝트 마이그레이션 {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 은 YAML을 [설정 형식으로](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) 사용하여 Xcode 프로젝트를 정의합니다. 많은 조직이 **Xcode 프로젝트 작업 시 자주 발생하는 Git 충돌을 피하기 위해 이를 도입했습니다.** 하지만 잦은 Git 충돌은 조직이 겪는 많은 문제 중 하나일 뿐입니다. Xcode는 개발자에게 많은 복잡성과 암시적 구성을 노출하여 대규모로 프로젝트를 유지 관리하고 최적화하기 어렵게 만듭니다. XcodeGen은 설계상 이 부분에서 부족함이 있는데, 이는 Xcode 프로젝트를 생성하는 도구이지 프로젝트 관리자가 아니기 때문입니다. Xcode 프로젝트 생성 이상의 도움을 주는 도구가 필요하다면 Tuist를 고려해 볼 수 있습니다. Tuist를 사용하기 위해 반드시 마이그레이션할 필요는 없습니다. [XcodeGen vs Tuist](https://tuist.dev/compare/xcodegen) 에서는 Xcode 캐시 및 빌드 인사이트와 같은 기능 중 XcodeGen 프로젝트에서 작동하는 기능과 마이그레이션이 필요한 시기에 대해 설명합니다.

> [!TIP]
> **YAML 대신 Swift**
>
> 많은 조직이 구성 형식으로 Swift를 사용한다는 점에서 프로젝트 생성 도구로서도 Tuist를 선호합니다. Swift는 개발자들에게 친숙한 프로그래밍 언어이며, Xcode의 자동 완성, 타입 검사, 유효성 검사 기능을 사용할 수 있는 편의성을 제공합니다.


다음은 XcodeGen에서 Tuist로 프로젝트를 마이그레이션하는 데 도움이 되는 고려 사항과 가이드라인입니다.

## 프로젝트 생성 {#project-generation}

Tuist와 XcodeGen 모두 프로젝트 선언을 Xcode 프로젝트 및 워크스페이스로 변환하는 `generate` 명령어를 제공합니다.

::: code-group

```bash [XcodeGen]
xcodegen generate
```

```bash [Tuist]
tuist generate
```
<!-- -->
:::

차이는 편집 경험에 있습니다. Tuist에서는 `tuist edit` 명령어를 실행하여 즉시 Xcode 프로젝트를 생성할 수 있으며, 이를 열어 바로 작업을 시작할 수 있습니다. 이는 프로젝트에 빠른 변경 사항을 적용하려는 경우에 특히 유용합니다.

## `project.yaml` {#projectyaml}

XcodeGen의 `project.yaml` 설명 파일은 `Project.swift`가 됩니다. 또한, `Workspace.swift`를 사용하여 워크스페이스에서 프로젝트가 그룹화되는 방식을 사용자 정의할 수 있습니다. 다른 프로젝트의 타겟을 참조하는 타겟을 포함한 프로젝트 `Project.swift`를 가질 수도 있습니다. 이러한 경우 Tuist는 모든 프로젝트를 포함하는 Xcode 워크스페이스를 생성합니다.

::: code-group

```bash [XcodeGen directory structure]
/
  project.yaml
```

```bash [Tuist directory structure]
/
  Tuist.swift
  Project.swift
  Workspace.swift
```
<!-- -->
:::

> [!TIP]
> **Xcode의 언어**
>
> XcodeGen과 Tuist 모두 Xcode의 언어와 개념을 수용합니다. 하지만 Tuist의 Swift 기반 구성은 Xcode의 자동 완성, 타입 검사, 유효성 검사 기능을 사용할 수 있는 편의성을 제공합니다.


## 명세 템플릿 {#spec-templates}

프로젝트 구성 언어로서 YAML의 단점 중 하나는 기본적으로 YAML 파일 간의 재사용성을 지원하지 않는다는 것입니다. 이는 프로젝트를 설명할 때 흔히 필요한 부분이며, XcodeGen은 이를 *"템플릿"*. 이라는 독자적인 솔루션으로 해결해야 했습니다. Tuist에서는 재사용성이 언어 자체인 Swift에 내장되어 있으며, <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link>이라는 Swift 모듈을 통해 모든 매니페스트 파일에서 코드를 재사용할 수 있습니다.

::: code-group
```swift [Tuist/ProjectDescriptionHelpers/Target+Features.swift]
import ProjectDescription

extension Target {
  /**
    This function is a factory of targets that together represent a feature.
  */
  static func featureTargets(name: String) -> [Target] {
    // ...
  }
}
```
```swift [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(name: "MyProject",
                      targets: Target.featureTargets(name: "MyFeature"))
```
:::
