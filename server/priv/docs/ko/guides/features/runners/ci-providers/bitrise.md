---
{
  "title": "Bitrise",
  "titleTemplate": ":title · CI 제공업체 · 러너 · 기능 · 가이드 · Tuist",
  "description": "Tuist Runners에서 Bitrise 빌드를 실행하세요. 워크스페이스를 연결하고, 자체 호스팅 러너 풀을 Tuist 프로필과 연결한 후 워크플로에서 풀을 선택합니다."
}
---
# Bitrise {#bitrise}

> [!WARNING]
> **비공개 저장소만**
>
> Tuist는 모든 Bitrise 빌드를 신뢰합니다. 빌드는 계정의 캐시를 공유하고 쓸 수 있습니다. 공개 저장소의 포크에서 풀 리퀘스트를 빌드하는 워크플로가 있는 풀은 연결하지 마세요.

Tuist는 Bitrise 워크스페이스의 자체 호스팅 러너 풀을 제공합니다. 해당 풀 중 하나를 선택한 빌드는 풀과 연결한 <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link>의 Tuist 머신에서 실행됩니다. 워크플로, 트리거, 로그는 Bitrise에 그대로 유지되며, 머신만 변경됩니다.

1. **워크스페이스 연결하기** Bitrise에서 **Workspace settings → Security → Workspace API tokens** 를 열고 다음 권한으로 토큰을 생성합니다. **Viewer** 워크스페이스 역할 및 **Tester/QA** 권한을 포함해야 합니다. Tuist 대시보드에서 **Settings → Integrations**, 를 열고 **Connect** 를 Bitrise 카드에서 선택하고 토큰을 붙여넣습니다. Tuist는 토큰에서 워크스페이스를 읽어 암호화하여 저장하며, 다시는 토큰을 표시하지 않습니다.
2. **러너 풀 생성하기** Bitrise에서 **Workspace settings → Infrastructure**, 를 열고 **Add Runner pool**, 을 선택하고, 해당 머신의 이름을 따서 명명합니다(예: `tuist-macos`). 풀 토큰을 복사합니다. Bitrise는 토큰을 한 번만 표시합니다.
3. **풀과 Tuist 프로필 연결하기** Tuist의 Bitrise 카드에서 **Runner pools**, 에서 풀을 선택하고, 해당 빌드가 실행될 Tuist 프로필을 지정한 뒤 풀 토큰을 붙여넣습니다. 그리고 **Add pool**. 을 클릭합니다. 모든 활성화된 계정은 `tuist-linux`와 `tuist-macos` 두 개의 프로필로 시작합니다. 사용하려는 프로필마다 하나의 풀을 추가합니다.
4. **워크플로에서 풀 선택하기** Bitrise의 Workflow Editor에서 **Stacks & Machines** 를 열고 **Self-Hosted Runner: tuist-macos**. 를 선택합니다. `bitrise.yml`에서 Tuist가 풀 이름 아래에 표시하는 풀의 스택을 설정합니다.

   ```yaml
   meta:
     bitrise.io:
       stack: agent-pool-a0c641c0-142f-427d-a326-07f0f6c2a1be
   ```

5. **빌드 실행하기** 몇 초 안에 Tuist 머신이 풀에 연결되어 빌드를 가져오고, 완료되면 연결을 해제합니다. 빌드는 **Runners** 섹션에 머신 지표 및 Bitrise로 연결되는 링크와 함께 표시됩니다. 로그는 Bitrise에 그대로 유지됩니다.

## 전용 풀 {#dedicated-pools}

Tuist와 페어링한 풀은 오직 Tuist 전용으로 사용하세요. 자체 머신이 페어링된 풀에 연결되면 해당 풀의 빌드를 두고 Tuist와 경쟁하게 됩니다.

## 러너 제한 {#runner-limit}

각 Tuist 머신은 빌드를 실행하는 동안 Bitrise 러너 1개로 계산되며, 연결이 끊기면 계산에서 제외됩니다. 따라서 Bitrise 플랜의 러너 제한은 Tuist의 동시성 제한과 더불어 Tuist에서 동시에 실행할 수 있는 빌드 수를 제한합니다.

## 연결 해제 {#disconnecting}

Bitrise 카드에서 풀을 제거하면 Tuist가 해당 풀의 빌드를 가져오지 않게 됩니다. 이미 실행 중인 빌드에는 영향을 주지 않습니다.

선택 **연결 해제** Bitrise 카드에서 선택하면 워크스페이스와 모든 풀이 제거됩니다.
