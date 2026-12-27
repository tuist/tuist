---
{
  "title": "Bazel 프로젝트 마이그레이션",
  "titleTemplate": ":title · 마이그레이션 · 도입 · 프로젝트 · 기능 · 가이드 · Tuist",
  "description": "Bazel에서 Tuist로 프로젝트를 마이그레이션하는 방법을 알아보세요."
}
---
# Bazel 프로젝트 마이그레이션 {#migrate-a-bazel-project}

[Bazel](https://bazel.build) 는 2015년 Google이 오픈소스로 공개한 빌드 시스템입니다. 규모에 상관없이 소프트웨어를 빠르고 안정적으로 빌드하고 테스트할 수 있는 강력한 도구입니다. 다음과 같은 대규모 조직에서 [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae)나 [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) 도 사용하고 있지만, 도입과 유지를 위해서는 초기(예: 기술 학습) 및 지속적인 투자(예: Xcode 업데이트 대응)가 필요합니다. 이를 횡단 관심사로 취급하는 일부 조직에서는 잘 작동하지만, 제품 개발에 집중하려는 다른 조직에는 적합하지 않을 수 있습니다. 예를 들어, iOS 플랫폼 팀이 Bazel을 도입했다가 해당 노력을 주도했던 엔지니어들이 회사를 떠나면서 결국 포기해야 했던 조직을 본 적이 있습니다. Xcode와 빌드 시스템 간의 강한 결합에 대한 Apple의 입장도 시간이 지남에 따라 Bazel 프로젝트를 유지하기 어렵게 만드는 또 다른 요인입니다.

> [!TIP]
> **Tuist의 독창성은 세심한 접근에서 비롯됩니다**
>
> Xcode 및 Xcode 프로젝트에 맞서기보다는 이를 있는 그대로 수용합니다. 동일한 개념(예: 타겟, 스킴, 빌드 설정)과 익숙한 언어(즉, Swift), 그리고 간단하고 즐거운 경험을 통해 프로젝트 유지 관리 및 확장을 iOS 플랫폼 팀뿐만 아니라 모든 사람의 역할로 만듭니다.


## 규칙 {#rules}

Bazel은 규칙을 사용하여 소프트웨어를 빌드하고 테스트하는 방법을 정의합니다. 규칙은 [Starlark](https://github.com/bazelbuild/starlark)와 같은 Python 유사 언어로 작성됩니다. Tuist는 Swift를 구성 언어로 사용하여 개발자에게 Xcode의 자동 완성, 타입 검사 및 유효성 검사 기능을 사용할 수 있는 편의성을 제공합니다. 예를 들어, 다음 규칙은 Bazel에서 Swift 라이브러리를 빌드하는 방법을 설명합니다.

::: code-group
```txt [BUILD (Bazel)]
swift_library(
    name = "MyLibrary.library",
    srcs = glob(["**/*.swift"]),
    module_name = "MyLibrary"
)
```

```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .staticLibrary,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["**/*.swift"]
        )
    ]
)
```
<!-- -->
:::

다음은 Bazel과 Tuist에서 단위 테스트를 정의하는 방법을 비교한 또 다른 예시입니다.

::: code-group
```txt [BUILD (Bazel)]
ios_unit_test(
    name = "MyLibraryTests",
    bundle_id = "dev.tuist.MyLibraryTests",
    minimum_os_version = "16.0",
    test_host = "//MyApp:MyLibrary",
    deps = [":MyLibraryTests.library"],
)

```
```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibraryTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyLibraryTests",
            sources: "Tests/MyLibraryTests/**",
            dependencies: [
                .target(name: "MyLibrary"),
            ]
        )
    ]
)
```
<!-- -->
:::


## Swift Package Manager 의존성 {#swift-package-manager-dependencies}

Bazel에서는 [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md) 플러그인을 사용하여 Swift Package를 의존성으로 사용할 수 있습니다. 이 플러그인은 의존성의 단일 소스로 `Package.swift`를 필요로 합니다. Tuist의 인터페이스도 이 점에서 Bazel과 유사합니다. `tuist install` 명령어를 사용하여 패키지의 의존성을 해결하고 가져올 수 있습니다. 해결이 완료되면 `tuist generate` 명령어로 프로젝트를 생성할 수 있습니다.

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## 프로젝트 생성 {#project-generation}

커뮤니티에서는 [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj)이라는 규칙 세트를 제공하여 Bazel로 선언된 프로젝트를 기반으로 Xcode 프로젝트를 생성합니다. `BUILD` 파일에 일부 구성을 추가해야 하는 Bazel과 달리, Tuist는 어떠한 구성도 필요로 하지 않습니다. 프로젝트 루트 디렉토리에서 `tuist generate`를 실행하면 Tuist가 Xcode 프로젝트를 생성해 줍니다.
