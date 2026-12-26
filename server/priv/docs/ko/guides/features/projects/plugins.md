---
{
  "title": "플러그인",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuist에서 플러그인을 생성하고 사용하여 기능을 확장하는 방법을 알아보세요."
}
---
# 플러그인 {#plugins}

플러그인은 여러 프로젝트에 걸쳐 Tuist 아티팩트를 공유하고 재사용하기 위한 도구입니다. 다음 아티팩트가 지원됩니다.

- 여러 프로젝트에 걸친 <.localized_link href="/guides/features/projects/code-sharing">프로젝트 설명 헬퍼</.localized_link>.
- 여러 프로젝트에 걸친 <.localized_link href="/guides/features/projects/templates">템플릿</.localized_link>.
- 여러 프로젝트에 걸친 작업.
- 여러 프로젝트에 걸친 <.localized_link href="/guides/features/projects/synthesized-files">리소스 접근자</.localized_link> 템플릿

플러그인은 Tuist의 기능을 확장하는 간단한 방법으로 설계되었습니다. 따라서 **고려해야 할 몇 가지 제한 사항이 있습니다.**:

- 플러그인은 다른 플러그인에 의존할 수 없습니다.
- 플러그인은 서드파티 Swift 패키지에 의존할 수 없습니다.
- 플러그인은 해당 플러그인을 사용하는 프로젝트의 프로젝트 설명 헬퍼를 사용할 수 없습니다.

더 많은 유연성이 필요하다면 도구에 기능을 제안하거나 Tuist의 생성 프레임워크를 기반으로 자체 솔루션을 구축하는 것을 고려해 보세요. [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## 플러그인 유형 {#plugin-types}

### 프로젝트 설명 헬퍼 플러그인 {#project-description-helper-plugin}

프로젝트 설명 헬퍼 플러그인은 플러그인의 이름을 선언하는 `Plugin.swift` 매니페스트 파일과 헬퍼 Swift 파일을 포함하는 `ProjectDescriptionHelpers` 디렉터리로 구성된 디렉터리로 표현됩니다.

::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ProjectDescriptionHelpers
└── ...
```
<!-- -->
:::

### 리소스 접근자 템플릿 플러그인 {#resource-accessor-templates-plugin}

<.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">합성된 리소스 접근자</.localized_link>를 공유해야 하는 경우
이러한 유형의 플러그인을 사용할 수 있습니다. 이 플러그인은 플러그인의 이름을 선언하는 `Plugin.swift` 매니페스트 파일과 리소스 접근자 템플릿 파일을 포함하는 `ResourceSynthesizers` 디렉터리로 구성된 디렉터리로 표현됩니다.


::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ResourceSynthesizers
├───── Strings.stencil
├───── Plists.stencil
├───── CustomTemplate.stencil
└── ...
```
<!-- -->
:::

템플릿의 이름은 리소스 유형의 [캐멀 케이스](https://en.wikipedia.org/wiki/Camel_case) 버전입니다:

| 리소스 유형 | 템플릿 파일 이름 |
| ------------- | ------------------ |
| 문자열 | Strings.stencil |
| 에셋 | Assets.stencil |
| 속성 목록 | Plists.stencil |
| 글꼴 | Fonts.stencil |
| Core Data | CoreData.stencil |
| Interface Builder | InterfaceBuilder.stencil |
| JSON | JSON.stencil |
| YAML | YAML.stencil |

프로젝트에서 리소스 합성기를 정의할 때, 플러그인 이름을 지정하여 플러그인의 템플릿을 사용할 수 있습니다:

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### Task 플러그인 <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **지원 중단**
>
> Task 플러그인은 지원이 중단되었습니다. 확인해 보세요 [이 블로그 게시물을](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) 프로젝트용 자동화 솔루션을 찾고 있다면


Task는 `tuist-<task-name>` 명명 규칙을 따르는 경우 `tuist` 명령을 통해 호출할 수 있는 `$PATH`에 노출된 실행 파일입니다. 이전 버전에서 Tuist는 `tuist plugin` 아래에 `build`를, `run`, Swift Package의 실행 파일로 표현되는 `test` 및 `archive` Task를 위한 몇 가지 규칙과 도구를 제공했지만, 유지 보수 부담과 도구의 복잡성을 증가시키기 때문에 이 기능은 지원이 중단되었습니다.

Task를 플러그인으로 배포하고 있었다면, 대신 독립 실행형 실행 파일로 빌드하세요:

- 모든 Tuist 릴리스와 함께 배포되는 `ProjectAutomation.xcframework`를 계속 사용하여 로직에서 `let graph = try Tuist.graph()`로 프로젝트 그래프에 접근할 수 있습니다. 이는 `tuist`를 하위 프로세스로 실행하고 프로젝트 그래프의 메모리 내 표현을 반환합니다.
- Task를 배포하려면 GitHub 릴리스에 `arm64` 및 `x86_64`를 지원하는 유니버설 바이너리를 게시하고 [Mise](https://mise.jdx.dev) 를 설치 도구로 사용하는 것을 권장합니다. Mise에 도구 설치 방법을 지시하려면 플러그인 저장소가 필요합니다. 다음을 [Tuist의](https://github.com/asdf-community/asdf-tuist) 참조로 사용할 수 있습니다.
- 도구 이름을 `tuist-{xxx}`로 지정하고 사용자가 `mise install`을 실행하여 설치할 수 있다면, 도구를 직접 호출하거나 `tuist xxx`를 통해 실행할 수 있습니다.

> [!NOTE]
> **ProjectAutomation의 미래**
>
> `ProjectAutomation`과 `XcodeGraph`의 모델을 통합하여 프로젝트 그래프 전체를 사용자에게 노출하는 단일 하위 호환 프레임워크로 만들 계획입니다. 또한, 생성 로직을 새 레이어인 `XcodeGraph`로 추출하여 자체 CLI에서도 사용할 수 있도록 할 것입니다. 나만의 Tuist를 구축한다고 생각하면 됩니다.


## 플러그인 사용 {#using-plugins}

플러그인을 사용하려면 프로젝트의 [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 매니페스트 파일에 추가해야 합니다:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

서로 다른 저장소에 있는 프로젝트 간에 플러그인을 재사용하려면 플러그인을 Git 저장소에 푸시하고 `Tuist.swift` 파일에서 참조할 수 있습니다:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

플러그인을 추가한 후 `tuist install`은 전역 캐시 디렉터리에서 플러그인을 가져옵니다.

> [!NOTE]
> **버전 해결 없음**
>
> 알아차렸을 수도 있듯이, 플러그인에 대한 버전 해결을 제공하지 않습니다. 재현 가능성을 보장하기 위해 Git 태그 또는 SHA를 사용하는 것을 권장합니다.


> [!TIP]
> **프로젝트 설명 도우미 플러그인**
>
> 프로젝트 설명 도우미 플러그인을 사용할 때, 도우미를 포함하는 모듈의 이름은 플러그인의 이름이 됩니다
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

