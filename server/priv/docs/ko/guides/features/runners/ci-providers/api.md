---
{
  "title": "API",
  "titleTemplate": ":title · CI 제공업체 · 러너 · 기능 · 가이드 · Tuist",
  "description": "자체 Git 포지 또는 오케스트레이터에서 Tuist 러너로 작업을 실행하세요. 하나의 API 요청으로 작업을 생성하고 웹훅으로 추적할 수 있습니다."
}
---
# API {#api}

자체 러너 프로토콜이 없는 Git 포지, 병합 대기열, 에이전트 오케스트레이터는 Tuist 러너에서 직접 작업을 실행할 수 있습니다. 하나의 요청으로 작업을 생성하면, 선택한 <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link>의 Tuist 머신이 커밋을 체크아웃하고 스크립트를 실행한 뒤, Tuist가 결과를 웹훅 엔드포인트로 보고합니다.

## 작업 실행 {#run-a-job}

1. **계정 토큰 생성**  `account:runners:write` 범위 포함:

   ```bash
   tuist account tokens create my-org --scopes account:runners:write --name forge
   ```

2. **작업을 생성합니다.** 일반적으로 호출자는 푸시 훅에서 이 작업을 수행하며, 머신이 저장소를 복제할 수 있도록 단기 토큰을 사용합니다.

   ```bash
   curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs \
     -H "Authorization: Bearer $TUIST_TOKEN" \
     -H "Content-Type: application/json" \
     -d '{
       "profile": "tuist-macos",
       "repository_url": "https://git.example.com/acme/app.git",
       "clone_token": "<short-lived token>",
       "commit_sha": "4f1c2d0e9b8a7c6d5e4f3a2b1c0d9e8f7a6b5c4d",
       "ref": "refs/heads/main",
       "default_branch": "main",
       "name": "test",
       "script": "mise install\nmise run test",
       "secrets": { "SIGNING_KEY": "..." },
       "timeout_minutes": 30,
       "idempotency_key": "acme/app:4f1c2d0e:test"
     }'
   ```

   응답은 `workflow_job_id`가 포함된 작업입니다. 이 작업은 **러너** Tuist 대시보드 섹션에 즉시 표시되며, 해당 프로필의 머신이 비는 즉시 시작됩니다. 웜 머신은 보통 몇 초 내에 시작합니다.

3. **작업 추적** <.localized_link href="/guides/integrations/webhooks">웹훅 엔드포인트</.localized_link>를 `runner_job.started` 및 `runner_job.completed`에 구독합니다. 완료 이벤트는 작업의 `conclusion`을: `success`, `failure` 또는 `cancelled` 값으로 전달합니다. `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}`를 폴링하거나 `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}/logs`에서 로그를 확인할 수도 있습니다..

## Git 포지 통합 {#integrate-a-git-forge}

러너 프로토콜이 없는 포지는 소규모 브리지를 통해 연결되며, 이는 포지 자체의 서비스이거나 훅에서 호출하는 함수일 수 있습니다.

1. **푸시 시**, 포지의 푸시 훅이 브리지에 도달합니다. 브리지는 훅을 검증하고 커밋에 필요한 검사를 결정한 후, 작업 타임아웃 이후에 만료되는 저장소용 읽기 전용 복제 토큰을 발급합니다.
2. **각 검사에 대해**, 브리지는 `idempotency_key`를 `<repository>:<commit>:<check>`로 설정하여 작업을 생성하므로, 재전달된 훅은 새 작업을 생성하지 않습니다. 반환된 `workflow_job_id`를 저장하고 포지에서 검사를 대기 중으로 표시할 수 있습니다.
3. **`runner_job.started` 및 `runner_job.completed` 시**, 브리지는 엔드포인트 시크릿으로 `Tuist-Signature` 헤더를 검증하고, `workflow_job_id` 또는 `idempotency_key`로 검사를 찾아 `conclusion`으로 포지의 커밋 상태를 업데이트합니다. 이 상태를 Tuist 대시보드의 작업 페이지에 연결할 수 있습니다.
4. **푸시가 커밋을 대체할 때**, 브리지는 이전 커밋에 대해 생성한 작업을 취소합니다.

## 작업 실행 방식 {#how-the-job-runs}

머신은 HTTPS를 통해 `repository_url`에서 `commit_sha`를 가져옵니다. 서버가 SHA로 커밋을 제공하지 않는 경우, 커밋을 포함해야 하는 `ref`를 대신 가져옵니다. `clone_token`을 제공한 경우, `Authorization: Bearer <token>` 형식으로 저장소 호스트에만 전송됩니다. 이 토큰은 스크립트나 작업 로그에 절대 노출되지 않습니다.

스크립트는 체크아웃 루트에서 로그인 셸의 Bash로 실행되며, `set -eo pipefail`이 적용됩니다. 스크립트가 0이 아닌 상태로 종료되거나 `timeout_minutes`(기본값 60, 최대 360)을 초과하여 실행되면 작업이 실패합니다. `env` 및 `secrets` 외에도 스크립트는 `CI=true`를, `TUIST_JOB_ID`, `TUIST_JOB_NAME`, `TUIST_JOB_REPOSITORY_URL`, `TUIST_JOB_REF`, `TUIST_JOB_COMMIT_SHA` 및 체크아웃 경로인 `TUIST_JOB_CHECKOUT`. `secrets`의 값은 작업 로그에서 마스킹됩니다.

스크립트에서 `actions/checkout`를 실행하는 포지 러너와 같이 저장소를 직접 체크아웃한다면, `checkout`을 `false`로 설정하세요. 그러면 머신에서 git이 전혀 실행되지 않습니다. 스크립트는 비어 있는 `TUIST_JOB_CHECKOUT` 디렉터리에서 시작되며, 작업은 어떤 [캐시된 체크아웃](#trust)도 사용하지 않습니다. `cached_checkout` 설정과 무관하게 `repository_url`과 `commit_sha`는 여전히 필요하며, 스크립트에서도 이를 계속 확인할 수 있습니다.

## 재시도 및 멱등성 {#idempotency}

각 작업에 `<repository>:<commit>:<check>`와 같이 용도를 나타내는 `idempotency_key`를 지정합니다. 계정에서 이미 사용된 키로 요청하면 새 작업이 생성되지 않고 기존 작업이 상태 코드 201 대신 200으로 반환됩니다. 이를 통해 푸시 훅이 중복 작업 위험 없이 요청을 재시도 대기열로 전달할 수 있습니다.

웹훅 전달은 엔드포인트가 2xx 상태로 응답할 때까지 재시도되므로 이벤트가 두 번 이상 도착할 수 있습니다. 엔벨로프의 `id` 또는 이벤트 유형과 함께 작업의 `workflow_job_id`를 사용하여 중복을 제거하세요.

## 작업 취소 {#cancel-a-job}

```bash
curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs/{workflow_job_id}/cancel \
  -H "Authorization: Bearer $TUIST_TOKEN"
```

어떤 머신도 시작하지 않은 작업은 즉시 취소됩니다. 실행 중인 작업은 몇 초 내에 중지되며, 완료 이벤트는 `cancelled`를 보고합니다. 24시간 내에 어떤 머신도 시작하지 않은 작업은 자동으로 취소됩니다.

## 캐싱 및 신뢰 {#trust}

저장소에 푸시할 수 있는 모든 사람이 작업 실행 내용을 변경할 수 있으므로 API 작업은 신뢰할 수 없는 것으로 간주됩니다. 따라서 계정의 공유 <.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link>이나 캐시 서명 권한을 부여받지 못합니다.

Linux 러너에서 작업은 러너 머신이 보관하는 `repository_url`의 사본에서 체크아웃하므로, 전체 커밋 대신 해당 사본 이후 변경된 내용만 가져옵니다. 같은 저장소의 작업은 사본을 공유하며, `ref`가 `refs/heads/<default_branch>`인 작업만 이를 업데이트하므로 모든 작업에 저장소의 `default_branch`를 전달하세요. `default_branch`가 없는 작업도 기존 사본에서 체크아웃하지만, 사본을 새로 만들거나 업데이트하지는 않습니다. 머신은 항상 `commit_sha`를 직접 가져오고 체크아웃하므로, 작업은 요청하지 않은 코드를 실행하지 않습니다. 처음부터 클론하려면 `cached_checkout`을 `false`로 설정하세요. 스크립트에서 저장소를 추가로 체크아웃할 때, 예를 들어 `git clone --reference "$TUIST_JOB_CHECKOUT"`를 사용하여 이 사본에서 오브젝트를 빌려올 수 있습니다. 이 기능은 머신이 체크아웃할 때만 작동합니다. `checkout`이 `false`로 설정되면 디렉터리가 비어 있고 작업은 캐시된 체크아웃 없이 실행됩니다. 작업의 시크릿, 스크립트, 클론 토큰은 암호화되어 저장되며 작업이 완료되면 삭제됩니다.
