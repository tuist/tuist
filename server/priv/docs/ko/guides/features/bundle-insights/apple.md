---
{
  "title": "Apple",
  "titleTemplate": ":title · 번들 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 번들 인사이트로 iOS, iPadOS, macOS, watchOS 및 tvOS 번들(.ipa, .xcarchive, .app)을 분석하세요."
}
---
# Apple {#bundle-insights-apple}

Apple 번들을 분석하려면 `tuist inspect bundle` 아카이브, 설치 파일 또는 빌드된 앱을 지정하세요:

::: code-group
```bash [Analyze an .ipa]
tuist inspect bundle App.ipa
```
```bash [Analyze an .xcarchive]
tuist inspect bundle App.xcarchive
```
```bash [Analyze an app bundle]
tuist inspect bundle App.app
```
```bash [Analyze by app name]
tuist inspect bundle App --platforms ios --configuration Debug
```
<!-- -->
:::

macOS에서 경로 대신 앱 이름을 전달하면, Tuist는 빌드된 `.app` 을 Xcode의 빌드 결과물에서 찾습니다( `--derived-data-path` 가 설정된 경우 이를 반영하여)  `tuist share` 와 동일한 방식으로 처리합니다.

<!-- @snippet: ./_upload-result -->

## App Store Connect와 비교 {#app-store-connect}

Tuist는 제공된 번들을 있는 그대로 측정하며 [앱 시닝](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size)을 적용하지 않습니다. 보고되는 크기는 **범용** (시닝되지 않은) 변형, 즉 App Store Connect의 앱 파일 크기 보고서에서 '범용'으로 표시된 행에 해당하며, 기기별 변형이 아닙니다.

수치는 범용 행과 비슷한 범위 내에 있지만 정확히 동일하지는 않습니다:

- **설치 크기** 는 범용 설치 크기와 비슷합니다. App Store Connect는 파일 시스템 블록 할당 및 Apple 자체 추정과 같이 원시 파일 크기 측정에서 포착되지 않는 기기 오버헤드를 포함하므로 약간 더 높은 값을 보고합니다.
- **다운로드 크기** 는 범용 다운로드 크기보다 작습니다. Apple은 업로드 후 앱 바이너리를 암호화하며, 암호화된 데이터는 압축 효율이 낮기 때문에 App Store의 압축된 다운로드가 `.ipa` Tuist가 측정하는 아카이브보다 크게 됩니다. 이는 업로드 후 Apple 측에서 발생하므로 Tuist의 수치에는 반영되지 않습니다.

App Store Connect의 기기별 행은 앱 시닝이 특정 기기에 필요하지 않은 CPU 아키텍처 및 에셋 변형을 제거하기 때문에 더 작습니다. Tuist는 현재 기기별(시닝된) 크기를 보고하지 않습니다.

<!-- @snippet: ./_shared -->

