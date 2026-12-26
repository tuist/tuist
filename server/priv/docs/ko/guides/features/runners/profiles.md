---
{
  "title": "프로필",
  "titleTemplate": ":title · 러너 · 기능 · 가이드 · Tuist",
  "description": "러너 프로필은 runs-on에서 참조하여 Tuist 러너의 플랫폼, 크기, Ubuntu 릴리스 또는 Xcode 버전을 선택하는 이름이 지정된 머신 사양입니다."
}
---
# 프로필 {#profiles}

한 **프로필** 은 계정 범위 내에서 이름이 지정된 머신 셰이프입니다. 워크플로의 `runs-on`에서 참조하며, Tuist는 일치하는 Runner로 작업을 라우팅합니다. 프로필은 인프라 선택 사항(플랫폼, 크기, Ubuntu 릴리스 또는 Xcode 버전)을 모든 워크플로 파일에 분산시키지 않고 한 곳에 유지하며, CI가 참조할 수 있는 안정적인 레이블을 제공합니다.

```yaml
jobs:
  build:
    runs-on: tuist-macos
```

레이블은 `tuist-` 접두사가 붙은 프로필의 이름입니다. `macos`라는 이름의 프로필은 `runs-on: tuist-macos`이고, `linux-large`라는 이름의 프로필은 `runs-on: tuist-linux-large`입니다. 대소문자를 구분하지 않습니다.

## 기본 프로필 {#default-profiles}

Runners가 활성화된 모든 계정은 두 개의 프로필로 시작하므로 아무것도 구성하지 않고도 플릿을 사용할 수 있습니다:

{{runner_default_profiles_table}}

둘 다 해당 플랫폼의 기본 <.localized_link href="/guides/features/runners/profiles#machine-shapes">셰이프</.localized_link>를 가리킵니다. 이 프로필은 **보호되어**,  삭제할 수 없으며 워크플로가 의존하는 레이블이 항상 해석됩니다. 여전히 셰이프나 Xcode 버전을 변경할 수 있으며, 다른 크기나 Xcode 버전에 대한 추가 프로필을 생성할 수 있습니다.

## 머신 셰이프 {#machine-shapes}

Runners는 macOS(Apple silicon, Mac 플릿에서 가상화) 및 Linux에서 사용할 수 있습니다. 각 프로필은 아래 카탈로그의 머신 셰이프, 즉 `(vCPUs, memory)` 쌍 중 하나를 고정합니다.

### Linux {#linux}

{{runner_linux_shapes_table}}

Linux 프로필은 또한 **Ubuntu 릴리스를**, 선택합니다. 이는 macOS 프로필이 Xcode 버전을 선택하는 방식과 동일합니다:

- **Ubuntu 24.04** (`ubuntu-24.04`): 새 프로필의 기본값입니다.
- **Ubuntu 22.04** (`ubuntu-22.04`): 아직 이 버전이 필요한 워크플로용입니다. GitHub는 22.04 호스팅 이미지를 지원 중단했으며 2027년 4월 17일에 제거합니다. 그전까지 마이그레이션을 계획하세요.

프로필은 변경할 때까지 선택한 릴리스를 유지하므로, 더 새로운 기본값이 작업을 자동으로 다른 OS로 이동시키지 않습니다. 24.04에서 빌드된 바이너리는 더 새로운 glibc(2.39)를 필요로 하며 이전 시스템에서는 실행되지 않을 수 있고, 시스템 Python은 가상 환경 외부에서의 `pip install`을 거부합니다(PEP 668). Runner는 `ImageOS`를 (`ubuntu24` 또는 `ubuntu22`로 설정하며, 이는 GitHub 호스팅 Runner와 동일하므로 설정 작업이 올바른 릴리스에 대한 빌드를 선택합니다.

모든 Linux 프로파일은 `/dev/kvm`을 통해 <.localized_link href="/guides/features/runners/android-emulators">하드웨어 가속 Android 에뮬레이터</.localized_link>를 지원합니다. 별도의 KVM 프로파일은 필요하지 않습니다.

### macOS {#macos}

{{runner_macos_shapes_table}}

8 vCPU / 24 GB macOS shape는 18코어 M5 Pro의 절반인 9 vCPU / 24 GB 가상 머신에서 실행됩니다. 프로필, 러너 이름, 동시성 제한, 과금에서는 여전히 8 vCPU / 24 GB로 표시되며, 비용도 동일하게 적용됩니다.

더 큰 macOS 셰이프는 플릿의 더 적은 수의 머신에서 실행되므로, 이를 요청하는 작업은 더 작은 셰이프의 동일한 작업보다 시작을 더 오래 기다릴 수 있습니다. 작업이 CPU에 의해 제한될 때 더 큰 셰이프를 선택하고, 그 외의 모든 경우에는 기본 셰이프를 유지하세요. 확실하지 않다면 두 셰이프 모두에서 작업을 실행하고 대시보드에서 소요 시간을 비교해 보세요.

macOS 프로필은 또한 **Xcode 버전을**. 고정합니다. 해당 버전은 지정된 Xcode가 사전 설치된 Runner 이미지를 선택하므로, 작업이 도구 체인이 이미 준비된 상태에서 시작됩니다. 각 이미지에 포함된 다른 모든 항목에 대해서는 <.localized_link href="/guides/features/runners/images">이미지</.localized_link>를 참조하세요. 현재 지원되는 버전은 다음과 같습니다:

{{runner_macos_xcode_versions}}

> [!NOTE]
> 카탈로그는 하드웨어 및 Xcode 릴리스가 추가됨에 따라 발전합니다. 대시보드의 **New profile** 양식과 `tuist runner profile catalog`는 항상 계정에 현재 사용 가능한 셰이프, Xcode 버전 및 Ubuntu 릴리스를 표시하므로 이를 단일 정보 소스로 간주하세요.

macOS Runner의 이름은 실행하는 macOS 버전, 프로필의 Xcode 버전 및 셰이프를 나타냅니다. 예를 들어 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-1a2b3c4d5e6f`입니다. 이 이름은 작업의 **작업 설정** 단계에서 GitHub에 표시되며 Tuist 대시보드의 작업 세부 정보에도 나타납니다.

## 프로필 생성 {#creating-a-profile}

1. 계정 대시보드의 **Runners → Profiles** 섹션을 엽니다.
2. 선택합니다 **New profile**.
3. 이름을 지정하고, 플랫폼을 선택한 후, 셰이프를 선택합니다. Linux의 경우 Ubuntu 릴리스도 선택해야 하며, macOS의 경우 Xcode 버전을 선택합니다.
4. 저장한 후, 워크플로에서 `runs-on: tuist-<name>`으로 참조합니다..

명령줄에서 프로필을 관리할 수도 있습니다. 프로필 생성, 수정, 삭제에는 대시보드와 마찬가지로 계정 관리 권한이나 `account:runners:write` 스코프가 포함된 계정 토큰이 필요합니다.

```bash
tuist runner profile catalog
tuist runner profile create linux-large --platform linux --vcpus 8 --memory-gb 32
tuist runner profile update linux-large --vcpus 16 --memory-gb 32
tuist runner profile delete linux-large --yes
```

에이전트는 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 서버</.localized_link>를 통해서도 동일한 작업을 수행할 수 있습니다..

예를 들어, 8 vCPU / 32 GB 셰이프에 `linux-large`라는 이름의 프로필:

```yaml
jobs:
  integration-tests:
    runs-on: tuist-linux-large
```

또는 Xcode `26.4.1`로 고정된 `xcode-26-4`라는 이름의 macOS 프로필을 사용하면, 기본 `macos` 프로필이 최신 버전을 추적하는 동안에도 이전 툴체인에서 작업을 실행할 수 있습니다.

```yaml
jobs:
  build-legacy:
    runs-on: tuist-xcode-26-4
```
