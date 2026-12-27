---
{
  "title": "Rex",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "코딩 에이전트 옆 Rex 패널에서 Tuist Mac 및 Linux 샌드박스, 라이브 iOS 시뮬레이터를 엽니다."
}
---
# Rex {#rex}

Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>를 [Rex](https://www.superlogical.com/rex) 터미널 패널에서 코딩 에이전트 옆에 열어보세요. Xcode가 설치된 Mac 셸, Linux 셸, 또는 탭하고 입력할 수 있는 라이브 iOS 시뮬레이터를 사용할 수 있습니다.

## 설치 {#install}

Rex, Node.js 22.19 이상, 그리고 `tuist auth login`으로 로그인된 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>가 필요합니다. 그 후 다음 명령어를 실행하세요:

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

설치 프로그램은 `@tuist/rex` 패키지, Rex `init.lua`에 한 줄의 코드, 그리고 에이전트가 이를 사용하도록 가르치는 스킬을 추가합니다.

## 패널 열기 {#open}

누르세요 <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>를 누른 다음 <.shortcut_key size="small">O</.shortcut_key>를 누르고 Mac, Linux 머신 또는 시뮬레이터를 선택하세요. <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key> 다음 <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> 또는 <.shortcut_key size="small">S</.shortcut_key>를 누르면 바로 열립니다.

시뮬레이터 창에서 클릭하여 탭하고, 드래그하여 스와이프하며, <.shortcut_key size="small">I</.shortcut_key>를 눌러 입력합니다(<.shortcut_key size="small">Esc</.shortcut_key>를 누르면 중지). <.shortcut_key size="small">H</.shortcut_key>는 홈, <.shortcut_key size="small">Q</.shortcut_key>는 닫기입니다. 초당 약 4번 다시 그려집니다.

에이전트는 `tuist-rex open mac`과 `tuist-rex open sim`으로 동일한 패널을 열 수 있습니다..

## 일시 중지 {#pausing}

샌드박스를 사용하는 마지막 패널을 닫으면 플러그인이 이를 일시 중지하고 파일을 유지합니다. 다음 패널에서 다시 시작됩니다. 모든 샌드박스를 지금 일시 중지하려면 `tuist-rex pause`를 실행하고, 하나를 삭제하려면 `tuist-rex delete <id>`를 실행하세요.
