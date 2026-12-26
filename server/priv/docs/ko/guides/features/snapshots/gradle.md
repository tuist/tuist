---
{
  "title": "Gradle",
  "titleTemplate": ":title · 스냅샷 · 기능 · 가이드 · Tuist",
  "description": "Tuist Gradle 플러그인으로 모든 Compose 프리뷰를 스냅샷으로 캡처하거나, Paparazzi와 Roborazzi가 기록한 내용을 업로드하세요."
}
---
# Gradle 스냅샷 {#gradle-snapshots}

> [!IMPORTANT]
> **요구 사항**
>
> - 계정에서 스냅샷이 활성화되어 있어야 합니다. 현재는 초대 전용입니다: [문의해 주시거나](mailto:contact@tuist.dev) 또는 [커뮤니티 디스코드](https://discord.gg/VDX5Tq8x99) 에 요청해 주세요.
> - <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle 플러그인</.localized_link>과.
> - [Paparazzi](https://github.com/cashapp/paparazzi) 또는 [Roborazzi](https://github.com/takahirom/roborazzi) 를 스냅샷을 사용할 모듈에 적용하세요.

Tuist Gradle 플러그인은 Paparazzi와 Roborazzi가 기록한 이미지를 업로드하며, Tuist는 이를 <.localized_link href="/guides/features/snapshots#how-it-works">베이스라인</.localized_link>과 비교합니다. Paparazzi가 적용된 모듈에서는 플러그인이 모든 Compose `@Preview`를 렌더링하는 테스트를 자동으로 생성하므로, 스냅샷 테스트를 직접 작성할 필요가 없습니다.

## 설정 {#set-up}

`settings.gradle.kts`에서 스냅샷 활성화:

```kotlin
tuist {
    snapshots {
        enabled = true
        set = "android-phone" // Defaults to the Gradle project's path.
    }
}
```

## 실행 {#run}

CI에서는 `./gradlew test`가 프리뷰를 렌더링하고 업로드하며, 변경 사항이 발생했는데 아무도 승인하지 않으면 빌드가 실패합니다. 로컬 실행에서는 커밋되지 않은 변경 사항이 업로드되므로 아무것도 업로드하지 않습니다. CI에서 업로드를 끄려면 `-Ptuist.snapshots=false`를 전달하세요.

`recordPaparazziDebug`와 같은 Paparazzi 및 Roborazzi 기록 작업은 스냅샷이 활성화되어 있을 때 항상 업로드합니다.

## 옵션 {#options}

`snapshots` 블록은 다음 옵션을 사용합니다:

- `enabled`: 스냅샷 업로드 여부. 기본값은 `false`.
- `set`: 빌드가 비교되는 세트. 기본값은 Gradle 프로젝트의 경로
- `directory`: 업로드할 이미지가 있는 디렉터리(Gradle 프로젝트 기준 상대 경로). 기본값은 생성된 프리뷰 테스트 또는 스냅샷 라이브러리가 기록하는 위치
- `failOnChanges`: 승인되지 않은 변경 사항 발생 시 빌드 실패 여부. 기본값은 `true`.
- `diffThreshold`: 이미지가 변경된 것으로 간주되기 전에 차이가 날 수 있는 픽셀 비율(0에서 1 사이). 기본값은 `0`.
- `previews { generateTests }`: Compose 프리뷰 테스트 생성 여부. 기본값은 `true`.
- `previews { packageTrees }`: 프리뷰를 스캔할 패키지. 기본값은 Android 네임스페이스
- `previews { includePrivatePreviews }`: 비공개 `@Preview` 함수도 렌더링할지 여부. 기본값은 `false`.
- `previews { theme }`: 프리뷰가 렌더링되는 Android 테마. 기본값은 Paparazzi의 테마
