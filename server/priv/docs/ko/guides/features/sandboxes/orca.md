---
{
  "title": "Orca",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "Tuist macOS 샌드박스에서 Orca 워크스페이스를 실행하고, Xcode와 iOS 시뮬레이터를 Orca로 스트리밍합니다."
}
---
# Orca {#orca}

다음에서 [Orca](https://orca.dev) 워크스페이스를 Tuist macOS <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>에서 실행합니다. Orca는 SSH를 통해 샌드박스에 연결되어 터미널, 파일 트리, 에이전트를 그곳에서 실행하므로, 에이전트는 어떤 컴퓨터에서든 Xcode로 빌드하고 iOS 시뮬레이터를 사용할 수 있습니다. Orca의 시뮬레이터 창은 샌드박스의 시뮬레이터를 데스크톱에 표시하며, 여러분과 에이전트가 이를 제어할 수 있습니다.

각 워크스페이스에는 자체 샌드박스가 할당됩니다. 워크스페이스를 일시 중지하면 Orca는 샌드박스를 일시 중지하고 파일을 유지합니다. 워크스페이스를 다시 시작하면 샌드박스도 다시 시작되며, 워크스페이스를 삭제하면 샌드박스도 삭제됩니다.

## 요구 사항 {#requirements}

- Orca 1.4.305 이상,  **Cloud VM**  설정이 Settings → Experimental에서 활성화되어 있어야 합니다.
- Orca를 실행하는 컴퓨터에 Node.js 22.19 이상 설치
- HTTPS 또는 GitHub 원격 저장소가 있는 Git 호스트에 푸시된 저장소. 샌드박스는 이를 복제하고 워크스페이스가 시작되는 커밋을 체크아웃합니다. 로컬 체크아웃과 커밋되지 않은 변경 사항은 복사되지 않습니다.
- 샌드박스가 포함된 Tuist 계정. `tuist auth login`으로 로그인하거나, `TUIST_TOKEN`을 `account:sandboxes:write` 범위의 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>으로 설정합니다.

## 레시피 추가 {#setup}

저장소 루트의 `orca.yaml`에 다음을 추가하고 커밋하여, 저장소에서 작업하는 모든 사람이 이 옵션을 사용할 수 있도록 합니다:

```yaml
environmentRecipes:
  - id: tuist-macos
    name: Tuist macOS sandbox
    create: npx --yes @tuist/orca-sandbox create
    suspend: npx --yes @tuist/orca-sandbox suspend
    resume: npx --yes @tuist/orca-sandbox resume
    destroy: npx --yes @tuist/orca-sandbox destroy
```

둘 이상의 Tuist 계정에 속해 있는 경우, `create` 명령어에 `--account <handle>`을 추가하거나 `TUIST_ACCOUNT_HANDLE`을 설정합니다. Xcode 버전이나 macOS 릴리스를 선택하려면 `create`에 `--xcode <version>` 또는 `--os <macos-NN>`을 추가합니다. Orca의 `orca vm recipe doctor`는 이 명령어들이 저장소 스크립트가 아니라고 경고할 수 있습니다. 이 경고는 무시해도 됩니다.

## 워크스페이스 생성 {#workspace}

워크스페이스를 생성하고  **Tuist macOS 샌드박스** 를  **실행 환경에서 선택**. 처음 실행할 때 Orca는 저장소의 레시피를 신뢰할지 묻습니다. 샌드박스 생성, 저장소 복제, 연결에는 약 1분 정도 소요됩니다.

레시피는 다음 작업을 수행합니다:

- macOS 샌드박스를 생성하고 그 안에 `~/work/<name>` 경로로 저장소를 복제합니다.
- 컴퓨터의 `~/.local/state/tuist-orca-sandbox`에 보관된 SSH 키를 인증합니다. Orca는 Tuist 자격 증명을 사용하여 Tuist API를 통해 연결되므로, 샌드박스에 공개 주소가 필요하지 않습니다.
- GitHub 저장소의 경우, 해당 클론에만 전달되는 GitHub 토큰을 사용해 클론합니다. `GH_TOKEN`,, `GITHUB_TOKEN` 또는 GitHub CLI의 토큰 순서로 사용하며 다른 호스트로는 절대 전송하지 않습니다. 계정에서 다음 설정을 켰을 때만 **생성자 전용 액세스** (조직 설정 → Sandboxes)를 켰을 때만 에이전트가 푸시할 수 있도록 github.com용 토큰을 샌드박스의 Git 자격 증명 저장소에 저장합니다. 그렇지 않으면 캐시 접근 권한이 샌드박스까지 미치는 모든 멤버가 샌드박스에서 명령을 실행하거나 스냅샷을 생성해 토큰을 읽을 수 있습니다. 이 설정을 사용하지 않는다면, 에이전트가 푸시하기 전에 샌드박스 내부에서 직접 GitHub에 로그인해야 하며, 가능하면 해당 저장소로 범위가 제한된 토큰을 사용하세요.
- 다음 설치: [serve-sim](https://www.npmjs.com/package/serve-sim) 을 Orca 시뮬레이터 창용으로 설치합니다.

## 샌드박스에서 에이전트 실행 {#agents}

에이전트는 컴퓨터가 아닌 샌드박스에서 실행되므로, 각 에이전트를 그곳에 설치하고 로그인해야 합니다. 워크스페이스에서 새 탭을 열고  **설치** Claude나 Codex와 함께 실행한 후 에이전트 터미널에서 로그인하세요. 샌드박스는 워크스페이스를 삭제할 때까지 에이전트의 자격 증명과 저장된 GitHub 토큰을 유지합니다.

## iOS 시뮬레이터 사용 {#simulator}

새 탭을 열고 휴대전화 아이콘을 선택하여 Orca의 시뮬레이터 창을 엽니다. 기기를 선택하면 Orca가 샌드박스에서 기기를 부팅하고 데스크톱으로 스트리밍합니다. 에이전트는 `orca emulator tap` 및 `orca emulator ax`와 같은 `orca emulator` 명령어로 동일한 시뮬레이터를 제어하므로, 에이전트의 작업을 직접 확인할 수 있습니다.

## 제한 사항 {#limits}

- macOS 샌드박스만 지원됩니다. Linux 샌드박스는 Orca에 필요한 SSH 연결을 허용하지 않습니다.
- Tuist는 각 SSH 연결을 1시간 후에 종료하며, 이후 Orca는 워크스페이스에 다시 연결해야 합니다.
- 샌드박스의 수명은 24시간이며, 워크스페이스가 연결된 동안 갱신됩니다. 수명이 다하면 Tuist는 샌드박스를 일시 중지하고 아카이브하여 파일을 유지합니다.
