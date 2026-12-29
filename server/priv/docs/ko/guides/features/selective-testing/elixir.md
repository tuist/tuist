---
{
  "title": "Elixir",
  "titleTemplate": ":title · 선택적 테스팅 · 기능 · 가이드 · Tuist",
  "description": "이전 mix test --cover 실행에서 각 테스트가 실행한 코드를 기반으로, Elixir 프로젝트에서 변경 사항이 영향을 미칠 수 없는 테스트는 건너뜁니다."
}
---
# Elixir를 위한 선택적 테스팅 {#selective-testing-for-elixir}

Hex 패키지를 사용하면 변경 사항이 영향을 미치지 않는 테스트를 건너뛸 수 있습니다. `mix test`가 실행되기 전, 최근 전체 실행 이후의 변경 사항이 도달할 수 있는 테스트를 이전 실행에서 각 테스트가 실행한 코드를 기반으로 Tuist에 문의하고, 해당 테스트만 실행합니다.

## 필수 조건 {#requirements}

- `mix test`를 패키지를 통해 라우팅하는 <.localized_link href="/guides/get-started/elixir-project">공유 Elixir 설정</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/elixir">코드 커버리지</.localized_link>를 CI 실행 시 `--cover` 또는 `coverage: [enabled: true]` 옵션과 함께 사용하면, 모든 테스트를 실행하는 과정에서 각 테스트가 실행한 코드도 기록되며, 이는 모든 실행이 선택하는 기준이 됩니다.
- Git 리포지토리에 있는 프로젝트
- **적절한 빈도의 전체 테스트 실행** 모든 테스트 실행은 기준선이 되며, 선택적 실행은 커밋 기록의 최근 기준선과 비교합니다. Hex 패키지 1.8.0 이상을 사용하는 경우, 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>이 어떤 CI 실행이 기준선이 될지 결정합니다. 기본적으로는 기본 브랜치의 모든 실행이 기준선이 됩니다. 이전 버전을 사용하는 경우, 다음과 같이 직접 설정해야 합니다. [모든 테스트 직접 실행하기](#running-every-test-yourself) 설명합니다.

## 설정 {#setup}

`mix.exs`의 `tuist` 옵션에서 커버리지 전략을 설정하고 커버리지를 활성화하세요.:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true]
    ]
  ]
end
```

그런 다음 테스트를 실행합니다.

```sh
mix test
```

로컬 `mix test`는 Tuist가 없을 때와 마찬가지로 모든 테스트를 실행합니다. 로컬에서도 선택적 테스팅을 사용하려면 `local: true`를 설정하세요.:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, local: true],
      coverage: [enabled: true]
    ]
  ]
end
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`은 프로젝트 설정과 관계없이 한 번의 실행에 대해 로컬 선택적 테스팅을 켜고, `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0`은 끕니다. 테스트를 건너뛴 실행은 출력에서 건너뛴 테스트 수를 표시합니다.

### CI의 브랜치 규칙 {#branch-rules-on-ci}

CI에서 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>은 각 실행이 테스트를 선택할지 모두 실행할지, 그리고 각 테스트가 실행한 내용을 기록할지 결정하므로, 모든 브랜치에서 동일한 `mix test`가 작동합니다. 기본적으로 기본 브랜치의 실행은 모든 테스트를 실행하고 해당 증거를 새로 고쳐야 할 때 각 테스트가 실행한 내용을 기록하며, 다른 모든 브랜치는 테스트를 선택합니다. 다음 위치에서 규칙을 변경하세요. **프로젝트 설정 → 테스트 선택** 대시보드에서 변경하세요. <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에는 기본 브랜치로 직접 푸시하는 팀, 릴리스 브랜치 및 병합 큐에 대한 예시가 포함되어 있습니다.

이 규칙에는 Hex 패키지 1.8.0 이상이 필요합니다. 이전 버전에서는 CI의 모든 실행이 선택하므로, 다음과 같이 모든 테스트를 직접 실행해야 합니다. [모든 테스트 직접 실행하기](#running-every-test-yourself) 설명합니다.

### 추적 파일 {#tracked-files}

테스트가 읽는 fixture처럼 커버리지에 표시되지 않으면서 테스트에 영향을 미치는 파일이 있습니다. 추적된 파일이 변경되면 모든 테스트가 실행됩니다. Tuist는 기본적으로 리포지토리의 모든 깊이에서 다음 파일들을 추적합니다.

- `mix.exs` 및 `mix.lock`
- `config/**` 및 `test_helper.exs`
- `priv/repo/migrations/**`, 마이그레이션이 모든 데이터베이스 테스트가 실행되는 스키마를 변경하므로
- `.tool-versions`, `mise.toml` 및 `.mise.toml`

`mix.exs`를 기준으로 하는 glob 형태로 `tracked_files`에 직접 추가할 수 있습니다. `!`로 시작하는 패턴은 Tuist가 기본적으로 추적하는 파일을 포함한 모든 파일을 제외합니다.

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, tracked_files: ["test/fixtures/**", "!config/dev.exs"]],
      coverage: [enabled: true]
    ]
  ]
end
```

> [!NOTE]
> **기본값은 어디에서나 매칭되며, 사용자 패턴은 프로젝트 내에서 매칭됩니다**
>
> - **Tuist의 기본값** 저장소의 모든 깊이에서 일치: `**/mix.lock`은 프로젝트, 그 위의 모든 디렉터리, 저장소 내 다른 모든 프로젝트의 `mix.lock`과 일치합니다.
> - **사용자 패턴**, 제외 사항까지 모두 `mix.exs`가 있는 디렉터리를 기준으로 합니다. `server/`에 있는 프로젝트의 경우, `test/fixtures/**`는 `server/test/fixtures/**`를 추적하고, `!**/mise.toml`은 `server/` 하위의 `mise.toml` 파일 추적만 중지합니다.
>
> 따라서 제외 사항만으로는 다른 프로젝트의 파일이 기본값과 매칭되는 것을 막을 수 없습니다.  [커버리지 경로](#monorepos) 를 사용하세요.

### 모노레포 {#monorepos}

기본 추적 파일은 모든 깊이에서 매칭되므로, 다른 프로젝트를 포함하는 리포지토리에서는 다른 프로젝트의 `mix.lock`이나 `mise.toml`이 변경되어도 모든 테스트가 실행됩니다. <.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">커버리지 경로</.localized_link>를 사용하여 프로젝트에 속한 파일을 지정하세요.:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, paths: ["**", "../shared/**"]]
    ]
  ]
end
```

Tuist는 두 단계로 이를 적용합니다.

1. **먼저 경로.** 경로 외부의 변경된 파일은 제외됩니다. 이러한 파일은 테스트를 선택하지 않으며 전체 테스트를 실행하지도 않습니다.
2. **남은 파일에 대한 추적 파일.** Tuist의 기본값을 포함한 추적 파일 패턴이 남은 변경 파일과 매칭됩니다.

`paths`는 기본값을 비활성화하지 않으며, 기본값이 참조할 파일을 결정합니다. `server/` 디렉터리의 프로젝트에서 `paths: ["**"]`로 설정한 경우, 첫 단계에서 `atlas/mise.toml`의 변경은 제외되지만, `server/mise.toml`의 변경은 여전히 기본 `**/mise.toml` 패턴과 일치하여 모든 테스트를 실행합니다. 자체 파일 중 하나에 대한 추적을 중지하려면 `!` 패턴을 추가하세요. [`tracked_files`](#tracked-files).

리포지토리 내부의 경로 종속성의 `lib` 및 `priv` 디렉터리는 자동으로 경로에 추가됩니다. 경로 외부의 코드를 실행하는 테스트는 해당 코드가 변경될 때 선택되지 않으므로, 테스트가 실행하는 공유 코드를 나열해야 합니다. `paths`가 없으면 전체 리포지토리가 대상에 포함됩니다.

### 모든 테스트 직접 실행하기 {#running-every-test-yourself}

> [!WARNING]
> **이 설정은 브랜치 규칙을 재정의합니다**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE`와 `coverage`의 `scope`는 프로젝트의 브랜치 규칙보다 우선합니다. 규칙을 무시하는 1.8.0 이전의 Hex 패키지와 함께 사용하거나, 특정 작업이 의도적으로 다르게 동작하도록 만들 때 사용하세요.

기본 브랜치의 CI 작업과 같이 모든 테스트를 실행해야 하는 실행에 대해서는 `TUIST_TEST_SELECTIVE_TESTING=0`을 사용하여 선택적 테스팅을 끕니다..

#### 각 테스트가 실행한 코드 기록하기 {#recording-what-each-test-executed}

Tuist는 각 테스트가 실행한 코드를 기준으로 선택하며, 이는 테스트 범위로 지정된 커버리지가 있는 실행에서만 기록됩니다. 자체 범위를 지정하지 않으면 브랜치 규칙이 이를 결정합니다. 이전 Hex 패키지에서는 커버리지 전략이 설정된 경우 선택적 테스팅을 끄는 실행에서도 기본적으로 커버리지 범위가 테스트로 지정됩니다. 해당 실행의 커버지만 보고하려면 범위를 실행으로 지정하세요.

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, scope: :run]
    ]
  ]
end
```

기록 시 테스트 모듈을 한 번에 하나씩 실행하므로, 샤딩하지 않으면 기록하는 실행에 더 오랜 시간이 걸립니다. 반면 실행 범위로 지정하면 테스트 스위트의 동시성을 유지할 수 있습니다. `TUIST_TEST_COVERAGE` (`1`/`0`)은 커버리지를 켜거나 끄고, `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`)은 설정과 관계없이 한 번의 실행에 대한 범위를 설정하므로, CI가 기본 브랜치에서만 기록할 수 있습니다.

| 실행의 동작 | 명령어 |
| --- | --- |
| 모든 테스트를 실행하고 각 테스트가 실행한 코드를 기록합니다(기본 브랜치) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 모든 테스트를 실행하고 커버리지를 보고합니다 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 선택하고, 커버리지를 보고하며, 각 테스트가 실행한 코드를 기록합니다 | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 선택하고 커버리지를 보고합니다 | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 커버리지 없이 선택합니다 | `TUIST_TEST_COVERAGE=0 mix test` |

명령어는 설정에서 커버리지가 켜져 있다고 가정하며(`coverage: [enabled: true]` 또는 `--cover` 전달), 명시적인 `--cover`는 항상 커버리지를 수집합니다.

기록 없이 선택만 하는 실행은 출력에 이를 표시합니다. Tuist가 선택하는 기준을 갱신하지 않으므로, 통과한 테스트는 다음에도 동일한 기록을 기반으로 다시 결정되고, 마지막 기록 실행 이후 추가된 테스트는 항상 실행됩니다. 커버리지 없는 실행은 테스트가 실패할 때 이후 선택을 위한 기록도 남기지 않습니다. 기본 브랜치에서 기록 실행을 유지하세요. 기록을 갱신하고 선택에서 누락된 부분을 포착합니다.

## 작동 방식 {#how-it-works}

모든 `mix test` 실행은 테스트를 실행하기 전에 Tuist에게 변경 사항이 어떤 테스트에 영향을 미칠 수 있는지 묻고, 결정된 내용을 출력합니다.

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- 선택된 테스트가 없는 테스트 모듈은 실행에서 제외됩니다. 다른 모듈 내부에서는 Tuist가 선택하지 않은 테스트가 필터를 통해 제외됩니다.
- 새 테스트, 마지막에 실패한 테스트, 변경된 테스트 파일의 테스트, 그리고 기록된 커버리지가 없는 테스트는 항상 실행됩니다.
- <.localized_link href="/guides/features/test-sharding/elixir">테스트 샤딩</.localized_link>과 함께, `mix tuist.test.build`는 한 번만 선택하고 선택된 테스트만 계획하며, 모든 샤드는 해당 테스트만 실행합니다.
- 격리된 테스트는 이전과 마찬가지로 계속 건너뜁니다.
- 엄브렐라 루트는 선택되지 않습니다. 각 애플리케이션 내부에서 선택을 실행하세요.

때때로 커버리지가 적용되지 않아 모든 테스트가 실행되며, 출력에 그 이유가 표시됩니다. 이는 최근 기준선이 없거나, [추적되는 파일](#tracked-files)  가 변경되었거나, Tuist에 체크아웃된 커밋의 파일이나 비교할 기준선 파일이 없는 경우(`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

어떤 테스트의 커버리지에도 포함되지 않고 어떤 패턴으로도 추적되지 않는 변경된 파일은 테스트를 선택하지 않습니다. 선택 과정은 실행을 실패하게 만들지 않습니다. Tuist에 연결할 수 없는 경우 경고와 함께 모든 테스트가 실행됩니다.

테스트 실행의 **선택적 테스팅** 탭에서는 각 테스트의 결정과 이유, 변경된 파일을 표시하며, **구성** 탭에는 실행에 사용된 모든 추적 파일 패턴이 표시됩니다.

> [!NOTE]
> **제한 사항**
>
> 커버리지는 테스트가 실행하는 코드만 확인합니다. 실제 입력이 픽스처, 데이터베이스, 네트워크 또는 환경인 테스트는 커버리지 대상 코드가 변경되지 않아도 실패할 수 있으므로, 기본 브랜치에서 전체 실행을 수행하는 것이 중요합니다.

> [!TIP]
> **테스트 커버리지**
>
> 선택적 실행은 건너뛴 테스트를 제외합니다. Tuist의 <.localized_link href="/guides/features/test-code-coverage/elixir">코드 커버리지</.localized_link>는 이전 실행에서 해당 커버리지를 이월하므로, 커밋에 대한 수치가 온전하게 유지됩니다.
