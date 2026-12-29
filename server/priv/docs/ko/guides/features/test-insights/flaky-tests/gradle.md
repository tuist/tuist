---
{
  "title": "Gradle 불안정한 테스트",
  "titleTemplate": ":title · 불안정한 테스트 · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist로 Gradle 프로젝트의 불안정한 테스트를 감지하고, 관리하고, 격리하세요."
}
---
# Gradle 불안정한 테스트 {#gradle-flaky-tests}

> [!IMPORTANT]
> **요구 사항**
>
> - <.localized_link href="/guides/features/test-insights/gradle">Gradle 테스트 인사이트</.localized_link>가 구성되어 있어야 합니다.

<!-- @snippet: ./_intro -->

![불안정한 테스트 페이지](/images/guides/features/test-insights/flaky-tests-page.png)

## 불안정한 테스트 감지 작동 방식 {#how-it-works}

Tuist는 다음 두 가지 방식으로 불안정한 테스트를 감지합니다.

### 테스트 재시도 {#test-retries}

재시도 기능을 사용하여 테스트를 실행하면 Tuist가 각 시도 결과를 분석합니다. 테스트가 일부 시도에서는 실패하고 다른 시도에서는 통과하면 불안정한 테스트로 표시됩니다.

다음  [Test Retry 플러그인](https://github.com/gradle/test-retry-gradle-plugin) 이나 유사한 메커니즘을 사용하여 실패한 테스트를 다시 실행할 수 있습니다. Tuist는 일부 시도에서는 통과하고 다른 시도에서는 실패하는 테스트를 감지합니다.

`build.gradle.kts`에 플러그인 추가:

```kotlin
plugins {
    id("org.gradle.test-retry") version "1.6.2"
}

tasks.test {
    retry {
        maxRetries = 3
        maxFailures = 5
        failOnPassedAfterRetry = false
    }
}
```

![불안정한 테스트 케이스 세부 정보](/images/guides/features/test-insights/flaky-test-case-detail.png)

### 교차 실행 감지 {#cross-run-detection}

테스트 재시도가 없더라도 Tuist는 동일한 커밋과 동일한 Gradle 프로젝트에 대한 다양한 CI 실행 결과를 비교하여 불안정한 테스트를 감지할 수 있습니다. 동일한 커밋과 프로젝트에 대해 한 CI 실행에서는 테스트가 통과했지만 다른 실행에서는 실패한 경우, 실패한 실행은 불안정한 것으로 표시됩니다.

Gradle 프로젝트는 비교 키의 일부입니다. 동일한 테스트라도 프로젝트에 따라 결정론적으로 다르게 동작할 수 있기 때문입니다. 예를 들어, 다른 의존성으로 컴파일된 공유 테스트 클래스나 다른 모듈 픽스처에서 실행되는 경우가 있습니다. 서로 다른 Gradle 프로젝트에서 동일한 커밋을 두 번 실행하는 것은 별도의 실행 변형으로 처리되므로 서로를 불안정한 것으로 표시하지 않습니다.

이는 재시도로 잡힐 만큼 일관되게 실패하지는 않지만 여전히 간헐적인 CI 실패를 유발하는 불안정한 테스트를 잡는 데 특히 유용합니다.

<!-- @snippet: ./_managing -->

## 불안정한 테스트 격리 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

격리된 테스트는 다음 두 가지 모드 중 하나입니다.

- **음소거**: 테스트는 계속 실행되지만 플러그인이 `ignoreFailures = true`를 설정하고 격리되지 않은 실패에 대해서만 빌드를 다시 실패시킵니다. 실패는 여전히 불안정한 테스트 감지기에 전달되므로 빌드를 중단하지 않고도 테스트를 계속 관찰할 수 있습니다. 적극적으로 조사 중인 테스트에 이 모드를 선택하세요.
- **건너뜀**: 플러그인이 Gradle의 `excludeTestsMatching`을 통해 테스트를 필터링하므로 테스트가 시작되지 않습니다. 새로운 결과를 생성하지 않으며 다시 활성화할 때까지 불안정한 테스트 대시보드에서 사라집니다. 테스트가 손상되었거나 느리거나, 너무 지속적으로 불안정하여 실행하는 것이 CI 시간을 낭비하는 경우 이 모드를 선택하세요.

<!-- @snippet: ./_quarantined-passing -->

### 격리 활성화 {#enabling-quarantine}

격리는  **CI에서 자동으로 활성화되며** (`CI` 환경 변수가 설정된 경우) 로컬 빌드에서는 비활성화됩니다. 플러그인은 각 테스트 작업 전에 Tuist 서버에서 격리된 테스트 목록을 가져옵니다. 음소거된 테스트는 정상적으로 실행되고 실패가 마스킹되며, 건너뛴 테스트는 필터링됩니다.

`settings.gradle.kts`에서 이를 명시적으로 제어할 수 있습니다.:

```kotlin
tuist {
    testQuarantine {
        enabled = true  // or false to disable
    }
}
```

`enabled`가 설정되지 않은 경우 자동 감지가 기본값으로 사용됩니다. CI에서는 활성화되고 로컬에서는 비활성화됩니다.

## 신규 테스트 스트레스 테스트 {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

테스트 케이스는 프로젝트의 기본 브랜치나 해당 브랜치에 병합된 커밋에서 지난 90일 동안 CI에서 실행되지 않았을 때 신규로 간주됩니다. 병합 대기열을 사용하는 경우, 대기열에서 실행한 테스트 케이스는 대기열의 커밋이 병합되면 알려지며, 대기열에서 삭제되면 신규 상태로 유지됩니다. 커밋은 Tuist가 CI에서 수집하는 <.localized_link href="/guides/features/test-insights/gradle#git-history">Git 히스토리</.localized_link>를 통해 매칭됩니다.

<!-- @snippet: ./_stress-modes -->

`settings.gradle.kts`에 선언하거나 `TUIST_TEST_STRESS_NEW_TESTS`를 설정하여 CI 레인별로 모드를 변경할 수 있습니다.

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

격리와 달리 게이트에는 CI 인식 기본값이 없습니다. `mode`가 설정되지 않으면 어디에서도 실행되지 않습니다.

<!-- @snippet: ./_stress-reruns -->

각 재실행은 해당 테스트 케이스 하나로 필터링된 중첩 Gradle 빌드이므로 모든 재실행은 새로운 테스트 JVM을 얻습니다.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
