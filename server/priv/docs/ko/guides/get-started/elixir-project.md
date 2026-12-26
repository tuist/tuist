---
{
  "title": "Elixir 프로젝트",
  "titleTemplate": ":title · 시작하기 · 가이드 · Tuist",
  "description": "Elixir 의존성 캐싱, 빌드 및 테스트 인사이트, 불안정한 테스트 감지, 선택적 테스트 샤딩을 위해 Tuist를 한 번만 설정하세요."
}
---
# Elixir 프로젝트 {#elixir-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/elixir-project
```

:::

Tuist를 한 번만 설정하면 `mix compile`과 `mix test`를 계속 사용할 수 있습니다. `tuist_ex` Hex 패키지는 지원되는 의존성을 캐싱하고 빌드 및 테스트 실행 결과를 대시보드에 보고합니다.

## 사전 요구 사항

- Mix로 빌드된 Elixir 1.18 이상 버전의 Elixir 프로젝트.
- Tuist 계정.

## Tuist 설정 {#set-up-tuist}

`https://tuist.dev/mcp`에서 사용자 자격으로 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">Tuist MCP 엔드포인트</.localized_link>에 연결합니다. `list_accounts`을 호출하고 `can_create_projects: true`로 대상 계정을 선택합니다. 새 팀 계정이 필요한 경우, 합의된 `handle`로 `create_organization`을 호출합니다. 기존 프로젝트를 재사용하려면 `list_projects`를 호출하거나, `create_project`을 `account_handle`와 함께 호출합니다, `project_handle` 및 `build_system: "mix"`을 지정한 다음 `get_project`로 확인합니다. 계정이나 프로젝트 생성, Mix 통합 모두 Tuist CLI를 필요로 하지 않습니다. 대시보드도 대안으로 사용할 수 있습니다.

MCP 설정에는 사용자 인증과 프로젝트 생성 권한이 필요합니다. 읽기 전용 워크스페이스 ID나 빌드/CI 토큰으로는 부족합니다. <.localized_link href="/guides/get-started#account-and-project">계정 설정 단계</.localized_link>에서는 사용자 동의, 헤드리스 인증, 워크스페이스 신뢰에 대해 설명합니다. MCP 로그인은 Mix를 인증하지 않습니다. 아래 설명에 따라 승인된 워크로드 ID 또는 범위 지정된 `TUIST_TOKEN`을 별도로 제공해야 합니다.

`mix.exs`의 의존성에 패키지 추가:

<!-- @snippet: ../_tuist-ex-dependency -->

패키지를 가져오고 프로젝트를 구성합니다.

```bash
mix deps.get
mix tuist.setup --project account/project
```

설정 시 프로젝트 핸들로 `mix.exs`를 업데이트하고, 의존성 캐싱을 활성화하며, 컴파일 및 테스트 별칭을 설치합니다. 다른 설정과 Phoenix의 데이터베이스 설정 같은 표준 테스트 준비 과정은 유지됩니다. 커스텀 별칭을 안전하게 통합할 수 없는 경우, 파일을 변경하지 않고 중단됩니다.

업데이트된 `mix.exs`를 커밋하여 팀과 CI가 동일한 설정을 사용하도록 합니다. 복사할 스크립트나 평가 코드가 없습니다. 승인된 `TUIST_TOKEN`이나 지원되는 OpenID Connect ID가 제공되면 로그인을 건너뛰고 컴파일과 테스트가 자동으로 인증됩니다. 제공된 자격 증명 없이 대화형으로 사용하려면 기본적으로 브라우저를 여는 `mix tuist.login`을 실행합니다. 이메일/비밀번호 로그인 및 CI 자격 증명에 대해서는 <.localized_link href="/guides/install-hex-package#authenticate">인증</.localized_link>을 참조하세요.

이제 평소 사용하던 명령어를 실행합니다.

```bash
mix compile
mix test
```

빌드는 **빌드**, 테스트 실행은 **테스트**, 의존성 캐시 활동은 **Mix 캐시**. 이것은 세 가지 모두에 대한 공유 설정입니다. 불안정한 테스트 감지는 보고된 실행을 사용하며, 재시도 및 CI 샤딩은 선택 사항입니다.

### MCP를 통한 검증 {#verify}

`account_handle`과 `project_handle`로 `list_mix_builds`를 호출한 다음, 반환된 `build_id`로 `get_mix_build`를 호출합니다. 동일한 계정/프로젝트에 대해 `list_test_runs`를 호출하고 반환된 `test_run_id`로 `get_test_run`을 호출합니다. 새 ID, 타임스탬프, 커밋 및 Mix 환경을 이 실행과 일치시킵니다. 보고서를 읽을 수 있게 되는 데 시간이 걸릴 수 있으므로, 빌드를 다시 제출하기보다는 제한된 시간 내에 읽기를 재시도하세요. no-op 컴파일은 보고서를 생성하지 않을 수 있습니다.

보고는 실패 시 개방(fail-open)됩니다. 성공적인 `mix test`는 테스트가 통과되었음을 증명할 뿐, Tuist가 보고서를 수락했다는 것을 증명하지는 않습니다. 보고서가 누락된 경우 `TUIST_DEBUG=1`을 사용하고 비밀을 출력하지 않고 선택한 프로젝트 및 빌드 자격 증명을 확인합니다. 의도적으로 실패하는 일회용 테스트가 실패로 보고되는지 확인한 다음 복원하고 더 새로운 성공적인 실행을 검증합니다. 만료되거나 거부된 자격 증명은 브라우저 자동화로 폴백하는 것이 아니라 갱신이나 적절한 권한이 필요합니다.

빌드 세부 정보에서 `local_hits`,, `remote_hits`, `misses`가 구분됩니다. 이미 최신 상태인 출력물이나 로컬 스냅샷은 원격 전송을 증명하지 않습니다. 팀의 공유 캐시를 지우지 않고 <.localized_link href="/guides/features/cache/elixir#see-your-cache-hits">캐시 검증 단계</.localized_link>를 따르세요. 이러한 보고서 읽기에는 MCP로 충분하며, [HTTP API](https://tuist.dev/api/docs) 를 대안으로 사용할 수 있습니다.

## 의존성 캐싱

Tuist는 의존성 목록 없이 지원되는 Hex 및 Git 의존성을 자동으로 선택합니다. 캐시 미스 시 정상적으로 컴파일하여 결과를 저장하고, 캐시 히트 시 복원합니다. 네이티브/커스텀 컴파일 및 로컬 의존성은 Mix에 남아 있습니다.

컴파일은 재현 가능해야 합니다. 추가 컴파일 시간 입력을 선언하고 모델링되지 않은 입력이나 필수 부작용이 있는 의존성을 제외하세요. 지원되는 입력, 캐시 검증 및 커스터마이징에 대해서는 <.localized_link href="/guides/features/cache/elixir">Elixir 캐시</.localized_link>를 참조하세요.

## 빌드 인사이트

빌드 시간, 파일 간의 의존성 그래프, 그리고 이 둘이 시간에 따라 어떻게 변하는지는 빌드 그래프를 최적화하고 컴파일이 이루어지는 환경에서 사용 가능한 모든 코어를 최대한 활용하는 데 필요한 정보를 제공합니다.

`compile` 별칭이 설정되면 Tuist는 모든 빌드를 보고합니다. 소요 시간, 경고 및 오류, 각 파일의 컴파일 시간, 그리고 의존하는 파일들입니다. 다음 **빌드** `mix compile` 실행 후 대시보드에서 열어서 확인하세요.

## 테스트 인사이트

Tuist는 모든 `mix test` 실행에서 모든 테스트의 결과와 소요 시간을 기록하므로, 테스트 스위트가 시간에 따라 어떻게 변하는지 확인하고, 느리거나 더 느려진 테스트를 찾으며, CI에서 실행이 실패한 이유를 이해할 수 있습니다. 다음 항목에서 확인할 수 있습니다. **테스트** 대시보드에서 모듈, `describe` 블록, 테스트 단위까지 세분화하여 확인할 수 있습니다.

## 불안정한 테스트

불안정한 테스트는 동일한 코드에서도 통과와 실패를 반복합니다. Tuist는 CI에서 동일한 커밋에서 실패했다가 통과한 테스트를 불안정한 테스트로 표시합니다. 실패한 테스트를 자동으로 재시도하도록 설정하여 한 번의 실행에서 이를 감지할 수도 있습니다.

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

재시도에서 통과한 테스트는 불안정한 테스트로 보고되며 실행은 성공으로 처리됩니다.  **불안정한 테스트** 페이지에 목록이 표시됩니다.

## 테스트 샤딩

테스트 샤딩은 테스트 스위트를 CI 러너에 분산합니다. Tuist는 이전 실행에서 각 테스트 파일에 소요된 시간을 기준으로 샤드를 균형 있게 배분하며, 프로젝트를 한 번만 컴파일하고 해당 빌드를 모든 러너와 공유합니다. 하나의 명령어로 샤드를 계획할 수 있습니다.

```bash
mix tuist.test.build --shard-max 4
```

각 러너는 `TUIST_SHARD_INDEX`가 설정된 상태에서 할당된 샤드를 실행하며, 결과는 대시보드에 단일 테스트 실행으로 집계됩니다.

```bash
TUIST_SHARD_INDEX=0 mix test
```

## 팀과 함께하기

인사이트는 프로젝트에 연결된 사람 수에 따라 그 효과가 배가됩니다. 대시보드의 계정 설정에서 팀원을 조직에 초대하고 <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>(Google, Okta, Microsoft)을 설정하여, 사람마다 일일이 `mix tuist.login`을 실행할 필요 없이 클릭 한 번으로 온보딩을 완료하세요.

CI에서는 개인 로그인을 사용하지 마세요. GitHub Actions와 CircleCI는 OpenID Connect를 통해, Bitrise는 <.localized_link href="/guides/server/authentication#bitrise">신뢰 정책</.localized_link>을 통해 인증할 수 있습니다. 다른 제공업체에서는 스코프가 지정된 `TUIST_TOKEN`을 설정하고, <.localized_link href="/guides/install-hex-package#authenticate">CI 인증 단계</.localized_link>를 따르세요..
