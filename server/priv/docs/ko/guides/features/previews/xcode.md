---
{
  "title": "Xcode 프리뷰",
  "titleTemplate": ":title · 프리뷰 · Tuist",
  "description": "기존 Xcode 프로젝트 및 Tuist로 생성한 프로젝트의 앱 프리뷰를 공유합니다."
}
---
# Xcode 프리뷰

앱을 빌드한 후 `tuist share`를 사용하여 Tuist 프로젝트에 게시하세요. 먼저 <.localized_link href="/guides/get-started/existing-xcode-project">기존 Xcode 프로젝트</.localized_link> 또는 <.localized_link href="/guides/get-started/generated-xcode-project">생성된 프로젝트</.localized_link> 가이드를 따라 프로젝트를 연결하세요.

## 빌드 및 공유

Tuist로 생성한 프로젝트의 경우:

```bash
tuist generate App
tuist xcodebuild build -scheme App -workspace App.xcworkspace \
  -configuration Debug -sdk iphonesimulator
tuist share App
```

기존 Xcode 프로젝트의 경우:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -sdk iphonesimulator
tuist share App --configuration Debug --platforms iOS
```

스킴, 프로젝트, 워크스페이스 이름을 실제 값으로 바꾸세요. Release 빌드를 공유하려면 빌드할 때 `-configuration Release`를, 공유할 때 `--configuration Release`를 사용하세요.

## 실제 기기

수신자의 기기에 설치할 수 있는 프로비저닝 프로필로 기기 빌드에 서명해야 합니다. 시뮬레이터 SDK 대신 기기 대상을 지정하여 빌드하세요:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS'
tuist share App --configuration Debug --platforms iOS
```

이미 내보낸 IPA를 공유할 수도 있습니다:

```bash
tuist share App.ipa
```

수신자는 모바일 기기에서 IPA 프리뷰 링크를 열어 앱을 설치할 수 있습니다. 인증 및 프로젝트의 프리뷰 공개 설정이 계속 적용됩니다.

## CI 및 빌드 번호

기존 <.localized_link href="/guides/integrations/continuous-integration">CI 인증</.localized_link>을 사용하고, 새로운 빌드마다 `CFBundleVersion`이 고유하도록 설정하세요. 예를 들어 GitHub Actions의 <code v-pre>${{ github.run_number }}</code>를 사용합니다. `tuist share`를 통해 동일한 바이너리와 빌드 번호를 다시 업로드하면 중복이 생성되지 않고 실패합니다.

```bash
tuist share App --track beta --release-notes "Fix sign-in"
```

게시된 빌드 실행, 접근 권한, 트랙 및 README 배지에 대한 <.localized_link href="/guides/features/previews#run-a-preview">프리뷰 실행</.localized_link> 문서를 참고하세요.

<!-- @snippet: ./_tuist-share -->

수신자는 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 앱</.localized_link> 또는 <.localized_link href="/guides/features/previews/run/ios">iPhone 앱</.localized_link> 을 빌드 시스템 통합과 독립적으로 사용할 수 있습니다. iPhone 가이드에서는 <.localized_link href="/guides/features/previews/run/ios#in-app-update-notifications">Tuist SDK를 사용한</.localized_link> 앱 내 업데이트 알림도 다룹니다.
