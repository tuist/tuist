---
{
  "title": "Gradle 빌드 캐시: CI와 팀을 위한 원격 캐시 설정",
  "titleTemplate": ":title · Tuist",
  "description": "Tuist 플러그인과 org.gradle.caching=true를 사용하여 Gradle 원격 빌드 캐시를 설정하면, CI와 개발자가 작업을 다시 실행하는 대신 작업 출력을 재사용할 수 있습니다."
}
---
# Gradle 빌드 캐시 {#gradle-cache}

Tuist는 Gradle 원격 빌드 캐시입니다. Tuist Gradle 플러그인이 [Gradle의 내장 빌드 캐시를](https://docs.gradle.org/current/userguide/build_cache.html) 공유 서버에 연결하여 CI와 모든 개발자 머신에서 작업을 다시 실행하지 않고 작업 출력을 재사용할 수 있습니다. 작업 출력이 이미 캐시되어 있으면 Gradle은 실행을 건너뛰고 Tuist에서 결과를 가져와 팀과 CI 환경 전체의 빌드 시간을 절약합니다. 빌드 인사이트 및 테스트 인사이트 등 Tuist가 Gradle 빌드에 추가하는 다른 기능에 대해서는 [Tuist와 함께하는 Gradle](https://tuist.dev/build-systems/gradle)을 참조하세요. Develocity와 비교 중이라면 [Develocity vs Tuist](https://tuist.dev/compare/develocity)를 참조하세요. Gradle의 로컬 및 원격 빌드 캐시가 최신 상태 확인(up-to-date checks) 및 구성 캐시(configuration cache)와 어떻게 다른지에 대해서는 <.localized_link href="/references/concepts/build-cache#gradle">빌드 캐시란 무엇인가요?</.localized_link>를 참조하세요. 캐시가 느린 빌드의 어떤 부분을 제거하는지, 그리고 프로젝트에서 먼저 수정해야 할 사항에 대해서는 [느린 빌드](https://tuist.dev/solutions/slow-builds).

설치된 <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle 플러그인</.localized_link> 을 구성한 후에는 다음 `gradle.properties` 파일에서 Gradle 빌드 캐시를 활성화해야 합니다:

```properties
org.gradle.caching=true
```

이 설정이 없으면 Gradle은 빌드 캐시 하위 시스템을 활성화하지 않습니다. 원격 캐시가 구성되어 있어도 모든 작업이 캐시를 히트하거나 채우지 않고 실행됩니다. 활성화되면 Gradle은 Tuist를 원격 빌드 캐시로 사용하여 캐시 히트 시 캐시된 작업 출력을 다운로드하고 작업 실행 후 업로드합니다.

## 캐시 업로드 정책 {#cache-upload-policy}

기본적으로 플러그인은 원격 캐시에 아티팩트를 다운로드하고 업로드합니다. 다음 `push` 블록의 `buildCache` 옵션으로 업로드를 제어할 수 있습니다:

```kotlin
tuist {
    buildCache {
        push = false // read-only mode
    }
}
```

일반적인 패턴은 빌드가 재현 가능한 CI에서만 아티팩트를 푸시하고 로컬 환경은 읽기 전용으로 유지하는 것입니다.

```kotlin
tuist {
    buildCache {
        push = System.getenv("CI") != null
    }
}
```

이 설정을 통해 로컬 빌드는 업로드 없이 캐시된 아티팩트의 이점을 누릴 수 있으며, CI 빌드는 팀의 다른 구성원을 위해 캐시를 채웁니다.

## 지속적 통합 {#continuous-integration}

CI 환경에서는 <.localized_link href="/guides/server/authentication#continuous-integration">인증 가이드</.localized_link>의 방법 중 하나를 사용하여 인증하세요. GitHub Actions와 CircleCI, 그리고 <.localized_link href="/guides/server/authentication#bitrise">신뢰 정책</.localized_link>을 사용하는 Bitrise에서는 플러그인이 CI 제공자의 OIDC 토큰을 직접 교환하므로 GitHub Actions에서 `permissions: id-token: write` 설정만으로 충분하며 `TUIST_TOKEN` 시크릿이나 Tuist CLI가 필요하지 않습니다. 예시 워크플로우는 <.localized_link href="/guides/install-gradle-plugin#authenticate">팀 및 CI 인증</.localized_link>을 참조하세요.
방법 중 하나로 인증하세요. 제공업체별 CI 예시는 <.localized_link href="/guides/integrations/continuous-integration">지속적 통합 가이드를</.localized_link> 참조하세요.

### 로컬 빌드 캐시 비활성화 {#disabling-the-local-build-cache}

Gradle은 로컬 및 원격 빌드 캐시를 모두 유지합니다. 로컬 빌드 캐시는 디스크의 다음 위치에 작업 출력을 저장합니다. `~/.gradle/caches/build-cache-1`.

Tuist가 원격 빌드 캐시로 구성된 경우, CI에서 로컬 빌드 캐시를 비활성화하는 것이 좋습니다. 이렇게 하면 CI 러너에 중복 아티팩트가 저장되는 것을 방지하고, 빌드가 항상 팀의 다른 구성원을 위해 최신 항목으로 원격 캐시를 채우도록 보장합니다.

CI에서 Gradle의 로컬 빌드 캐시를 비활성화하려면 다음 `settings.gradle.kts`:

```kotlin
buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
```

파일에서 구성하세요. 이 설정은 로컬 개발을 위해 로컬 빌드 캐시를 유지하는 반면, Tuist의 원격 캐시가 아티팩트 공유를 처리하는 CI에서는 이를 비활성화합니다.

## 구성 참조 {#configuration-reference}

다음 `buildCache` 블록은 다음을 지원합니다.

| 옵션 | 유형 | 기본값 | 설명 |
| --- | --- | --- | --- |
| `enabled` | `Boolean` | `true` | 원격 빌드 캐시 사용 여부입니다. |
| `push` | `Boolean` | `true` | 작업 출력을 원격 캐시에 업로드할지 여부입니다. |
| `allowInsecureProtocol` | `Boolean` | `false` | 안전하지 않은 HTTP 연결을 허용할지 여부입니다. |
