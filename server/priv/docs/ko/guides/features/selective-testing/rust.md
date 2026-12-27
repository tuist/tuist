---
{
  "title": "Rust",
  "titleTemplate": ":title · 선택적 테스팅 · 기능 · 가이드 · Tuist",
  "description": "이전 실행의 테스트별 코드 커버리지를 사용하여 변경 사항이 영향을 미치지 않는 Cargo 테스트를 건너뜁니다."
}
---
# Rust를 위한 선택적 테스팅 {#selective-testing-for-rust}

`tuist cargo test`는 변경 사항이 영향을 미치지 않는 테스트를 건너뛸 수 있습니다. 최근 전체 실행 이후 변경된 사항이 이전 실행에서 각 테스트가 기록한 코드 커버리지를 기반으로 Tuist에 어떤 테스트에 영향을 줄 수 있는지 확인하고, 해당 테스트만 실행합니다.

## 요구 사항 {#requirements}

- <.localized_link href="/guides/get-started/rust-project">Rust 프로젝트 설정</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/rust">코드 커버리지</.localized_link>를 CI 실행에 대해 켭니다. 모든 테스트를 실행하는 작업은 각 테스트의 커버리지도 기록하며, 이것이 모든 실행이 선택하는 기준입니다.
- Rust의 표준 테스트 하네스(libtest)를 사용한 테스트, 기본 캡처 출력 사용
- Git 저장소에 있는 프로젝트
- **충분히 자주 진행되는 전체 테스트 실행** 모든 테스트를 실행한 결과가 기준선이 되며, 선택적 실행은 커밋 기록의 최근 결과와 비교합니다. Tuist CLI 4.221.0-rc.1 이상에서는 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>이 어떤 CI 실행을 기준으로 삼을지 결정합니다. 기본적으로는 기본 브랜치의 모든 실행이 기준이 됩니다. 이전 버전에서는 다음과 같이 직접 설정해야 합니다. [모든 테스트 직접 실행하기](#running-every-test-yourself) 설명합니다.

## 설정 {#setup}

워크스페이스 루트의 `Cargo.toml`에서 커버리지 옆에 커버리지 전략을 설정합니다.

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

대신 `tuist.toml`에서 Tuist를 구성하는 경우, `[selective_testing]`을 추가하고 `strategy = "coverage"`를 설정합니다.

그런 다음 평소와 같이 테스트를 실행합니다.

```sh
tuist cargo test --workspace
```

로컬 실행은 Tuist가 없을 때와 마찬가지로 모든 테스트를 실행합니다. 로컬에서도 선택적 테스트를 사용하려면 `local = true`를 추가합니다.:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`)는 설정과 관계없이 한 번의 실행에 대한 로컬 선택을 켜거나 끕니다.

### CI의 브랜치 규칙 {#branch-rules-on-ci}

CI에서 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에 따라 각 실행이 테스트를 선택할지 모든 테스트를 실행할지, 그리고 각 테스트가 실행한 내용을 기록할지 결정되므로 모든 브랜치에서 동일한 `tuist cargo test`가 작동합니다. 기본적으로 기본 브랜치의 실행은 모든 테스트를 실행하고 해당 증거를 새로 고쳐야 할 때 각 테스트가 실행한 내용을 기록하며, 다른 모든 브랜치는 테스트를 선택합니다. 다음 위치에서 규칙을 변경할 수 있습니다. **프로젝트 설정 → 테스트 선택** 대시보드에서 변경할 수 있습니다. <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>에는 기본 브랜치에 직접 푸시하는 팀, 릴리스 브랜치 및 병합 큐에 대한 예제가 있습니다.

이 규칙에는 Tuist CLI 4.221.0-rc.1 이상이 필요합니다. 이전 버전에서는 CI의 모든 실행이 테스트를 선택하므로, 다음과 같이 모든 테스트를 직접 실행해야 합니다. [모든 테스트 직접 실행하기](#running-every-test-yourself) 설명합니다.

### 추적 파일 {#tracked-files}

테스트가 읽는 픽스처나 리소스처럼 일부 파일은 커버리지에 표시되지 않으면서 테스트에 영향을 미칩니다. 이러한 파일들을 `tracked_files`에 워크스페이스 루트 기준의 글롭(glob)으로 나열하세요. 하나라도 변경되면 모든 테스트가 실행됩니다. `!`로 시작하는 패턴은 Tuist가 기본적으로 추적하는 파일을 포함하여 파일을 제외합니다.

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **기본값은 어디서나 매칭되며, 사용자 패턴은 워크스페이스 내에서 매칭됩니다**
>
> - **Tuist의 기본값** 저장소의 모든 깊이에서 매칭됩니다: `Cargo.toml`, `Cargo.lock`, 빌드 스크립트(`build.rs`), Cargo 구성 파일(`.cargo/config`, `.cargo/config.toml`) 및 툴체인 핀(`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock`는 워크스페이스의 잠금 파일, 그 위에 있는 모든 디렉터리의 잠금 파일, 그리고 저장소의 다른 모든 프로젝트의 잠금 파일과 매칭됩니다.
> - **사용자 패턴**, 제외 사항이 포함되며, 워크스페이스 루트 기준입니다. 워크스페이스가 `cli/`에 있는 경우, `tests/fixtures/**`는 `cli/tests/fixtures/**`를 추적하고, `!**/*.md`는 `cli/` 아래의 Markdown 파일 추적만 중지합니다.
>
> 따라서 제외 사항이 다른 프로젝트의 파일이 기본값과 매칭되는 것을 막을 수 없습니다. 이 경우 [커버리지 경로](#monorepos) 를 사용하세요.

### 모노레포 {#monorepos}

기본 추적 파일은 모든 깊이에서 매칭되므로, 다른 프로젝트를 포함하는 저장소에서 다른 프로젝트의 `Cargo.lock`이나 `mise.toml`이 변경되면 모든 테스트가 실행됩니다. <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">커버리지 경로</.localized_link>를 사용하여 프로젝트에 속한 파일을 지정하세요.:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

`tracked_files`와 마찬가지로 패턴은 워크스페이스 루트 기준입니다. Tuist는 두 단계로 이를 적용합니다.

1. **먼저 경로를 확인합니다.** 경로 외부의 변경된 파일은 제외됩니다. 이 파일들은 어떤 테스트도 선택하지 않으며 모든 테스트를 실행하지도 않습니다.
2. **남은 파일에 대한 추적 파일 매칭.** Tuist의 기본값을 포함한 추적 파일 패턴이 남은 변경된 파일과 매칭됩니다.

`paths`는 어떤 기본값도 비활성화하지 않습니다. 기본값이 참조할 파일을 결정합니다. `paths = ["**"]`로 설정된 `cli/` 워크스페이스에서 `server/mise.toml`이 변경되면 첫 번째 단계에서 제외되지만, `cli/Cargo.lock`의 변경 사항은 여전히 기본 `**/Cargo.lock` 패턴과 일치하여 모든 테스트를 실행합니다. 자체 파일 중 하나에 대한 추적을 중지하려면 `!` 패턴을 다음에 추가하세요. [`tracked_files`](#tracked-files).

저장소 내 워크스페이스의 `path` 종속성의 `src` 디렉터리는 자동으로 경로에 추가됩니다. 경로 외부의 코드를 실행하는 테스트는 해당 코드가 변경될 때 선택되지 않으므로, 테스트가 실행하는 공유 코드를 나열하세요. `paths`가 없으면 전체 저장소가 대상이 됩니다.

### 모든 테스트 직접 실행하기 {#running-every-test-yourself}

> [!WARNING]
> **이 설정은 브랜치 규칙을 재정의합니다**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` 및 커버리지 구성의 `scope`는 프로젝트의 브랜치 규칙이 결정하는 내용보다 우선합니다. 규칙을 무시하는 4.221.0-rc.1 이전의 Tuist CLI와 함께 사용하거나, 특정 작업이 의도적으로 다르게 동작하도록 만들 때 사용합니다.

기본 브랜치의 CI 작업과 같이 모든 테스트를 실행해야 하는 실행에 대해 `--no-selective-testing`(또는 `TUIST_TEST_SELECTIVE_TESTING=0`)을 사용하여 선택을 끕니다.).

#### 각 테스트가 실행한 내용 기록하기 {#recording-what-each-test-executed}

Tuist는 각 테스트가 실행한 코드를 기준으로 선택하며, 이는 테스트 범위로 지정된 커버리지를 실행할 때만 기록됩니다. 자체 범위가 없으면 브랜치 규칙이 이를 선택합니다. 이전 CLI에서는 커버리지 전략이 설정된 경우 테스트 범위가 기본적으로 적용되며, 선택을 끄는 실행에서도 마찬가지입니다. 해당 실행의 커버리지 단독으로 보고하려면 실행 범위로 지정합니다.

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

각 스코프는 각 테스트를 자체 프로세스에서 실행합니다. 실행 스코프는 각 테스트가 실행한 내용 기록만 중단합니다. `TUIST_TEST_COVERAGE` (`1`/`0`)은 커버리지를 켜거나 끄고 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`)은 설정과 관계없이 단일 실행에 대한 범위를 설정하므로, CI가 기본 브랜치에서만 기록하도록 할 수 있습니다:

| 실행의 동작 | 명령어 |
| --- | --- |
| 모든 테스트를 실행하고 각 테스트가 실행한 내용을 기록합니다(기본 브랜치) | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| 모든 테스트를 실행하고 커버리지를 보고합니다 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| 테스트를 선택하고, 커버리지를 보고하며, 각 테스트가 실행한 내용을 기록합니다 | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| 테스트를 선택하고 커버리지를 보고합니다 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| 커버리지 없이 테스트를 선택합니다 | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

명령어는 설정에서 커버리지가 켜져 있다고 가정합니다(`upload = true`); `TUIST_TEST_COVERAGE=1`은 꺼져 있을 때 실행에 대해 커버리지를 켭니다.

기록 없이 선택만 수행하는 실행은 결과에 이를 표시합니다. 이는 Tuist의 선택 기준을 갱신하지 않습니다. 통과한 테스트는 다음에도 동일한 기록을 기반으로 다시 선택되며, 마지막 기록 실행 이후 추가된 테스트는 항상 실행됩니다. 커버리지 없는 실행은 테스트 실패 시 이후 선택을 위한 흔적도 남기지 않습니다. 기본 브랜치에서는 기록 실행을 유지하세요. 기록을 갱신하고 선택 과정에서 놓친 부분을 포착해 줍니다.

## 작동 방식 {#how-it-works}

`tuist cargo test`는 자체 테스트 러너를 통해 테스트 바이너리를 실행합니다. 커버리지가 켜져 있거나 선택적 테스팅이 바이너리의 일부 테스트를 건너뛸 때, 해당 바이너리의 각 테스트를 자체 프로세스에서 실행하여 기록되는 커버리지가 해당 테스트 하나에 귀속되도록 합니다. 실행 전에 Tuist에게 변경 사항이 어떤 테스트에 영향을 미칠 수 있는지 묻고, 결정된 내용을 출력합니다.

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Tuist가 선택하지 않은 테스트는 Cargo가 이름 필터로 제외된 테스트를 보고하는 방식과 마찬가지로 필터링된 것으로 보고됩니다. 건너뛴 테스트 목록은 길이에 관계없이 Cargo의 명령줄에 전달되지 않습니다.
- 새 테스트, 마지막 실행에서 실패한 테스트, 변경된 테스트 파일의 테스트, 그리고 기록된 커버리지가 없는 테스트는 항상 실행됩니다.
- 문서 테스트는 항상 실행됩니다. 커버리지를 기록하지 않기 때문에 Tuist는 해당 테스트가 무엇에 의존하는지 알 수 없습니다.
- 테스트 이름 필터, `--skip`, `--ignored` 및 `--include-ignored`는 Cargo와 마찬가지로 먼저 적용됩니다. 종료 코드, 출력 순서 및 fail-fast 동작은 `cargo test`와 동일하게 작동합니다..
- 선택은 동일한 타겟 트리플의 실행과 비교됩니다. `TUIST_SCHEME`으로 레이블이 지정된 실행은 동일한 레이블을 가진 실행과 비교됩니다.
- <.localized_link href="/guides/features/test-sharding/rust">테스트 샤딩</.localized_link>을 사용하면, 계획 명령(`tuist cargo test --no-run --shard-*`)이 한 번 선택하고 선택된 항목이 있는 테스트 타겟만 계획하며, 모든 샤드는 나머지를 건너뜁니다.
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">격리된 테스트</.localized_link>는 이전과 마찬가지로 계속 음소거되거나 건너뛰어집니다.

때때로 커버리지가 적용되지 않아 모든 테스트가 실행되며, 실행 종료 시 경고 메시지로 그 이유가 표시됩니다. 이는 최근 기준선이 없거나, `Cargo.toml`과 같이 모든 테스트에 영향을 줄 수 있는 파일이 변경되었을 때, `Cargo.lock`, 빌드 스크립트 또는 [추적되는 파일](#tracked-files), 또는 Tuist에 체크아웃된 커밋의 파일이나 비교할 기준선이 없을 때 발생합니다(`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

체크아웃된 환경의 커밋되지 않은 변경 사항도 변경으로 간주되며, 이로 인해 모든 테스트가 실행될 경우 경고 메시지에 최대 5개까지 나열됩니다. 어떤 테스트의 커버리지도 포함하지 않고 어떤 패턴도 추적하지 않는 변경된 파일은 테스트를 선택하지 않습니다. 선택적 테스팅은 실행을 실패하게 만들지 않습니다. Tuist에 연결할 수 없으면 경고와 함께 모든 테스트가 실행됩니다.

테스트 실행의 **선택적 테스팅** 탭에서는 각 테스트의 결정 사항과 그 이유, 그리고 변경된 파일을 보여줍니다.

> [!NOTE]
> **제한 사항**
>
> - 선택은 Tuist가 테스트 출력을 읽을 수 있는 명령에만 적용됩니다. quiet(`-q`), verbose(`-v`), 대체 형식(`--format json`, `--message-format`), 캡처되지 않은 출력(`--nocapture`, `--show-output`) 및 필터, `--skip` 외의 테스트 하네스 옵션을 사용하면 모든 테스트가 실행됩니다., `--exact`, `--ignored`, `--include-ignored`, `--test-threads` 및 `--color` 옵션을 사용하면 모든 테스트가 실행됩니다. 사용자 지정 테스트 하네스(`harness = false`)가 있는 타겟은 항상 전체가 실행됩니다.
> - Cargo 구성 파일(`target.<triple>.runner`)이나 `CARGO_TARGET_<TRIPLE>_RUNNER`를 통해 설정한 자체 타겟 러너가 Tuist의 러너를 대체하며, 모든 테스트가 실행됩니다.
> - 커버리지가 켜져 있거나 선택적 테스팅이 바이너리의 일부 테스트를 건너뛸 때, 각 테스트는 `--exact`를 테스트마다 사용하는 것처럼 자체 프로세스에서 실행됩니다. 동일한 바이너리의 다른 테스트가 프로세스에 남긴 상태(정적 카운터 등)에 의존하는 테스트는 마치 단독으로 실행된 것처럼 동작합니다.
> - 커버리지는 테스트가 실행하는 코드만 감지하며, 여기에는 `CARGO_BIN_EXE_<name>`과 같이 패키지에서 시작하는 프로그램도 포함됩니다. 실제 입력이 픽스처, 리소스, 네트워크 또는 환경인 테스트는 커버리지에 포함된 코드가 변경되지 않아도 실패할 수 있으므로 기본 브랜치에서의 전체 실행이 중요합니다.

> [!TIP]
> **테스트 커버리지**
>
> 선택적 실행의 커버리지 보고서는 건너뛴 테스트를 제외합니다. Tuist의 <.localized_link href="/guides/features/test-code-coverage/rust">코드 커버리지</.localized_link>는 대신 이전 실행에서 해당 커버리지를 이어받아 커밋에 대한 수치가 온전히 유지되도록 합니다.
