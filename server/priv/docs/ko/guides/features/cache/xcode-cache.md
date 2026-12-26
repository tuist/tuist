---
{
  "title": "Xcode 캐시",
  "titleTemplate": ":title · 캐시 · 기능 · 가이드 · Tuist",
  "description": "Tuist의 Xcode 캐시 통합으로 로컬 및 CI에서 Xcode 빌드 속도를 높이세요."
}
---
# Xcode 캐시 {#xcode-cache}

Tuist는 Xcode 컴파일 캐시를 지원하여, 빌드 시스템의 캐시 기능을 활용해 팀이 컴파일 결과물을 공유할 수 있도록 합니다.

Xcode 캐시는 Xcode 26에서 도입되었습니다. Xcode 빌드 캐시라고도 불리며, 입력값을 키로 사용하여 컴파일 결과물을 재사용하고, Tuist의 원격 캐시를 통해 이러한 결과물을 여러 기기에서 공유할 수 있습니다. DerivedData 및 Clang 모듈 캐시와의 관계는 다음을 참조하세요. <.localized_link href="/references/concepts/build-cache#xcode">Xcode 캐시란?</.localized_link>. 캐시가 느린 빌드의 어느 부분을 줄여주는지, 그리고 프로젝트에서 먼저 수정해야 할 부분을 확인하려면 다음을 참조하세요. [느린 빌드](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **모듈 캐시와 함께 사용**
>
> Xcode 캐시와 <.localized_link href="/guides/features/cache/module-cache">모듈 캐시</.localized_link> 서로 다른 세분화 수준에서 작동하며 상호 보완적입니다. 모듈 캐시는 전체 모듈을 사전 빌드된 `.xcframework`로 빌드 전에 교체하는 반면, Xcode 캐시는 빌드 중에 컴파일 결과물을 재사용합니다.

> [!TIP]
> **개발자 기기에서는 `CompilationCache.noindex` 정리할 때**
>
> 기본적으로 컴파일 캐시 저장소는 `DerivedData`, 따라서 `DerivedData` 빌드 결과물과 함께 캐시도 삭제됩니다. 개발자 기기에서는 빌드 결과물만 삭제하는 것이 좋습니다. 이렇게 하면 다시 빌드할 때 네트워크에서 가져오지 않고 디스크의 저장소에서 재실행됩니다.

## 설정 {#setup}

아직 Tuist 계정과 프로젝트가 없다면 다음 명령어를 실행하여 생성할 수 있습니다.

```bash
tuist init
```

다음 파일이 있으면 `Tuist.swift` 파일을 참조하는 `fullHandle`, 다음 명령어를 실행하여 프로젝트의 캐시를 설정할 수 있습니다.

```bash
tuist setup cache
```

이 명령어는 [LaunchAgent를](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) 생성하여, 시작 시 로컬 캐시 서비스를 실행합니다. 이 서비스는 Swift [빌드 시스템](https://github.com/swiftlang/swift-build) 이 컴파일 결과물을 공유하는 데 사용합니다. 처음에는 개발자 기기에서 실행하고, 이후 각 CI 작업 설정의 일부로 실행하세요.

CI에서 캐시를 설정하려면 <.localized_link href="/guides/server/authentication#continuous-integration">인증되어 있어야 합니다.</.localized_link>.

### 캐시 구성 요소 업데이트 {#updating-the-cache-components}

캐시 프록시는 마지막으로 설정을 실행한 Tuist 설치 경로에 고정된 경로 대신 안정적 런처를 사용합니다. 설치되면, `tuist setup cache` 및 캐시가 활성화된 `tuist generate` 사용 가능한 타겟을 최신 Tuist 릴리스로 업데이트합니다. 따라서 이전 Tuist 버전에 고정된 프로젝트는 공유 프록시를 다운그레이드하지 않습니다. 생성은 기존 런처 타겟만 업데이트하며, 서비스 설치, 인증, 플러그인 교체, 프록시 재시작은 수행하지 않습니다. 사용자 지정 플러그인, 프록시, 소켓 또는 레지스트리 재정의가 있는 경우 자동 업데이트가 건너워집니다.

실행 중인 프록시는 캐시 요청이 최소 30초 동안 없고, 진행 중인 요청이나 백그라운드 작업이 없으며, 게시 스풀이 모두 비워진 후에만 새 타겟을 채택합니다. 이후 프록시는 종료되고 launchd가 선택한 CLI를 시작하여 서비스의 인수 및 자격 증명 환경을 유지합니다. 실제로 타겟을 채택한 프록시만 번들에서 디스크 플러그인을 원자적으로 새로 고칩니다. 설정 과정은 이전 프록시의 작업이 아직 진행 중일 때 새 플러그인을 설치하지 않습니다. 설치된 플러그인이 누락된 경우, 유휴 상태에서의 명시적 설정은 선택한 프록시를 재시작하여 새로 고침을 재시도합니다. 레지스트리와 스풀을 소유하는 프록시는 여전히 하나뿐입니다. 사용 불가능한 타겟이나 배출되지 않은 업로드는 활성 요청을 중단하지 않고 전환을 연기합니다. 자격 증명 새로 고침은 전환 전에도 선택한 CLI를 따르므로, 이전 CLI 설치를 제거해도 배출을 기다리는 업로드가 중단되지 않습니다.

안정적 런처 이전에 생성된 기존 설치본은 한 번의 명시적 마이그레이션이 필요합니다. 빌드가 실행 중이지 않을 때 다음을 실행하세요.

```bash
tuist setup cache
```

해당 마이그레이션 후, Tuist를 업데이트하고 평소 사용하던 `tuist generate` 을 실행하는 것만으로 프록시와 설치된 플러그인을 업데이트할 수 있습니다. 각 CLI 릴리스마다 설정을 다시 실행할 필요가 없습니다. 동일한 경로에서 업데이트된 Xcode를 포함하여 다른 Xcode를 선택하려면 여전히 명시적 설정이 필요합니다. 설정은 구성이 변경될 때 공유 서비스를 교체할 수 있으므로, 먼저 기기의 모든 빌드가 완료될 때까지 기다려야 합니다. 프록시는 이전 플러그인 프로토콜과 현재 프로토콜을 모두 지원하므로, Xcode에 이미 로드된 호환 가능한 플러그인은 프록시 업그레이드 후에도 계속 작동합니다. 최신 플러그인을 로드하려면 Xcode를 완전히 종료하고 다시 시작해야 하지만, 호환 가능한 로드된 플러그인은 즉시 재시작할 필요가 없습니다. 릴리스에서 생성된 빌드 설정이 변경되면 프로젝트를 다시 생성하세요.

선택한 Tuist 설치본을 사용 가능한 상태로 유지하세요. 런처는 시작, 구성 및 자격 증명 새로 고침에 이를 사용합니다. 런처가 업데이트되면 이전 설치본은 제거할 수 있습니다. 선택한 실행 파일이 삭제되었거나 더 이상 실행할 수 없는 경우, `tuist setup cache` 기존 캐시를 먼저 제거하지 않고도 사용 가능한 설치본(이전 릴리스 포함)을 사용하여 대상을 복구할 수 있습니다. 안정적인 실행 파일 별칭은 패키지 관리자 업그레이드 시에도 유지되며, 심볼릭 링크는 설치 ID를 비교할 때만 해석됩니다. 시작 시 프록시는 실제로 실행된 버전을 기록하며, 여기에는 제자리 업데이트나 의도적인 롤백이 포함됩니다. 동시에 사용 중인 최고 버전을 유지하여 관련 없는 이전 체크아웃이 사용 가능한 설치본을 변경하는 것을 방지합니다.

릴리스 버전이 없는 소스 빌드 CLI 및 명시적 `TUIST_CAS_PLUGIN_PATH` 또는  `TUIST_CAS_PROXY_PATH` 설치는 자동 버전 선택 대신 명시적 실행 구성을 사용합니다. 해당 구성 요소를 다시 빌드한 후 설치를 다시 실행하세요. 설치 프로세스는 구성 요소의 최신 상태를 확인하며, 대체 준비가 완료된 후에만 관리되는 대상 진행을 비활성화합니다.

`tuist teardown cache` 런처 대상을 제거하기 전에 서비스를 중지하며, 기존 프로젝트를 위한 안정적인 플러그인은 유지합니다. 서비스 중지에 실패할 경우 런처는 재시작 및 추가 제거 시도를 위해 계속 사용 가능합니다. 성공적으로 제거한 후 생성 단계에서 서비스를 다시 만들 수 없습니다.

### Xcode 빌드 설정 구성 {#configure-xcode-build-settings}

기존 Xcode 프로젝트의 경우, 다음이 출력하는 빌드 설정을 `tuist setup cache` 프로젝트의 빌드 설정이나 기존 `.xcconfig` 파일에 복사하세요. 이 명령은 계정의 구성을 출력하며, 구성 파일을 생성하거나 Xcode 프로젝트를 수정하지는 않습니다. 다음을 유지하여 `$(inherited)` 를 확장할 때 `OTHER_SWIFT_FLAGS` 다른 컴파일러 옵션이 유지되도록 합니다.

설정에는 다음이 포함됩니다.

```
COMPILATION_CACHE_ENABLE_CACHING = YES
COMPILATION_CACHE_ENABLE_PLUGIN = YES
COMPILATION_CACHE_PLUGIN_PATH = $HOME/.local/state/tuist/libtuist_cas_plugin.dylib
COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock
COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES = YES
COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES
OTHER_SWIFT_FLAGS = $(inherited) -cas-plugin-option tuist-instance=your-org/your-project
```

참고로 `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH`, 그리고 `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 을(는) 다음으로 추가해야 합니다. **사용자 정의 빌드 설정** . Xcode의 빌드 설정 UI에 직접 표시되지 않기 때문입니다.

> [!NOTE]
> **플러그인 경로**
>
> `libtuist_cas_plugin.dylib` 는 Tuist와 함께 제공되는 컴파일 캐시 플러그인으로, `tuist` 실행 파일 옆에 있습니다. `tuist setup cache` 는 이를 다음 위치로 복사합니다. `$HOME/.local/state/tuist/libtuist_cas_plugin.dylib`, 그리고 `COMPILATION_CACHE_PLUGIN_PATH` 는 해당 복사본을 가리킵니다. 이 경로는 모든 머신에서 동일하며 Tuist를 업데이트해도 변경되지 않으므로 프로젝트와 함께 설정을 커밋할 수 있습니다. 설치 및 새로 실행된 프록시는 선택한 Tuist 번들에서 복사본을 새로 고칩니다. 이전 체크아웃에서 설치를 실행해도 최신 플러그인이 다운그레이드되지 않습니다.

> [!NOTE]
> **프로젝트당 하나의 소켓**
>
> `tuist setup cache` 는 머신당 단일 캐시 프록시를 설치하므로 모든 프로젝트가 동일한 `COMPILATION_CACHE_REMOTE_SERVICE_PATH`를 사용합니다.  `tuist-instance` 플러그인 옵션이 프로젝트를 식별합니다.
>
> Xcode는 `OTHER_SWIFT_FLAGS` 를 Swift 컴파일러에만 전달하며, 빌드 시스템 자체의 캐시 조회에는 전달하지 않습니다. 해당 조회는 동일한 빌드에서 Swift 컴파일러의 옵션을 통해 프로젝트를 학습합니다. `tuist build`, `tuist test` 및 `tuist xcodebuild` 도 프로젝트를 직접 전달합니다. Swift 코드 없이 일반 `xcodebuild` 이나 Xcode 앱과 같은 다른 방식으로 빌드되는 프로젝트는 소켓 경로 뒤에 프로젝트를 추가할 수 있습니다. `COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock?tuist-instance=your-org/your-project`. 그렇지 않으면 캐시 프록시가 아직 프로젝트를 인식하지 못하는 머신(예: 작업 간 재설정된 CI 머신)에서의 첫 빌드에서 이미 캐시된 일부 파일을 다시 컴파일할 수 있습니다.

> [!IMPORTANT]
> **`COMPILATION_CACHE_REMOTE_SERVICE_PATH` 는 C 및 Objective-C**
>
> 를 공유하는 설정입니다. 이 설정을 '캐시 서비스가 있는 위치'로 해석하여 선택 사항으로 취급하기 쉽습니다. 하지만 이 설정은 C, Objective-C, 사전 컴파일된 모듈 및 사전 컴파일된 헤더의 공유 여부를 결정하는 스위치이기도 합니다. 빌드 시스템은 원격 캐시 서비스가 구성된 경우에만 이러한 요소에 대한 캐싱을 실행합니다. 이 설정을 생략해도 Swift 컴파일은 계속 공유되지만, 이전에 프로젝트를 빌드하지 않은 머신에서는 모든 C/Objective-C 파일과 모든 모듈이 다시 컴파일됩니다.

> [!NOTE]
> **동시 캐시 조회**
>
> `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 빌드 시스템이 각 컴파일마다 수행하는 원격 캐시 조회를 빌드 실행 레인에서 소량씩 처리하는 대신, 빌드의 나머지 작업과 함께 실행합니다. 원격 캐시에서 많은 컴파일을 미스하거나 복원해야 하는 빌드는 더 빨리 완료됩니다.

실행 시 이러한 설정을 지정할 수도 있습니다. `xcodebuild` 다음과 같은 플래그를 추가하여 지정할 수 있습니다.

```
xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILATION_CACHE_ENABLE_PLUGIN=YES \
    COMPILATION_CACHE_PLUGIN_PATH=$HOME/.local/state/tuist/libtuist_cas_plugin.dylib \
    COMPILATION_CACHE_REMOTE_SERVICE_PATH=$HOME/.local/state/tuist/cas-proxy.sock \
    COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES=YES \
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
    'OTHER_SWIFT_FLAGS=$(inherited) -cas-plugin-option tuist-instance=your-org/your-project'
```

> [!NOTE]
> **Xcode 27 이상에서의 접두사 매핑**
>
> Xcode 27 이상에서는 `tuist setup cache` 다음도 출력합니다 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, 그리고 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`. 이를 통해 컴파일 캐시 키가 프로젝트 및 `DerivedData` 위치에 독립적이게 됩니다. 사용자 정의 빌드 설정으로 추가하세요. 이 설정을 활성화하면 모든 캐시 키가 변경되므로 다음 빌드에서 캐시가 다시 채워집니다. `tuist generate` 다음가 활성화되어 있을 때 자동으로 설정합니다 `enableCaching` 켜져 있습니다.
>
> 컴파일러는 매핑된 경로를 코드 커버리지 데이터에도 기록하지만 Xcode는 이를 해석할 수 없으므로, 접두사 매핑을 사용하여 컴파일된 모든 소스가 커버리지 보고서에서 누락됩니다. 출력된 설정과 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 설정을 함께 사용하면 코드 커버리지를 수집하는 빌드에서 접두사 매핑이 해제됩니다. `tuist generate` 도 동일한 동작을 합니다. 해당 빌드는 여전히 컴파일 캐시를 사용하지만, 캐시 키는 프로젝트 및 `DerivedData` 경로에 따라 달라집니다.
>
> 다음 설정을 `xcodebuild` 에 명령줄에서 전달할 때, 다음이 포함된 값은 작은따옴표로 감싸세요. `$(...)`, 다음과 같이 `OTHER_SWIFT_FLAGS` 와 같이 합니다. 그렇지 않으면 셸이 이를 빈 문자열로 확장하여 접두사 매핑이 해제됩니다.
>
> ```
> xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
>     'SWIFT_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     'CLANG_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_NO=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_YES=NO
> ```

> [!NOTE]
> **생성된 프로젝트**
>
> 프로젝트가 Tuist에 의해 생성된 경우 수동으로 설정을 지정할 필요가 없습니다.
>
> 이 경우, 다음을 `enableCaching: true` 에 추가하기만 하면 됩니다. `Tuist.swift` 파일:
> ```swift
> import ProjectDescription
>
> let tuist = Tuist(
>     fullHandle: "your-org/your-project",
>     project: .tuist(
>         generationOptions: .options(
>             enableCaching: true
>         )
>     )
> )
> ```

### 접두사 매핑을 사용한 커버리지 {#coverage-with-prefix-mapping}

기본적으로 생성된 프로젝트는 Xcode의 커버리지 보고서 및 `xccov` 이 정상적으로 작동하도록 커버리지 빌드에 대해 접두사 매핑을 비활성화합니다. 체크아웃 간에 커버리지 컴파일을 공유하려면 이 기능을 활성화할 수 있습니다.

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            enableCaching: true,
            coverage: .coverage(prefixMapping: true)
        )
    )
)
```

다음 `TUIST_COVERAGE_PREFIX_MAPPING` 환경 변수(`1` 또는  `0`)가 다음보다 우선합니다. `prefixMapping`. 이 옵션은 Xcode 27 이상에 적용되며 다음이 필요합니다. `enableCaching`. 다음 커버리지 `tuist test` 업로드는 이를 지원합니다. Tuist는 다음을 사용하여 실행을 측정하고, `llvm-cov`, 매핑된 경로가 포함된 소스를 읽어 저장소의 파일에 다시 연결합니다. Xcode 자체의 커버리지 보고서 및 `xccov` 는 여전히 해당 소스를 누락할 수 있으며, 결과 번들의 다음으로 대체되는 업로드 또한 `xccov` 보고서로 대체될 수 있습니다. 이는 다음 `llvm-cov` 내보내기가 실패했기 때문입니다. 매핑된 `#filePath` 값은 소스 파일을 기준으로 픽스처를 찾는 테스트에도 영향을 줄 수 있습니다. 대신 명시적인 런타임 체크아웃 경로를 통해 픽스처를 해결하세요. 커버리지를 직접 처리할 때는 계측된 각 바이너리를 해당 타겟의 `$(TARGET_TEMP_DIR)/compilation-prefix-map.json`, 가상 접두사를 로컬 디렉터리에 다시 매핑합니다. 프로젝트별 매핑이 활성화되어 있다면 모든 바이너리에 대해 하나의 타겟 맵을 재사용하지 마세요.

coverage-prefix 설정은 binary-cache 및 selective-testing 해시에 포함되는데, 이는 커버리지 아티팩트에 기록되는 경로를 제어하기 때문입니다. 이 옵션을 변경하거나 설정을 `TUIST_COVERAGE_PREFIX_MAPPING` 을 다르게 설정하면 일반 빌드의 해시도 무효화됩니다. 바이너리 캐시와 선택적 테스팅 결과를 공유하려면 개발자와 CI 작업 간에 값을 일관되게 유지하세요.

### 생성된 프로젝트 디버깅 {#debugging-generated-projects}

복원된 네이티브 모듈에는 연결된 디버그 정보와 컴파일 캐시에 대한 접근이 필요합니다. Tuist는 dSYM 및 슬라이스별 소스 식별 메타데이터로 Debug 및 Release 모듈을 워밍업하여, 디버그 심볼을 비활성화하는 구성에서도 디버그 심볼을 생성합니다(`GCC_GENERATE_DEBUGGING_SYMBOLS`), 타겟을 교체하기 전에 소비자가 선언한 소스를 기준으로 메타데이터를 검증합니다. 메타데이터가 누락되었거나 호환되지 않으면 해당 타겟의 소스가 유지됩니다. 스크립트로 생성된 `.generated(...)` 소스에는 검증 가능한 콘텐츠 체크섬 대신 선언 지문이 포함되어 있으므로, 해당 타겟은 소스 빌드 상태로 유지되며 네이티브 모듈 캐시에 게시되지 않습니다. 실제 콘텐츠 체크섬을 가진 생성된 리소스 접근자는 계속 적격입니다. 지원되지 않는 디버그 정보가 있으면 관련 없는 제품은 차단하지 않으면서 영향을 받는 타겟의 게시를 건너뜁니다. 소스 변경 및 취소는 여전히 워밍업을 실패시킵니다. 캐시 형식이 변경되었으므로 이전 버전에서 워밍된 아티팩트는 다시 워밍해야 합니다.

검증된 교체의 경우, Tuist는 소비자 소유의 dSYM UUID plists에 소스 재배치를 준비하고 정적 캐시 코드에 대한 디버그 전용 컴패니언을 연결합니다. 캐시된 바이너리를 재작성하거나 LLDB의 영구 전역 소스 맵에 프로듀서 소스 경로를 설치하지 않습니다. 명시적인 디버거 이니셜라이저 및 모듈 로더 설정은 여전히 우선 적용됩니다. CI에서는( `CI` 또는  `JENKINS_URL` 이 설정되어 있으면, 이 작업을 수행하는 스킴 사전 작업은 변경 없이 종료됩니다. 이는 디버거가 테스트에 연결되지 않기 때문입니다. 디버그 심볼 및 소스 재배치는 소스 관련 런타임 파일 접근이나 네이티브 Xcode 커버리지 보고서를 복구하지 않습니다. 커버리지 변형 선택 및 LLVM 내보내기는 별도의 기능으로 유지됩니다.

와 함께 `enableCaching: true`, Tuist는 Run 및 Test 작업에 대한 LLDB 소스 맵을 구성합니다. 작업에 사용자 정의 LLDB 이니셜라이저가 있는 경우, Tuist는 먼저 해결된 소스 맵을 기록한 다음 사용자 정의 이니셜라이저를 소스로 사용하여 맵을 확장하거나 재정의할 수 있습니다. 그렇지 않으면 `~/.lldbinit-Xcode` 파일이 존재하면 로드하고, 그렇지 않으면 `~/.lldbinit`를 로드한 후 소스 맵을 교체합니다. 하나의 홈 파일만 로드하여 이중 소싱 없이 사용자별 디버거 설정을 복원합니다. 교체 시 이전 실행의 오래된 매핑이 제거되고 홈 파일 소스 맵보다 우선 적용됩니다. 유지해야 하는 소스 맵 항목은 작업의 사용자 정의 이니셜라이저에 추가하세요. 다른 홈 설정은 유지됩니다. Tuist의 캐시별 모듈 검색 경로, 로더 설정 및 Clang 플래그는 이후에 적용되며 해당 설정에 대한 사용자 값보다 우선합니다. 홈 파일 오류는 이후 명령의 로드를 중단하지 않으면서도 계속 표시되며, 명령은 에코되지 않습니다. 이 이니셜라이저 보존은 모듈 캐시에서 복원된 바이너리에 대한 디버깅을 Tuist가 구성할 때도 적용되며, 심지어 `enableCaching` 및 이전 Xcode 버전에서도 적용됩니다.

Xcode 27 이상에서는 생성된 프로젝트가 프로젝트별 접두사 매핑(`SWIFT_ENABLE_PROJECT_PREFIX_MAPPING` 및 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`)은 프로젝트에서 별도로 설정하지 않는 한 비활성화 상태로 둡니다. 이러한 접두사(예: `/^src`)는 모든 프로젝트에서 서로 다른 디렉터리를 가리키며, LLDB는 디버깅 대상 타겟의 프로젝트에 대해서만 이를 해석합니다. 대신 소스는 워크스페이스 전체 접두사 아래에 기록됩니다. `/^root` Tuist 루트 디렉터리의 경우, `/^spm` Swift 패키지 스크래치 디렉터리의 경우, 그리고 `/^intermediates` 및 `/^products` 빌드 출력의 경우입니다. 각 접두사는 모든 프로젝트에서 동일한 디렉터리를 가리키므로, 워크스페이스 내 모든 프로젝트의 소스에서 중단점이 올바르게 해석됩니다.

Tuist 루트 외부의 경로는 매핑되지 않습니다. 루트 외부 프로젝트의 캐시 키는 체크아웃 위치에 따라 달라지므로, 다른 체크아웃 및 머신에서는 해당 프로젝트의 캐시를 적중시키지 못합니다. 캐시 키를 체크아웃 위치와 독립적으로 유지하려면 해당 프로젝트의 매니페스트에서 프로젝트별 매핑을 활성화하세요.

```swift
let checkoutIndependentSettings = Settings.settings(base: [
    "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
    "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
])
```

이 설정을 해당 `Project`에 전달하세요. 다른 프로젝트의 타겟을 디버깅할 때 LLDB는 해당 프로젝트의 소스를 찾을 수 없습니다. 매니페스트 프로젝트 기본 설정은 프로젝트 수준 xcconfig 값보다 우선 적용되므로 매니페스트 자체에서 설정해야 합니다.

이러한 설정을 변경하면 컴파일 캐시 키, 바이너리 캐시 해시 및 선택적 테스팅 해시가 변경되므로 해당 캐시를 다시 워밍해야 합니다. 팀 전체에서 설정을 일관되게 유지하세요.

### 캐시 업로드 정책 {#cache-upload-policy}

기본적으로 캐시 서비스는 아티팩트를 원격 캐시에서 다운로드하고 업로드합니다. 다음 옵션을 사용하여 이를 제어할 수 있습니다. `xcodeCache` 옵션을 `Tuist.swift` 파일에서 사용하여 아티팩트가 다운로드되지만 업로드되지 않는 읽기 전용 모드를 활성화할 수 있습니다.

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: false
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

일반적인 패턴은 빌드가 재현 가능한 CI에서만 아티팩트를 푸시하고 로컬 환경은 읽기 전용으로 유지하는 것입니다. 다음을 사용하여 이를 구현할 수 있습니다. `Environment.isCI`, 이는 다음을 확인합니다. `CI` 환경 변수가 대부분의 CI 제공업체에서 설정되었는지 확인합니다.

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: Environment.isCI
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

이 설정을 사용하면 로컬 빌드는 업로드 없이 캐시된 아티팩트의 이점을 누리는 반면, CI 빌드는 나머지 팀원을 위해 캐시를 채워줍니다.

업로드 정책은 다음을 실행하는 머신에서 프로젝트별로 기록됩니다. `tuist setup cache`. 이를 변경하려면 `upload` 을 업데이트한 후 `tuist setup cache` 을 다시 실행하세요. 그리고 `tuist generate` Tuist가 프로젝트를 생성하는 경우에도 마찬가지입니다. 그 이후의 업로드는 해당 머신의 캐시를 재시작하지 않고도 새 정책을 따릅니다. 동일한 프로젝트의 작업이 하나의 머신에서 동시에 실행되면 해당 정책을 공유하므로, 가장 최근의 `tuist setup cache` 정책이 모든 작업에 적용됩니다.

### 저장소 크기 제한 {#store-size-limit}

컴파일 캐시 저장소는 빌드할 때마다 커집니다. 프로젝트의 저장소 크기를 제한하려면 `storeSizeLimit` 의 `Tuist.swift` 파일:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        storeSizeLimit: .gigabytes(20)
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Tuist는 캐시 프록시가 시작될 때, 즉 빌드가 캐시를 사용하기 전과 빌드가 실행 중이지 않을 때 10분마다 프로젝트의 각 저장소를 확인합니다. `tuist setup cache` 는 프록시가 실행 중이지 않을 때 프록시를 시작하므로, `tuist setup cache` 빌드 전에 실행되고 `tuist teardown cache` 빌드 후에 실행되는 CI 작업은 모든 작업 시작 시 장기간 사용되는 러너의 저장소 크기를 제한합니다. 최신 빌드가 제한 크기의 약 절반 정도를 기록하면 저장소에서 가장 오래된 캐시 출력을 삭제하여, 저장소 크기가 대략 제한 크기 정도로 유지됩니다. 빌드가 실행 중일 때는 저장소가 제한 크기보다 커질 수 있으며, 제한을 설정할 때 이미 제한보다 컸던 저장소도 새 빌드가 해당 크기만큼 기록되면 줄어듭니다. 여러 프로젝트가 기본 위치와 같이 동일한 저장소를 사용하는 경우, 가장 작은 제한 크기가 적용됩니다. 이 제한은 `tuist setup cache`을 실행하는 모든 머신에 적용되므로, 제한을 변경한 후 다시 실행하세요. 이미 실행 중인 캐시 프록시는 계속 실행되며 다음 확인 시 새 제한을 적용합니다.

### 모듈 캐시 해시 {#module-cache-hashes}

컴파일 캐시 설정은 <.localized_link href="/guides/features/projects/hashing">모듈 캐시 해시</.localized_link>. Tuist는 모든 `COMPILATION_CACHE_*` 빌드 설정과 모든 `-cas-plugin-option` 플래그와 해당 값을 해시에서 제외합니다. `enableCaching` 를 켜거나 끄거나 업로드 정책을 변경해도 타겟의 해시는 유지되므로, <.localized_link href="/guides/features/cache/module-cache">모듈 캐시</.localized_link> 의 미리 캐시된 바이너리는 여전히 유효합니다. Xcode 캐시를 사용하거나 사용하지 않은 빌드를 동일한 모듈 캐시와 비교할 수 있습니다.

> [!NOTE]
> **접두사 매핑 설정은 해시에 포함됩니다**
>
> Xcode 27 이상에서는 `enableCaching: true` 도 설정하며, `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`및 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 설정도 설정합니다. 이 설정들은 모듈 캐시 해시의 일부이므로, Xcode 27 이상에서는 `enableCaching` 를 켜거나 끄면 타겟의 해시가 변경됩니다.

### 대용량 출력의 일부 재사용 {#reusing-parts-of-large-outputs}

서버가 지원하는 경우, Xcode 캐시는 대용량 출력을 청크 단위로 전송하며 이전 버전 이후 변경된 청크만 보내거나 가져옵니다. 청크는 `DerivedData`와 분리된 작은 로컬 캐시에 보관되므로 컴파일 캐시를 정리해도 유지됩니다. 소규모 출력, 이전 서버 및 이전 클라이언트는 일반적인 전체 출력 전송을 사용합니다.

이렇게 하면 재컴파일되는 양이 아니라 다운로드 및 업로드되는 양이 줄어듭니다. 일치하는 청크가 없는 초기 상태의 머신은 여전히 전체 출력을 다운로드합니다.

### 지속적 통합 {#continuous-integration}

CI 환경에서 캐싱을 활성화하려면 로컬 환경과 동일한 명령을 실행해야 합니다. `tuist setup cache`.

작업에서 `xcode-select`나 `DEVELOPER_DIR`을 사용하여 Xcode 버전을 선택해야 한다면, 반드시 `tuist setup cache` 이전에 실행하세요. Xcode 26과 Xcode 27은 컴파일 출력을 서로 다른 형식으로 저장하므로, 이 순서를 지키지 않으면 일부 Tuist 버전에서 원격 캐시 히트가 발생하지 않거나 업로드되지 않습니다.

인증에는 다음 중 하나를 사용할 수 있습니다. <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 인증</.localized_link> (지원되는 CI 제공 업체에 권장) 또는 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link> 을 `TUIST_TOKEN` 환경 변수

OIDC 인증을 사용하는 GitHub Actions 워크플로 예시:
```yaml
name: Build

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - run: tuist setup cache
      - # Your build steps
```

자세한 내용은 <.localized_link href="/guides/integrations/continuous-integration">지속적 통합 가이드</.localized_link> 에서 토큰 기반 인증 및 Xcode Cloud, CircleCI, Bitrise, Codemagic과 같은 다른 CI 플랫폼을 포함한 더 많은 예시를 확인해 보세요.

#### 작업 간 상태를 유지하는 러너 {#persistent-runners}

작업이 `TUIST_TOKEN`(또는 지원 중단된 `TUIST_CONFIG_TOKEN`)으로 인증하면, `tuist setup cache`가 시작하는 캐시 서비스는 해당 토큰을 LaunchAgent 구성과 환경에 유지합니다. 서비스가 실행되는 동안 동일한 macOS 사용자로 실행되는 모든 작업에서 이 토큰을 읽을 수 있습니다. Tuist 및 GitHub 호스팅 러너처럼 각 작업 종료 후 폐기되는 러너는 영향을 받지 않습니다.

**자체 호스팅 GitHub Actions 러너에서**, Tuist 4.222.0부터는 작업이 실패하거나 취소되더라도 작업이 종료되면 서비스가 자동으로 중지됩니다. 수 초 내에 LaunchAgent를 제거하고, 최대 2분간 대기 중인 업로드를 완료한 뒤 종료됩니다. 종료 전까지는 토큰이 환경에 그대로 남아 있습니다. 여러 작업이 서비스를 공유할 경우, `tuist setup cache`를 실행한 마지막 작업이 끝난 후 중지됩니다. macOS 사용자당 캐시 서비스는 하나만 존재하므로, 토큰을 사용해 캐시를 설정하는 작업은 동일한 사용자에 대해 이전에 설정된 서비스를 덮어쓴 후 중지하기도 합니다.

> [!WARNING]
> **모든 작업에서 `tuist setup cache` 실행**
>
> 토큰을 사용해 특정 작업에서 `tuist setup cache`를 한 번 실행하고 후속 작업에서 해당 서비스에 의존했다면, 이제 후속 작업은 로컬 캐시만으로 빌드됩니다. 캐시를 사용하는 모든 작업에 `tuist setup cache`를 추가하세요. 작업 종료 후에도 서비스를 계속 실행하려면 토큰을 사용해 `tuist setup cache`를 실행하는 모든 작업에서 `--keep-running` 플래그를 전달하거나 `TUIST_SETUP_CACHE_KEEP_RUNNING=1`을 설정하세요. 이렇게 하면 `tuist teardown cache`를 실행하기 전까지 후속 작업에서 토큰을 계속 읽을 수 있습니다..

**다른 CI 제공업체 및 이전 Tuist 버전에서**, 작업이 종료된 후에도 서비스가 계속 실행됩니다. 두 개 이상의 작업을 실행하는 자체 호스팅 Mac에서는 토큰을 설정하는 모든 작업이 끝날 때 서비스를 중지해야 합니다. 이때 실패 시에도 실행되는 단계를 추가하세요. 예를 들어 GitHub Actions에서는 다음과 같이 설정합니다.

```yaml
      - run: tuist setup cache
      - # Your build steps
      - if: always()
        run: tuist teardown cache
```

`tuist teardown cache`는 서비스를 중지하고 LaunchAgent를 제거하며, 토큰이 필요하지 않습니다. 진행 중인 업로드가 완료될 때까지 기다리지 않으며, 동일한 macOS 사용자의 다른 실행 중인 빌드는 로컬 캐시만 사용하게 됩니다. 이 단계가 실행되기 전에 머신이 중지되면, 해당 머신에서 `tuist teardown cache`를 실행할 때까지 토큰이 남아 있습니다. 이 단계 없이 해당 작업을 이미 실행한 적이 있는 머신에도 동일하게 적용됩니다.

두 경우 모두 완료되지 않은 업로드는 디스크에 남아 있으며, 컴파일 캐시 저장소가 삭제되거나 1시간 이상 경과하지 않는 한 해당 머신에서 다음 `tuist setup cache` 실행 시 전송됩니다.

Mac에서 여러 작업을 동시에 실행할 경우 각 러너에 별도의 macOS 사용자를 할당하세요. 시크릿을 포함하는 작업과 동일한 macOS 사용자로 포크의 PR과 같이 신뢰할 수 없는 작업을 실행하지 마세요. 신뢰할 수 없는 작업에는 각 작업 종료 후 폐기되는 러너를 사용해야 합니다. 만약 신뢰할 수 없는 작업이 이미 해당 머신에서 실행된 적이 있다면 토큰을 폐기하고 새 토큰을 생성하세요.

CI 제공업체가 지원하는 경우 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 인증</.localized_link>을 사용하세요. 세션 역시 머신에 저장되지만 1시간 이내에 만료됩니다. 계정 토큰에는 작업에 필요한 범위와 프로젝트, 만료 날짜만 부여하세요.

### CI에서의 컴파일레이션 캐시 저장소 {#compilation-cache-store-on-ci}

컴파일레이션 캐시 저장소는 Xcode가 컴파일 출력을 보관하는 로컬 디렉터리입니다.  `COMPILATION_CACHE_CAS_PATH` 빌드 설정이 해당 위치를 지정하며, 기본값은  `CompilationCache.noindex` 내부의  `DerivedData`.

#### 상태 유지 저장소 {#stateful-store}

빌드 간에 저장소를 유지하려면  `COMPILATION_CACHE_CAS_PATH` (및  `TUIST_COMPILATION_CACHE_CAS_PATH` 용  `tuist cache`)를 단일 영구 경로로 지정하고,  [저장소 크기 제한](#store-size-limit).

## 문제 해결 {#troubleshooting}

### 빌드 시 Xcode 캐시 프록시 실패 경고 {#cas-proxy-failed}

빌드에서 다음과 같은 경고가 표시되고 Xcode가  `CAS error:` 또는  `CAS operation failed:` 를 어떤 컴파일에서 먼저 오류가 발생했는지에 따라 접두사로 붙이는 경우:

```
warning: CAS error: The Tuist Xcode cache proxy at /Users/you/.local/state/tuist/cas-proxy.sock failed (proxy connect: No such file or directory (os error 2)). Compilations that needed it used the local cache only, without remote cache hits. Their uploads are kept on disk and sent once the proxy is reachable again. Run `tuist setup cache` if the proxy is not running.
```

그러면 컴파일레이션 캐시가  `tuist setup cache` 이 설치한 로컬 캐시 프록시에 도달하지 못한 것입니다. 빌드는 여전히 성공하지만, 영향을 받은 컴파일은 원격 캐시 히트를 얻지 못하므로 빈 캐시로 빌드하는 것과 동일하게 실행됩니다. 업로드된 파일은 디스크에 보관되었다가 프록시가 다시 요청을 처리할 수 있게 되면 전송됩니다. 같은 빌드 중에 프록시가 복구되면 해당 빌드 내에서, 그렇지 않으면 같은 머신에서의 다음 빌드 중에 전송됩니다. 작업 후 폐기되는 CI 머신은 이를 잃게 됩니다. 경고는 빌드당 한 번씩 Xcode의 Issue navigator와  `xcodebuild` 출력에 표시됩니다.

프록시가 실행 중인지 확인하려면 경고에 언급된 소켓을 수신하는 프로세스를 찾으세요.

```bash
lsof ~/.local/state/tuist/cas-proxy.sock
```

명령어가 아무것도 출력하지 않으면  `tuist setup cache` 을 실행하여 프록시를 다시 시작하세요. CI에서는 모든 작업에서  `tuist setup cache` 호출 전에  `xcodebuild` 을 실행하세요.

### 빌드가 매우 느리고  `CAS error: deadlineExceeded` 경고를 발생시킵니다 {#cas-deadline-exceeded}

빌드가 예상보다 훨씬 오래 걸리고 Xcode 빌드 로그에 다음과 같은 경고로 가득 차 있다면:

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): No such file or directory (errno: 2)))
note: cache key query failed
```

또는:

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): Connection refused (errno: 61)))
```

그러면  `COMPILATION_CACHE_REMOTE_SERVICE_PATH` 가 아무도 수신하지 않는 소켓을 가리키는 것입니다. 일반적으로 이전 버전의 Tuist가 구성한 프로젝트별 소켓(`~/.local/state/tuist/<org>_<project>.sock`)입니다. Tuist는 더 이상 해당 소켓을 제공하지 않습니다. Xcode는 빠르게 실패하는 대신 모든 컴파일레이션 캐시 요청에서 연결을 재시도하므로 빌드에 한 시간 이상이 걸릴 수 있으며, Tuist는 이 동작을 변경할 수 없습니다.

해결 방법:

- **생성된 프로젝트**: 실행 `tuist generate` 를 다시 실행하세요.
- **기타 프로젝트**: 에서  `COMPILATION_CACHE_*` 빌드 설정을  `tuist setup cache` 출력됩니다. 자세한 내용은 [Xcode 빌드 설정 구성](#configure-xcode-build-settings).

Xcode 캐시를 사용하지 않는 경우, `COMPILATION_CACHE_*` 빌드 설정을 대신 제거하고 `tuist teardown cache`.

### `uploaded CAS output` 업로드가 비활성화되어 있어도 로컬에 표시됩니다 {#uploaded-cas-output-with-upload-disabled}

다음일 때 `xcodeCache: .xcodeCache(upload: false)` (또는 `upload: Environment.isCI` CI가 아닌 머신에서) 설정되어 있으면 여전히 `note: uploaded CAS output ...` 빌드 로그에서 확인할 수 있습니다. `xcodebuild` 해당 호출을 건너뛸 수 없어 Tuist가 여전히 수신하지만 Tuist 서버에는 아무것도 업로드하지 않습니다. 대시보드 지표는 이를 반영하므로 잘못된 업로드 트래픽이 보고되지 않습니다.

## 관련 {#related}

살펴보기 [Tuist의 공유 캐시](https://tuist.dev/cache) 엔지니어링 팀과 코딩 에이전트가 빌드 아티팩트를 어떻게 재사용하는지 확인하세요.
