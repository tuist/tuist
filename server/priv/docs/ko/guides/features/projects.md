---
{
  "title": "프로젝트",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Swift로 Xcode 프로젝트를 정의하고 Tuist로 일관되게 생성하세요. 병합 충돌을 제거하고, 의존성을 그래프로 모델링하며, 모듈 캐시를 활용하세요."
}
---
# 생성된 프로젝트 {#generated-projects}

Tuist Generated Projects는 복잡성과 비용을 적절한 수준으로 유지하면서 이러한 문제를 해결하는 실용적인 대안입니다. Xcode 프로젝트를 핵심 요소로 간주해 향후 Xcode 업데이트에 대한 복원력을 보장하고, Xcode 프로젝트 생성을 활용해 모듈화에 중점을 둔 선언형 API를 제공합니다. Tuist는 프로젝트 선언을 통해 모듈화의 복잡성을 단순화하고, 다양한 환경에서 빌드 및 테스트 워크플로를 최적화하며, Xcode 프로젝트의 진화를 용이하게 하고 누구나 쉽게 참여할 수 있게 합니다.

## 작동 방식 {#how-does-it-work}

생성된 프로젝트를 시작하려면 다음을 사용해 프로젝트를 정의하기만 하면 됩니다. **Tuist의 도메인 특정 언어(DSL)**. 여기에는 `Workspace.swift` 또는 `Project.swift`와 같은 매니페스트 파일을 사용하는 작업이 포함됩니다. 이전에 Swift Package Manager를 사용해 본 적이 있다면 매우 유사한 방식입니다.

프로젝트를 정의한 후 Tuist는 이를 관리하고 상호 작용하기 위한 다양한 워크플로를 제공합니다.

- **Generate:** 기본이 되는 워크플로입니다. Xcode와 호환되는 Xcode 프로젝트를 생성하는 데 사용합니다.
- **<.localized_link href="/cli/build">Build</.localized_link>:** 이 워크플로는 Xcode 프로젝트를 생성할 뿐만 아니라 `xcodebuild`를 사용하여 컴파일합니다.
- **<.localized_link href="/cli/test">Test</.localized_link>:** 빌드 워크플로와 유사하게 작동하며, Xcode 프로젝트를 생성할 뿐만 아니라 `xcodebuild`를 사용하여 테스트합니다.

## Xcode 프로젝트의 과제 {#challenges-with-xcode-projects}

Xcode 프로젝트가 커짐에 따라 **생산성이 저하될 수 있습니다** 이는 신뢰할 수 없는 증분 빌드, 문제 발생 시 개발자에 의한 Xcode 전역 캐시의 빈번한 삭제, 취약한 프로젝트 구성 등 여러 요인 때문입니다. 빠른 기능 개발을 유지하기 위해 일반적으로 다양한 전략을 모색합니다.

일부 조직은 다음과 같은 JavaScript 기반 동적 런타임을 사용해 플랫폼을 추상화함으로써 컴파일러를 우회하는 방식을 선택합니다. [React Native](https://reactnative.dev/). 이 방식이 효과적일 수 있지만 [플랫폼의 네이티브 기능 접근을 복잡하게 만듭니다](https://shopify.engineering/building-app-clip-react-native). 다른 조직은 **코드베이스 모듈화를 선택합니다**, 이를 통해 명확한 경계를 설정해 코드베이스를 더 쉽게 관리할 수 있게 하고 빌드 시간의 신뢰성을 높일 수 있습니다. 하지만 Xcode 프로젝트 형식은 모듈화를 위해 설계되지 않아 소수만 이해하는 암시적 구성과 빈번한 충돌을 초래합니다. 이로 인해 버스 팩터가 나빠지고, 증분 빌드가 개선될 수 있음에도 빌드 실패 시 개발자가 여전히 Xcode 빌드 캐시(즉, 파생 데이터)를 자주 삭제할 수 있습니다. 이를 해결하기 위해 일부 조직은 **Xcode의 빌드 시스템을 포기하고** 다음과 같은 대안을 선택합니다. [Buck](https://buck.build/) 또는 [Bazel](https://bazel.build/). 하지만 이로 인해 [높은 복잡성과 유지보수 부담이 따릅니다](https://bazel.build/migrate/xcode).


## 대안 {#alternatives}

### Swift Package Manager {#swift-package-manager}

Swift Package Manager(SPM)가 주로 의존성에 중점을 두는 반면, Tuist는 다른 접근 방식을 제공합니다. Tuist를 사용하면 SPM 통합을 위한 패키지를 정의하는 것을 넘어, 프로젝트, 워크스페이스, 타겟, 스킴과 같은 친숙한 개념을 사용하여 프로젝트를 구성할 수 있습니다.

### XcodeGen {#xcodegen}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 은 협업 Xcode 프로젝트의 충돌을 줄이고 Xcode 내부 작동의 일부 복잡성을 단순화하도록 설계된 전용 프로젝트 생성기입니다. 하지만 프로젝트는 다음과 같은 직렬화 가능한 형식을 사용해 정의됩니다. [YAML](https://yaml.org/). Swift와 달리 이 방식은 추가 도구 없이 추상화나 검증을 기반으로 기능을 확장하기 어렵습니다. XcodeGen이 유효성 검사 및 최적화를 위해 의존성을 내부 표현에 매핑하는 방법을 제공하긴 하지만, 여전히 개발자가 Xcode의 세부적인 사항에 직접 노출됩니다. 이로 인해 XcodeGen은 다음을 위한 적합한 기반이 될 수 있습니다. [빌드 도구](https://github.com/MobileNativeFoundation/rules_xcodeproj), Bazel 커뮤니티에서 볼 수 있듯이, 건강하고 생산적인 환경을 유지하며 포용적으로 프로젝트를 발전시키기에는 최적의 방법이 아닙니다. 현재 XcodeGen을 사용하고 있다면, [XcodeGen vs Tuist](https://tuist.dev/compare/xcodegen) 기존 XcodeGen 프로젝트와 호환되는 Tuist 기능을 설명합니다. Tuist로 생성된 프로젝트로 전환하려면 <.localized_link href="/guides/features/projects/adoption/migrate/xcodegen-project">마이그레이션 가이드</.localized_link>.

### Bazel {#bazel}

[Bazel](https://bazel.build) 는 원격 캐싱 기능으로 유명한 고급 빌드 시스템으로, 주로 이 기능 덕분에 Swift 커뮤니티에서 인기를 끌고 있습니다. 하지만 Xcode와 빌드 시스템의 확장성이 제한되어 있어 Bazel 시스템으로 대체하려면 상당한 노력과 유지보수가 필요합니다. Bazel을 Xcode에 통합하기 위해 막대한 투자를 하는 일부 기업들에서 볼 수 있듯이, 이런 오버헤드를 감당할 수 있는 자원이 풍부한 회사는 많지 않습니다. 흥미롭게도 커뮤니티에서는 [도구](https://github.com/MobileNativeFoundation/rules_xcodeproj) 를 활용해 Bazel의 XcodeGen으로 Xcode 프로젝트를 생성합니다. 이로 인해 Bazel 파일에서 XcodeGen YAML을 거쳐 최종적으로 Xcode 프로젝트로 변환되는 복잡한 변환 체인이 발생합니다. 이러한 다단계 간접 구조는 문제 해결을 복잡하게 만들어 문제를 진단하고 해결하기 훨씬 어렵게 만듭니다.
