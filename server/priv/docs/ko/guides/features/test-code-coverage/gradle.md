---
{
  "title": "Gradle 코드 커버리지",
  "titleTemplate": ":title · 코드 커버리지 · 기능 · 가이드 · Tuist",
  "description": "JaCoCo로 측정한 Gradle 프로젝트 테스트의 코드 커버리지를 업로드하고, 파일별, 프로젝트별, 커밋별로 추적하세요."
}
---
# Gradle 코드 커버리지 {#gradle-code-coverage}

코드 커버리지는 테스트가 실행한 코드 라인을 보여줍니다. Tuist Gradle 플러그인은 JaCoCo로 테스트 작업의 커버리지를 측정하여 각 테스트 실행과 함께 업로드하며, Tuist는 커밋의 실행 결과를 프로젝트, 각 Gradle 프로젝트, 각 파일에 대한 하나의 수치로 통합합니다. 대시보드의 **코드 커버리지** 페이지에서는 커밋별 및 각 브랜치의 추이로 이를 보여줍니다.

> [!중요]
> **요구 사항**
>
> - <.localized_link href="/guides/get-started/gradle-project">Gradle 프로젝트 시작하기</.localized_link>에 설명된 대로 `dev.tuist` Gradle 플러그인 0.33.0 이상이 적용되어 있어야 합니다.
> - Git 저장소에 프로젝트가 있어야 함: 저장소 외부에서 실행하면 테스트 결과는 업로드되지만 커버리지는 업로드되지 않음

## 설정 {#setup}

### 커버리지 활성화 {#turn-coverage-on}

`settings.gradle.kts`의 `tuist` 블록에서 커버리지를 활성화합니다.:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

또는 환경 변수를 사용하여 CI 작업과 같은 단일 호출에 대해 커버리지를 활성화할 수 있으며, 이 경우 환경 변수가 설정보다 우선합니다.

```sh
TUIST_TEST_COVERAGE=1 ./gradlew test
```

커버리지가 활성화된 테스트 작업과 비활성화된 테스트 작업은 별도의 빌드 캐시 항목을 가집니다( [성능 영향](#performance-impact)), 따라서 CI와 로컬 빌드가 빌드 캐시를 공유하는 경우 설정을 사용하는 것이 좋습니다. CI에서만 커버리지를 활성화하면 서로의 테스트 결과를 재사용하지 않게 됩니다.

커버리지가 활성화되면 플러그인은 모든 JVM 프로젝트에 Gradle의 `jacoco` 플러그인을 적용합니다. JaCoCo 에이전트는 사용자가 직접 플러그인을 적용했을 때와 마찬가지로 프로젝트의 저장소에서 가져옵니다. 이미 JaCoCo를 구성한 프로젝트는 기존 설정을 유지하며 자체 보고서도 계속 작동합니다.

플러그인은 저장소 코드의 커버리지만 보고하므로 JaCoCo를 해당 코드로 제한합니다. 테스트 작업이 JaCoCo의 `includes`를 직접 설정하지 않는 한, 에이전트는 저장소가 컴파일하는 클래스의 패키지만 계측합니다. 의존성에도 클래스가 있는 패키지(예: `android.util.Log`의 테스트 스텁)에서는 해당 패키지의 저장소 클래스만 계측합니다. 의존성, Android 프레임워크 및 테스트 프레임워크는 계측되지 않은 상태로 실행되어 JaCoCo 데이터와 테스트 작업의 빌드 캐시 항목을 작게 유지합니다.

실행의 커버리지가 부분적일 경우 플러그인은 빌드가 테스트를 실행하지 않은 프로젝트 등 그 이유를 경고로 기록합니다. `test` 작업에 테스트 소스가 없는 JVM 라이브러리나 계측된 테스트만 있는 Android 라이브러리처럼 단위 테스트가 없는 프로젝트는 제외된 것으로 계산되지 않습니다.

### Android 프로젝트 {#android-projects}

플러그인은 `testDebugUnitTest`와 같은 Android 프로젝트의 로컬 단위 테스트를 측정합니다. 디바이스나 에뮬레이터에서 실행되는 계측된 테스트는 측정되지 않습니다.

단위 테스트에서 Robolectric을 사용하는 경우 JaCoCo가 Robolectric이 로드하는 클래스를 포함하도록 지시해야 합니다. Robolectric은 자체 클래스 로더에 앱의 클래스를 정의하며, JaCoCo는 기본적으로 이러한 클래스를 건너뛰므로 해당 테스트가 실행하는 코드는 커버리지 없음으로 표시됩니다. Android 프로젝트의 `build.gradle.kts`에서:

```kotlin
pluginManager.withPlugin("jacoco") {
    tasks.withType<Test>().configureEach {
        extensions.configure<JacocoTaskExtension> {
            isIncludeNoLocationClasses = true
            excludes = listOf("jdk.internal.*")
        }
    }
}
```

이 블록은 커버리지가 활성화된 경우에만 적용되는데, 이때 플러그인이 `jacoco`를 적용하기 때문입니다..

Android 단위 테스트는 기본적으로 JUnit 4에서 실행되며, 이는 커버리지를 기록하지만 [각 테스트가 실행한 코드](#per-test-evidence)는 기록하지 않습니다. 이를 기록하려면 JUnit Vintage를 통해 JUnit Platform에서 실행하세요.

### 커버리지 경로 {#coverage-paths}

기본적으로 Tuist는 테스트가 실행하는 저장소의 모든 파일을 측정합니다. 모노레포처럼 저장소에 다른 프로젝트도 포함된 경우, `paths`를 사용하여 커버리지와 <.localized_link href="/guides/features/selective-testing/gradle#monorepos">커버리지 기반 테스트 선택</.localized_link>을 빌드에 속하는 파일로 제한할 수 있습니다.:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**", "!app/src/main/java/com/example/generated/**"))
    }
}
```

- **패턴.** `settings.gradle.kts` 디렉터리, 즉 루트 프로젝트 디렉터리에 상대적인 글로브이므로 `**`는 전체 빌드이고 `../shared/**`는 형제 디렉터리에 도달합니다. `*`와 `?`는 디렉터리 내에 머무르고 `**`는 모든 수의 디렉터리와 일치합니다. 이는 선택적 테스팅의 `trackedFiles`와 동일한 디렉터리에 상대적인 동일한 규칙입니다..
- **제외.** `!`로 시작하는 패턴은 일치하는 파일을 제외하며 다른 패턴보다 우선합니다. 제외 항목만 있는 목록은 나머지 모든 것을 유지합니다.
- **포함된 빌드 및 외부 프로젝트.** `paths`에 제외가 아닌 패턴이 하나 이상 있는 경우, 저장소 내에 있는 포함된 빌드(`includeBuild`)의 디렉터리와 루트 프로젝트 외부에 디렉터리가 있는 프로젝트(`project(":shared").projectDir = file("../shared")`)의 디렉터리가 자동으로 추가됩니다. 테스트가 해당 코드를 실행하지만 `**`로는 도달할 수 없습니다.

`paths` 외부의 파일은 절대 저장되지 않으므로 어떤 수치, 파일 목록 또는 선택이 읽는 테스트별 기록에도 표시되지 않습니다. 선택은 추적된 파일을 확인하기 전에 `paths` 외부의 변경된 파일을 삭제하므로 Tuist의 기본 추적 파일은 경로 내부에서만 일치합니다(<.localized_link href="/guides/features/selective-testing/gradle#monorepos">모노레포</.localized_link> 참조). `paths`를 생략하면 아무것도 필터링되지 않습니다.

`paths`를 변경해도 커밋이 불완전해지거나 전체 실행이 강제되지 않습니다. 추가한 파일은 이를 측정하는 다음 실행부터 카운트되기 시작합니다.

### 샤딩된 실행 {#sharded-runs}

<.localized_link href="/guides/features/test-sharding/gradle">테스트를 샤딩</.localized_link>할 때 커버리지가 활성화된 상태로 실행되는 모든 샤드는 실행한 테스트의 커버리지를 보고하며, Tuist는 실행의 샤드를 하나의 수치로 병합합니다. 샤드는 의도적으로 스위트의 일부를 실행하므로 커밋의 커버리지를 불완전하게 만들지 않습니다.

### CI에서 각 커밋 완료 {#complete-each-commit}

커밋의 커버리지는 종종 샤드당 하나와 같은 여러 작업에서 제공됩니다. Tuist는 마지막 작업이 언제 보고했는지 알 수 없으므로 직접 알려주어야 합니다. 커밋의 모든 테스트 작업이 완료되면 이 작업들에 의존하는 작업에서 다음을 실행하세요.

```sh
./gradlew tuistCoverageComplete
```

예를 들어 GitHub Actions의 경우:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: ./gradlew tuistCoverageComplete
```

기본적으로 의존하는 작업 중 하나라도 실패하거나 건너뛰어지면 해당 작업도 건너뛰어집니다. `!cancelled()`을 사용하면 실패한 테스트의 커버리지가 여전히 보고되도록 작업을 강제로 실행합니다. 모든 테스트가 실행되기 전에 취소된 워크플로의 커밋을 완료해 버리는 `always()`보다 이를 사용하는 것이 좋습니다. 다른 CI 제공업체를 사용하는 경우 테스트 작업의 결과와 관계없이 작업이 실행되도록 설정하세요.

단일 작업에서 커밋의 모든 테스트를 실행할 때는 테스트가 실패하더라도 테스트 대신 테스트 다음 단계로 작업을 실행하세요. 테스트가 실패한 실행도 커버리지를 보고합니다.

작업은 체크아웃의 `HEAD`에서 테스트가 실행된 커밋을 읽습니다. 다른 커밋을 지정하려면 `-Ptuist.coverage.commit=<sha>`를 전달하세요. 대시보드에 표시되는 대로 커밋의 커버리지를 출력하며, 해당 수치가 부분적일 경우 실제 커버리지가 더 높을 수 있음을 알립니다. 커밋이 완료될 때까지 커버리지는 다음으로 표시됩니다. **진행 중** 브랜치 추세에는 포함되지 않습니다.

테스트가 실행된 커밋을 완료합니다. GitHub의 `pull_request` 이벤트에서 이는 `actions/checkout`이 체크아웃하는 병합 커밋을 의미하며 풀 리퀘스트의 헤드 커밋이 아닙니다. 따라서 테스트 작업에서 해당 커밋을 체크아웃하지 않는 한 `github.event.pull_request.head.sha`를 `-Ptuist.coverage.commit`에 전달하지 마세요.

아무것도 커밋을 완료하지 않으면 Tuist는 마지막 업로드 후 2시간이 지나면 자동으로 커밋을 완료합니다. 이후에 도착하는 커버리지도 여전히 집계됩니다. 그때까지 최근 커밋들이 모두 포함했던 스킴이 누락되면 해당 커밋은 **불완전**.

## 작동 방식 {#how-it-works}

### Tuist가 측정하는 항목 {#what-tuist-measures}

- **프로젝트.** 각 Gradle 프로젝트는 대시보드에서 자체 커버리지를 가진 모듈입니다.
- **프로덕션 코드만.** 테스트 소스 세트에서 컴파일된 클래스는 테스트 코드입니다. Tuist는 이를 저장하지만 모든 수치에서는 제외합니다.
- **저장소의 파일.** 클래스는 저장소 내 경로에 따라 컴파일된 소스 파일로 계산됩니다. 생성된 소스 및 Git이 무시하는 파일은 보고되지 않습니다.
- **각 라인이 실행되었는지 여부.** JaCoCo는 코드가 실행된 횟수가 아닌 실행 여부만 기록하므로, 대시보드의 실행 횟수는 0 또는 1입니다.

### 각 테스트가 실행한 코드 {#per-test-evidence}

JUnit Platform(JUnit 5 또는 JUnit Vintage을 통한 JUnit 4)에서 실행되는 테스트의 경우, 테스트 범위로 커버리지가 설정된 빌드(`coverage { scope = "test" }` 또는 `TUIST_TEST_COVERAGE_SCOPE=test`)는 각 테스트가 실행한 코드와 `@BeforeAll`과 같이 테스트 외부에서 각 테스트 클래스가 실행한 내용도 기록합니다. 이를 통해 Tuist는 실행에서 제외된 테스트의 커버리지를 이월할 수 있습니다(참조 [건너뛴 테스트](#skipped-tests)). 테스트에 아무것도 추가할 필요가 없습니다.

이는 각 테스트 JVM이 한 번에 하나의 테스트를 실행할 때 작동하며, JUnit의 병렬 실행을 켜지 않는 한 Gradle이 테스트를 실행하는 방식입니다. `maxParallelForks`를 사용하여 여러 JVM에서 테스트 클래스를 실행하는 것도 괜찮습니다. 하나의 JVM에서 동시에 실행되는 테스트도 커버리지에 포함되지만, 개별적으로는 계산되지 않습니다.

### Gradle 빌드를 실행하는 테스트 {#testkit}

Gradle 플러그인이 자체 테스트를 수행하듯 Gradle TestKit의 `GradleRunner`로 빌드를 실행하는 테스트는 테스트 대상 코드를 별도의 Gradle 데몬에서 실행합니다. Gradle 9.7 이상에서는 플러그인이 해당 데몬에도 JaCoCo 에이전트를 제공하므로, `withPluginClasspath()`의 플러그인 클래스를 포함해 테스트의 빌드가 실행하는 코드가 해당 테스트의 커버리지로 계산됩니다. 테스트에 아무것도 추가할 필요가 없습니다.

- **Gradle 버전.** TestKit 빌드는 테스트에서 `withGradleVersion`로 다른 버전을 선택하지 않는 한 테스트를 실행하는 Gradle을 실행합니다. 9.7 이전 버전에서는 Java 에이전트가 있고 구성 캐시를 사용하는 TestKit 빌드가 실패하므로, 테스트를 실행하는 빌드가 이전 Gradle을 사용하는 경우 플러그인이 TestKit 빌드를 제외합니다. 9.7 이전 버전을 선택하고 `--configuration-cache`를 전달하는 테스트는 에이전트와 함께 실패하므로 해당 테스트 작업을 제외하세요(아래 참조).
- **데몬 JVM 인수.** 플러그인은 TestKit 빌드의 자체 `gradle.properties`에서 설정한 값 대신 Gradle이 읽는 테스트 JVM의 `org.gradle.jvmargs`를 통해 에이전트를 전달합니다. 따라서 테스트가 빌드에 대해 `org.gradle.jvmargs`를 설정하면 플러그인은 해당 빌드를 에이전트 없이 두고 발견한 인수와 함께 경고를 기록합니다. 이를 기록하려면 테스트 작업에 해당 인수를 설정하면 에이전트가 추가됩니다.

  ```kotlin
  tasks.withType<Test>().configureEach {
      systemProperty("org.gradle.jvmargs", "-Xmx1g")
  }
  ```

- **메모리.** Gradle은 일반적으로 테스트 JVM 간에 TestKit 데몬을 재사용합니다. 에이전트를 사용하면 각 테스트 JVM이 자체 데몬을 시작하므로 `maxParallelForks`가 테스트에서 계속 실행하는 데몬 수를 곱합니다.
- **TestKit 빌드 제외.** `settings.gradle.kts`의 `coverage { testKit = false }`로 모든 테스트 작업에 대해 이 기능을 끄거나, `systemProperty("tuist.coverage.testkit", "false")`로 단일 테스트 작업에 대해 끌 수 있습니다. 테스트 자체 코드는 여전히 계산되지만 빌드가 실행하는 코드는 계산되지 않습니다. <.localized_link href="/guides/features/selective-testing/gradle">커버리지 기반 테스트 선택</.localized_link>을 사용할 때는 `trackedFiles`에 플러그인의 소스를 나열하여, 해당 소스 변경 시 모든 테스트가 실행되도록 하세요.

### 빌드 캐시 {#build-cache}

Gradle이 빌드 캐시에서 복원하거나 최신 상태인 테스트 작업은 테스트를 실행하지 않으므로, `-x`로 작업을 제외한 경우와 마찬가지로 해당 테스트가 실행에서 제외되어 실행의 커버리지가 부분적으로만 측정됩니다. 작업과 함께 복원된 JaCoCo 데이터는 측정되지 않습니다. 대신 테스트가 실행한 코드가 변경되지 않은 한 이전 실행에서 프로젝트의 커버리지가 채워집니다( [건너뛴 테스트](#skipped-tests)). 테스트 작업이 모두 복원된 빌드도 아무것도 측정하지 않은 부분 실행으로 Tuist에 보고됩니다.

### 건너뛴 테스트 {#skipped-tests}

실행에서 테스트가 제외되면 Tuist는 해당 테스트가 실행한 코드가 변경되지 않은 한 이전 실행에서 커버리지를 채웁니다. 그렇지 않으면 커밋의 커버리지가 **불완전**. 실행에서 제외되는 항목:

- **제외된 프로젝트의 테스트 작업** `-x :app:test`. 코드가 변경되지 않은 마지막 실행에서 테스트가 이월됩니다.
- **빌드 캐시에서 복원되었거나 최신 상태인 테스트 작업** (참고: [빌드 캐시](#build-cache)). 제외된 테스트 작업의 테스트와 동일하게 이전됩니다.
- **<.localized_link href="/guides/features/selective-testing/gradle">커버리지 기반 테스트 선택</.localized_link>에서 건너뛴 테스트**, 프로젝트의 전체 테스트 작업이든 개별 테스트이든 관계없이 동일한 방식으로 이전됩니다.
- **일부 프로젝트의 테스트** `./gradlew :core:test`를 사용하거나, **일부 테스트를** `--tests`로 실행할 수 있습니다. 실행 시 요청한 부분만 커버리지가 측정되므로, 해당 커밋의 다른 실행에서 모든 테스트를 실행하지 않는 한 커밋은 불완전합니다.
- **첫 번째 실패에서 중단된 테스트 작업** (`failFast`).

일부 테스트는 의도적으로 제외되며, 커밋을 불완전하게 만들지 않습니다:

- **빌드 스크립트의 필터**, `filter { excludeTestsMatching(...) }`와 같이 테스트 스위트에서 실행할 대상을 정의하는 필터입니다.
- **빌드 스크립트에서 비활성화된 테스트 작업**, `enabled = false` 또는 해당 작업을 건너뛰는 `onlyIf` 조건이 적용된 작업입니다.
- **<.localized_link href="/guides/features/test-insights/flaky-tests/gradle">격리</.localized_link>로 건너뛴 테스트입니다.** 마치 제거된 것처럼 제외되므로, 해당 테스트만 커버하던 라인은 커버리지 없음으로 계산됩니다.
- **다른 샤드의 테스트**, 여러분이 [테스트를 샤딩할 때](#sharded-runs).

### 완전 및 불완전 커밋 {#commit-status}

| 상태 | 의미 |
| --- | --- |
| 진행 중 | 실행에서 커버리지가 보고되었지만, `tuistCoverageComplete`가 아직 해당 커밋에 대해 실행되지 않았으며 마지막 업로드가 2시간이 채 되지 않았습니다. |
| 완료 | 해당 커밋 실행의 모든 테스트가 실행되었거나, 이전되었거나, 의도적으로 제외되었습니다. |
| 불완전 | 일부 커버리지를 확인할 수 없으므로, 수치는 하한선입니다. |
| 측정되지 않음 | 해당 커밋에 대해 보고된 커버리지 실행이 없습니다. |

브랜치의 추세는 완전한 커밋만 포함합니다.

## 성능 영향 {#performance-impact}

JaCoCo는 테스트 JVM이 클래스를 로드할 때 계측하므로, 컴파일된 클래스와 컴파일 작업의 빌드 캐시 항목은 커버리지 활성화 여부와 관계없이 동일하게 유지됩니다. SBOM 생성기와 같이 모든 의존성 구성을 읽는 작업은 JaCoCo 에이전트도 감지하므로, 커버리지를 켜면 해당 작업의 출력이 변경됩니다. 테스트는 약간 느려지며, 플러그인은 테스트 작업이 완료된 후 JaCoCo의 데이터를 읽습니다. 커버리지가 켜진 테스트 작업과 꺼진 테스트 작업은 별도의 빌드 캐시 항목을 가지므로, 커버리지를 켜고 처음 실행할 때는 커버리지가 꺼진 상태의 결과가 캐시되어 있더라도 테스트를 실행합니다.

## 제한 사항 {#limitations}

- **Isolated Projects 및 주문형 구성.** 이러한 빌드는 모든 프로젝트를 구성하지 않으므로, 플러그인은 실행에서 어떤 프로젝트의 테스트가 제외되었는지 확인할 수 없으며, 일부 프로젝트의 테스트 실행은 완료된 것으로 간주됩니다.
- **포크에서 생성된 풀 리퀘스트에서는 커버리지가 수집되지 않습니다.** 커버리지는 Tuist로 인증된 실행에서만 업로드되며, CI는 일반적으로 포크에서 열린 풀 리퀘스트에 대해 시크릿 및 ID 토큰을 제공하지 않습니다.

## 커버리지 조회 {#querying}

대시보드의 **코드 커버리지** 페이지에는 각 커밋의 수치, 모듈 및 파일과 각 실행에서 커버된 라인이 표시됩니다. 동일한 데이터는 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 서버</.localized_link>를 통해 에이전트에서도 확인할 수 있습니다..
