---
{
  "title": "웹훅",
  "titleTemplate": ":title | 통합 | 가이드 | Tuist",
  "description": "Tuist 이벤트에 HTTPS 엔드포인트를 구독하고, 서명된 페이로드를 사용해 전달을 검증하고, 대시보드에서 모든 전송 시도를 확인하세요."
}
---
# 웹훅 {#webhooks}

웹훅을 사용하면 Tuist 내부의 변경 사항이 발생하는 즉시 시스템이 반응할 수 있습니다. 새로운 테스트 케이스가 감지되거나 프리뷰 업로드가 완료되거나 불안정한 테스트가 해결되는 등 관련 이벤트가 발생하면, Tuist는 해당 이벤트 유형을 구독한 모든 엔드포인트로 HTTP POST를 전송합니다. 요청 본문은 JSON 인벨롭이며, 각 전달에는 엔드포인트의 서명 시크릿으로 검증할 수 있는 서명 헤더가 포함됩니다.

대상 URL을 등록하고 원하는 이벤트를 선택하면, Tuist가 서명, 재시도, 전달 감사 로그를 자동으로 처리합니다.

## 웹훅 수신 단계 {#steps}

다음 단계를 따라 앱에서 이벤트 알림 수신을 시작할 수 있습니다.

1. [이벤트 식별](#event-types) 애플리케이션이 수신하려는 이벤트
2. [웹훅 엔드포인트 생성](#create-an-endpoint) 로컬 서버의 HTTP 엔드포인트(URL)로 생성합니다.
3. Tuist의 요청을 [페이로드를 파싱하고](#payload) 응답으로 [2xx 상태 코드를 반환하여](#responding) Tuist가 전달을 성공으로 표시하도록 합니다.
4. [서명 검증](#verify-signature) Tuist에서 전송되었음을 증명하기 위해 각 요청의 서명을 검증합니다.
5. 다음 [이벤트 로그](#inspect-deliveries) 를 Tuist 대시보드에서 빌드 중 디버깅에 활용하세요.

## 이벤트 유형 {#event-types}

Tuist는 이벤트가 설명하는 리소스별로 이벤트를 그룹화합니다. JSON 인벨롭의 `type` 필드는 점 표기법(`{resource}.{action}`)을 사용하며, 이는 대시보드에서 구독하는 값과 동일합니다.

{{webhook_events_table}}

더 많은 이벤트 유형이 추가될 예정입니다. 현재 제공되지 않는 이벤트 유형이 필요하시면 알려주세요. 카탈로그에 추가하겠습니다.

## 엔드포인트 생성 {#create-an-endpoint}

엔드포인트는 계정별로 구성됩니다. 계정 설정에서 **웹훅** 을 열고 **엔드포인트 추가**, 를 클릭하고 다음 정보를 입력합니다.

- **이름** 목록에 표시되는 엔드포인트의 이름입니다.
- **엔드포인트 URL** 반드시 `https://`를 사용해야 합니다..
- **수신할 이벤트** 특정 이벤트를 선택하거나 **모두 선택** 을 그룹 수준에서 사용합니다. Tuist는 구독한 이벤트 중 하나가 발생할 때만 엔드포인트로 POST를 전송합니다.

![각각 두 개의 이벤트에 구독된 두 개의 웹훅 엔드포인트가 있는 엔드포인트 목록](/images/guides/integrations/webhooks/endpoints.png)

저장하면 Tuist가 새로운 서명 시크릿을 생성하고 한 번만 표시합니다. 애플리케이션 구성에 즉시 복사하세요. 대시보드에서 다시 검색할 수 없습니다. 분실한 경우 **시크릿 순환** 엔드포인트의 작업 메뉴에서 새 시크릿을 발급합니다.

<img src="/images/guides/integrations/webhooks/create-endpoint.png" alt="The Webhook endpoint creation modal with name, URL, and grouped event-type checkboxes" style="max-width: 500px;" />

## 페이로드 {#payload}

모든 전송은 단일 JSON 객체입니다. 이 엔벨로프는 이벤트별 리소스 스냅샷을 메타데이터로 감싸며, 이를 통해 전송의 중복 제거, 라우팅, 감사를 수행할 수 있습니다.

| 필드     | 설명                                                              |
| --------- | ------------------------------------------------------------------------ |
| `id`      | 이 전송에 고유한 UUID입니다. 재시도 발생 시 중복을 제거하는 데 사용합니다. |
| `type`    | 점(.)으로 구분된 이벤트 유형(예: `test_case.updated`).                         |
| `created` | Tuist가 전송을 큐에 추가한 Unix 타임스탬프(초)           |
| `object`  | 리소스 스냅샷. 구조는 이벤트 유형에 따라 다릅니다.              |

각 이벤트 유형에 대한 정확한 페이로드 스키마는 [Tuist API 레퍼런스](https://tuist.dev/api/docs#section/Webhook-events) 의 **웹훅 이벤트** - 모든 이벤트에는 코드 생성기에서 `$ref`로 참조할 수 있는 `components.schemas` 아래의 일치하는 `WebhookXxxEvent` 스키마가 있습니다.

`test_case.updated` 페이로드에는 쓰기를 유발한 전환을 나열하는 `events` 배열도 포함되어 있습니다(`marked_flaky`, `muted`, `unskipped`, …). `actor_user_id`는 레거시 계정 ID(`actor_id`)가 null인 경우에도 수동으로 편집한 사용자를 식별합니다. 이전 서버에서는 `actor_user_id`가 생략될 수 있습니다.. `alert_id`는 변경을 트리거한 자동화 알림을 식별합니다.

테스트 케이스 스냅샷에는 `account_handle`,, `project_handle`, 그리고 대시보드의 테스트 케이스로 연결되는 `url`이 포함됩니다.

### 프로젝트 이벤트 {#project-events}

자동화를 생성하지 않고도 계정 내 모든 프로젝트에 대한 알림을 받으려면 이 이벤트를 직접 구독하세요. 각 `object`에는 `project_id`가.

- `build.failed`에는 `build_system`이, `build_id`(Bazel의 호출 ID), `is_ci`, `git_branch`가.
- `test_run.failed`에는 `test_run_id`가, `is_ci`, `git_branch`가.
- `preview.published`에는 `preview_id`가 포함됩니다. Tuist가 미리보기 레코드를 생성할 때 발생하는 `preview.created`와 달리, 이 이벤트는 업로드가 완료될 때까지 대기합니다. 원격 빌드의 비공개 업로드에서는 전송되지 않습니다.

네트워크 신뢰를 통해 자격 증명 없이 보고된 빌드 및 테스트 실패는 웹훅을 전송하지 않습니다. 알 수 없는 브랜치는 빈 문자열입니다.

### 자동화 이벤트 {#automation-events}

특정 규칙의 이벤트를 받으려면 `automation.triggered` 또는 `automation.recovered`를 구독하세요. <.localized_link href="/guides/features/automations">자동화</.localized_link>에서 **위치** 추가하고 **웹훅 보내기** 의 **내용** 또는 **복구**, 를 각각 지정합니다. 일치하는 이벤트를 구독하는 계정 내 엔드포인트만 표시됩니다. 다음과 같은 일회성 이벤트는 **미리보기 게시** 에는 복구 작업이 없습니다.

`automation` 필드에는 자동화의 `id`,, `name`, `monitor_type`가 포함됩니다. `object`에는 테스트 케이스 스냅샷, 위에 나열된 프로젝트 이벤트 필드, 또는 모니터링 중인 지표의 `project_id`,, `category`, `current`, `previous`, `deviation` 및 조건 설정이 포함됩니다. <.localized_link href="/guides/integrations/amp">Amp</.localized_link>는 테스트가 불안정해질 때 스레드를 깨우는 데 이 이벤트를 사용합니다.

대상 **지출**, `automation.triggered`를 선택합니다. 이 규칙은 조직 전체에 적용되며 프로젝트나 복구 작업은 없습니다. `object`에는 `account_name`이 포함됩니다., `product`, `measure` (`actual` 또는 `projected`), `amount_cents`, `threshold_cents`, `currency`(USD), `period_start` 및 `period_end`.

### 스냅샷 이벤트 {#snapshot-events}

`snapshot.changed`는 PR 리뷰 여부와 상관없이 프로젝트의 기본 브랜치 커밋이 이전 기본 브랜치 커밋과 비교해 <.localized_link href="/guides/features/snapshots">스냅샷</.localized_link>을 변경하거나 제거할 때 전송됩니다. 새 스냅샷만 추가된 경우에는 전송되지 않으며, CI를 실패로 처리하지도 않습니다. 하나의 이벤트에 커밋의 모든 세트, 샤드, 재실행이 포함됩니다. Tuist는 CI에서 `tuist coverage complete`를 실행한 후 이벤트를 전송하며, 실행하지 않을 경우 마지막 결과 수신 후 5분이 지나면 전송합니다. 몇 시간 후 CI를 다시 실행하면 이벤트가 재전송될 수 있으므로, 이미 처리한 커밋을 식별하려면 `git_commit_sha`를 사용하세요.

`object`는 `account_handle`과 `project_handle`, 비교 기준이 된 `git_commit_sha`와 `previous_commit_sha`, 대시보드의 커밋 `url`, 그리고 변경된 첫 100개의 `images`를 포함합니다. 커밋 메시지에 `Amp-Thread-ID` 트레일러가 포함되고 프로젝트가 GitHub 저장소에 연결되어 있는 경우, `amp_thread_id`와 `amp_thread_url`은 변경을 수행한 Amp 스레드를 나타내므로 수신 측에서 이벤트를 해당 스레드로 전달할 수 있습니다.

### 요청 헤더 {#request-headers}

각 요청에는 다음 HTTP 헤더도 포함됩니다.

| 헤더              | 설명                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------- |
| `Content-Type`      | 항상 `application/json`.                                                                    |
| `User-Agent`        | `Tuist-Webhooks/1.0`.                                                                         |
| `Tuist-Event-Id`    | 본문의 `id`와 동일한 UUID - 페이로드를 파싱하기 전에 헤더를 기록할 때 유용합니다.     |
| `Tuist-Event-Type`  | 본문의 `type`과 동일한 문자열                                                            |
| `Tuist-Signature`   | `t={timestamp},v1={hex_digest}` 형식의 HMAC-SHA256 서명 - 아래 참조          |
| `Idempotency-Key`   | `id`와 동일한 UUID. 요청을 큐에 넣는 수신자는 이를 사용하여 재시도를 인식할 수 있습니다.             |

## 웹훅 응답 {#responding}

전송을 승인하려면 엔드포인트에서 `2xx` 상태 코드를 반환해야 합니다. `2xx` 범위를 벗어나는 모든 응답과 연결 실패, 시간 초과 등은 전송 실패로 간주되어 재시도됩니다. Tuist는 `3xx` 응답을 따르지 않으므로 리디렉션하지 않고 정규 URL에서 직접 응답해야 합니다.

핸들러를 **빠르게 유지하세요.**: Tuist는 최대 **10초간 대기합니다.** 응답에 대해. 무거운 작업(다른 API 호출, 데이터베이스 업데이트, 알림 전송)이 있다면 요청을 수락하고 비동기적으로 처리하세요. 빠르게 응답하면 다운스트림 서비스의 일시적인 지연에도 견딜 수 있습니다.

## 서명 검증 {#verify-signature}

엔드포인트 URL을 알게 된 누구나 POST 요청을 보낼 수 있습니다. 서명 시크릿을 사용하면 서버가 Tuist에서 오지 않은 요청을 거부할 수 있습니다.

Tuist는 모든 요청에 대해 다음을 계산합니다.

```
signed_payload = "{timestamp}.{raw_request_body}"
signature      = HMAC-SHA256(signing_secret, signed_payload)
header         = "t={timestamp},v1={hex(signature)}"
```

서버 측에서 검증하려면:

1. `Tuist-Signature` 헤더를 읽고 `t=`(타임스탬프)와 `v1=`(hex 다이제스트) 부분으로 나눕니다.
2. 타임스탬프가 **5분** 이상 서버의 현재 시간과 차이가 나면 요청을 거부합니다. 이렇게 하면 *리플레이 창을* 제한하지만 완전히 차단하지는 않으므로, 아래의 멱등성 처리와 함께 사용해야 합니다.
3. `HMAC-SHA256(signing_secret, "{timestamp}.{raw_body}")`를 다시 계산하고 다음을 사용하여 다이제스트와 비교합니다: **상수 시간**.
4. 페이로드의 `id`(`Tuist-Event-Id` 헤더로도 노출됨)를 기준으로 전달을 중복 제거하세요. 이 ID는 재시도 시에도 유지되므로, 이미 처리한 ID를 저장해 두면 캡처된 요청이 허용 창 내에서 리플레이되는 것을 방지하고 재시도 시 이중 처리를 막을 수 있습니다.

> [!중요] 원본 바디 사용
> 서명은 Tuist가 전송한 바이트를 기반으로 계산됩니다. 검증하기 전에 웹 프레임워크가 JSON을 다시 파싱하고 직렬화하면 다이제스트가 일치하지 않습니다. 원본 바디(예: Rack의 `request.body.read`, Express의 원본 `Buffer`)를 캡처하여 검증기에 전달하세요.

Node.js 참조 검증기입니다. 수신기가 작성된 언어에 따라 동일한 네 단계(헤더 파싱, 타임스탬프 차이 확인, HMAC 재계산, 상수 시간 비교)를 적용하세요:

```javascript
import crypto from "node:crypto";

function verifyTuistSignature(rawBody, header, secret, toleranceSeconds = 300) {
  const parts = Object.fromEntries(
    header.split(",").map((kv) => kv.split("=", 2))
  );
  const timestamp = Number(parts.t);
  const signature = parts.v1;
  if (!timestamp || !signature) return false;

  const drift = Math.abs(Math.floor(Date.now() / 1000) - timestamp);
  if (drift > toleranceSeconds) return false;

  const expected = crypto
    .createHmac("sha256", secret)
    .update(`${timestamp}.${rawBody}`)
    .digest("hex");

  const a = Buffer.from(expected, "hex");
  const b = Buffer.from(signature, "hex");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
```

## 재시도 {#retries}

Tuist는 `2xx`가 아닌 상태를 반환하거나, 시간이 초과되거나, 연결에 실패한 모든 전달을 재시도합니다. 일정은 다음과 같이 고정되어 있습니다:

| 시도 | 전송 전 대기 시간 |
| ------- | ------------------- |
| 1       | (즉시)         |
| 2       | 1분            |
| 3       | 5분           |
| 4       | 30분          |
| 5       | 2시간             |
| 6       | 8시간             |
| 7       | 24시간            |

엔드포인트가 초 단위의 `Retry-After` 헤더와 함께 `429 Too Many Requests`로 응답하면, Tuist는 해당 시간(최대 10분, 헤더가 없으면 1분)만큼 기다린 후 다시 시도하며, 이 대기 시간은 7번의 시도 중 하나로 계산되지 않습니다. 이러한 대기가 30번 발생한 후에는 `429` 응답이 위의 일정을 따릅니다.

7번째 시도에서 실패하면 전달은 영구적으로 실패로 표시됩니다. 모든 시도는 전송된 시점의 타임스탬프로 서명되므로, 재시도 시에도 리플레이 보호 창이 그대로 적용됩니다. 따라서 보호 창을 넓힐 필요가 없습니다.

## 전달 내역 확인 {#inspect-deliveries}

다음에서 엔드포인트를 엽니다: **웹훅** 페이지에서 전송 내역을 확인할 수 있습니다. 상세 페이지에는 다음 정보가 표시됩니다:

- 하나의 **요약 카드** 대상 URL, 마스킹된 서명 시크릿, 구독 중인 이벤트, 생성 날짜를 포함합니다.
- 하나의 **전송 차트** 선택한 시간 범위 내의 누적 합계 및 실패 횟수가 표시됩니다.
- 하나의 **이벤트 테이블** 상태, 이벤트 유형 또는 이벤트 ID로 필터링할 수 있습니다.

![요약 카드와 이벤트 전송 차트를 보여주는 웹훅 엔드포인트 상세 페이지](/images/guides/integrations/webhooks/endpoint-detail.png)

이벤트를 클릭하면 해당 시도에서의 전체 요청과 응답을 확인할 수 있습니다. Tuist가 전송한 정확한 페이로드, 헤더, 업스트림 상태 코드, 응답 본문이 포함됩니다. 이는 여러분의 서버가 수신한 데이터와 동일하므로, 서명 검증 불일치나 업스트림 5xx 오류를 디버깅하는 가장 빠른 방법입니다.

![요약, 요청 헤더 및 본문, 업스트림 응답을 보여주는 웹훅 이벤트 상세 페이지](/images/guides/integrations/webhooks/event-detail.png)

전송 기록은 통합 디버깅 시 참고할 수 있도록 무기한 보관됩니다. 다운스트림 시스템에서 영구적인 사본이 필요한 경우(예: 규정 준수), 수신되는 전송을 자체 인프라에서 캡처하세요.

## 엔드포인트 순환 또는 삭제 {#rotate-or-delete}

두 작업 모두 엔드포인트 행의 케밥 메뉴와 엔드포인트 상세 페이지에서 수행할 수 있습니다.

- **시크릿 순환** - 새로운 서명 시크릿을 생성하고 한 번만 표시합니다. 기존 소비자는 업데이트할 때까지 검증에 실패하므로, 배포와 함께 순환 계획을 세워야 합니다.
- **엔드포인트 삭제** - 엔드포인트를 제거하고 전송을 중지합니다. 이미 기록된 전송 시도는 표준 보관 기간이 만료될 때까지 유지됩니다.

## 보안 참고 사항 {#security}

- 엔드포인트 URL은 HTTPS여야 합니다. Tuist는 평문 대상지로의 전송을 거부합니다.
- Tuist는 각 전송 전에 대상 호스트 이름을 확인하고 루프백, RFC1918, 링크 로컬, ULA 및 클라우드 메타데이터 주소(`169.254.169.254`, `fd00::/8`, ...)를 거부합니다. 이를 통해 잘못 구성된 웹훅이 Tuist 서버가 실행 중인 호스트를 스캔하거나 공격하는 데 사용되는 것을 방지합니다.
- 엔드포인트 URL과 서명 시크릿은 저장 시 암호화됩니다. 베어러 자격 증명으로 간주되어 GDPR/CCPA 데이터 내보내기에서 제외됩니다.
- 서명 시크릿은 정확히 한 번만 표시됩니다. 비밀번호와 같이 취급하여 리포지토리가 아닌 시크릿 관리자에 저장하세요.
