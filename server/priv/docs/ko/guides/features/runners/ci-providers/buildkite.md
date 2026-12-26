---
{
  "title": "Buildkite",
  "titleTemplate": ":title · CI 제공업체 · Runners · Features · Guides · Tuist",
  "description": "Tuist Runners에서 첫 Buildkite 작업을 실행해 보세요. 클러스터를 연결하고, Tuist 프로필 이름으로 큐를 지정한 뒤, 단계에서 해당 큐를 타겟팅하세요."
}
---
# Buildkite {#buildkite}

Tuist는 Buildkite 클러스터의 자체 호스팅 큐를 모니터링하고, 해당 큐에서 발견한 작업을 플릿에서 실행합니다. 파이프라인은 계속 Buildkite에서 실행되며, 컴퓨팅 환경만 변경됩니다. 플릿에서 작업을 실행하려면 세 가지를 변경해야 합니다. 클러스터를 연결하고, Tuist <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link> 이름으로 큐를 지정한 다음, 단계에서 해당 큐를 타겟팅하세요.

1. **클러스터 연결** Buildkite에서 클러스터를 열고, **Agent Tokens**, `bkct_`로 시작하는 토큰을 생성합니다. Tuist 대시보드에서 **설정 → 통합**, 선택하고 **연결** Buildkite 카드에서 선택한 후 조직 슬러그와 토큰을 입력합니다. 토큰은 암호화되어 저장되며 다시 표시되지 않습니다. 나중에 조직을 변경하거나 토큰을 갱신하려면 카드의 필드를 수정하고 **변경 사항 저장**. Tuist가 1분 이내에 클러스터 모니터링을 시작합니다.
2. **Tuist 프로필 이름으로 큐 지정** 활성화된 모든 계정에는 즉시 사용 가능한 두 개의 <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link>이, `linux`와 `macos`가 있으며, 작업의 큐 키가 프로필의 레이블과 일치할 때 작업이 할당됩니다. 클러스터에 `tuist-linux` 및 `tuist-macos` 키를 가진 자체 호스팅 큐를 생성한 다음, 단계에서 하나를 타겟팅하세요.

   ```yaml
   # .buildkite/pipeline.yml
   steps:
     - label: "Test"
       command: tuist test
       agents:
         queue: tuist-macos # or tuist-linux
   ```

3. **푸시 및 모니터링** 작업이 큐에 등록되고, 러너에 의해 할당되어 **Runners** Tuist 대시보드의 섹션으로 스트리밍됩니다. 여기에서 로그, 단계, 머신 메트릭을 확인할 수 있습니다. 러너는 해당 작업에만 범위가 지정된 자격 증명을 사용하여 작업 내부에서 로그를 전송하므로 Buildkite API 토큰이 필요하지 않습니다.

## 일시 중지 및 연결 해제 {#pausing-and-disconnecting}

Buildkite 큐의 디스패치를 일시 중지하면 Tuist가 해당 큐에서 새 작업을 가져오지 않습니다. 이미 실행 중인 작업은 영향을 받지 않습니다.

Buildkite 카드에서 클러스터 연결을 해제하면 **설정 → 통합** Tuist가 해당 클러스터에 대한 모니터링을 완전히 중단합니다.

## 캐시 볼륨 {#cache-volumes}

<.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link>을 사용하여 작업 간에 Xcode, 모듈 및 Gradle 캐시와 기타 디렉터리를 유지하세요. 체크아웃 후 해당 캐시를 사용하는 명령어 전에 추가합니다.
