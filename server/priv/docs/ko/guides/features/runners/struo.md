---
{
  "title": "Struo 원격 실행",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Tuist의 Linux 원격 실행 워커에서 조건에 맞는 Struo 그래프 명령 작업을 실행합니다."
}
---
# Struo 원격 실행 {#struo-remote-execution}

<a id="once-remote-execution"></a>

공유 캐싱은 다른 머신에서 이미 완료된 작업을 반복하지 않도록 합니다. 원격 실행은 조건에 맞는 캐시 미스를 여러분의 컴퓨터에서 벗어나게 해줍니다. Struo는 Tuist의 일회용 Linux 워커에서 그래프 명령 작업을 예약하고 동일한 프로젝트 캐시를 통해 결과를 가져옵니다.

> [!NOTE]
> 원격 실행은 현재 초대 전용으로 운영됩니다. [문의하기](mailto:contact@tuist.dev) 를 통해 계정의 접근 권한을 요청하세요.

> [!IMPORTANT]
> **요구 사항**
>
> - 원격 실행이 활성화되어 있고 사용 가능한 실행 용량이 있는 Tuist 계정
> - Struo 4.4.0 이상.
> - 워커 이미지, 캐시 엔드포인트, 동시성, 절대 실행 디렉터리를 알리는 호환 서버. 디렉터리를 생략하는 서버는 현재 Struo 클라이언트와 호환되지 않으며, Struo는 작업을 업로드하기 전에 중단됩니다.
> - 서버가 알리는 워커 이미지 내부의 `linux/amd64`에서 실행할 수 있는 명령 및 툴체인

이는 그래프 작업을 실행하는 것이지 전체 CI 작업을 실행하는 것이 아닙니다. Struo를 구성한다고 해서 GitHub 또는 GitLab 워크플로 오케스트레이션이 설치되지는 않습니다.

## 설정 {#setup}

<.localized_link href="/guides/get-started/struo-project">Struo 시작하기</.localized_link>를 완료하세요. 캐싱 및 실행을 위해 동일한 Tuist 프로바이더를 선택하고, `struo.star`에서 서비스가 제공하는 워커 이미지를 고정하세요.:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    execution_image = "sha-REPLACE_WITH_THE_IMAGE_TAG",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    execution = {"provider": "tuist"},
)
```

프로젝트 캐시를 읽고 쓸 수 있는 자격 증명으로 인증한 다음 원격 실행을 요청합니다.

```bash
struo build --remote MyTarget
```

타겟과 이미지 태그를 여러분의 것으로 바꾸세요. Struo는 작업을 업로드하기 전에 알린 이미지, 실행 디렉터리, 캐시 대상 및 계정 용량을 확인합니다. 캐시와 실행은 동일한 프로젝트를 가리켜야 합니다.

## 워커를 위한 작업 준비 {#prepare-actions-for-workers}

- 입력과 출력을 선언합니다. 출력은 작업 디렉터리 내에 남아 있어야 합니다.
- 도구는 시작 컴퓨터의 절대 경로가 아닌 워커 이미지 내부에서 해결합니다.
- 반복해도 안전한 작업을 사용하세요. 워커 장애나 서비스 재시작으로 인해 다른 실행이 발생할 수 있습니다.
- 타임아웃을 서비스의 10분 작업 제한 내로 유지하세요. 네트워크 거부 등 지원되지 않는 요구 사항은 로컬에서 조용히 실행되지 않고 실패합니다.

Struo는 계정에 노출된 작업 동시성을 준수하며 서비스 큐가 가득 차면 백오프합니다. 이미지를 변경하면 빌드 구성과 캐시된 결과가 분리되어 호환되지 않는 워커 이미지 간의 재사용을 방지합니다.

## 원격 실행 검사 {#inspect-remote-execution}

프로젝트 사이드바에는 **원격 실행** 페이지가 있습니다. 이 페이지의 **분석** 카드에는 <.localized_link href="/guides/features/cache/bazel-cache#running-actions-and-usage">작업 실행 및 사용량</.localized_link>에 설명된 대로 선택한 기간의 실행 및 총 실행 시간이 표시됩니다. Struo 2.19.0 이후 릴리스부터 각 원격 작업은 자신이 속한 Struo 실행의 이름을 가지므로, 이 페이지는 큐 및 실행 시간도 차트로 표시하고 실행 중인 실행을 먼저 나열하여 원격 작업, 결과 및 시간이 포함된 실행을 목록으로 표시합니다. 실행을 선택하면 **빌드 실행**. 페이지가 열립니다. 이전 클라이언트의 실행과 원격 캐시에서 응답된 작업은 여기에 포함되지 않습니다. 현재 실행 중이고 큐에 대기 중인 원격 작업은 `get_remote_execution_activity` MCP 도구 및 해당 REST 엔드포인트에서 확인할 수 있습니다. 둘 다 워커 레인이 아닌 실행 서비스에서 제공됩니다.

자세한 내용은 [Struo의 원격 실행 가이드](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-runners#run-actions-on-tuist-workers) 에서 큐잉, 인증 새로 고침 및 캐시 엔드포인트 재정의에 대해 확인하세요. 결과 실행을 검사하려면 <.localized_link href="/guides/features/build-insights/struo">Struo 빌드 인사이트</.localized_link>를 따르세요.
