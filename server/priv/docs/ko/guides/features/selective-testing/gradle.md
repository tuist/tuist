---
{
  "title": "Gradle",
  "titleTemplate": ":title · 선택적 테스팅 · 기능 · 가이드 · Tuist",
  "description": "이전 실행의 테스트별 코드 커버리지를 사용하여 Gradle 프로젝트에서 변경 사항이 영향을 미칠 수 없는 테스트를 건너뜁니다."
}
---
# Gradle 선택적 테스팅 {#selective-testing-for-gradle}

Tuist Gradle 플러그인은 변경 사항이 영향을 미칠 수 없는 테스트를 건너뛸 수 있습니다. 최근 전체 실행 이후의 변경 사항이 각 테스트의 이전 실행에서 기록한 코드 커버리지를 기반으로 어떤 테스트에 영향을 미치는지 Tuist에 물어보고, 해당 테스트만 실행합니다.

## 요구 사항 {#requirements}

- `dev.tuist` Gradle 플러그인이 적용되어 있어야 합니다. 자세한 내용은 <.localized_link href="/guides/get-started/gradle-project">Gradle 프로젝트 시작하기</.localized_link>를 참조하세요.
- <.localized_link href="/guides/features/test-code-coverage/gradle">코드 커버리지</.localized_link>를 CI 빌드에 대해 켭니다. 모든 테스트를 실행하는 빌드는 각 테스트의 커버리지도 기록하며, 모든 빌드는 이를 기준으로 선택하는
- 각 테스트가 실행하는 파일을 기록하는 JUnit Platform(JUnit 5 또는 Vintage을 통한 JUnit 4)의 테스트
- Git 리포지토리에 있는 프로젝트
- **충분히 자주 전체 테스트 실행** 모든 테스트를 실행한 빌드가 기준점이 되며, 선택적 빌드는 커밋 기록의 최근 기준점과 비교합니다. Gradle 플러그인 0.33.0 이상에서는 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>이 어떤 CI 빌드가 기준점이 될지 결정합니다. 기본적으로는 기본 브랜치의 모든 빌드가 기준점이 됩니다. 이전 버전을 사용하는 경우, 다음과 같이 직접 설정해야 합니다 [직접 모든 테스트 실행하기](#running-every-test-yourself) 설명한 대로입니다.

## 설정 {#setup}

`settings.gradle.kts`의 `tuist` 블록에서 coverage 옆에 커버리지 전략을 설정합니다.

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

명령줄이나 IDE에서 실행하는 로컬 빌드는 Tuist가 없을 때와 마찬가지로 모든 테스트를 실행합니다. 로컬에서도 선택적 테스트를 사용하려면 `local = true`를 설정합니다.:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`은 설정과 관계없이 해당 빌드에 대해 로컬 선택을 켜고, `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0`은 끕니다. 테스트를 건너뛰는 빌드는 출력에서 건너뛴 테스트 수를 표시합니다.

### CI의 브랜치 규칙 {#branch-rules-on-ci}

CI에서 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>은 각 빌드가 테스트를 선택할지 모든 테스트를 실행할지, 그리고 각 테스트의 실행 결과를 기록할지 결정하므로 모든 브랜치에서 동일한 `./gradlew test`가 동작합니다. 기본적으로 기본 브랜치의 빌드는 모든 테스트를 실행하고, 해당 증거를 새로 고쳐야 할 때 각 테스트의 실행 결과를 기록하며, 다른 모든 브랜치는 선택적 테스트를 수행합니다. 다음 위치에서 규칙을 변경할 수 있습니다 **프로젝트 설정 → 테스트 선택** 대시보드에서 확인할 수 있습니다. <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에는 기본 브랜치로 직접 푸시하는 팀, 릴리스 브랜치 및 병합 큐에 대한 예제가 있습니다.

이 규칙에는 Gradle 플러그인 0.33.0 이상이 필요합니다. 이전 버전을 사용하면 CI의 모든 빌드가 선택적 테스트를 수행하므로, 다음과 같이 직접 모든 테스트를 실행해야 합니다 [직접 모든 테스트 실행하기](#running-every-test-yourself) 설명한 대로입니다.

### 추적되는 파일 {#tracked-files}

테스트가 읽는 픽스처나 리소스처럼 커버리지에 표시되지 않지만 테스트에 영향을 미치는 파일이 있습니다. 이러한 파일을 루트 프로젝트 기준의 글로브로 `trackedFiles`에 나열하세요. 이 중 하나라도 변경되면 모든 테스트가 실행됩니다. `!`로 시작하는 패턴은 Tuist가 기본적으로 추적하는 파일을 포함하여 파일을 제외합니다.

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [!NOTE]
> **기본값은 어디에서든 매칭되며, 지정한 패턴은 빌드 내에서 매칭됩니다.**
>
> - **Tuist의 기본값** 리포지토리의 모든 깊이에서 매칭됩니다. 빌드 스크립트(`*.gradle`, `*.gradle.kts`), , `gradle.properties`, 버전 카탈로그, `gradle.lockfile`, Gradle 래퍼의 properties, `buildSrc/**`, , `build-logic/**` 및 툴체인 핀(`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties`는 빌드 내의 파일, 그 위쪽의 모든 디렉터리, 그리고 리포지토리의 다른 모든 프로젝트에 있는 파일을 매칭합니다.
> - **지정한 패턴**, 은 제외 사항을 포함하여 루트 프로젝트의 디렉터리를 기준으로 합니다. 루트 프로젝트가 `android/`에 있는 경우, , `app/src/test/resources/**`는 `android/app/src/test/resources/**`를 추적하고, `!**/*.md`는 `android/` 아래의 Markdown 파일 추적만 중지합니다.
>
> 따라서 제외 사항을 사용해도 다른 프로젝트의 파일이 기본값과 매칭되는 것을 막을 수 없습니다. 이 경우에는 [커버리지 경로](#monorepos) 를 사용하세요.

### 모노레포 {#monorepos}

기본 추적 파일은 모든 깊이에서 매칭되므로, 다른 프로젝트를 포함하는 리포지토리에서는 다른 프로젝트의 `gradle.properties`나 `mise.toml`이 변경될 경우 모든 테스트가 실행됩니다. <.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">커버리지 경로</.localized_link>로 빌드에 속하는 파일을 지정하세요.:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**"))
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Tuist는 다음 두 단계로 이를 적용합니다.

1. **먼저 경로를 확인합니다.** 지정한 경로 외부의 변경된 파일은 제외됩니다. 이 파일들은 어떤 테스트도 선택하지 않으며 전체 테스트를 실행하지도 않습니다.
2. **남은 파일에 대해 추적 파일을 확인합니다.** Tuist의 기본값을 포함한 추적 파일 패턴이 남은 변경된 파일과 매칭됩니다.

`paths`는 기본값을 끄지 않습니다. 기본값이 어떤 파일을 보는지 결정할 뿐입니다. `android/`에 있는 루트 프로젝트의 `paths`가 `**`로 설정된 경우, `server/mise.toml`의 변경 사항은 첫 번째 단계에서 제외되지만, `android/gradle.properties`의 변경 사항은 여전히 기본값인 `**/gradle.properties`와 매칭되어 모든 테스트를 실행합니다. 자체 파일 중 하나의 추적을 중지하려면 `!` 패턴을 추가하세요. [`trackedFiles`](#tracked-files).

포함된 빌드와 루트 프로젝트 디렉터리 외부에 있는 프로젝트의 디렉터리가 리포지토리 내부에 있으면 자동으로 경로에 추가됩니다. 경로 외부의 코드를 실행하는 테스트는 해당 코드가 변경될 때 선택되지 않으므로, 테스트가 실행하는 공유 코드를 나열하세요. `paths`가 없으면 전체 리포지토리가 대상이 됩니다.

### 직접 모든 테스트 실행하기 {#running-every-test-yourself}

> [!WARNING]
> **Tuist는 각 테스트가 실행된 코드를 기준으로 선택하며, 이는 테스트 범위로 설정된 커버리지를 기록하는 빌드에서만 가능합니다. 직접 범위를 설정하지 않으면 브랜치 규칙이 범위를 선택합니다. 이전 플러그인을 사용하는 경우, 커버리지 전략이 설정되면 선택적 테스트를 끄는 빌드에서도 기본적으로 커버리지 범위가 테스트로 설정됩니다. 빌드의 커버리지만 보고하려면 범위를 빌드로 설정합니다.**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 및 `coverage` 내의 `scope`은(는) 프로젝트의 브랜치 규칙 설정보다 우선합니다. 규칙을 무시하는 0.33.0 이전 Gradle 플러그인과 함께 사용하거나, 특정 작업이 의도적으로 다르게 동작하도록 설정할 때 활용하세요.

기본 브랜치의 CI 작업처럼 모든 테스트를 실행해야 하는 빌드의 경우 `TUIST_TEST_SELECTIVE_TESTING=0`을 사용하여 선택적 테스팅을 끕니다..

#### 각 테스트의 실행 내용 기록 {#recording-what-each-test-executed}

Tuist는 각 테스트가 실행된 코드를 기준으로 선택하며, 이는 테스트 범위로 설정된 커버리지를 기록하는 빌드에서만 가능합니다. 직접 범위를 설정하지 않으면 브랜치 규칙이 범위를 선택합니다. 이전 플러그인을 사용하는 경우, 커버리지 전략이 설정되면 선택적 테스트를 끄는 빌드에서도 기본적으로 커버리지 범위가 테스트로 설정됩니다. 빌드의 커버리지만 보고하려면 범위를 빌드로 설정합니다.

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

어느 범위를 사용하든 동일한 커버리지 수치를 보고합니다. `TUIST_TEST_COVERAGE` (`1`/`0`)는 커버리지를 켜거나 끄고, `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`)는 설정과 관계없이 단일 빌드에 대한 범위를 설정하므로, CI가 기본 브랜치에서만 기록할 수 있습니다.

| 빌드의 동작 | 명령 |
| --- | --- |
| 모든 테스트를 실행하고 각 테스트의 실행 내용을 기록합니다(기본 브랜치) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 모든 테스트를 실행하고 커버리지를 보고합니다 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 선택하고, 커버리지를 보고하며, 각 테스트의 실행 내용을 기록합니다 | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 선택하고 커버리지를 보고합니다 | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 커버리지 없이 선택합니다 | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

명령은 설정에서 커버리지가 활성화되어 있다고 가정합니다(`coverage { enabled = true }`)); `TUIST_TEST_COVERAGE=1`은 빌드에 커버리지가 활성화되지 않은 경우 활성화합니다.

기록 없이 선택만 수행하는 빌드는 출력에 이를 명시합니다. 이러한 빌드는 Tuist의 선택 기준을 갱신하지 않습니다. 통과한 테스트는 다음에도 동일한 기록을 기반으로 다시 결정되며, 마지막 기록 빌드 이후 추가된 테스트는 항상 실행됩니다. 또한 커버리지 없이 실행된 빌드는 테스트 실패 시 이후 선택을 위한 추적 정보를 남기지 않습니다. 기본 브랜치에서는 기록 빌드를 유지하여 기록을 갱신하고 선택 과정에서 놓친 부분을 포착하세요.

## 작동 방식 {#how-it-works}

테스트 작업을 실행하는 모든 빌드는 `./gradlew test`,, `check`, `build` 작업은 테스트를 실행하기 전에 Tuist에게 변경 사항이 어떤 테스트에 영향을 미칠지 물어보고, 결정한 내용을 출력합니다:

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- 선택된 테스트가 없는 프로젝트는 테스트 작업이 건너뛰어집니다. 다른 프로젝트에서는 Tuist가 선택하지 않은 테스트가 테스트 필터를 통해 제외됩니다.
- 새 테스트, 지난번에 실패한 테스트, 변경된 테스트 파일의 테스트, 그리고 기록된 커버리지가 없는 테스트는 항상 실행됩니다. 매개변수화된 테스트는 해당 메서드가 실행될 때마다 전체가 실행됩니다.
- 필터는 각 테스트 작업의 빌드 캐시 키에 포함되므로, 선택적 실행은 다른 테스트를 선택한 실행의 결과를 절대 재사용하지 않습니다. 변경되지 않은 선택은 구성 캐시를 유지합니다.
- <.localized_link href="/guides/features/test-sharding/gradle">테스트 샤딩</.localized_link>과 함께, `tuistPrepareTestShards`는 한 번만 선택하고 선택된 테스트만 계획하며, 모든 샤드는 나머지를 건너뜁니다.
- 격리된 테스트는 이전과 마찬가지로 계속 건너뛰어집니다.

때로는 커버리지가 적용되지 않아 출력에 그 이유가 표시됩니다. 모든 테스트가 실행되는 것이죠. 이는 최근 기준선이 없거나, 빌드 스크립트, 버전 카탈로그, `gradle.properties`, Gradle 래퍼 또는 여러분의 [추적 파일](#tracked-files), 또는 Tuist에 체크아웃된 커밋의 파일이나 비교할 기준선이 없는 경우(`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

Git이 추적하는 파일의 커밋되지 않은 변경 사항도 변경으로 간주되며, 이로 인해 모든 테스트가 실행될 경우 경고에 최대 5개의 파일이 나열됩니다. CI 작업이 생성한 파일과 같이 추적되지 않는 파일은 포함되지 않습니다. 어떤 테스트의 커버리지에도 포함되지 않고 어떤 패턴으로도 추적되지 않는 변경된 파일은 테스트를 선택하지 않습니다. 테스트 선택은 절대 빌드를 실패시키지 않습니다. Tuist에 연결할 수 없는 경우 모든 테스트가 실행됩니다.

> [!NOTE]
> **제한 사항**
>
> 선택은 모든 프로젝트의 구성을 읽으므로 격리된 프로젝트(Isolated Projects) 또는 주문형 구성(configuration on demand)을 사용하는 빌드에서는 비활성화됩니다. Gradle 플러그인의 테스트처럼 TestKit으로 Gradle 빌드를 실행하는 테스트는 Gradle 9.7 이상에서만 해당 빌드가 실행하는 코드에 의해 선택됩니다(<.localized_link href="/guides/features/test-code-coverage/gradle#testkit">Gradle 빌드를 실행하는 테스트</.localized_link> 참조). 이전 Gradle 버전에서는 `trackedFiles`에 플러그인의 소스를 나열하세요. 커버리지는 테스트가 실행하는 코드만 확인합니다. 실제 입력이 픽스처, 리소스, 네트워크 또는 환경인 테스트는 커버리지에 포함된 코드가 변경되지 않아도 실패할 수 있으므로 기본 브랜치에서 전체 실행이 중요합니다.

> [!TIP]
> **테스트 커버리지**
>
> 선택적 실행의 커버리지 리포트에는 건너뛴 테스트가 제외됩니다. Tuist의 <.localized_link href="/guides/features/test-code-coverage/gradle">코드 커버리지</.localized_link>는 대신 이전 실행의 커버리지를 이어받아 사용하므로, 커밋에 대한 수치는 온전히 유지됩니다.
