---
{
  "title": "Struo 캐시",
  "titleTemplate": ":title · 캐시 · 기능 · 가이드 · Tuist",
  "description": "Tuist의 원격 캐시를 사용하여 개발자 머신과 CI 간에 Struo 작업 결과를 공유합니다."
}
---
# Struo 캐시 {#struo-cache}

<a id="once-cache"></a>

Struo는 로컬에서 결과를 재사용할 수 있지만, 개발자의 로컬 캐시는 팀원이나 새로운 CI 워커까지 전달되지 않습니다. Tuist는 공유 원격 캐시를 제공하여 동일한 작업을 한 대의 머신에서만 실행하면 되도록 합니다.

## 설정 {#setup}

<.localized_link href="/guides/get-started/struo-project#connect-the-project">Struo 시작하기</.localized_link>를 완료한 후, 저장소 루트의 `struo.star`에서 캐시 바인딩을 확인하세요:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

인증 `struo auth login --provider tuist`. Tuist 실행 파일이나 추가 캐시 플러그인은 필요하지 않습니다. 동일한 프로바이더가 다음을 지원합니다: [캐시 가능한 스크립트](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) 및 [그래프 타겟](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

Struo에서 캐시 가능하다고 선언된 작업만 재사용할 수 있습니다. 작업이 의존하는 입력, 출력, 환경을 선언해야 합니다. 원격 캐시를 구성한다고 해서 임의의 명령을 재현할 수 있는 것은 아닙니다.

## 공유 재사용 확인 {#verify-shared-reuse}

입력과 구성이 일치하는 두 대의 머신에서 동일한 캐시 가능한 스크립트나 그래프 타겟을 실행합니다.

```bash
struo build MyApplication
```

첫 번째 머신은 공유 캐시를 채웁니다. 로컬 캐시에 해당 결과가 없는 두 번째 머신에서 캐시 히트와 복원된 출력이 나타나면 원격 재사용이 확인됩니다. 첫 번째 머신에서만 명령을 반복하면 로컬 히트를 확인할 수 있지만, 이것이 Tuist가 결과를 제공했다는 의미는 아닙니다.

## 캐시 활동 확인 {#inspect-cache-activity}

열기 **Struo 캐시** 를 열어 Tuist 프로젝트의 작업 캐시 히트, 전송, 지연 시간, 처리량을 확인합니다. 실행의  **캐시** 보기를 열어 보고된 작업 결정과 콘텐츠 객체 활동을 확인합니다.

작업 결과와 콘텐츠 객체는 서로 다른 질문에 답합니다. 작업 결과가 없으면 Struo가 해당 작업을 직접 수행해야 하며, 콘텐츠 객체 요청은 입력이나 출력을 전송합니다. 블롭 다운로드를 실행된 작업이나 작업 캐시 히트로 간주해서는 안 됩니다.

실행의 작업 그래프 및 구조화된 오류는 다음을 참조하세요: <.localized_link href="/guides/features/build-insights/struo">Struo 빌드 인사이트</.localized_link>.

## 지속적 통합 {#continuous-integration}

사용 `TUIST_TOKEN` 또는 Struo의 헤드리스 OIDC 로그인, 자세한 내용은 다음을 참조하세요: <.localized_link href="/guides/integrations/continuous-integration#struo">지속적 통합에서의 Struo</.localized_link>. 자격 증명은 다음에서 제외하세요: `struo.star`.

계정의  <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">캐시 업로드 정책</.localized_link> 은(는) 결과를 게시할 수 있는 사용자를 결정합니다. 읽기 전용 개발자는 캐시 작성자가 되지 않고도 CI에서 생성된 항목을 사용할 수 있습니다.

자세한 내용은 [Struo의 Tuist 통합](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) 에서 연결 재시도 및 문제 해결 방법을 확인하세요. 재시도 기능이 있다고 해서 중단된 업로드가 재개되는 것은 아닙니다.
