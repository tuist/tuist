---
{
  "title": "T3 Code",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Tuist Linux 및 macOS 샌드박스에서 T3 Code를 실행하며, T3 Code에서는 Tuist Linux 및 Tuist macOS로 표시됩니다."
}
---
# T3 Code {#t3-code}

실행 [T3 Code](https://t3.codes) Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>에서 실행되어, 에이전트와 스레드가 여러분의 컴퓨터가 아닌 직접 관리하는 머신에서 동작합니다. T3 Code에서는 **Tuist Linux** 및 **Tuist macOS**, 여러분의 컴퓨터와 함께 사용하며, 스레드를 시작할 때 하나를 선택합니다. Linux 샌드박스는 <.localized_link href="/guides/features/sandboxes#persistent">지속적</.localized_link>입니다. 연결된 T3 Code 창이 없으면 절전 모드로 전환되고, T3 Code를 다시 열면 깨어납니다. Mac은 Xcode가 필요한 작업에 사용됩니다.

## 요구 사항 {#requirements}

- 컴퓨터에 Node.js 22.19 이상.
- T3 Code 데스크톱 앱 또는 모든 브라우저.
- 샌드박스가 포함된 Tuist 계정. `tuist auth login`으로 로그인하거나, `TUIST_TOKEN`을 `account:sandboxes:write` 범위의 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>으로 설정하세요.

## 데스크톱 앱에 샌드박스 추가 {#ssh}

데스크톱 앱은 SSH를 통해 다른 머신에 연결되며, Tuist 샌드박스는 이러한 머신 역할을 합니다. 다음을 한 번 실행하세요.

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

`t3-code-<your handle>`이라는 이름의 영구 Linux 샌드박스 및 `t3-code-<your handle>-macos`라는 이름의 Mac을 생성하고, `~/.ssh/config`에 `tuist-linux` 및 `tuist-macos` 호스트를 추가한 후 각 호스트에 연결하여 작동 여부를 확인합니다. 처음 실행할 때 `ssh`는 호스트 키 수락을 요청하며, SSH 키가 아직 Tuist 프로필에 없는 경우 추가할 수 있는 링크를 표시합니다. <.localized_link href="/guides/features/sandboxes#ssh">Connect with SSH</.localized_link>에서 비교할 핑거프린트를 확인할 수 있습니다.

그런 다음 T3 Code에서 **설정 > 환경**, 선택한 다음 **환경 추가 > SSH** 을 선택하고 `tuist-linux` 또는 `tuist-macos`를 선택합니다. T3 Code는 샌드박스 내에 서버를 설치하고 시작하며 SSH 연결을 통해 이를 사용하므로, 공개되는 정보가 없으며 페어링 링크도 없습니다.

- **샌드박스는 T3 Code가 연결되어 있는 동안 깨어 있으며**, 비용이 청구됩니다. 연결을 해제한 후 유휴 상태가 되면 일시 중지됩니다.
- **T3 Code는 연결 시 샌드박스를 깨우며**, Linux와 macOS 모두에서 작동합니다. 오랫동안 절전 상태였던 Mac은 복원하는 데 몇 분 정도 걸릴 수 있습니다.
- **T3 Code를 종료하면 샌드박스 내의 서버가 중지되고**, 거기서 실행 중인 에이전트도 함께 중지됩니다. 스레드와 파일은 유지됩니다. 종료 후에도 에이전트가 계속 작동하게 하려면 아래 방법처럼 링크를 사용하여 T3 Code를 여세요.

`--platform`, `--name`, `--retention-days` 및 `--account`는 `open`에서와 동일하게 작동합니다. 다른 이름을 가진 샌드박스는 `tuist-linux-my-app`과 같은 호스트를 할당받습니다..

## 링크로 T3 Code 열기 {#open}

브라우저, 모바일 기기, 또는 T3 Code 종료 후에도 계속 작동하는 에이전트의 경우 샌드박스에서 서버를 실행하고 페어링하세요.

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

처음 실행하면 `t3-code-<your handle>`이라는 이름의 영구 Linux 샌드박스 및 `t3-code-<your handle>-macos`라는 이름의 Mac이 생성되고, 두 환경 모두에 T3 Code가 설치된 후 서버가 시작됩니다. 이 과정은 약 30초 정도 소요됩니다. 그 다음 각 환경과 페어링된 T3 Code 앱이 열립니다. 대신 브라우저와 페어링할 수 있는 링크도 출력됩니다. 각 페어링 링크는 한 번만 사용할 수 있습니다. 기본값인 `--platform linux` 또는 `--platform macos`를 지정하면 하나만 열립니다.

다른 기기에서 다시 실행하거나 페어링을 제거한 후 다시 실행하여 재페어링할 수 있습니다. 동일한 샌드박스와 서버를 재사용하며 1~2초 정도 소요됩니다.

둘 이상의 Tuist 계정에 속해 있는 경우 `--account <handle>`을 추가하거나 `TUIST_ACCOUNT_HANDLE`을 설정하세요. 기타 옵션:

- `--name <name>`을 사용하면 프로젝트당 하나와 같이 다른 샌드박스를 사용할 수 있습니다. `--platform all`을 사용하면 Mac에는 `-macos`가 추가된 이름이 부여됩니다. 0.4.1 이하 버전에서는 샌드박스 이름이 `t3-code` 및 `t3-code-macos`였습니다. 계속 사용하려면 해당 이름을 전달하거나, 생성한 샌드박스를 삭제하세요.
- `--retention-days <days>`는 Linux 샌드박스가 지정된 일수 동안 깨지 않고 절전 상태를 유지하면 삭제합니다.
- `--restart`는 실행 중인 T3 Code 서버를 재시작합니다. 예를 들어 에이전트에 새로운 자격 증명을 제공할 때 사용합니다. 페어링된 클라이언트는 페어링 상태가 유지됩니다.
- `--no-open`은 링크만 출력하고, `--json`은 링크를 JSON 형식으로 출력합니다.

## 에이전트 로그인 {#agents}

새 샌드박스에는 로그인된 에이전트가 없으므로 T3 Code에서 설정을 요청합니다. T3 Code 설정에서 Claude, Codex 또는 다른 에이전트 옆의 **설정** 을 선택한 후 로그인합니다. 이 과정은 여러분의 컴퓨터에서와 마찬가지로 샌드박스에서도 동일하게 작동합니다.

`open` 명령으로 Claude에 대해 이 과정을 건너뛰려면 `open`을 실행하기 전에 `ANTHROPIC_API_KEY` 또는 Claude 구독을 위해 `claude setup-token`이 출력하는 `CLAUDE_CODE_OAUTH_TOKEN`을 설정하세요. Tuist는 이를 시작하는 T3 Code 서버에 전달하며 저장하지는 않지만, [조직의 다른 멤버가 샌드박스에서 이를 읽을 수 있습니다](#security) 기본적으로 적용됩니다. 이미 실행 중인 서버에 전달하려면 `--restart`를 추가하세요. T3 Code는 `OPENAI_API_KEY`를 무시하는 자체 Codex 사본을 실행하므로, T3 Code에서 Codex에 로그인하세요.

## 링크를 사용한 절전 및 깨우기 {#sleep}

Linux:

- **T3 Code를 닫으면 샌드박스가 절전됩니다.** T3 Code 창이 연결되어 있는 동안 샌드박스는 깨어 있는 상태이며 비용이 청구됩니다. 모든 창이 닫히면 일시 중지되고, 몇 시간 후 메모리와 파일이 스토리지로 이동합니다.
- **T3 Code를 열면 깨어납니다.** 일시 중지된 샌드박스는 1초 이내에 응답하며, 스토리지에 있는 샌드박스는 약 15초 후에 응답합니다. T3 Code 서버는 두 상태 모두에서 계속 실행되며, 스레드와 에이전트는 이전 상태로 유지됩니다.
- **한 번에 최대 24시간까지 실행됩니다.** 일시 중지 없이 24시간이 지나면 T3 Code가 열려 있어도 샌드박스가 일시 중지되며, 다음 요청 시 깨어납니다.

macOS:

- **Mac은 6시간 동안 T3 Code를 실행하고,** `open`이 서버를 시작한 시점부터이며, T3 Code가 열려 있는지 여부와 관계없이 해당 시간 동안 비용이 청구됩니다.
- **이후 파일과 함께 절전 모드로 전환됩니다.** 리포지토리와 T3 Code의 스레드는 30일 동안 유지됩니다. Mac은 CI와 호스트를 공유하므로 실행 중인 프로세스는 유지되지 않습니다.
- **다시 시작하려면 `open --platform macos`를 실행합니다.** 이 과정은 약 1~2분 정도 소요되며 T3 Code 서버를 다시 시작합니다. T3 Code는 페어링 상태가 유지되므로 새 링크 없이 앱이 다시 연결됩니다. 그전까지는 T3 Code에서 Tuist macOS가 오프라인으로 표시됩니다. T3 Code를 연다고 해서 Mac이 깨어나지는 않습니다.

## 보안 {#security}

**기본적으로 샌드박스를 사용할 수 있는 조직의 모든 멤버는 여러분의 샌드박스에서 명령을 실행할 수 있으며**, 따라서 `open`이 서버에 전달하는 Claude 자격 증명, T3 Code에서 로그인한 자격 증명, 여러분의 저장소 및 스레드 등 샌드박스 내부의 모든 내용을 읽을 수 있습니다. 또한 해당 환경에서 실행되는 내용을 변경할 수도 있습니다. 샌드박스에 개인 자격 증명을 저장하기 전에, 조직 관리자에게 <.localized_link href="/guides/features/sandboxes#creator-only">Limit sandbox access to their creator</.localized_link> 설정을 활성화해 달라고 요청하거나 개인 계정을 사용하세요. 해당 설정이 없는 조직에서 이미 샌드박스를 사용했다면, 자격 증명이 공유된 것으로 간주하고 교체해야 합니다.

`open` 및 `ssh`는 여러분이 생성한 샌드박스만 사용하며, 다른 사람이 생성한 동일한 이름의 샌드박스는 거부합니다. 계정 토큰으로 생성된 샌드박스는 해당 토큰을 보유한 모든 사용자가 생성한 것으로 간주되므로, 토큰을 공유하지 말고 `tuist auth login`으로 로그인하세요. `open`은 서버를 시작하기 전에 릴리스의 체크섬을 확인하여 T3 Code의 최신 사본을 설치합니다.

다음 경로를 통해 [SSH](#ssh), 샌드박스에 연결할 수 있는 멤버만 연결되며 T3 Code에는 URL이 없습니다.

`open`을 사용하면 각 샌드박스의 T3 Code URL이 공개됩니다. T3 Code 앱이 Tuist에 로그인할 수 없기 때문이며, T3 Code 앱이 자체 창에서 연결되므로 다른 출처의 요청도 수락합니다. Linux URL을 아는 사람은 누구나 비용이 청구되는 샌드박스를 깨울 수 있지만, T3 Code는 일회용 링크로 페어링된 클라이언트만 허용합니다. 페어링 링크를 비공개로 유지하고, T3 Code 설정에서 더 이상 사용하지 않는 페어링을 제거하세요. T3 Code는 페어링된 모든 클라이언트의 주소를 `127.0.0.1`로 표시하는데, 이는 Tuist가 샌드박스 내부에서 연결되기 때문입니다.

## 샌드박스 삭제 {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

이 명령은 샌드박스, T3 Code의 스레드, 샌드박스에 복제한 모든 항목, 그리고 `~/.ssh/config`의 해당 호스트를 삭제합니다.. `--platform` 및 `--name`은 `open`에서와 동일하게 대상을 선택합니다..
