---
{
  "title": "Amp",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Linux 또는 macOS의 Tuist 샌드박스에서 Amp 워크스페이스의 orb를 실행하거나, Tuist Mac 플러그인을 사용해 모든 Amp 스레드에 Xcode 빌드를 위한 Mac을 할당하세요."
}
---
# Amp {#amp}

[Amp](https://ampcode.com) 는 각 스레드의 도구를 [orb](https://ampcode.com/docs/orbs), 스레드의 저장소가 체크아웃된 머신입니다. Tuist는 여러분의 Amp 워크스페이스를 위한 [셀프 호스팅 orb 제공자](https://ampcode.com/docs/orbs/self-hosted): 이를 선택한 모든 스레드는 Linux 또는 macOS에서 자체 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>에서 실행됩니다. 직접 실행하거나 호스팅할 필요가 없습니다.

현재 orb를 유지하면서 Apple 플랫폼 코드만 Mac에서 빌드, 테스트, 실행하려면 [Tuist Mac 플러그인](#remote-mac) 을 대신 사용하세요.

## Amp 연결 {#connect}

Amp 워크스페이스와 Tuist 계정 모두의 관리자여야 합니다.

1. Amp에서 워크스페이스의 **설정 → Orbs**, 을 클릭하고, **Add Orb Provider**, 를 클릭해 이름을 지정합니다(예: `tuist`). 멤버는 이 이름으로 제공자를 선택합니다. `aop_live_…` 토큰을 복사하세요. Amp에서는 이 토큰이 한 번만 표시됩니다.
2. 제공자의 **Edit** 대화상자에서 **Orb types** 를 추가하고 기본값을 선택합니다. Linux 타입은 [Amp 자체 orb](https://ampcode.com/docs/orbs/sizes-and-costs)의 메모리와 일치합니다. 각 타입은 GiB당 vCPU의 4분의 1을 보장받으며, 머신에 유휴 코어가 있을 때 최대 16개의 vCPU로 버스트됩니다(<.localized_link href="/guides/features/sandboxes#guaranteed-cpu">Guaranteed CPU</.localized_link> 참조)):

   | Type | Shape |
   | --- | --- |
   | `linux` | Linux, 8 GiB RAM, 2 vCPU 보장 |
   | `linux-tiny` | Linux, 2 GiB RAM, 0.5 vCPU 보장 |
   | `linux-small` | Linux, 4 GiB RAM, 1 vCPU 보장 |
   | `linux-medium` | `linux`와 동일 |
   | `linux-large` | Linux, 16 GiB RAM, 4 vCPU 보장 |
   | `linux-xxlarge` | Linux, 32 GiB RAM, 8 vCPU 보장 |
   | `linux-3xlarge` | Linux, 44GiB RAM, 11개 보장 vCPU |
   | `macos` | 기본 Xcode가 포함된 macOS, 8 vCPU, 8GiB RAM |
   | `macos-xcode-<version>` | 해당 Xcode가 포함된 macOS [Xcode](#xcode), 8 vCPU, 8GiB RAM |

   Linux 타입의 워크스페이스는 10GB, macOS 타입은 30GB입니다.

3. Tuist에서 **샌드박스** 계정 대시보드에서 **연결** Amp 카드에서 클릭한 후 토큰을 붙여넣으세요.

카드에 **연결됨** 상태가 표시되면 Tuist가 프로바이더를 제공하고 있다는 뜻입니다. 하나의 Tuist 계정은 하나의 프로바이더만 제공할 수 있습니다. Amp에서 해당 프로바이더를 사용할 수 있는 모든 사용자는 연결된 Tuist 계정에서 orb를 실행하며, 비용도 이 계정에 청구됩니다. 중지하려면 **연결 해제** 를 클릭하거나 Amp에서 프로바이더를 끄세요.

## 스레드 시작 {#start-a-thread}

Amp의 새 스레드 작성기에서 **Orb**, 를 클릭하고 **셀프 호스팅**, 에서 Tuist 프로바이더를 선택하고, `linux`보다 적은 리소스가 필요한 저장소에는 `linux-small`을, 더 많은 리소스가 필요한 저장소에는 `linux-large`와 같은 타입을 선택하세요. Amp CLI에서는 다음과 같이 실행합니다.

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos
```

스레드는 생성 후 항상 동일한 orb 타입을 유지합니다. 타입을 지정하지 않으면 프로바이더의 기본값이 적용됩니다. 모든 새 스레드에 동일한 타입을 사용하려면, **기본 Orb** Amp의 **설정 → Orbs**.

### Xcode 선택 {#xcode}

`macos`는 기본 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>를 실행합니다. 다른 버전을 사용하려면 해당 버전을 이름으로 하는 orb 타입을 추가하되, 점(.)은 대시(-)로 대체합니다. 예를 들어 `macos-xcode-26-1-1`은 Xcode 26.1.1을, `macos-xcode-27-0`은 Xcode 27.0을 실행합니다. 저장소에서 고정하는 각 Xcode 버전에 대해 타입을 추가하고, 다른 타입과 마찬가지로 스레드마다 선택하여 사용할 수 있습니다.

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos-xcode-26-1-1
```

Tuist에서 제공하지 않는 Xcode 버전의 타입으로 새 orb를 시작하면 실패합니다. 하지만 Tuist가 해당 Xcode 제공을 중단하기 전에 이미 시작된 orb는 계속 재개되어 실행됩니다.

Amp는 모든 orb에 적용되는 방식과 동일하게 저장소를 클론하고, `.agents/setup` 스크립트를 실행한 후 Git 자격 증명을 설정합니다. 각 orb는 계정의 Tuist <.localized_link href="/guides/features/cache">캐시</.localized_link>를 읽을 수도 있습니다..

## 일시 중지 및 보관 {#retention}

스레드가 유휴 상태가 되면 Amp는 해당 orb를 일시 중지합니다. 다음 메시지가 전송되면 파일이 그대로 유지된 상태로 재개됩니다.

- **Linux:** 실행 중인 프로세스는 일시 중지 후에도 유지됩니다. 오랫동안 일시 중지된 orb는 아카이브 스토리지로 이동하며, 다음 메시지 수신 시 일반적으로 메모리와 실행 중인 프로세스와 함께 복원됩니다. 복원 시 저장된 메모리를 먼저 다운로드하므로 수십 초가 소요될 수 있습니다. Linux orb는 Amp가 스레드의 orb를 삭제할 때까지 파일을 유지합니다.
- **macOS:** 7일 동안 일시 중지되거나 오류 상태인 orb는 삭제됩니다. 스레드의 다음 메시지는 새 orb를 시작하며, Amp는 `.agents/setup`을 다시 실행합니다. 머신에서 첫 번째 macOS orb는 Amp CLI를 설치하므로 시작하는 데 최대 2분 정도 소요될 수 있습니다.

Amp가 일시 중지하지 않은 채로 유휴 상태가 유지되는 orb(예: 일시 중지 명령이 도달하지 않은 경우)는 10분 후 CPU 사용량이 거의 없는 상태로 일시 중지됩니다.

## 모든 Amp 스레드에서 Mac 사이드카 사용하기 {#remote-mac}

Tuist Mac 플러그인은 Amp 스레드가 현재 실행 중인 위치(예: Amp의 Linux orb 중 하나)에서 계속 실행되는 동안, Xcode, iOS 시뮬레이터 및 Homebrew가 포함된 macOS 샌드박스를 제공합니다. Amp에게 작업을 요청하면 필요할 때 Mac을 시작합니다.

> 설정 화면에 다크 모드 토글을 추가하고, iOS 시뮬레이터에서 앱을 실행한 다음 스크린샷을 보여주세요.

Amp는 실행되는 위치에서 코드를 계속 편집합니다. Mac에서 각 명령을 실행하기 전에 플러그인이 `tuist sandbox sync`를 실행하여 Git이 무시하지 않는 파일(커밋 여부 무관)을 복사하고, 이후에는 변경된 파일만 복사합니다. Mac에서 생성된 빌드 결과물 및 기타 무시된 파일은 해당 위치에 유지되므로 빌드는 증분 상태로 유지됩니다. 플러그인은 이러한 도구와 Amp에 사용 시기와 방법을 지시하는 `remote-mac` 스킬을 추가합니다.

| 도구 | 기능 |
| --- | --- |
| `tuist_mac_start` | 스레드의 Mac을 생성하거나 재사용하고 동기화합니다. |
| `tuist_mac_shell` | 동기화한 후 Mac에서 명령을 실행합니다. |
| `tuist_mac_screenshot` | 스레드에서 시뮬레이터나 화면을 표시합니다. |
| `tuist_mac_download` | 빌드된 `.app`과 같은 파일을 다시 복사합니다. |
| `tuist_mac_stop` | 스레드의 Mac을 삭제합니다. |

Mac에는 Tuist CLI가 있으며, mise를 통해 특정 버전을 고정하면 프로젝트 자체 버전을 실행합니다. `tuist_mac_shell`은 mise의 shim을 `PATH`의 맨 앞에 배치합니다. Mac의 각 명령은 Tuist 4.218.0 이상에서 자체적으로 <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">계정의 캐시에 로그인</.localized_link>됩니다. 4.215.0에서 4.217.x 버전에서는 Amp가 먼저 `tuist auth login`을 실행합니다.

스레드 하나당 Mac 하나를 사용합니다. Amp는 `tuist_mac_start`에 리포지토리가 `.xcode-version` 등에서 지정한 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> 버전을 전달하며, 직접 요청할 수도 있습니다("Xcode 26.1.1 사용"). 지정하지 않으면 Mac은 리포지토리가 <.localized_link href="/guides/features/sandboxes#repository-toolchain">`tuist.toml`에 지정한</.localized_link> Xcode와 macOS를 실행하고, 없으면 기본값을 사용합니다. Mac은 Xcode를 유지하므로, 전환하려면 기존 Mac을 중지하고 새 Mac을 시작해야 합니다. 유휴 상태가 되면 Tuist가 일시 중지하고, 다음 명령이 실행될 때 다시 시작합니다. 작업이 완료되면 Amp가 이를 삭제하며, 방치된 Mac은 30일 동안 일시 중지된 후 삭제됩니다. Mac은 다른 모든 샌드박스처럼 Tuist 계정 사용량에 포함됩니다.

### 설정하기 {#remote-mac-setup}

1. **플러그인을 설치합니다.** 단일 파일이며, [`tuist-mac.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-mac.ts). Amp 워크스페이스의 모든 사용자가 사용할 수 있도록 하려면 워크스페이스 관리자가 스레드에서 Amp에 다음을 요청합니다.

   > 워크스페이스 플러그인에 https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-mac.ts 를 추가합니다.

   Amp는 이를 워크스페이스의 [플러그인 저장소에 커밋하고](https://ampcode.com/docs/customize/global-plugins-and-skills) 푸시하기 전에 확인을 요청합니다. 본인만 사용하려면 대신 "my personal plugins"를 요청하거나, 해당 저장소에서만 사용하려면 파일을 `.amp/plugins/tuist-mac.ts`로 저장하세요. 플러그인은 복사본입니다. 업데이트하려면 Amp에 동일한 URL의 최신 버전으로 교체해 달라고 요청하세요.
2. **Tuist CLI 설치** Amp가 실행되는 위치. Orb의 경우 저장소의 [`.agents/setup`](https://ampcode.com/docs/orbs/customizing) 스크립트에 추가합니다. 예: `mise use -g tuist@latest` 또는 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. **CLI가 계정의 샌드박스를 사용하도록 설정합니다.** Orb의 경우 <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link>에 설명된 대로 Amp 워크스페이스를 Tuist 계정에 연결합니다. 그러면 Orb가 자동으로 로그인하여 샌드박스에 접근합니다. Linux 머신의 Amp CLI와 같은 다른 환경에서는 계정 멤버로 `tuist auth login`을 실행하거나, `TUIST_MAC_TOKEN`을 `account:sandboxes:write` 범위 및 Mac에서 캐시를 사용하기 위한 `ci`가 포함된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>으로 설정합니다. 플러그인은 `TUIST_TOKEN` 대신 `TUIST_MAC_TOKEN`을 CLI에 전달하므로, Orb에 해당 범위가 없는 `TUIST_TOKEN`이 이미 있는 경우에도 함께 설정해야 합니다.
4. **사용할 계정 지정**, 저장소에 `project = "<account>/<project>"`가 포함된 `tuist.toml`이 없는 경우. Linux에서는 CLI가 `Tuist.swift`에서 계정을 읽을 수 없습니다. Amp 프로젝트의 환경 변수에서 `TUIST_MAC_ACCOUNT`를 계정 핸들로 설정하세요. 설정하지 않으면 Amp는 `Tuist.swift`의 `fullHandle`에서 계정을 가져와 `tuist_mac_start`에 전달합니다..

CLI는 `tuist.dev`를 통해서만 Mac에 접근할 수 있으므로 네트워크 접근이 제한된 환경에서는 해당 도메인만 허용해야 합니다. `PATH`에 없는 CLI를 사용하려면 `TUIST_MAC_CLI`를 해당 경로로 설정하세요.

Claude Code나 Cursor처럼 Amp 플러그인을 지원하지 않는 에이전트도 Tuist MCP 서버와 CLI를 사용해 동일한 작업을 수행할 수 있습니다. 자세한 내용은 <.localized_link href="/guides/features/sandboxes#coding-agents">코딩 에이전트를 위한 Mac 사이드카</.localized_link>를 참조하세요..

### Amp의 macOS Satellites 대신 Tuist Mac 사용 {#remote-mac-satellites}

Amp에는 자체 클라우드 Mac인 [macOS Satellites](https://ampcode.com/docs/orbs/mac), 대기 목록에 가입한 워크스페이스를 대상으로 베타 테스트 중입니다. 스레드에서 둘 다 시작할 수 있는 경우 Amp의 기본 지침은 macOS 작업을 자체 Satellites로 전송하므로 플러그인이 선택되는 경우는 드뭅니다. 스레드에서 Tuist Mac을 사용하려면 다음 중 하나를 수행하세요.

- **본인에 대해 macOS Satellites를 끕니다.** 각 멤버는 다음에서 끕니다. **Mac Satellites** Amp의 [Settings → Experimental Features](https://ampcode.com/settings/experimental-features).
- **워크스페이스에 대해 끕니다.** 워크스페이스의 Orb가 [Tuist에서 실행될 때](#connect), 워크스페이스 관리자가 다음을 설정할 수 있습니다. **Orb 실행 위치** 로 **자체 호스팅 전용** Amp 워크스페이스 설정의 **Orb**. 이렇게 설정하면 에이전트가 Amp 호스팅 새틀라이트를 시작할 수 없고, 멤버도 Amp 기본 제공 Orb를 사용할 수 없습니다. 따라서 모든 스레드가 자체 Orb 프로바이더에서 실행되는 경우에만 이 옵션을 사용하세요.
- **Tuist Mac을 요청하세요.** 프롬프트나 Amp 워크스페이스 설정의 에이전트 가이드에 "macOS 작업에는 macOS 새틀라이트가 아닌 `tuist_mac_*` 도구를 사용하세요."를 추가하여 모든 스레드가 이를 따르도록 하세요.
