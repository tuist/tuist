---
{
  "title": "합성된 파일",
  "titleTemplate": ":title · 프로젝트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 프로젝트의 합성된 파일에 대해 알아보세요."
}
---
# 합성된 파일 {#synthesized-files}

Tuist는 Xcode 프로젝트를 관리하고 작업하는 데 편의를 제공하기 위해 생성 시점에 파일과 코드를 생성할 수 있습니다. 이 페이지에서는 이 기능과 프로젝트에서 사용하는 방법에 대해 알아봅니다.

## 타겟 리소스 {#target-resources}

Xcode 프로젝트는 타겟에 리소스를 추가할 수 있습니다. 하지만 특히 소스와 리소스가 자주 이동하는 모듈형 프로젝트에서는 몇 가지 어려움이 따릅니다.

- **일관성 없는 런타임 접근**: 리소스가 최종 제품에서 어디에 위치하게 되고 어떻게 접근하는지는 타겟 제품에 따라 다릅니다. 예를 들어, 타겟이 애플리케이션을 나타내는 경우 리소스는 애플리케이션 번들로 복사됩니다. 이로 인해 번들 구조를 가정하고 리소스에 접근하는 코드가 작성되는데, 이는 코드를 이해하기 어렵게 만들고 리소스 이동을 복잡하게 만들기 때문에 이상적이지 않습니다.
- **리소스를 지원하지 않는 제품**: 정적 라이브러리와 같은 일부 제품은 번들이 아니므로 리소스를 지원하지 않습니다. 이로 인해 프로젝트나 앱에 오버헤드를 추가할 수 있는 프레임워크와 같은 다른 제품 타입을 사용해야 합니다. 예를 들어, 정적 프레임워크는 최종 제품에 정적으로 링크되며, 리소스만 최종 제품으로 복사하기 위한 빌드 단계가 필요합니다. 또는 동적 프레임워크의 경우 Xcode가 바이너리와 리소스를 모두 최종 제품으로 복사하지만, 프레임워크를 동적으로 로드해야 하므로 앱의 시작 시간이 늘어납니다.
- **런타임 오류 발생 가능성**: 리소스는 이름과 확장자(문자열)로 식별됩니다. 따라서 이 중 오타가 있으면 리소스에 접근하려고 할 때 런타임 오류가 발생합니다. 컴파일 시간에 발견되지 않고 릴리스에서 충돌을 일으킬 수 있으므로 이상적이지 않습니다.

Tuist는 다음과 같이 해결합니다: **번들 및 리소스에 접근하는 통합 인터페이스를 합성하여** 구현 세부 정보를 추상화합니다.

> [!WARNING]
> **권장**
>
> Tuist가 합성한 인터페이스를 통해 리소스에 접근하는 것은 필수 사항이 아니지만, 코드를 더 쉽게 이해할 수 있고 리소스 이동을 용이하게 하므로 권장합니다.


## 리소스 {#resources}

Tuist는 Swift로 `Info.plist` 또는 entitlements와 같은 파일의 내용을 선언할 수 있는 인터페이스를 제공합니다.
이는 타겟과 프로젝트 간의 일관성을 보장하고,
컴파일러를 활용해 컴파일 시간에 문제를 발견하는 데 유용합니다.
또한 자체 추상화를 통해 내용을 모델링하고 타겟과 프로젝트 간에 공유할 수도 있습니다.

프로젝트가 생성될 때,
Tuist는 해당 파일의 내용을 합성하여 이를 정의한 프로젝트가 포함된 디렉터리를 기준으로 `Derived` 디렉터리에 기록합니다.

> [!TIP]
> **Derived 디렉터리 Gitignore 처리**
>
> 프로젝트의 `.gitignore` 파일에 `Derived` 디렉터리를 추가하는 것을 권장합니다.


## 번들 접근자 {#bundle-accessors}

Tuist는 타겟 리소스를 포함하는 번들에 접근하기 위한 인터페이스를 합성합니다.

### Swift {#swift}

타겟에는 번들을 노출하는 `Bundle` 타입의 확장자가 포함됩니다.

```swift
let bundle = Bundle.module
```

### Objective-C {#objectivec}

Objective-C에서는 번들에 접근하기 위한 `{Target}Resources` 인터페이스가 제공됩니다.

```objc
NSBundle *bundle = [MyFeatureResources bundle];
```

> [!WARNING]
> **내부 타겟의 제한 사항**
>
> 현재 Tuist는 Objective-C 소스만 포함된 내부 타겟에 대해 리소스 번들 접근자를 생성하지 않습니다. 이는 다음에서 추적 중인 알려진 제한 사항입니다. [이슈 #6456](https://github.com/tuist/tuist/issues/6456).


> [!TIP]
> **번들을 통한 라이브러리의 리소스 지원**
>
> 타겟 제품(예: 라이브러리)이 리소스를 지원하지 않는 경우, Tuist는 리소스를 제품 타입이 `bundle`인 타겟에 포함시켜 최종 제품에 포함되고 인터페이스가 올바른 번드를 가리키도록 합니다. 이러한 합성된 번들에는 자동으로 `tuist:synthesized` 태그가 지정되며 상위 타겟의 모든 태그를 상속받아 <.localized_link href="/guides/features/projects/metadata-tags#system-tags">캐시 프로파일</.localized_link>에서 타겟팅할 수 있습니다..


## 리소스 접근자 {#resource-accessors}

리소스는 문자열을 사용하여 이름과 확장자로 식별됩니다. 이는 컴파일 시점에 발견되지 않아 릴리스 시 충돌을 유발할 수 있으므로 이상적이지 않습니다. 이를 방지하기 위해 Tuist는 [SwiftGen](https://github.com/SwiftGen/SwiftGen) 를 프로젝트 생성 프로세스에 통합하여 리소스에 접근하기 위한 인터페이스를 합성합니다. 이를 통해 컴파일러를 활용해 문제를 사전에 파악하며 리소스에 안전하게 접근할 수 있습니다.

Tuist는 [템플릿을](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator/Templates) 포함하여 기본적으로 다음 리소스 타입에 대한 접근자를 합성합니다:

| 리소스 타입 | 합성된 파일 |
| --- | ---- |
| 이미지 및 색상 | `Assets+{Target}.swift` |
| 문자열 | `Strings+{Target}.swift` |
| Plists | `{NameOfPlist}.swift` |
| 폰트 | `Fonts+{Target}.swift` |
| 파일 | `Files+{Target}.swift` |

> 참고: 프로젝트 옵션에 `disableSynthesizedResourceAccessors` 옵션을 전달하여 프로젝트별로 리소스 접근자 합성을 비활성화할 수 있습니다.

### 사용자 정의 템플릿 {#custom-templates}

다른 리소스 타입에 대한 접근자를 합성할 자체 템플릿을 제공하려면,
이는 [SwiftGen](https://github.com/SwiftGen/SwiftGen),
에서 지원되어야 하며, `Tuist/ResourceSynthesizers/{name}.stencil` 경로에 템플릿을 생성할 수 있습니다.,
여기서 name은 리소스의 카멜 케이스 버전입니다.

| 리소스 | 템플릿 이름 |
| --- | --- |
| strings | `Strings.stencil` |
| assets | `Assets.stencil` |
| plists | `Plists.stencil` |
| fonts | `Fonts.stencil` |
| coreData | `CoreData.stencil` |
| interfaceBuilder | `InterfaceBuilder.stencil` |
| json | `JSON.stencil` |
| yaml | `YAML.stencil` |
| files | `Files.stencil` |

접근자를 합성할 리소스 타입 목록을 구성하려면,
사용하려는 리소스 합성기 목록을 전달하여 `Project.resourceSynthesizers` 속성을 사용할 수 있습니다:

```swift
let project = Project(name: "App", resourceSynthesizers: [.strings(), .fonts()])
```

> [!NOTE]
> **참고**
>
> 다음 [예시](https://github.com/tuist/tuist/tree/main/examples/xcode/generated_ios_app_with_templates) 를 확인하여 사용자 정의 템플릿으로 리소스 접근자를 합성하는 방법을 살펴보세요.

