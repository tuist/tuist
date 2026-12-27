---
{
  "title": "Rust 테스트 샤딩",
  "titleTemplate": ":title · 테스트 샤딩 · 기능 · 가이드 · Tuist",
  "description": "과거 테스트 소요 시간을 사용하여 Cargo 테스트 타겟을 CI 워커에 분산합니다."
}
---
# Rust 테스트 샤딩 {#rust-test-sharding}

Tuist는 과거 타겟 소요 시간을 사용하여 Cargo 테스트 타겟을 CI 워커에 분산합니다. 유닛 테스트 타겟, 통합 테스트 타겟, 각 라이브러리의 doctest는 별도의 모듈입니다. 하나의 타겟 내 테스트는 함께 유지됩니다.

> [!중요]
> **요구 사항**
>
> - <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link>를 구성하고 계획 작업과 워커에서 CLI를 인증합니다.
> - 워크스페이스에서 `-p <package>`를 사용하여 하나의 패키지를 선택합니다. 다중 패키지 샤딩은 지원되지 않습니다.
> - 모든 작업에서 동일한 리비전, Rust 툴체인, 패키지 선택, 기능, 테스트 필터를 사용합니다.

## 계획 생성 {#create-a-plan}

테스트를 실행하지 않고 타겟을 컴파일하고 나열하려면 `--no-run`에 샤드 수를 추가합니다.

```sh
TUIST_SHARD_REFERENCE=my-ci-run tuist cargo test -p store --no-run --shard-max 4
```

명령어는 `shard_plan_id`와 0부터 시작하는 `shards` 배열이 포함된 JSON을 출력합니다. GitHub Actions에서는 `shard-plan-id`와 `shards`를 `GITHUB_OUTPUT`에 기록합니다. 명시적 참조가 없으면 Tuist는 지원되는 CI 환경에서 참조를 유추합니다.

| 옵션 | 설명 |
| --- | --- |
| `--shard-max N` | 최대 샤드 수 |
| `--shard-min N` | 최소 샤드 수 |
| `--shard-total N` | 사용 가능한 타겟까지의 정확한 수 |
| `--shard-max-duration N` | 밀리초 단위의 타겟 최대 샤드 소요 시간 |

`--shard-total`만 사용하거나 `--shard-min`과 `--shard-max`를 결합합니다. 과거 소요 시간이 없으면 플래너는 기본 타겟 추정치를 사용합니다. 샤드 옵션이 없는 일반 `--no-run`은 빌드 전용 명령으로 유지됩니다.

## 각 샤드 실행 {#execute-each-shard}

각 워커에서 계획 ID와 샤드 인덱스를 설정한 다음 동일한 Cargo 테스트 인수를 사용합니다.

```sh
TUIST_SHARD_PLAN_ID=<plan-id> TUIST_SHARD_INDEX=0 tuist cargo test -p store
```

대신 계획 ID를 전달하는 대신 `TUIST_SHARD_REFERENCE`를 계획 작업의 참조로 설정합니다. Tuist는 할당을 가져와서 해당 타겟만 실행하도록 Cargo에 요청합니다. 유효하지 않거나 호환되지 않는 할당은 모든 테스트를 실행하는 대신 명령을 실패시킵니다. 빈 할당은 테스트를 실행하지 않습니다. 워커의 결과는 Test Insights에서 계획에 연결되며, <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">격리</.localized_link>는 각 샤드 내에서 적용됩니다.

## 제한 사항 {#limits}

이것은 타겟 수준 샤딩이며, 일회성 빌드 배포가 아닙니다. 각 워커는 소스 체크아웃이 필요하며 자체 타겟을 빌드합니다. <.localized_link href="/guides/features/cache/rust">Cargo 컴파일 캐시</.localized_link>는 적절한 컴파일 출력을 재사용할 수 있습니다. Tuist는 테스트 실행 파일을 업로드하거나 다른 Rust 테스트 러너를 요구하지 않습니다.

샤딩에는 선택된 하나의 패키지가 필요합니다. 다중 패키지 명령을 좁히면 Cargo의 통합 의존성 기능이 변경될 수 있으므로, Tuist는 다른 기능 그래프로 테스트를 실행하는 대신 이를 거부합니다. 다중 패키지 샤딩이 지원될 때까지 각 패키지를 별도로 계획합니다.

샤딩에는 표준 libtest 하네스와 캡처된 기본 출력이 필요합니다. Quiet, verbose, alternate-format, uncaptured-output, custom-harness 명령은 거부됩니다. Cargo가 타겟을 고유하게 식별할 수 없는 경우 `-p <package>`로 정확한 워크스페이스 패키지를 선택합니다. 의존성 패키지, 버전 한정 선택기, 패키지/타겟 이름 글로브, Cargo의 nightly `-C` 옵션은 샤딩에 지원되지 않습니다. 계획과 실행 간에 테스트 선택을 동일하게 유지합니다.
