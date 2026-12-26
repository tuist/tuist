---
{
  "title": "Gradle 프리뷰",
  "titleTemplate": ":title · 프리뷰 · Tuist",
  "description": "Tuist 프리뷰로 Gradle 프로젝트에서 Android 앱과 네이티브 명령줄 도구를 빌드하고 공유하세요."
}
---
# Gradle 프리뷰

Gradle에서 직접 Android 앱과 네이티브 명령줄 도구를 빌드하고 공유하세요. 먼저 <.localized_link href="/guides/get-started/gradle-project">Gradle 프로젝트 가이드</.localized_link> 를 통해 프로젝트를 연결하고 인증을 진행하세요.

## Android 앱

```bash
./gradlew :app:tuistShareDebug
```

`dev.tuist` 설정 플러그인은 Android Gradle Plugin(8.8.2 이상)의 각 애플리케이션 변형(variant)에 대해 `tuistShare<Variant>` 작업을 등록합니다. `app`과 `Debug`를 실제 애플리케이션 모듈과 변형으로 바꾸어 사용하세요. 예를 들어 product flavor의 경우 `:app:tuistShareDemoDebug`를 사용합니다. 이 작업은 APK를 게시하기 전에 Gradle의 선언된 아티팩트 의존성을 통해 빌드합니다. 빌드 결과가 최신 상태이거나 빌드 캐시에서 복원된 경우에도 동일하게 작동합니다.

서명된 단일 범용 애플리케이션 APK만 지원됩니다. Android의 debug 변형은 일반적으로 debug 서명 키를 사용하며, release 변형에는 자체 서명 구성이 필요합니다. 이 작업은 인증 또는 업로드 전에 APK 서명을 검증합니다. 서명되지 않았거나 유효하지 않은 APK, instrumentation APK, split APK는 거부됩니다. 라이브러리 모듈, 테스트 APK, Android App Bundle(`.aab`)은 게시 대상이 아닙니다.

## 네이티브 명령줄 도구

Gradle의 `cpp-application` 또는 `swift-application` 플러그인을 사용하는 프로젝트는 각 네이티브 바이너리에 대한 공유 작업을 얻습니다.

```bash
./gradlew :app:tuistShareMainDebug
```

이 작업은 런처 및 런타임 라이브러리를 포함한 설치된 배포판을 빌드하고 패키징합니다. release 바이너리에는 `tuistShareMainRelease`를 사용하세요. 여러 머신을 타겟팅하는 프로젝트는 각 바이너리마다 작업을 가지며, `./gradlew :app:tasks --all`을 실행하여 작업 이름을 확인할 수 있습니다.

arm64 또는 x86_64용 네이티브 macOS 및 Linux 실행 파일이 지원됩니다. Gradle 플러그인에 필요한 툴체인을 사용하여 타겟 플랫폼에서 빌드하세요. JVM 애플리케이션과 생성된 런처 스크립트는 이 통합에서 지원되지 않습니다.

## 게시 동작

공유 작업은 Tuist CLI를 호출하지 않고 플러그인의 기존 Tuist 자격 증명을 사용하여 게시합니다. 일반적인 `assemble`, `build`, 테스트 작업은 프리뷰를 게시하지 않습니다.

공유 후, **프리뷰** 페이지를 열어 링크를 복사하세요. 동일한 빌드와 트랙의 공유를 반복하면 빌드 캐시 히트 후에도 게시물이 재사용됩니다. 업로드가 실패하거나 확인되지 않으면 공유 작업이 실패하며, 성공한 프리뷰로 보고되지 않습니다.

## CI 및 트랙

구성 <.localized_link href="/guides/integrations/continuous-integration">CI 인증</.localized_link> 을 플러그인의 다른 인증된 기능에 사용하는 것과 동일한 자격 증명으로 구성한 후, 명시적으로 게시를 요청하세요.

```bash
./gradlew :app:tuistShareDebug --track nightly
```

네이티브 공유 작업에 동일한 방식으로 `--track nightly`를 추가하세요. 작업은 구성된 Tuist 프로젝트, 서버 URL, 프록시 설정을 사용합니다. 프리뷰 게시에는 항상 인증이 필요합니다. Git 리비전 메타데이터, 릴리스 노트, 자동 Pull Request 댓글은 이 작업들에 의해 첨부되지 않습니다.

호스팅된 Tuist에서 아티팩트 게시물은 30일 후에 만료됩니다. 자체 호스팅 인스턴스는 `TUIST_APP_PREVIEW_RETENTION_DAYS`를 사용하며, 설정하지 않으면 이 그룹에 대한 만료가 비활성화됩니다. 만료된 게시물은 동일한 intent를 반복해도 복구할 수 없습니다.

## 기존 APK 공유

이 워크플로 외부에서 빌드된 APK의 경우 또는 레거시 업로드 흐름에 릴리스 노트를 포함하려면 CLI를 계속 사용할 수 있습니다.

```bash
tuist share app/build/outputs/apk/debug/app-debug.apk \
  --track nightly --release-notes "Improve checkout"
```

다음 참조: <.localized_link href="/guides/features/previews#run-a-preview">프리뷰 실행</.localized_link> 게시된 빌드 실행, 접근 권한, 트랙 및 README 배지에 대한 내용을 확인하세요.

<!-- @snippet: ./_tuist-share -->
