---
{
  "title": "Swift",
  "titleTemplate": ":title · 패키지 레지스트리 · 기능 · 가이드 · Tuist",
  "description": "Tuist의 글로벌 캐시 네트워크를 지원하는 Tuist Swift 패키지 레지스트리를 통해 Swift Package Manager의 의존성 해결 시간을 수 분에서 수 초로 단축하세요."
}
---
# Swift Package Registry {#swift-package-registry}

의존성이 늘어날수록 해결하는 데 걸리는 시간도 늘어납니다. 다음과 같은 다른 패키지 매니저와 달리 [CocoaPods](https://cocoapods.org/) 또는 [npm](https://www.npmjs.com/) Swift Package Manager는 중앙화되어 있지 않습니다. 이로 인해 SwiftPM은 각 저장소를 깊이 복제하여 의존성을 해결해야 하므로 시간이 많이 걸리고 중앙화 방식보다 더 많은 메모리를 사용합니다. 이 문제를 해결하기 위해 Tuist는 다음과 같은 [Package Registry](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md)구현을 제공하여 실제로 필요한 커밋만 _다운로드할 수 있습니다._. 레지스트리의 패키지는 [Swift Package Index](https://swiftpackageindex.com/) 기반으로 합니다. 여기서 패키지를 찾을 수 있다면 Tuist Registry에서도 사용할 수 있습니다. 또한, 패키지는 전 세계 엣지 스토리지에 배포되어 의존성 해결 시 지연 시간을 최소화합니다.

## 사용 방법 {#usage}

레지스트리를 설정하는 방법에는 두 가지가 있습니다.

### 옵션 1: 생성 중 자동 설정(권장) {#automatic-setup}

Tuist를 사용하여 프로젝트를 생성하는 경우 `registryEnabled` 옵션을 `Tuist.swift` 설정에 지정하세요:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

이 옵션을 사용하면 `tuist generate` 워크스페이스에 레지스트리 구성 파일을 자동으로 생성하므로 `tuist registry setup` 별도로 실행할 필요가 없습니다.

> [!TIP]
> `registryEnabled` Tuist의 XcodeProj 기반 통합이 아닌 Xcode의 기본 Swift Package Manager 통합을 통해 의존성을 통합하는 프로젝트에 대해서도 레지스트리를 구성합니다. 하지만 소스 제어 URL로 선언된 패키지를 레지스트리에서 해결하도록 Xcode를 구성하지는 않습니다. 이를 구성하려면 `tuist registry setup` 명령을 각 머신에서 한 번 실행하세요. 자세한 내용은 <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">소스 제어 패키지 해결</.localized_link>.


### 옵션 2: 수동 설정 {#manual-setup}

레지스트리를 수동으로 설정하려면 프로젝트 디렉터리에서 다음 명령을 실행하세요.

```bash
tuist registry setup
```

이 명령은 프로젝트에 레지스트리를 활성화하는 레지스트리 구성 파일을 생성합니다. 팀원들도 레지스트리의 이점을 누릴 수 있도록 이 파일을 커밋해야 합니다.

### 인증(선택 사항) {#authentication}

인증은 **선택 사항입니다.**. 인증 없이도 분당 **1,000개의 요청** 제한으로 레지스트리를 사용할 수 있습니다. 더 높은 분당 **20,000개의 요청**, 제한을 받으려면 다음을 실행하여 인증할 수 있습니다.

```bash
tuist registry login
```

> [!NOTE]
> 인증에는 <.localized_link href="/guides/server/accounts-and-projects">Tuist 계정과 프로젝트가 필요합니다.</.localized_link>.


### 의존성 해결 {#resolving-dependencies}

소스 제어 대신 레지스트리에서 의존성을 해결하려면 프로젝트 설정에 따라 다음 안내를 참고하세요:
- <.localized_link href="/guides/features/package-registries/swift/xcode-project">Xcode 프로젝트</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/generated-project">Xcode 패키지 통합이 적용된 생성 프로젝트</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/xcodeproj-integration">XcodeProj 기반 패키지 통합이 적용된 생성 프로젝트</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/swift-package">Swift 패키지</.localized_link>

CI에서 레지스트리를 설정하려면 다음 가이드를 따르세요: <.localized_link href="/guides/features/package-registries/swift/continuous-integration">지속적 통합</.localized_link>.

### 패키지 레지스트리 식별자 {#package-registry-identifiers}

패키지 레지스트리 식별자를 `Package.swift` 또는 `Project.swift` 파일에서 사용하는 경우, 패키지 URL을 레지스트리 규칙에 맞게 변환해야 합니다. 레지스트리 식별자는 항상 `{organization}.{repository}`형식입니다. 예를 들어, `https://github.com/pointfreeco/swift-composable-architecture` 패키지의 레지스트리를 사용하려면 패키지 레지스트리 식별자는 `pointfreeco.swift-composable-architecture`.

> [!NOTE]
> 식별자에는 둘 이상의 점을 포함할 수 없습니다. 저장소 이름에 점이 포함된 경우 밑줄로 대체됩니다.
> 예를 들어, `https://github.com/groue/GRDB.swift` 패키지의 레지스트리 식별자는 `groue.GRDB_swift`.

