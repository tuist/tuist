---
{
  "title": "e2e",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Tuist Mac 샌드박스의 원격 iOS 시뮬레이터에서 Linux 또는 macOS를 사용해 e2e 테스트 및 에이전트 기반 iOS 검사를 실행합니다."
}
---
# e2e {#e2e}

실행 [e2e](https://e2e.com/docs) Linux 또는 macOS 워크스테이션이나 CI 러너에서 Tuist <.localized_link href="/guides/features/sandboxes">Mac 샌드박스</.localized_link> 내 시뮬레이터로 iOS 앱을 실행하며 e2e를 실행합니다. 자동화 테스트와 e2e의 MCP 서버를 통해 앱을 검사하거나 탭, 캡처해야 하는 에이전트에 동일한 타겟을 사용합니다.

## 설치 및 인증 {#install}

22.x 계열의 Node.js 22.22.3 이상 또는 Node.js 24.8 이상, 그리고 `PATH`에 `tuist sandbox port-forward`가 포함된 Tuist CLI가 필요합니다..

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

CI에서는 대화형으로 로그인하는 대신 `account:sandboxes:write` 스코프가 포함된 저장된 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>에서 `TUIST_TOKEN`을 설정합니다.

## iOS에서 테스트 실행 {#test}

시뮬레이터의 설정 앱을 여는 iOS 타겟을 사용하여 `e2e.config.ts`를 생성합니다.

```ts
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: "ios",
    engine: mobile({ platform: "ios", device: tuistSimulators() }),
    app: { bundleId: "com.apple.Preferences" },
  }],
}
```

이 스모크 테스트를 `tests/settings.e2e.ts`로 저장합니다.:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("opens iOS Settings", async ({ app, device }) => {
  await app.open()
  expect((await device.foregroundApp()).bundleId).toBe("com.apple.Preferences")
  await app.screenshot()
})
```

```bash
npx e2e run --target ios
```

자체 앱을 테스트하려면 `app`을 `{ appPath: "./artifacts/MyApp.app" }`로 교체합니다. 먼저 Apple silicon iOS 시뮬레이터용으로 앱을 빌드합니다. 어댑터는 `.app` 번들을 설치하며, 앱을 컴파일하거나 실제 기기용으로 빌드된 `.ipa`를 설치하지 않습니다.

## 에이전트에 시뮬레이터 액세스 권한 부여 {#mcp}

에이전트에 stdio MCP 서버로 `npx e2e mcp --target ios`를 등록하고, 작업 디렉터리를 `e2e.config.ts`가 포함된 폴더로 설정합니다. 에이전트에게 `ios` 세션을 열고, 앱을 관찰하고, 보이는 컨트롤을 탭하고, 스크린샷을 찍도록 요청합니다. 완료되면 세션을 닫습니다.

## 시뮬레이터 및 샌드박스 수명 주기 {#lifecycle}

어댑터의 기본값은 Xcode 26.6, iOS 26.5, iPhone 17 Pro입니다. 이를 변경하려면 `xcode`,, `runtime`, `device`를 호환되는 Xcode 버전, CoreSimulator 런타임 및 디바이스 타입 식별자와 함께 `tuistSimulators()`에 전달합니다.

각 워커 또는 MCP 세션은 과금 대상 Mac 샌드박스를 할당하고 인증된 터널을 통해 연결됩니다. 어댑터는 종료 시 샌드박스를 삭제합니다. 클라이언트가 정리 전에 종료되면 샌드박스의 런타임 제한은 30분입니다. 어댑터는 iOS 시뮬레이터만 지원합니다.
