---
{
  "title": "macOS 앱으로 프리뷰 실행",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Tuist macOS 메뉴 막대 앱을 사용하여 기기 및 시뮬레이터에서 호환되는 Apple 프리뷰를 실행하세요."
}
---
# macOS 앱으로 프리뷰 실행

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

Apple 프리뷰의 경우, 빌드가 Xcode, Bazel, Struo 중 어디에서 생성되었든 Tuist macOS 메뉴 막대 앱을 CLI 대신 사용할 수 있습니다. 배포 워크플로의 서명 및 적격 요건은 그대로 적용됩니다.

## 설치 {#install}

[앱을 다운로드하거나](https://tuist.dev/download) 또는 `brew install --cask tuist/tuist/tuist`로 설치합니다..

## 빌드 실행 {#run-a-build}

메뉴 막대 앱에서 호환되는 기기나 시뮬레이터를 선택한 후 **실행** 프리뷰 페이지에서 클릭합니다.

macOS 앱은 먼저 앱별로 최신 호환 프리뷰를 요청합니다. 플랫폼 필터를 적용하기 전에 개별 앱을 선택하는 이전 서버의 경우, 사용 가능한 빌드를 숨길 수 있는 제한을 두지 않고 페이지네이션된 기록으로 대체됩니다.

접근 및 구성에 대해서는 다음을 참조하세요: <.localized_link href="/guides/features/previews#visibility">가시성 및 트랙</.localized_link>.
