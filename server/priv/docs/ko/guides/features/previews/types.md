---
{
  "title": "지원되는 프리뷰 유형",
  "titleTemplate": ":title · 프리뷰 · Tuist",
  "description": "모바일 앱, macOS 앱 및 커맨드라인 프리뷰의 패키징 및 호환성 요구 사항입니다."
}
---
# 지원되는 프리뷰 유형

프리뷰 유형은 빌드 시스템과 무관하게 패키징할 대상과 실행 가능한 환경을 결정합니다. 각 배포 워크플로에는 자체 서명 및 적격성 요구 사항이 있습니다.

## 모바일 앱 {#mobile-apps}

- **Android:** 서명된 애플리케이션 APK. 수신자는 호환되는 Android 기기나 에뮬레이터가 필요합니다. Android App Bundle(`.aab`)은 프리뷰 설치 패키지가 아닙니다.
- **Apple:** 시뮬레이터용 애플리케이션 번들이나 실제 기기용 내보낸 IPA. 기기 빌드에는 수신자의 기기에 설치를 허용하는 프로비저닝 프로파일이 필요합니다.

The <.localized_link href="/guides/features/previews/xcode">Xcode, </.localized_link>, <.localized_link href="/guides/features/previews/gradle">Gradle, </.localized_link>및  <.localized_link href="/guides/features/previews/bazel">Bazel </.localized_link> 가이드에서는 각 워크플로가 게시할 수 있는 출력물을 설명합니다. 예를 들어, Bazel과 Struo 게시는 실제 기기 빌드가 아닌 적격 Apple 시뮬레이터 및 macOS 애플리케이션을 지원합니다.

## 데스크톱 앱 {#desktop-apps}

빌드된 macOS 애플리케이션 번들 공유:

```bash
tuist share path/to/MyApp.app
```

서명 및 공증 요구 사항이 여전히 적용됩니다. 데스크톱 애플리케이션 번들은 수신자가 프리뷰를 실행하는 데 사용할 수 있는 Tuist macOS 앱과 다릅니다.

## 커맨드라인 도구 {#command-line-tools}

macOS 또는 Linux에서 독립 실행형 실행 파일 공유:

```bash
tuist share path/to/my-tool
```

CLI에 리소스 번들, 동적 라이브러리 또는 도우미 실행 파일이 필요한 경우, 배포 디렉터리를 구성하고 해당 디렉터리를 기준으로 진입점을 지정하세요.

```bash
tuist share path/to/distribution --executable bin/my-tool
```

전체 배포 디렉터리가 업로드됩니다. 도구에 필요한 라이브러리, 리소스 및 도우미를 포함하고 빌드 디렉터리 외부에서도 실행될 수 있는지 확인하세요. 스크립트에는 시뱅과 수신자 시스템에 설치된 인터프리터가 필요합니다.

실행 파일에는 자체 아이콘이 없습니다. 프리뷰에 아이콘을 표시하려면 `--icon`과 함께 PNG를 전달하세요. 예를 들어 Linux 데스크톱 앱의 경우:

```bash
tuist share path/to/distribution --executable bin/my-app --icon path/to/icon.png
```

## 여러 CLI 타겟 {#multiple-cli-targets}

프리뷰는 한 커밋에 대한 동일한 CLI의 빌드를 그룹화합니다. 각 빌드에는 하나의 운영체제 및 하나 이상의 CPU 아키텍처에 대한 배포가 포함됩니다. 예를 들어, 하나의 프리뷰에 macOS arm64, macOS x86_64 및 Linux x86_64 배포가 포함될 수 있습니다. 범용 macOS 실행 파일은 한 빌드에서 두 Mac 아키텍처를 모두 커버합니다.

각 타겟을 개별적으로 빌드한 다음, 동일한 Git 체크아웃에서 동일한 진입점 기본 이름과 트랙을 사용하여 배포를 순차적으로 게시하세요.

```bash
tuist share dist/macos-arm64 --executable bin/tuist --track pr
tuist share dist/macos-x86_64 --executable bin/tuist --track pr
tuist share dist/linux-x86_64 --executable bin/tuist --track pr
```

이러한 업로드는 동일한 프리뷰 링크에 빌드를 추가합니다. 업로드 간에 프로젝트, 커밋, 게시 계정, CLI 이름 및 트랙을 동일하게 유지하세요. Tuist는 수신자의 운영체제 및 CPU 아키텍처와 일치하는 빌드를 선택합니다.

## 클라이언트 및 서버 호환성 {#client-and-server-compatibility}

데스크톱 및 커맨드라인 프리뷰를 실행하려면 최신 Tuist CLI를 사용하세요. Tuist를 자체 호스팅하는 경우, 이러한 유형을 게시하기 전에 서버를 업데이트하세요. 모바일 프리뷰는 이전 클라이언트에서도 계속 작동합니다.

수신자의 운영체제 및 CPU 아키텍처에 맞게 빌드하세요. Tuist는 앱을 크로스 컴파일하거나 의존성을 설치하지 않습니다. Linux 도구에는 호환되는 시스템 라이브러리도 필요합니다.

프리뷰는 샌드박스가 아닌 사용자 계정의 권한으로 실행됩니다. 신뢰할 수 있는 작성자 및 풀 리퀘스트의 빌드만 실행하세요.

참조 <.localized_link href="/guides/features/previews/run/cli">CLI로 프리뷰 실행</.localized_link> 에서 실행 동작 및 인수 전달을 확인하고,  <.localized_link href="/guides/features/previews#visibility">프리뷰 개요</.localized_link> 에서 액세스, 트랙 및 README 배지를 확인하세요.
