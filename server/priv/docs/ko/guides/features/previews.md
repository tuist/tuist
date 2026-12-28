---
{
  "title": "Previews",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist Previews로 모바일 앱, 데스크톱 앱, 커맨드라인 도구를 공유하여 팀원이 로컬에서 다시 빌드하지 않고도 빌드를 사용해 볼 수 있습니다."
}
---
# Previews {#previews}

Tuist Previews를 사용하면 팀원이 로컬에서 다시 빌드하지 않고도 모바일 앱, 데스크톱 앱, 커맨드라인 도구를 사용해 볼 수 있습니다. 빌드를 Tuist 프로젝트에 게시한 다음 미리보기 링크를 공유하세요.

## 미리보기 가능 항목 {#what-you-can-preview}

- **모바일 앱:** Android APK 및 Apple 애플리케이션 번들 또는 IPA입니다. 지원되는 디바이스, 시뮬레이터 및 서명 요구 사항은 게시 워크플로에 따라 다릅니다.
- **데스크톱 앱:** macOS 애플리케이션 번들입니다.
- **커맨드라인 도구:** macOS 또는 Linux 실행 파일이며, 단독 또는 종속성과 함께 번들링될 수 있습니다.

자세한 내용은 <.localized_link href="/guides/features/previews/types">지원되는 유형</.localized_link> 에서 패키징 및 호환성 요구 사항을 확인하세요. 아티팩트 유형은 미리보기를 실행할 수 있는 위치를 결정하며, 어떤 빌드 시스템이 생성하는지는 결정하지 않습니다.

## 미리보기 게시 {#publish-a-preview}

설정 및 게시 명령에 사용할 빌드 시스템을 선택하세요.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

지원되는 빌드가 이미 있는 경우 <.localized_link href="/cli/share">`tuist share`</.localized_link> 를 사용하여 빌드 시스템 통합 없이 게시하세요. 패키징 및 서명 요구 사항은 계속 적용됩니다.

## 미리보기 실행 {#run-a-preview}

수신자는 미리보기를 생성한 빌드 시스템이 필요하지 않습니다. 호환되는 빌드에 접근할 방법을 선택하세요.

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## 공개 범위 {#visibility}

프리뷰는 프로젝트의 기본 공개 설정을 따릅니다. 비공개 프리뷰는 인증과 프로젝트 접근 권한이 필요합니다. <.localized_link href="/guides/features/remote-builds">원격 빌드</.localized_link>로 생성된 프리뷰는 공개 프로젝트에서도 항상 비공개로 설정됩니다. 빌드를 누구나 공유할 수 있는 경우에만 프로젝트 설정에서 프리뷰를 공개로 변경하세요. 공개 설정으로 변경해도 플랫폼 서명이나 디바이스 설치 요구 사항은 우회되지 않습니다.

## 트랙 {#tracks}

트랙은 미리보기를 명명된 그룹으로 정리합니다. 예를 들어 내부 테스터용 `beta`나 자동화된 빌드용 `nightly`가 있습니다. 워크플로의 게시 명령으로 트랙을 지정하며, 트랙은 처음 사용될 때 지연 생성됩니다. 트랙을 사용하여 목적별로 미리보기를 그룹화하고 Tuist 대시보드에서 미리보기를 필터링하세요.

## README 배지 {#readme-badge}

저장소의 `README`에 최신 미리보기를 가리키는 배지를 추가하세요.

[![Tuist Preview](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

계정 및 프로젝트 핸들을 자신의 것으로 바꾸세요.

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

프로젝트에 번들 식별자가 다른 여러 앱이 포함된 경우, `bundle-id` 쿼리 매개변수를 추가하여 앱을 선택하세요.

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
