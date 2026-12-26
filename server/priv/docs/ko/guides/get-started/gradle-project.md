---
{
  "title": "Gradle 프로젝트",
  "titleTemplate": ":title · 시작하기 · 가이드 · Tuist",
  "description": "Gradle 프로젝트를 Tuist에 연결해 공유 원격 빌드 캐시, CI 전반의 빌드 및 테스트 인사이트, 번들 크기 추적, 프리뷰 링크를 활용하세요."
}
---
# Gradle 프로젝트 {#gradle-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/gradle-project
```

:::

기존 Gradle 프로젝트를 Tuist에 연결하려면 이 경로를 따르세요. `dev.tuist` Gradle 플러그인은 Gradle의 로컬 빌드 캐시를 Tuist의 원격 캐시에 연결하고, `./gradlew` 명령을 하나도 변경하지 않고 빌드 및 테스트 데이터를 대시보드에 업로드합니다.

아래 각 섹션은 현재 부족한 부분으로 시작하여, 그 격차를 채워주는 기능을 안내합니다.

## 사전 요구 사항

- `settings.gradle.kts`(또는 `settings.gradle`)가 있는 Gradle 프로젝트).
- Gradle 8.12.1 이상. 플러그인에 인증된 `TUIST_TOKEN`이 제공되면 Tuist CLI는 선택 사항입니다.

## 프로젝트 연결

Agent 기반 설정의 경우, `build_system: "gradle"`로 <.localized_link href="/guides/get-started#account-and-project">MCP 계정 및 프로젝트 생성</.localized_link>을 따른 다음 `get_gradle_integration_guide`를 호출하세요. 여기에는 저장소 구성, 별도의 빌드 자격 증명, MCP 보고서 확인이 포함됩니다. 범위 지정된 `TUIST_TOKEN`을 사용하면 이 경로에서 브라우저 로그인이나 Tuist CLI가 필요하지 않습니다.

동일한 수동 설정은 반환된 핸들을 사용하여 루트 `tuist.toml`에 `project = "account/project"`를 작성한 다음 아래 설정 플러그인을 적용하는 것입니다. 다른 Tuist 서버를 사용하는 경우 해당 파일에 `url`을 설정하세요. 자격 증명은 파일에 포함하지 마세요.

대신 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>로 대화형 설정을 진행하려면:

Gradle 프로젝트 루트에서 `tuist init`을 실행합니다. 다음을 선택하세요: **Gradle 프로젝트 통합**, 그런 다음 브라우저에서 인증하고 프로젝트를 소유할 계정을 선택합니다.

```bash
tuist init
```

MCP 대신 CLI 설정을 선택하는 경우, 먼저 CLI를 인증한 다음 비대화형 양식을 사용하세요.

```bash
tuist init --build-system gradle --name <project-handle> --account <account>
```

Tuist는 저장소 루트에 프로젝트 핸들이 포함된 `tuist.toml`을 작성하고 `plugins { ... }` 블록을 출력합니다. 이를 `settings.gradle.kts`의 맨 위에 붙여넣으세요.:

<!-- @snippet: ../_gradle-plugin-block -->

`./gradlew help`로 정상 작동하는지 확인하세요. Gradle은 오류 없이 로드되어야 합니다. 플러그인을 찾을 수 없다면 블록이 `build.gradle.kts`가 아닌 `settings.gradle.kts`에 있는지 확인하세요..

아래 내용은 모두 선택 사항이며 독립적입니다.

## 원격 빌드 캐시

Gradle의 로컬 빌드 캐시는 작업 출력을 생성한 머신에 저장합니다. 같은 브랜치에서 작업하는 두 개발자는 서로의 캐시가 아닌 각자의 `~/.gradle`에서 캐시를 적중시키며, CI는 매 작업마다 새롭고 비어 있는 캐시를 적중시킵니다.

Tuist 원격 캐시는 Gradle이 이미 머신 간에 사용 중인 동일한 키/값 프로토콜을 확장합니다. 작업의 출력은 처음 실행한 머신에서 업로드되며, 동일한 입력을 접하는 다른 모든 사용자가 다운로드합니다. `gradle.properties`에서 활성화하세요.:

```properties
org.gradle.caching=true
```

그런 다음 두 환경에서 빌드합니다.

```bash
./gradlew clean build --build-cache --info
```

캐시 가능한 작업은 두 번째 실행 시 `FROM-CACHE`를 보고합니다. 다음을 엽니다: **캐시** 대시보드에서 시간에 따른 히트율을 확인하세요.

## 빌드 인사이트

Gradle은 빌드 종료 시 작업 시간을 출력하며, `--profile`을 사용하면 빌드별 HTML 보고서를 작성합니다. 어느 것도 실행 간에 집계하지 않습니다. 일련의 커밋을 거치며 느려진 작업은 단일 빌드 보고서에서 항상 그랬던 것과 동일하게 보입니다.

`dev.tuist` 플러그인은 적용되면 모든 빌드의 작업 시간을 자동으로 대시보드에 업로드합니다. 추가로 구성할 필요가 없습니다. 다음을 엽니다: **빌드** 다음 `./gradlew build` 후 대시보드에서 추이를 확인하세요.

## 테스트 인사이트

Gradle의 테스트 보고서는 빌드별로 `build/reports/tests/` 아래에 저장됩니다. 10번의 CI 실행 중 간헐적으로 실패하는 테스트는 특정 보고서에서 우연히 한 번 실패한 안정적인 테스트처럼 보입니다.

테스트 인사이트는 모든 `./gradlew test` 실행에 대해 각 작업의 결과와 소요 시간을 기록하고 실행 간 결과를 상관관계로 분석합니다. 불안정한 테스트, 느린 테스트, 실패는 대시보드의 **테스트** 탭에 표시됩니다. 불안정한 테스트가 누적되면 대시보드에서 격리하여 병합을 차단하지 않도록 하세요.

이 플러그인은 또한 **스트레스 테스트 모드** 를 지원하여 빌드가 도입한 테스트 케이스를 재실행하고, 병합 전 불안정한 것으로 판명되면 플래그를 지정합니다. `settings.gradle.kts`의 `tuist` 확장에 추가하세요.:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

## 코드 커버리지

JaCoCo는 테스트 작업 및 머신별로 커버리지 리포트를 작성합니다. 커밋의 CI 작업 리포트를 통합하거나 브랜치의 커버리지가 증가했는지 감소했는지 보여주는 기능은 없습니다.

이 플러그인은 JaCoCo를 사용하여 JVM 및 Android 유닛 테스트를 측정하고 각 테스트 실행 시 커버리지를 업로드할 수 있습니다. Tuist는 커밋의 모든 실행(샤드 포함)을 하나의 수치로 통합합니다. `settings.gradle.kts`의 `tuist` 확장 프로그램에서 이 기능을 켜세요.:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

열기 **코드 커버리지** 대시보드에서 커밋 및 파일별로 확인할 수 있습니다. CI에서 커밋 완료 및 Robolectric 설정에 대한 자세한 내용은 <.localized_link href="/guides/features/test-code-coverage/gradle">Gradle 코드 커버리지</.localized_link>를 참조하세요.

## 번들 인사이트

Android Gradle 플러그인은 빌드 출력에서 생성된 `.aab`의 크기를 보고합니다. 이 수치는 브랜치와 함께 사라지며, 릴리스 간 크기를 비교하려면 수동으로 계산해야 합니다. Play Console도 동일한 수치를 보고하지만 아티팩트가 업로드된 후에만 확인할 수 있습니다.

번들 인사이트는 모든 `.aab`(권장) 또는 `.apk`의 설치 및 다운로드 크기를 기록하며, 브랜치별 임계값을 초과하면 PR 검사를 실패시킬 수 있습니다. 빌드 단계 바로 뒤의 CI에 다음을 추가하세요.

```bash
tuist inspect bundle App.aab
```

열기 **번들 인사이트 → Android** 대시보드에서 추이를 확인하고 임계값을 구성하세요.

## 프리뷰

Play Console의 내부 테스트 트랙은 공유할 때마다 검토 및 전파 지연을 발생시킵니다. Slack이나 이메일을 통해 원본 `.apk`를 전송하는 것이 더 빠르지만, 특정 메시지가 어떤 빌드를 참조하는지 추적할 수 없게 됩니다.

이 플러그인은 별도의 CLI 업로드 없이 애플리케이션 변형을 직접 빌드하고 게시할 수 있습니다.

```bash
./gradlew :app:tuistShareDebug --track nightly
```

`tuistShare<Variant>` 작업을 요청하면 해당 호출이 게시 대상으로 선택됩니다. 일반 빌드는 절대 프리뷰를 업로드하지 않습니다. 지원되는 APK, 서명 및 설치에 대한 자세한 내용은 <.localized_link href="/guides/features/previews/gradle">Gradle 프리뷰</.localized_link>를 참조하세요.

## 팀과 함께하기

캐시 히트, 인사이트, 스트레스 테스팅은 모두 프로젝트에 연결된 인원수에 따라 그 효과가 배가됩니다. 대시보드의 계정 설정에서 팀원을 조직에 초대하고, <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>(Google, Okta, Microsoft)을 설정하여 온보딩을 사람별 `tuist auth login`이 아닌 클릭 한 번으로 완료할 수 있도록 하세요..

CI에서는 개인 로그인을 사용하지 마세요. CI 제공업체의 OIDC ID로 인증하거나, 대시보드에서 **CI** 프리셋으로 계정 토큰을 생성하고 `TUIST_TOKEN`으로 설정하세요. 자세한 내용은 <.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradle 플러그인 인증</.localized_link>을 참조하세요..

## 전체 플러그인 레퍼런스

여기서 다룬 내용은 모두 Gradle 프로젝트에서 Tuist의 가치를 얻기 위한 최소한의 구성입니다. `tuist` 확장 블록, `stressNewTests` 모드 및 CI 인증에 대한 구성 옵션은 [Gradle 플러그인 설치](https://tuist.dev/en/docs/guides/install-gradle-plugin) 레퍼런스에 있습니다.
