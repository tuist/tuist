---
{
  "title": "러너",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist Runners는 GitHub Actions, Buildkite, GitLab CI, Bitrise를 위한 관리형 macOS 및 Linux 러너로, 컴퓨팅 리소스 바로 옆에 위치하여 로컬 머신과 공유되는 캐시를 제공합니다."
}
---
# 러너 {#runners}

Tuist Runners는 GitHub Actions, Buildkite, GitLab CI, Bitrise 파이프라인을 위한 관리형 macOS 및 Linux 러너입니다. CI 제공업체의 호스팅 머신에서 작업을 실행하는 대신, Tuist <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link>을 지정하면 Tuist의 러너 풀에서 팀이 이미 사용 중인 <.localized_link href="/guides/features/cache">캐시</.localized_link> 바로 옆에서 실행됩니다. 러너 에이전트를 설치하거나 인프라를 유지 관리할 필요가 없습니다. 머신을 변경하기 전에 CI 비용의 원인을 파악하려면 다음을 참조하세요. [CI 비용](https://tuist.dev/solutions/ci-costs).

도입은 일반적으로 작업의 한 줄 변경으로 이루어집니다.

::: code-group

```diff [GitHub Actions]
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

```diff [Buildkite]
 steps:
   - label: "Test"
     command: tuist test
     agents:
-      queue: macos
+      queue: tuist-macos
```
<!-- -->
:::

## Linux의 Android 에뮬레이터 {#android-emulators}

Linux 러너는 모든 프로필에서 `/dev/kvm`을 통해 하드웨어 가속 가상화를 제공하므로, Gradle Managed Devices를 포함한 x86_64 Android 에뮬레이터를 추가 설정 없이 실행할 수 있습니다. 에뮬레이터를 설치하고 스냅샷에서 몇 초 만에 부팅하는 방법은 <.localized_link href="/guides/features/runners/android-emulators">Android 에뮬레이터</.localized_link>를 참조하세요..

## 동시 실행 제한 {#concurrency-limits}

각 계정은 macOS 및 Linux에 대해 독립적인 vCPU 및 메모리 동시 실행 제한을 가집니다. Tuist는 작업을 수락하기 전에, 해당 플랫폼에서 현재 실행 중인 모든 작업과 비교하여 작업의 <.localized_link href="/guides/features/runners/profiles#machine-shapes">머신 형태</.localized_link>를 확인합니다. 작업은 vCPU와 메모리가 모두 남은 용량 내에 맞을 때만 시작되며, 그렇지 않으면 용량이 확보될 때까지 대기열에 머뭅니다. 한 플랫폼에서의 작업은 다른 플랫폼의 용량을 소모하지 않습니다.

Air 계정의 동시 실행 제한은 고정되어 있습니다. macOS 표준 작업 2개(16 vCPU / 48 GB)와 Linux 16 vCPU / 64 GB로 설정됩니다. Pro 및 Enterprise 계정은 macOS 표준 작업 6개(48 vCPU / 144 GB)와 Linux 64 vCPU / 128 GB로 시작하며, Tuist는 반복 사용량과 활성 러너와 동시에 실행할 수 없는 최근 대기열 작업을 고려해 자동으로 여유 용량을 추가합니다. 제한이 낮은 구간(최대 macOS 표준 작업 12개 또는 Linux 128 vCPU / 512 GB)에서는 한 시간에 한 번씩 제한이 증가할 수 있으며, 지난 1시간 동안 실행되거나 동시에 대기열에 등록된 최대 작업량에 25%의 여유 용량이 추가됩니다. 해당 구간을 초과하면 안전 상한선에 도달할 때까지 하루에 한 번, 한 번에 최대 50%씩 증가하므로, 갑작스러운 작업 폭주로 무제한 동시 실행이 허용되지는 않습니다. 자동 조정은 제한을 증가시키는 방향으로만 이루어지며, 기존 할당량과 계약상 최소 용량은 유지됩니다. 계정 제한이 높다고 해서 즉시 사용 가능한 머신을 보장하는 것은 아닙니다.

해당 **동시 실행** 대시보드 섹션에는 매시간 기록된 최고 vCPU 및 메모리 사용량이 표시되며, 각 시간 시작 시점의 알려진 제한값은 계단식 선으로 나타납니다. 빨간색 막대는 해당 과거 임계값에 도달했음을 의미하지만, 작업이 대기했다는 것을 직접적으로 증명하지는 않습니다. 한 시간 동안의 증가는 피크값을 시간 시작선 위로 올릴 수 있습니다. 현재 제한값은 각 차트 옆에 표시됩니다. 기록 추적 시작 이전 기간에는 가정된 과거 값 대신 제한선이 표시되지 않습니다.

안전 상한선에서 워크플로가 계속 대기 상태에 머무른다면, [문의해 주세요](mailto:contact@tuist.dev) 계정 핸들, 플랫폼, 예상 병렬 작업량을 함께 알려주시면 필요한 용량을 검토해 드리겠습니다.

## 대화형 접근 {#interactive-access}

작업이 할당되거나 실행 중인 동안 러너에서 셸을 열거나 화면을 모니터링할 수 있습니다. 예를 들어 실패한 빌드나 멈춘 시뮬레이터를 확인할 때 유용합니다. 두 기능 모두 러너에 연결할 수 있는 역할이 필요하며, **Viewer** 역할은 사용할 수 없습니다.

Tuist가 직접 시작하는 작업은 GitLab의 보호된 브랜치처럼 더 엄격하게 보호됩니다. <.localized_link href="/guides/features/workflows">Workflows</.localized_link> 실행이나 원격 빌드의 작업은 시작한 사람에게만 열리며, 토큰이나 사람이 아닌 에이전트가 시작한 작업은 다른 누구에게도 열리지 않습니다. 기본 브랜치 푸시로 시작된 실행의 작업이나 시크릿을 전달받은 작업은 계정의 시크릿을 변경할 수 있는 사람에게만 열립니다. 시크릿을 변경할 수 있는 사용자는 모든 작업을 열 수 있습니다.

| | 대시보드 | CLI | 플랫폼 |
| --- | --- | --- | --- |
| 셸 | **터미널** 작업 페이지의 탭 | `tuist runner ssh <job>` | macOS 및 Linux |
| 화면 | **VNC** 작업 페이지의 탭 | `tuist runner vnc <job>` | macOS |

두 명령 모두 Tuist 러너 작업 URL, GitHub Actions 작업 URL 또는 GitHub Actions 워크플로 작업 ID를 인자로 받습니다.

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc`는 Tuist 서버를 통해 `127.0.0.1`에서 작업의 화면을 제공하며 Ctrl-C로 중지할 때까지 계속 실행됩니다. VNC 뷰어를 위한 일회용 비밀번호를 출력하며, macOS에서는 화면 공유에서 화면을 엽니다. `--no-open`을 사용하면 Linux의 TigerVNC나 Remmina와 같은 다른 뷰어로 연결할 수 있으며, `--port`를 사용하여 빈 포트 대신 로컬 포트를 선택할 수 있습니다.

작업이 종료되면 액세스도 종료됩니다. 디버깅을 위해 머신을 유지하려면 검사하려는 단계 뒤에 `sleep 1800`과 같이 대기하는 단계를 추가하세요.

## 네트워크 액세스 {#network-access}

작업은 공개 인터넷으로 나가는 연결을 열 수 있습니다. 개인 주소 범위(`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`)는 차단되며, 러너는 들어오는 연결을 허용하지 않습니다.

| 플랫폼 | 아웃바운드 포트 |
| --- | --- |
| Linux | TCP 22(SSH), 80(HTTP), 443(HTTPS) 및 DNS |
| macOS | 모든 포트 |

SSH는 `git@` 의존성, SSH 서브모듈, 배포 키, `ssh` 또는 `scp` 배포를 포함합니다. Linux 워크플로우에 다른 아웃바운드 포트가 필요한 경우, [문의해 주세요](mailto:contact@tuist.dev).

<.home_cards>
  <.home_card
    title="GitHub Actions"
    details="Connect GitHub, point runs-on at a Tuist profile, and run your first job on the fleet."
    link="/guides/features/runners/ci-providers/github-actions"
/>
  <.home_card
    title="Buildkite"
    details="Connect your cluster, name a queue after a Tuist profile, and target it from a step."
    link="/guides/features/runners/ci-providers/buildkite"
/>
  <.home_card
    title="GitLab CI"
    details="Connect GitLab once and choose each job’s machine with pipeline tags."
    link="/guides/features/runners/ci-providers/gitlab-ci"
/>
  <.home_card
    title="Bitrise"
    details="Connect your workspace and run builds of your self-hosted runner pools on Tuist profiles."
    link="/guides/features/runners/ci-providers/bitrise"
/>
  <.home_card
    title="API"
    details="Run jobs from your own git forge or orchestrator with one request and follow them with webhooks."
    link="/guides/features/runners/ci-providers/api"
/>
  <.home_card
    title="Profiles"
    details="Choose a platform, size, and Xcode version with named machine profiles you reference from your jobs."
    link="/guides/features/runners/profiles"
/>
  <.home_card
    title="Images"
    details="See what's preinstalled on macOS and Linux runners: Xcode, simulators, the Metal toolchain, Docker, the Android SDK and more."
    link="/guides/features/runners/images"
/>
  <.home_card
    title="Cache volumes"
    details="Keep the Xcode, module and Gradle caches and any other directory between jobs, with a private writable copy for each run."
    link="/guides/features/runners/cache-volumes"
/>
</.home_cards>

## Struo 그래프 작업 {#struo-graph-actions}

<a id="once-graph-actions"></a>

Struo는 계정에 원격 실행이 활성화되어 있고 서버가 호환되는 워커 기능을 광고할 때 Tuist의 Linux 워커에서 적합한 그래프 명령 작업을 실행할 수 있습니다. 이는 위의 CI 제공자 작업과 별개인 작업 수준 실행입니다. 설정, 이미지 요구 사항 및 호환성 확인에 대해서는 <.localized_link href="/guides/features/runners/struo">Struo 원격 실행</.localized_link>을 참조하세요.

## Tuist Runners를 사용하는 이유 {#why-tuist-runners}

대부분의 CI 러너 제공업체는 더 강력한 머신과 영구적인 캐시, 일반적으로 CI 실행에 다시 마운트되는 공유 볼륨을 제공하여 작업을 더 빠르게 만듭니다. 이는 도움이 되지만, 볼륨은 그냥 디스크일 뿐입니다. 이전 CI 실행에서 남겨진 것들을 그대로 담고 있을 뿐이죠. 빌드가 실행되는 곳에 최신 아티팩트만 가깝게 유지하도록 복제되지 않으며, 코드가 빌드되는 다른 곳에는 절대 도달하지 않습니다.

이제 빌드는 한 곳에서만 이루어지지 않습니다. 동일한 코드가 개발자 노트북, CI를 통해, 그리고 점점 더 코딩 에이전트 및 기타 자동화된 환경에서 컴파일됩니다. Tuist Runners는 사용하는 빌드 시스템에 관계없이 이러한 모든 환경이 이미 읽고 쓰는 동일한 <.localized_link href="/guides/features/cache">캐시</.localized_link>를 공유한다는 점에서 다릅니다. 팀원이 노트북에서 워밍업한 아티팩트, 에이전트가 생성한 아티팩트, 또는 이전 빌드가 남겨둔 아티팩트는 러너에서 캐시 히트가 되며, 그 반대도 마찬가지입니다. 워밍업해야 하는 별도의 CI 캐시는 없으며, 속도 향상은 CI에만 국한되지 않습니다.

게다가 캐시는 동일한 프라이빗 네트워크에서 러너와 함께 배치되므로, 캐시 읽기 및 쓰기는 공개 인터넷을 거치지 않고 내부에 머물며 컴퓨팅 리소스와 가까운 상태를 유지합니다.

요약하자면:

- **모든 환경에서 공유됩니다.** 러너는 개발자 머신, CI, 코딩 에이전트와 동일한 캐시를 읽고 쓰므로, 어디서 수행된 작업이든 모든 곳의 캐시를 워밍업합니다.
- **컴퓨팅 리소스와 함께 배치됩니다.** 캐시 트래픽은 공용 인그레스를 통하지 않고 러너 옆의 내부 네트워크에 머뭅니다.
- **스냅샷은 러너의 스토리지를 사용합니다.** <.localized_link href="/guides/features/snapshots">스냅샷</.localized_link> 이미지는 러너 자체 스토리지에 업로드 및 다운로드됩니다.
- **별도 추가가 아닌 하나의 시스템입니다.** 캐싱, <.localized_link href="/guides/features/selective-testing">선택적 테스팅</.localized_link>, <.localized_link href="/guides/features/test-sharding">테스트 샤딩</.localized_link>, <.localized_link href="/guides/features/build-insights">빌드 인사이트</.localized_link>가 모두 동일한 프로젝트 및 계정에 대해 실행되므로, 러너는 빌드 데이터의 분리된 사일로를 형성하지 않습니다.
