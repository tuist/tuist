---
{"title": "Pi", "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist", "description": "Linux 또는 Xcode가 설치된 macOS의 Tuist 샌드박스에서 Pi 및 Pi Durable 코딩 도구를 실행합니다."}
---
# Pi {#pi}

Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>를 작업 공간으로 사용합니다 [Pi](https://github.com/earendil-works/pi) 또는 [Pi Durable](https://github.com/earendil-works/pi/tree/main/packages/durable). Pi는 대화 및 모델 자격 증명을 로컬 머신이나 워커에 저장합니다. 코딩 도구는 샌드박스에서 파일을 읽고 편집하며 명령을 실행합니다. macOS 샌드박스에는 Xcode가 포함되어 있어, Pi는 Linux 호스트에서 Apple 플랫폼 코드를 빌드하고 테스트할 수 있습니다.

## 어댑터 설정 {#setup}

어댑터에는 Node.js 22.19 이상이 필요합니다. Tuist CLI와 동일한 방식으로 인증합니다:

- **Pi에서 로그인합니다.** 세션에서 `/tuist-login`을 실행하거나 `--tuist-login` 옵션으로 Pi를 시작하세요. Pi가 브라우저에서 승인할 짧은 코드를 표시합니다. 세션은 Tuist CLI의 세션과 공유되므로, Pi, `tuist auth login`, `mix tuist.login` 중 하나로 로그인하면 모두 로그인되며 충돌 없이 토큰이 갱신됩니다. 샌드박스를 처음 사용할 때 Pi는 사용할 계정을 묻고 해당 대화 세션 동안 선택을 기억합니다.
- **계정 토큰을 사용합니다.** CI나 Pi Durable worker에서는 `account:sandboxes:write` 스코프로 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고 `TUIST_TOKEN`을 해당 토큰으로, `TUIST_ACCOUNT_HANDLE`을 해당 계정으로 설정하세요. `TUIST_TOKEN`은 저장된 세션보다 우선 적용됩니다.

어댑터는 호스트의 환경 변수나 자격 증명을 Pi의 원격 셸로 전달하지 않습니다.

## Mac 샌드박스에서 Pi 실행 {#cli}

Pi 1.9가 설치되어 있고 npm에서 `@tuist/pi-sandbox` 0.1.0 이상을 사용할 수 있는 경우, Pi 패키지를 한 번 설치한 후 샌드박스 세션을 시작합니다.

```bash
pi install npm:@tuist/pi-sandbox
pi --tuist-login --tuist-sandbox macos
```

로그인 후에는 `--tuist-login`을 생략하세요. Pi에게 `xcodebuild -version` 실행을 요청합니다. `bash`, `read`, `write`, `edit` 도구와 `!`, `!!` 셸 명령어는 샌드박스를 사용합니다. Linux의 경우 `--tuist-sandbox linux`를 사용하거나, 일반 `pi`를 실행한 후 `/tuist-sandbox`로 런타임에 샌드박스를 선택하세요. 모델이 샌드박스에서 시뮬레이터 스크린샷과 같은 PNG, JPEG, GIF 또는 WebP 파일을 읽을 때, Pi는 이를 이미지로 모델에 전달하고 이미지를 지원하는 터미널에 인라인으로 표시합니다.

다른 확장 프로그램 및 MCP 도구는 여전히 호스트에서 실행할 수 있습니다. 이 확장 프로그램만 로드하고 MCP를 비활성화하려면 다음을 실행합니다.

```bash
pi --no-extensions --no-mcp -e npm:@tuist/pi-sandbox \
  --tuist-sandbox macos
```

## 샌드박스 전환 또는 재개 {#switch}

`/tuist-sandbox`를 실행하여 새 Mac 또는 Linux 샌드박스를 생성하거나, 저장된 샌드박스에 다시 연결하거나, 계정이나 ID로 최근 샌드박스에 연결합니다. Pi는 대화와 함께 샌드박스 ID 및 작업 디렉터리를 저장합니다. 대화를 다시 열면 Pi는 첫 번째 도구 호출 시 다시 연결됩니다. 샌드박스를 더 이상 사용할 수 없는 경우 `/tuist-sandbox`를 사용하여 다른 샌드박스를 선택합니다.

확장 프로그램은 전환하거나 종료할 때 생성한 샌드박스를 일시 중지하여 파일을 보존합니다. 연결한 샌드박스에서만 연결을 해제합니다. Pi를 시작하기 전에 `TUIST_SANDBOX_ID`와 `TUIST_SANDBOX_CWD`를 설정할 수도 있습니다. 로컬 체크아웃은 마운트되지 않으므로, 저장소가 이미 체크아웃된 샌드박스를 사용하거나 Pi가 해당 위치에 저장소를 복제하도록 합니다.

## 샌드박스에서 Pi Durable 도구 실행 {#durable}

0.1.0이 출시되면 Pi Durable 앱에서 `npm install @tuist/pi-sandbox`를 실행합니다. 소스에서 시도하려면 어댑터 디렉터리에서 `npm pack`을 실행하고 대신 tarball을 설치합니다. 모델 카탈로그 및 Durable 스토리지와 함께 샌드박스의 `env`를 `Harness.open`에 전달합니다.

```ts
import { BACKGROUND_CONTEXT } from "@earendil-works/chord/context"
import { createRegistry, Harness } from "@earendil-works/pi-durable"
import { CodingTools } from "@earendil-works/pi-durable/tools"
import { createTuistPiSandbox } from "@tuist/pi-sandbox"

const sandbox = await createTuistPiSandbox({ platform: "darwin" })
const registry = createRegistry()
registry.install(CodingTools)

const harness = await Harness.open(storage, {
  models,
  registry,
  env: () => sandbox.env,
}, BACKGROUND_CONTEXT)
```

예시에서는 하네스의 모든 대화에서 샌드박스를 공유합니다. 각 대화에 자체 샌드박스를 할당하려면 해당 대화와 함께 샌드박스 ID 및 작업 디렉터리를 저장하고 `env`가 이를 조회하도록 합니다. 워커 재시작 후 동일한 파일에 다시 연결하려면 `resumeTuistPiSandbox({ sandboxId, cwd })`를 사용합니다. 이전 연결에서 실행 중이던 명령은 재개되지 않습니다.

워커가 종료될 때는 하네스를 먼저 닫습니다. 연결을 해제하려면 `sandbox.close()`를, VM을 일시 중지하고 디스크를 유지하려면 `sandbox.stop()`을, 대화가 더 이상 필요하지 않을 때 삭제하려면 `sandbox.destroy()`를 호출합니다.
