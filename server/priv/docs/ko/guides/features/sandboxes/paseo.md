---
{
  "title": "Paseo",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Paseo에서 Linux 및 macOS 워크스페이스를 열고, Tuist 샌드박스에서 Codex를 실행하고 iOS Simulator와 상호 작용하세요."
}
---
# Paseo {#paseo}

Tuist 플러그인은 원격 워크스페이스를  [Paseo](https://paseo.sh)에 추가합니다. 셸, Git, Codex를 사용하려면 Linux를 선택하고, Xcode로 Apple 앱을 빌드하고 테스트하려면 macOS를 선택하세요. 각 <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>는 Paseo에서 연결된 호스트로 표시됩니다.

## Tuist 계정 연결 {#connect}

Paseo 데몬을 실행하는 머신에서 Paseo 0.23 이상, Node.js 24, npm을 사용하세요. Tuist CLI로 로그인하고 `TUIST_ACCOUNT_HANDLE`을 컴퓨팅 비용을 지불할 계정으로 설정하세요. 예를 들어, 독립 실행형 데몬을 시작하려면:

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

데몬이 이미 서비스로 실행 중이라면 환경 변수에 `TUIST_ACCOUNT_HANDLE`을 설정하고 다시 시작하세요. CLI 세션 대신 `account:sandboxes:write` 권한이 있는 `TUIST_TOKEN`을 데몬에 제공할 수 있습니다. 신뢰할 수 있는 데몬만 사용하세요. 데몬을 관리할 수 있는 사람은 샌드박스도 조작할 수 있습니다.

## 플러그인 설치 {#install}

다음에서 플러그인 활성화: **설정 → 플러그인**. 데몬 머신의 두 번째 터미널에서 다음을 실행하세요:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Paseo에서 플러그인을 허용하세요. 사이드바에서 **Tuist Sandboxes** 를 열고 Linux 또는 macOS 옆의 **만들기** 를 선택하세요. 플러그인은 샌드박스에 npm을 통해 Paseo와 Codex를 설치하고 Paseo의 암호화된 릴레이를 통해 연결합니다. 두 머신 모두 릴레이에 대한 아웃바운드 액세스가 필요합니다.

## 세션 시작 {#session}

샌드박스에 **온라인**, 이 표시되면 **워크스페이스 열기**. 를 선택하세요. 워크스페이스는 비어 있는 상태로 시작됩니다. 터미널에서 리포지토리를 복제하고 Codex에 로그인하세요:

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

Paseo에서 채팅을 시작하고 Codex에게 테스트 실행을 요청하세요. 파일, 에이전트 기록, 제공자 자격 증명은 샌드박스에 저장됩니다. 플러그인은 로컬 체크아웃을 복사하거나 로컬 모델 자격 증명을 전달하지 않습니다.

## iOS Simulator 사용 {#simulator}

macOS 행에서 **Simulator** 를 선택하세요. 플러그인은 실행 중인 iPhone을 재사용하거나 새로 부팅한 후 npm에서 `serve-sim`을 시작합니다. 워크스페이스에서 해당 기기로 앱을 실행하세요. Paseo의 데스크톱 브라우저 패널이나 외부 브라우저의 미리보기에서 탭하고 입력할 수 있습니다. 미리보기 URL에는 액세스 자격 증명이 포함되어 있으므로 비공개로 유지하세요.

## 컴퓨팅 비용 중지 {#pause}

각 Paseo 데몬에서 계정당 Linux 샌드박스 하나와 macOS 샌드박스 하나를 유지할 수 있습니다. 세션은 Paseo를 닫더라도 최대 6시간 동안 실행됩니다. 모든 시뮬레이터 미리보기를 닫고 **일시 중지** 를 선택하여 컴퓨팅 비용을 중지하세요. **다시 시작** 을 선택하면 파일은 유지되지만, 아카이브 후 프로세스를 다시 시작해야 할 수 있습니다.

샌드박스, 파일, 에이전트 기록을 영구적으로 제거하려면 **삭제** 를 선택하세요. 플러그인을 제거해도 Tuist에 샌드박스는 남아 있습니다.
