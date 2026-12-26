---
{
  "title": "Gradle 플러그인 설치",
  "titleTemplate": ":title · 가이드 · Tuist",
  "description": "프로젝트에 Tuist의 Gradle 플러그인을 설치하고 구성하는 방법을 알아보세요."
}
---
# Gradle 플러그인 설치 {#install-the-gradle-plugin}

Tuist는 Gradle 프로젝트와 통합되어 <.localized_link href="/guides/features/cache/gradle-cache">원격 빌드 캐싱</.localized_link> 및 <.localized_link href="/guides/features/build-insights/gradle">빌드 인사이트</.localized_link>와 같은 기능을 활성화하는 Gradle 플러그인을 제공합니다. 이 가이드에서는 플러그인 설치 및 구성 방법을 안내합니다.

이 플러그인에는 Gradle 8.12.1 이상이 필요합니다.

## 1. Tuist 초기화 {#initialize-tuist}

Gradle 프로젝트 루트에서 다음 명령어를 실행하세요:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

명령어를 실행하면 인증, Tuist 프로젝트 생성 또는 선택, Gradle 프로젝트 구성 생성 과정을 안내합니다.

## 2. 플러그인 적용 {#apply-the-plugin}

`tuist init`을 실행한 후, 명령어 출력의 안내에 따라 `settings.gradle.kts`에 Tuist 플러그인을 추가해야 합니다:

<!-- @snippet: ./_gradle-plugin-block -->

## 3. 팀 및 지속적 통합 인증 {#authenticate}

`tuist init`은 로컬에서 인증을 수행하지만, 팀원 및 <.localized_link href="/guides/integrations/continuous-integration">지속적 통합</.localized_link> 환경은 별도로 인증해야 합니다.

각 팀원은 다음을 실행하여 자신의 컴퓨터에서 Tuist 기능에 액세스할 수 있어야 합니다:

```bash
tuist auth login
```

자체 호스팅 또는 로컬 Tuist 서버를 사용하는 경우, `tuist.toml`에 구성된 것과 동일한 기본 URL을 전달하세요.:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

호스트 이름 표기를 일관되게 유지하세요. 예를 들어, `localhost`에 저장된 로그인은 `127.0.0.1`에 저장된 로그인과 별개입니다..

자동화된 러너의 경우, <.localized_link href="/guides/server/authentication#continuous-integration">지속적 통합 인증 가이드</.localized_link>에 따라 환경의 인증을 구성하세요.

GitHub Actions 및 CircleCI에서, 그리고 <.localized_link href="/guides/server/authentication#bitrise">신뢰 정책</.localized_link>과 `TUIST_OIDC_ACCOUNT`이 설정된 Bitrise에서 플러그인은 CI 제공자의 <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect 토큰</.localized_link>을 이용해 자체적으로 인증합니다. 따라서 CI 환경에 `TUIST_TOKEN` 시크릿이나 Tuist CLI가 필요하지 않습니다. GitHub Actions 및 CircleCI에서는 저장소를 Tuist 프로젝트에 연결하고 작업에 ID 토큰을 부여하세요. GitHub Actions의 경우 `permissions: id-token: write`로 설정합니다.:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

`TUIST_TOKEN`이나 `tuist auth login`의 로그인이 없는 경우, 플러그인은 Tuist에 대한 첫 요청에서 ID 토큰을 교환하고 빌드 동안 결과 세션을 메모리에 유지합니다. 이 세션을 디스크에 기록하지 않습니다. 다른 제공자의 워크로드 ID는 <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">워크로드 ID 신뢰 정책</.localized_link>에 설명된 대로 `TUIST_OIDC_ACCOUNT`와 함께 `TUIST_OIDC_TOKEN`을 통해 전달할 수 있습니다..

## 구성 캐시 및 격리된 프로젝트 {#configuration-cache-and-isolated-projects}

이 플러그인은 Gradle의 구성 캐시와 [격리된 프로젝트](https://docs.gradle.org/current/userguide/isolated_projects.html). 플러그인을 `settings.gradle.kts`에 유지하세요. 각 하위 프로젝트에 별도로 적용할 필요가 없습니다.

Tuist는 두 기능을 자동으로 활성화하지 않습니다. 사용하려면 다음을 `gradle.properties`에 추가하세요.:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

빌드 스크립트와 다른 플러그인도 이러한 기능을 지원해야 합니다. Gradle은 구성 캐시를 저장할 때 호환성 문제를 보고합니다.

## 미리보기 게시 {#publish-previews}

Android 애플리케이션 모듈의 경우, 플러그인은 `tuistShare<Variant>` 작업을 등록합니다:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

이 작업은 서명된 단일 APK를 빌드하고 검증한 다음 기존 Tuist 인증을 사용하여 게시합니다. 작업 호출이 선택적 사용입니다. 일반적인 `assemble`, `build` 및 테스트 작업은 미리보기를 게시하지 않습니다. CLI 업로드 단계가 필요하지 않습니다. 자격, 캐시 재실행 및 실패 동작에 대해서는 <.localized_link href="/guides/features/previews/gradle">Gradle 미리보기</.localized_link>를 참조하세요.

## 구성 참조 {#configuration-reference}

`settings.gradle.kts`의 `tuist` 확장 블록에서 다음 옵션을 사용할 수 있습니다.:

| 옵션 | 유형 | 기본값 | 설명 |
| --- | --- | --- | --- |
| `project` | `String?` | `null`(선택 사항) | `account/project` 형식의 프로젝트 식별자입니다. 설정하지 않으면 플러그인이 `tuist.toml`에서 읽습니다.. |
| `url` | `String?` | `null` | Tuist 서버의 기본 URL입니다. 설정하지 않으면 기본값은 `"https://tuist.dev"` 또는 `tuist.toml`에 정의된 값입니다.. |
| `uploadInBackground` | `Boolean?` | `null` | 빌드 및 테스트 인사이트를 백그라운드에서 업로드할지 여부입니다. `null`(기본값)인 경우, 로컬 빌드는 백그라운드에서, 지속적 통합 러너는 포그라운드에서 업로드가 실행됩니다. |
| `stressNewTests.mode` | `String?` | `null` | `"report"` 또는 `"enforce"`. 빌드가 추가한 테스트 케이스를 다시 실행하고 불안정한 것으로 판명된 테스트에 플래그를 지정합니다. <.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">새 테스트 스트레스 테스트</.localized_link>를 참조하세요. 설정하지 않으면 꺼집니다. |
| `coverage.enabled` | `Boolean?` | `null` | JaCoCo로 테스트 커버리지를 측정하고 각 테스트 실행과 함께 업로드합니다. 설정하지 않으면 꺼집니다. `TUIST_TEST_COVERAGE` 환경 변수가 이를 재정의합니다. <.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 코드 커버리지</.localized_link>를 참조하세요.. |

`http://` URL을 사용하는 로컬 서버의 경우, 해당 로컬 구성에서만 비보안 프로토콜을 허용하세요:

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

호스팅된 서버나 기타 `https://` 서버에는 `allowInsecureProtocol`을 활성화하지 마세요.

> [!NOTE]
> **Tuist.toml**
>
> `project`(및 선택적으로 `url`)를 구성하는 권장 방법은 프로젝트 루트에 `tuist.toml` 파일을 사용하는 것입니다. 이렇게 하면 Tuist 명령줄 인터페이스와 Gradle 플러그인 간에 구성이 공유됩니다. 필요한 경우 `settings.gradle.kts`에서 이러한 값을 재정의할 수 있습니다.

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTP 프록시 {#http-proxy}

네트워크가 HTTP 프록시를 통해 아웃바운드 트래픽을 라우팅하는 경우, <.localized_link href="/guides/integrations/http-proxy">HTTP 프록시 가이드</.localized_link>를 참조하세요..

## 다음 단계 {#next-steps}

플러그인이 설치되고 구성되면 다음을 활성화할 수 있습니다.

- <.localized_link href="/guides/features/cache/gradle-cache">원격 빌드 캐시</.localized_link>로 팀 및 CI 러너 간에 빌드 아티팩트를 공유합니다.
- <.localized_link href="/guides/features/build-insights/gradle">빌드 인사이트</.localized_link>로 Tuist 대시보드에서 작업 시간 및 캐시 동작을 추적합니다.
- <.localized_link href="/guides/features/test-insights/gradle">테스트 인사이트</.localized_link>로 테스트 성능을 추적하고 불안정한 테스트를 감지합니다.
- <.localized_link href="/guides/features/test-insights/flaky-tests">불안정한 테스트</.localized_link>로 불안정한 테스트를 자동으로 감지, 추적 및 격리합니다.
- <.localized_link href="/guides/features/test-code-coverage/gradle">코드 커버리지</.localized_link>로 커밋, 프로젝트 및 파일별 테스트 커버리지를 추적합니다.
