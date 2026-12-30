---
{
  "title": "Paseo",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Paseo에서 Linux 및 macOS 워크스페이스를 열고, 코딩 에이전트를 실행한 뒤 라이브 시뮬레이터에서 앱을 테스트해 보세요."
}
---
# Paseo {#paseo}

Tuist 플러그인은 원격 워크스페이스를  [Paseo](https://paseo.sh)에 추가합니다. 셸, Git, Codex를 사용하려면 Linux를 선택하고, Xcode로 Apple 앱을 빌드하고 테스트하려면 macOS를 선택하세요. 각 <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>는 Paseo에서 연결된 호스트로 표시됩니다.

## Tuist 계정 연결 {#connect}

Paseo 0.23 이상, Node.js 24, npm을 사용하세요. Paseo 데몬이 실행 중인 머신에서 `tuist auth login`으로 로그인하세요. 신뢰할 수 있는 데몬만 사용해야 합니다. 데몬을 관리할 수 있는 사람은 샌드박스도 조작할 수 있습니다.

## 플러그인 설치 {#install}

다음에서 플러그인 활성화: **설정 → 플러그인**. 데몬 머신에서 다음을 실행하세요:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Paseo에서 플러그인을 허용하고 **Tuist Sandboxes** 사이드바에서 엽니다. 아래 **결제 조직**, 개인 계정이나 조직을 선택하세요. 옵션이 하나뿐이면 Paseo가 자동으로 선택합니다. Paseo는 이 기기에서 선택한 내용을 기억합니다.

선택 **만들기** 를 선택하세요. 플러그인은 샌드박스에 npm을 통해 Paseo와 Codex를 설치하고 Paseo의 암호화된 릴레이를 통해 연결합니다. 두 머신 모두 릴레이에 대한 아웃바운드 액세스가 필요합니다.

![Linux 및 macOS가 온라인 상태로 표시되고 사이드바에 각 호스트의 워크스페이스가 있는 Paseo 화면](/marketing/images/changelog/2026.12.29-paseo.webp)

## 세션 시작 {#session}

샌드박스에 **온라인**, 폴더 아이콘을 선택합니다 (**워크스페이스 열기**). 터미널과 에이전트는 샌드박스 내에서 실행됩니다. 각 새 워크스페이스는 로컬 체크아웃이나 자격 증명 없이 비어 있는 상태로 시작됩니다. 파일과 에이전트 기록은 세션 간에도 그대로 유지됩니다.

## Simulator {#simulator}

휴대전화 아이콘을 선택합니다 (**Simulator**) macOS 옆에 있습니다. Paseo가 실행 중인 시뮬레이터의 라이브 미리보기를 열거나 새로 시작해 줍니다. 에이전트에게 해당 기기에서 앱을 빌드하고 실행하도록 요청하세요.

![기기 목록에서 스트리밍 기기가 선택된 상태의 라이브 iPhone 미리보기](/marketing/images/changelog/2026.12.29-paseo-simulator.webp)

Paseo의 데스크톱 브라우저 패널이나 외부 브라우저의 미리보기에서 탭하고 입력할 수 있습니다. 미리보기 URL에는 액세스 자격 증명이 포함되어 있으므로 비공개로 유지하세요.

## 컴퓨팅 비용 중지 {#pause}

각 Paseo 데몬에서 계정당 Linux 샌드박스 하나와 macOS 샌드박스 하나를 유지할 수 있습니다. 세션은 Paseo를 닫더라도 최대 6시간 동안 실행됩니다. 모든 시뮬레이터 미리보기를 닫고 **일시 중지** 를 선택하여 컴퓨팅 비용을 중지하세요. **다시 시작** 을 선택하면 파일은 유지되지만, 아카이브 후 프로세스를 다시 시작해야 할 수 있습니다.

macOS 행에서 **삭제** 를 선택하세요. 플러그인을 제거해도 Tuist에 샌드박스는 남아 있습니다.
