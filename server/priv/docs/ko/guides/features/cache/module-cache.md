---
{
  "title": "모듈 캐시",
  "titleTemplate": ":title · 캐시 · 기능 · 가이드 · Tuist",
  "description": "Tuist 모듈 캐시로 컴파일된 바이너리를 캐시하고 팀과 공유하세요."
}
---

# 모듈 캐시 {#module-cache}

> [!IMPORTANT]
> **요구 사항**
>
> - 하나의 <.localized_link href="/guides/features/projects">생성된 프로젝트</.localized_link>. 모듈 캐시는 Tuist가 백그라운드에 유지하는 프로젝트 그래프를 읽어 `Project.swift` 타겟을 해시하고 바이너리로 대체합니다.

Tuist 모듈 캐시는 모듈을 바이너리(`.xcframework`)로 캐시하고 다양한 환경에서 공유하여 빌드 시간을 최적화하는 강력한 방법을 제공합니다. 이 기능을 통해 이전에 생성된 바이너리를 활용하여 반복 컴파일 필요성을 줄이고 개발 프로세스의 속도를 높일 수 있습니다. 캐시가 느린 빌드의 어떤 부분을 제거하는지 확인하려면 [느린 빌드](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **Xcode 캐시와 함께 사용**
>
> 모듈 캐시와 <.localized_link href="/guides/features/cache/xcode-cache">Xcode 캐시</.localized_link> 는 서로 다른 세분화 수준에서 작동하므로 상호 보완적입니다. 모듈 캐시는 빌드 실행 전에 전체 모듈을 사전 빌드된 `.xcframework`로 대체하는 반면, Xcode 캐시는 빌드 중에 컴파일 출력을 재사용합니다.
>
> 컴파일 캐시 설정은 모듈 캐시 해시의 일부가 아니므로 Xcode 캐시를 켜거나 꺼도 이미 웜업된 바이너리가 유지됩니다. Xcode 27 이상에서는 함께 제공되는 접두사 매핑 설정이 해시됩니다. 자세한 내용은 <.localized_link href="/guides/features/cache/xcode-cache#module-cache-hashes">모듈 캐시 해시</.localized_link>.

## 웜업 {#warming}

Tuist는 효율적으로 <.localized_link href="/guides/features/projects/hashing">해시를 활용하여</.localized_link> 의존성 그래프의 각 타겟에 대해 변경 사항을 감지합니다. 이 데이터를 활용하여 이러한 타겟에서 파생된 바이너리를 빌드하고 고유 식별자를 할당합니다. 그래프 생성 시점에서 Tuist는 원래 타겟을 해당 바이너리 버전으로 원활하게 대체합니다.

이 작업은 *"웜업"으로 알려져 있으며,* 로컬 사용이나 Tuist를 통해 팀원 및 CI 환경과 공유할 바이너리를 생성합니다. 캐시 웜업 프로세스는 간단하며 다음 명령어로 시작할 수 있습니다.

```bash
tuist cache
```

이 명령어는 프로세스 속도를 높이기 위해 바이너리를 재사용합니다.

바이너리 업로드에 실패하더라도 명령어는 나머지를 계속 업로드한 후 0이 아닌 상태로 종료되고 업로드되지 않은 타겟 목록을 표시합니다. `tuist cache` 명령어를 다시 실행하여 재시도할 수 있습니다. 로컬 캐시에서 찾은 바이너리를 확인하고 원격 캐시에 없는 바이너리만 업로드하므로 로컬 캐시를 먼저 정리할 필요가 없습니다. `--no-upload` 로컬 캐시에만 바이너리를 저장합니다.

### xcodebuild 래퍼 사용하기 {#xcodebuild-wrapper}

앱 빌드에서 커스텀 툴체인을 선택하기 위해 래퍼를 사용하는 경우, 캐시 웜업 시 `TUIST_XCODEBUILD_PATH`를 동일한 실행 파일의 절대 경로로 설정하세요:

```bash
TUIST_XCODEBUILD_PATH="$PWD/scripts/custom xcodebuild" tuist cache
```

Tuist는 래퍼를 직접 실행합니다. `"$@"`를 사용해 모든 인수를 `xcodebuild`로 전달하세요. 래퍼만 변경해서는 기존 캐시된 바이너리가 무효화되지 않습니다.

### 대상 선택 {#destination-selection}

사용 `--destination simulator` 또는 `--destination device` 하나의 대상에 대해 캐시, 생성, 테스트를 수행하려면

```bash
tuist cache --destination simulator
tuist generate --destination simulator
tuist test --destination simulator

tuist cache --destination device
tuist generate --destination device
tuist test --destination device -- -destination 'platform=iOS,id=DEVICE_IDENTIFIER'
```

기본값은 `all`이며, Mac Catalyst를 포함한 타겟이 지원하는 모든 대상을 유지합니다. 이후 `tuist cache` 캐시된 슬라이스를 재사용하고 누락된 SDK만 빌드합니다. 일반 생성은 필요한 슬라이스가 누락된 경우 모듈의 소스를 유지합니다.

제한된 생성은 소스 타겟을 선택한 대상으로 제한하고 매크로를 포함한 네이티브 macOS 타겟을 유지합니다. 두 제한 모드 모두 Mac Catalyst를 포함하지 않습니다. `--destination all` 모든 대상을 복원하려면

`tuist test --destination` 선택한 대상의 슬라이스만 사용하고 다운로드하므로 시뮬레이터 테스트 실행은 시뮬레이터 전용 또는 전체 웜업의 바이너리를 사용할 수 있습니다. 전달된 대상이 `xcodebuild` 이후 `--` 일치하지 않으며, `--destination device` 디바이스가 필요합니다 `-destination`. 선택적 테스팅 해시는 대상에 의존하지 않으므로, 서로 다른 `--destination` 값을 가진 실행도 테스트 결과를 공유합니다.

슬라이스별 캐싱은 iOS 및 macOS를 지원합니다. SDK의 표준 아키텍처 세트보다 적은 아키텍처를 빌드하는 슬라이스(예:  `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`)는 해당 아키텍처로 캐시되며, 동일한 아키텍처를 제외하도록 설정된 빌드에서만 사용됩니다. Tuist는 프로젝트 및 타겟의 빌드 설정, xcconfig 파일, 그리고 `XCODE_XCCONFIG_FILE`에서 해당 설정을 읽습니다. 다른 빌드 설정을 참조하는 값 등 평가할 수 없는 아키텍처 설정은 전체 아티팩트 캐싱을 유지하며, 다른 플랫폼과 지원되지 않는 제품도 마찬가지입니다. 레거시 모듈 캐싱은 항상 전체 아티팩트를 다운로드하며 `--destination all` 워밍 시 필요합니다.

### 원격 업로드 수락 {#remote-upload-admission}

최신 모듈 캐싱은 REAPI를 사용합니다. 사용량이 많은 캐시가 일시적으로 업로드를 거부하며 `RESOURCE_EXHAUSTED`를 반환하면, Tuist는 지터를 적용한 백오프를 수행하고 표준 `google.rpc.RetryInfo` 최소 지연 시간을 준수하며 제한된 대기 예산 내에서 재시도합니다. 업로드 수락은 호출당 최대 6회의 재시도를 허용합니다. 각 Blob 업로드 작업은 존재 확인, 일괄 업로드, 스트리밍 쓰기에서 60초의 누적 백오프 예산을 공유합니다. 동시 대기는 각각 예산을 소모하므로, 반복적인 거부는 대기열의 모든 Blob에 1분간의 재시도를 부여하지 않습니다. 성공적인 전송은 이 예산을 소모하지 않으며 예산이 소진되어도 취소되지 않습니다. 작업 결과 게시에는 자체적인 제한 예산이 있습니다. 지수 지연은 1초로 시작하여 비례 지터 전에 30초까지 증가합니다. 서버에 필요한 지연 시간이 남은 예산을 초과하면, Tuist는 지시보다 일찍 재시도하는 대신 실패합니다. 취소는 백오프를 중단하며, 캐시 읽기는 짧은 재시도를 유지하여 과부하로 인해 생성이 중단되지 않도록 합니다.

이러한 기본값은 재시도 힌트가 없는 이전 Kura 버전에도 도움이 됩니다. 더 긴 재시도는 지속적인 과부하가 아닌 일시적인 경합을 흡수합니다. 다음을 줄이거나 [캐시 동시성 제한](#cache-concurrency-limit) 을 워밍 작업에 적용하거나, 거부가 지속될 경우 서버 용량을 늘리세요. 자세한 내용은 [Kura 업로드 사이징](https://github.com/tuist/tuist/blob/main/kura/README.md#upload-admission-and-sizing) 에서 Pod 메모리 추정치 및 수락 지표를 참조하세요.

### 구성 선택 {#configuration-selection}

다음을 전달하지 않고 캐시를 워밍할 때 `--configuration`, Tuist는 사용할 빌드 구성을 다음 순서로 선택합니다.

1. 해당 [`defaultConfiguration`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist/generationoptions/defaultconfiguration) 매니페스트의  `Project.Options.generationOptions`설정, 있는 경우입니다.
2. 그렇지 않은 경우, 변형의 첫 번째 빌드 구성 `debug`, 이름을 알파벳 순으로 정렬한 것 중 첫 번째입니다.

특정 구성에 대해 캐시를 워밍하려면 명시적으로 전달하세요.

```bash
tuist cache --configuration Release
```

## 사용법 {#usage}

기본적으로 Tuist 명령어가 프로젝트 생성을 필요로 할 때, 사용 가능한 경우 캐시의 바이너리 등가물로 종속성을 자동으로 대체합니다. 또한, 집중할 타겟 목록을 지정하면 Tuist는 사용 가능한 경우 종속된 타겟도 캐시된 바이너리로 대체합니다. 다른 방식을 선호하는 경우, 특정 플래그를 사용하여 이 동작을 완전히 옵트아웃할 수 있는 옵션이 있습니다.

::: code-group
```bash [Project generation]
tuist generate # Only dependencies
tuist generate Search # Dependencies + Search dependencies
tuist generate Search Settings # Dependencies, and Search and Settings dependencies
tuist generate --cache-profile none # No cache at all
```

```bash [Testing]
tuist test
```
<!-- -->
:::

> [!WARNING]
> 바이너리 캐싱은 시뮬레이터나 디바이스에서 앱을 실행하거나 테스트를 실행하는 것과 같은 개발 워크플로우를 위해 설계된 기능입니다. 릴리스 빌드용으로는 설계되지 않았습니다. 앱을 아카이브할 때는 다음을 사용하여 소스가 포함된 프로젝트를 생성하세요. `--cache-profile none`.

## 캐시 프로필 {#cache-profiles}

Tuist는 프로젝트를 생성할 때 타겟을 캐시된 바이너리로 얼마나 적극적으로 대체할지 제어하는 캐시 프로필을 지원합니다.

- 내장 프로필:
  - `only-external`: 외부 종속성만 대체(시스템 기본값)
  - `all-possible`: 가능한 한 많은 타겟 대체(내부 타겟 포함)
  - `none`: 캐시된 바이너리로 대체하지 않음

다음으로 프로필을 선택하세요. `--cache-profile` on `tuist generate`:

```bash
# Built-in profiles
tuist generate --cache-profile all-possible

# Custom profiles (defined in Tuist Config)
tuist generate --cache-profile development

# Use config default (no flag)
tuist generate

# Focus on specific targets (implies all-possible)
tuist generate MyModule AnotherTarget

# Disable binary replacement entirely
tuist generate --cache-profile none
```

> [!NOTE]
> **지원 중단된 플래그**
>
> 해당 `--no-binary-cache` 플래그는 지원 중단되었습니다. 대신 `--cache-profile none` 을 사용하세요. 지원 중단된 플래그도 하위 호환성을 위해 계속 작동합니다.

유효 동작 해결 시 우선순위(높은 순):

1. `--cache-profile none`
2. 타겟 포커스(타겟을 다음으로 전달 `generate`) → 프로필 `all-possible`
3. `--cache-profile <value>`
4. 설정 기본값(설정된 경우)
5. 시스템 기본값(`only-external`)

## 지원되는 제품 {#supported-products}

Tuist에서 캐시할 수 있는 타겟 제품은 다음뿐입니다.

- 프레임워크(정적 및 동적), 다음에 의존하는 테스트 지원 프레임워크 포함 [XCTest](https://developer.apple.com/documentation/xctest) 또는 Swift Testing
- 라이브러리(정적 및 동적), XCTest 또는 Swift Testing에 의존하는 테스트 지원 라이브러리 포함
- 번들
- Swift 매크로

테스트 번들은 모듈 캐시에서 계속 제외됩니다. 즉,  `unitTests` 그리고 `uiTests`  타겟은 바이너리로 캐시되지 않지만, 테스트가 의존하는 일반 프레임워크 및 라이브러리 타겟은 XCTest 또는 Swift Testing을 링크하더라도 캐시할 수 있습니다.

캐시된 라이브러리 `.xcframework`는 생성된 프로젝트가 이를 가져오는 데 필요한 메타데이터를 유지합니다. 여기에는 소스 타겟이 공개 헤더를 선언할 때 Swift 모듈 및 공개 C/Objective-C 헤더가 포함됩니다.

> [!NOTE]
> **업스트림 의존성**
>
> 타겟이 캐시 불가능하면 업스트림 타겟도 캐시 불가능해집니다. 예를 들어, 다음 의존성 그래프가 있다고 할 때 `A > B`A가 B에 의존하는 경우 B가 캐시 불가능하면 A 역시 캐시 불가능해집니다.

## 분석 {#analytics}

열기 **모듈 캐시 → 모듈** 프로젝트 대시보드에서 캐시 미스가 자주 발생하는 모듈을 찾으세요. 개선하려는 환경을 선택합니다. 예: **CI**, 및 날짜 범위를 선택합니다. 개요에는 캐시 히트, 미스 및 미스가 발생한 모듈이 표시됩니다. 모듈을 열면 히스토리와 각 관측값에 할당된 이유가 표시됩니다.

해당 **미스** 드롭다운에서는 하나의 이유에 대한 카운트와 설명을 선택합니다. 차트에는 네 가지 이유의 분포가 표시됩니다. 모듈 페이지에서 히스토리의 **이유**  필터를 사용하여 개별 발생 사항을 확인하세요. 이유 배지 위에 마우스를 올리거나 키보드로 포커스하면 정의가 표시됩니다.

### 미스 이유 {#miss-reasons}

| 이유 | 의미 |
| --- | --- |
| **변경됨** | 모듈 자체의 비교 입력이 변경되었습니다. 여기에는 파일 해시, 빌드 설정, 해결된 구성 및 컴파일러 식별자가 포함됩니다. 소스 편집은 가능한 원인 중 하나일 뿐입니다. |
| **업스트림** | 모듈 자체의 비교 입력은 동일하게 유지되었지만, 의존성 또는 외부 패키지 해시가 변경되었습니다. 모듈의 소스 파일은 변경되지 않았을 수 있습니다. |
| **콜드** | 비교할 이전 모듈 관찰 기록이 없거나, 보고된 입력으로 미스를 설명할 수 없으며 이전 원격 사용 가능 여부에 대한 유효한 증거가 없습니다. 콜드는 모듈이 한 번도 캐시된 적이 없다는 것을 증명하지 않습니다. |
| **제거됨** | 정확한 캐시 키가 이전에 동일한 프로젝트의 동일한 기록된 캐시 엔드포인트에서 원격 히트를 기록했지만, 지금은 미스입니다. |

라벨링된 미스의 경우 **제거됨**, 아티팩트가 이전에 원격 캐시에서 다운로드되었지만 이번에는 재사용할 수 없었습니다. 제거가 가장 유력한 원인이지만, 접근 또는 다운로드 실패로도 미스를 설명할 수 있습니다. Tuist는 이전 원격 히트를 발견한 경우에만 이 라벨을 할당합니다. 이전 미스 및 로컬 히트만으로는 충분하지 않습니다.

예시:

| 시나리오 | 분류 |
| --- | --- |
| 이전 관찰 기록이나 유효한 원격 히트 없이 모듈이 미스되는 경우 | 콜드 |
| A가 변경됨. B는 A에 의존하고 C는 B에 의존하며, 세 키 모두 변경됨 | A는 변경됨. B와 C는 업스트림 |
| 소스와 설정은 변경되지 않은 상태에서 워밍 후 컴파일러 버전이 변경됨 | 두 관찰 모두 컴파일러 입력을 보고하는 경우 영향을 받은 미스는 변경됨으로 분류됨 |
| 정확한 키가 원격으로 다운로드된 후, 아티팩트가 제거되어 미스되는 경우 | 이전 히트가 증거로 유효한 경우 제거됨 |
| 키가 반복적으로 미스되고 성공적으로 워밍된 적이 없는 경우 | 콜드 상태로 유지될 수 있음 |

이유는 관찰을 설명하며, 키에 영구적으로 첨부되는 라벨이 아닙니다. 예를 들어, 컴파일러 업그레이드 후 첫 미스는 변경됨이 될 수 있지만, 해당 새 키의 이후 미스는 원격에서 사용 가능한 것으로 관찰된 적이 없다면 콜드가 될 수 있습니다.

### 캐시 히트율 개선 {#improving-cache-hit-rate}

1. **일관된 기준선을 선택하세요.** CI와 대표적인 날짜 범위로 시작하세요. 모듈을 미스 횟수순으로 정렬한 다음, 히트율, 의존 모듈 및 빌드 비용을 고려하세요. 자주 미스되는 비용이 큰 의존성을 수정하면 작은 모듈의 히트율을 개선하는 것보다 더 많은 시간을 절약할 수 있습니다. 변경 후 동일한 환경과 유사한 워크로드를 비교하세요.
2. **변경됨 미스를 조사하세요.** 관련 실행을 열고 전체 키와 보고된 입력을 비교하세요. 의도한 Xcode/컴파일러 버전, 구성 및 대상에 대해 워밍 및 소비 작업을 정렬하세요. 의도적인 변경 후 다시 워밍하세요. 휘발성이 있는 생성 파일이나 환경에 종속된 설정으로 인해 안정적이던 모듈이 무효화된다면 해당 입력을 조사하세요. 바이너리 호환성에 영향을 미치는 입력은 해시에 유지하세요.
3. **업스트림 미스를 변경된 의존성까지 추적하세요.** 직접적인 변경 사항을 찾기 위해 해당 기록을 확인하세요. 결과 키를 워밍하면 재사용을 복원할 수 있습니다. 자주 변경되는 구현으로 인해 많은 비용이 드는 의존 모듈이 무효화된다면, 다음에서 설명하는 대로 더 작은 모듈이나 안정적인 인터페이스를 고려하세요. [효율성](#efficiency).
4. **콜드 미스에 대한 워밍 범위를 확인하세요.** 워밍이 필요한 모듈을 선택하고, 소비 작업의 구성 및 환경을 사용하며, 아티팩트를 성공적으로 업로드하는지 확인하세요. 실제 CI 작업에서 사용하는 전체 키를 확인하세요. 워밍과 소비가 서로 다른 키를 요청하는 경우, 캐시가 제거되었다고 가정하기 전에 해싱 입력을 확인하세요. 모듈의 소스가 변경되지 않았더라도 이전에 성공적으로 업로드된 적이 없어 반복적으로 미스되는 경우가 있을 수 있습니다.
5. **제거됨 미스에 대한 증거를 사용하세요.** 소비 실행의 키와 엔드포인트를 확인한 다음, 소비 실행의 캐시 경고와 워밍 작업의 업로드 결과를 확인하세요. 해당되는 경우 보존 또는 제거를 확인하세요. 필요한 아티팩트를 다시 워밍하고 후속 히트를 확인하세요. 여전히 미스되는 경우, 관련 실행 링크와 로그를 지원팀에 공유하세요.

해시 비교를 위해, 워밍 및 소비하려는 구성을 사용하여 각 관련 환경에서 다음을 실행하세요.

```bash
tuist hash cache --configuration Debug --verbose
```

모듈의 전체 해시와 구성 요소 블록을 비교하세요. 변경되지 않은 동일한 머신에서 명령을 반복하면 일반적으로 동일한 결과가 나와야 합니다. 불일치를 조사하려면 실제 워밍 및 소비 환경을 비교하세요. 두 명령 모두 캐시를 히트할 필요는 없습니다. 다음을 참조하세요. <.localized_link href="/guides/features/projects/hashing#debugging">해싱 진단</.localized_link> 추가 확인을 위해.

## 효율성 {#efficiency}

바이너리 캐싱으로 달성할 수 있는 효율성 수준은 그래프 구조에 크게 좌우됩니다. 최상의 결과를 얻으려면 다음을 권장합니다.

1. 깊이 중첩된 의존성 그래프는 피하세요. 그래프가 얕을수록 좋습니다.
2. 구현 타겟 대신 프로토콜/인터페이스 타겟으로 의존성을 정의하고, 최상위 타겟에서 구현을 의존성 주입하세요.
3. 자주 수정되는 타겟은 변경 가능성이 낮은 더 작은 타겟으로 분할하세요.

위의 제안 사항은 <.localized_link href="/guides/features/projects/tma-architecture">모듈형 아키텍처</.localized_link>의 일부이며, 이는 바이너리 캐싱뿐만 아니라 Xcode 기능의 이점도 극대화할 수 있도록 프로젝트를 구조화하는 방법으로 제안하는 것입니다.

## 권장 설정 {#recommended-setup}

다음을 수행하는 CI 작업을 **메인 브랜치의 모든 커밋에서 실행하여** 캐시를 워밍업하도록 구성하는 것을 권장합니다. 이렇게 하면 캐시에 항상 다음 변경 사항에 대한 바이너리가 포함되어 `main` 로컬 및 CI 브랜치 빌드가 이를 기반으로 증분 빌드될 수 있습니다.

> [!TIP]
> **캐시 워밍업 격리 유지**
>
> 다음을 `tuist cache` 생성된 워크스페이스에 의존하는 후속 단계 없이 전용 CI 단계에서 실행하세요. `tuist cache` 는 캐시 빌드를 위해 워크스페이스를 수정하므로, 워크스페이스가 필요한 모든 CI 단계는 `tuist generate` 먼저 실행하여 새롭고 사용 가능한 워크스페이스를 확보해야 합니다.

> [!TIP]
> **캐시 워밍업 시 바이너리 사용**
>
> 해당 `tuist cache` 명령어는 워밍업 속도를 높이기 위해 바이너리 캐시도 활용합니다.

다음은 일반적인 워크플로의 몇 가지 예입니다.

### 개발자가 새로운 기능 작업을 시작할 때 {#a-developer-starts-to-work-on-a-new-feature}

1. 에서 새 브랜치를 생성하고 `main`.
2. 다음을 실행하면 `tuist generate`.
3. Tuist가 다음에서 최신 바이너리를 가져오고 `main` 이를 사용해 프로젝트를 생성합니다.

### 개발자가 변경 사항을 업스트림에 푸시할 때 {#a-developer-pushes-changes-upstream}

1. CI 파이프라인이 다음을 실행하여 `xcodebuild build` 또는 `tuist test` 프로젝트를 빌드하거나 테스트합니다.
2. 워크플로는 다음에서 최신 바이너리를 가져오고 `main` 이를 사용해 프로젝트를 생성합니다.
3. 그런 다음 프로젝트를 증분 빌드하거나 테스트합니다.

## 구성 {#configuration}

### 캐시 동시성 제한 {#cache-concurrency-limit}

설정 `TUIST_CACHE_CONCURRENCY_LIMIT` 을 양의 정수로 설정하여 다운로드와 업로드를 모두 제한합니다. 예를 들어, 웜 작업에서 소규모 자체 호스팅 캐시의 부하를 줄일 수 있습니다:

```bash
TUIST_CACHE_CONCURRENCY_LIMIT=2 tuist cache
```

설정하지 않으면 REAPI 업로드에는 8개의 전송 작업이 사용됩니다. 다운로드의 경우 blob이 ByteStream을 필요로 하면 8개, 배치 전용 계획에서는 32개가 사용됩니다. 레거시 HTTP 캐시 경로의 기본값은 100이며, 이 기본값은 REAPI에 적용되지 않습니다. 이전에 문서화된 값을 포함한 잘못된 값은 `none`, 제한을 제거하는 대신 기본값을 유지합니다. 다음을 사용하여 `unset TUIST_CACHE_CONCURRENCY_LIMIT` 기본값을 복원할 수 있습니다.

제한은 작업 또는 CI 작업 전체에 전역으로 적용되는 것이 아니라 전송 작업별로 적용됩니다. 제한이 2인 3개의 동시 웜 작업은 동일한 캐시에 대해 6개의 업로드를 활성화할 수 있습니다. 소비자 작업은 변수를 설정하지 않은 상태로 두어 기본 다운로드 병렬 처리를 유지할 수 있습니다.

### 캐시 웜 스크래치 디렉터리 {#cache-warm-scratch-directory}

기본적으로, `tuist cache` 는 빌드 중간 파일과 조립된 캐시 아티팩트를 위한 임시 스크래치 디렉터리를 생성한 후 캐시 웜이 완료되면 이를 제거합니다. 이러한 파일을 관리하는 디렉터리에 보관하려면 `TUIST_CACHE_WARM_SCRATCH_DIRECTORY`.

경로는 절대 경로이거나 현재 작업 디렉터리에 대한 상대 경로일 수 있습니다. Tuist는 디렉터리가 존재하지 않으면 생성합니다. 이미 존재하는 경우 비어 있는 디렉터리여야 합니다.

이 환경 변수가 설정되면 Tuist는 명령이 완료된 후 디렉터리와 그 내용을 그대로 남겨둡니다. 호출자는 다음 캐시 웜 전에 이를 정리할 책임이 있습니다. 변수가 설정되지 않으면 Tuist는 계속 임시 디렉터리를 사용하고 제거합니다.

외부 빌드 타겟을 웜해야 하는 경우 Tuist는 호출자 소유의 스크래치 디렉터리를 거부합니다. 외부 빌드 스크립트는 자체 출력 위치를 제어하므로 Tuist는 해당 출력이 스크래치 디렉터리 내에 유지되도록 보장할 수 없습니다.

### 코드 커버리지 {#code-coverage}

모듈 캐시의 타겟은 미리 빌드된 바이너리이며, 테스트 실행은 해당 바이너리가 커버리지 카운터와 함께 빌드된 경우에만 코드를 측정합니다. 이 섹션에서는 캐시가 커버리지를 처리하는 방법을 설명합니다. 엔드투엔드 커버리지를 설정하려면 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">코드 커버리지</.localized_link>. 프로젝트의 커버리지를 켜려면 `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

다음과 함께 `enabled`, 모든 명령과 모든 환경은 프로젝트 자체 타겟에 대해 캐시의 계측된 변형 하나를 읽으므로 CI에서의 단일 웜 작업이 CI와 로컬 머신에 모두 제공됩니다:

| 명령 | 프로젝트의 타겟 | 외부 패키지 |
| --- | --- | --- |
| `tuist cache` (디버그 구성) | 계측된 바이너리 웜 | 일반 바이너리 웜 |
| `tuist cache` (릴리스 구성) | 일반 바이너리 웜 | 일반 바이너리 웜 |
| `tuist hash cache` | 계측된 키 출력 | 일반 키 출력 |
| `tuist generate` | 계측된 바이너리 읽기 | 일반 바이너리 읽기 |
| `tuist test` | 계측된 바이너리 읽기 | 일반 바이너리 읽기 |

이 옵션은 Xcode가 디버그로 처리하는 모든 구성에 적용됩니다. 릴리스 빌드는 절대 계측되지 않습니다. Tuist는 또한 해당 구성에서 프로파일 런타임을 링크하며(`CLANG_COVERAGE_MAPPING_LINKER_ARGS`), 커버리지를 수집하지 않는 빌드도 계측된 바이너리를 링크하고, 자동으로 생성하는 스키마와 사용자가 정의한 스키마의 테스트 작업에서 커버리지를 켭니다. 단, 다음을 `coverage` 설정하지 않은 상태로 둡니다.

사용자가 정의한 스키마는 자체적으로 커버리지를 설정하지 않는 한 이 옵션을 따릅니다: `.options(coverage: false)` 은(는) 이를 끄고 `.options(coverage: true)` 은(는) 옵션의 설정과 관계없이 이를 켭니다. 테스트 계획은 자체적으로 커버리지를 결정하며, `-enableCodeCoverage` 은 여전히 Xcode에서와 마찬가지로 실행을 재정의합니다. 커버리지를 수집하지 않고 계측된 바이너리를 읽는 실행은 정상적으로 빌드 및 테스트됩니다. 실행이 커버리지를 수집하지만 프로젝트의 타겟이 일반 바이너리로 캐시에서 제공된 경우, Tuist는 해당 타겟의 커버리지가 측정되지 않았다는 경고를 표시합니다.

해당 `TUIST_COVERAGE_ENABLED` 환경 변수(`1` 또는 `0`)가 다음보다 우선합니다. `coverage: .coverage(enabled:)`. 캐시를 워밍하는 명령어와 캐시를 읽는 명령어가 일치하도록, 단일 명령어가 아닌 CI 워크플로와 같은 전체 환경에 대해 설정하세요.

`prefixMapping` (자세한 내용은 <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Xcode 캐시</.localized_link>)에 자체 재정의가 있습니다. 해당 `TUIST_COVERAGE_PREFIX_MAPPING` 환경 변수(`1` 또는 `0`)가 다음보다 우선합니다. `coverage: .coverage(prefixMapping:)`.

비활성화로 재정의하면 커버리지가 활성화된 상태로 워밍된 캐시가 채우지 않는 일반 변형을 읽으므로, 해당 타겟은 소스에서 빌드됩니다. Release 워밍은 항상 일반 바이너리를 워밍합니다.

> [!IMPORTANT] 모든 곳에서 값을 동일하게 유지
> `enabled` 그리고 `prefixMapping` 프로젝트 타겟의 빌드 설정과 캐시 키, 그리고 테스트 타겟의 선택적 테스팅 해시를 변경합니다. 캐시를 공유하는 모든 머신에서 동일한 값으로 설정하고, 환경(예:  `Environment.isCI`)에서 파생하지 마세요. CI와 로컬 머신 간의 값이 다르면 서로 다른 키가 할당됩니다. 환경 변수도 마찬가지입니다. 다음을 사용한 실행은 `TUIST_COVERAGE_ENABLED=0` 커버리지가 활성화된 실행의 바이너리나 선택적 테스팅 결과를 재사용하지 않습니다.

참고 사항:

- 계측된 바이너리는 더 큽니다. 정적 아카이브와 동적 라이브러리의 경우 약 20~30% 정도 커집니다. 디버그 빌드는 동일한 속도로 실행됩니다.
- Xcode의 커버리지 보고서는 이 옵션 사용 여부와 관계없이 캐시에서 가져온 코드를 절대 표시하지 않습니다. Tuist의 커버리지 업로드는 이를 측정합니다. Xcode에서 타겟의 커버리지를 확인하려면, 다음을 사용하여 포커스를 맞추고 `tuist generate <target>` 소스에서 빌드되도록 하세요.

## 문제 해결 {#troubleshooting}

### 타겟에 바이너리를 사용하지 않음 {#it-doesnt-use-binaries-for-my-targets}

다음 <.localized_link href="/guides/features/projects/hashing#debugging">해시가</.localized_link> 환경과 실행에 걸쳐 결정론적임을 확인하세요. 프로젝트에 환경에 대한 참조(예: 절대 경로)가 있는 경우 이런 문제가 발생할 수 있습니다. 다음을 사용하여 `diff` 명령어를 사용하여 연속으로 두 번 호출한 `tuist generate` 또는 환경이나 실행 간에 생성된 프로젝트를 비교할 수 있습니다.

또한 타겟이 직접적 또는 간접적으로 다음에 의존하지 않는지 확인하세요: <.localized_link href="/guides/features/cache/module-cache#supported-products">캐시할 수 없는 타겟</.localized_link>.

### 누락된 심볼 {#missing-symbols}

소스를 사용할 때 Xcode의 빌드 시스템은 Derived Data를 통해 명시적으로 선언되지 않은 의존성을 해결할 수 있습니다. 하지만 바이너리 캐시에 의존할 때는 의존성을 명시적으로 선언해야 합니다. 그렇지 않으면 심볼을 찾을 수 없어 컴파일 오류가 발생할 가능성이 높습니다. 이를 디버깅하려면 다음을 사용하고 <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">`tuist inspect dependencies --only implicit`</.localized_link> 명령어를 사용하고 CI에서 설정하여 암시적 링크링의 회귀를 방지하는 것을 권장합니다.
