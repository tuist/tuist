---
{
  "title": "Struo",
  "titleTemplate": ":title · 선택적 테스팅 · 기능 · 가이드 · Tuist",
  "description": "이전 실행의 테스트별 코드 커버리지를 사용하여 변경 사항이 영향을 미칠 수 없는 Struo 테스트를 건너뜁니다."
}
---
# Struo 선택적 테스팅 {#selective-testing-for-struo}

Struo는 이미 빌드 그래프에서 테스트를 선택합니다. 변경 사항이 발생하면 이에 의존하는 테스트 타겟이 실행됩니다. Tuist를 사용하면 `struo test --coverage-selection`을 통해 이를 더 좁힐 수 있습니다. 최근 전체 실행 이후의 변경 사항이 각 선택된 타겟의 테스트 중 어디까지 영향을 미치는지 각 테스트가 기록한 코드 커버리지를 바탕으로 Tuist에 확인하고, 해당 테스트만 실행합니다.

## 요구 사항 {#requirements}

- Struo 4.4.0 이상
- <.localized_link href="/guides/features/test-code-coverage/struo">코드 커버리지</.localized_link>를 선택 범위를 좁히려는 테스트 타겟에 대해 켭니다(`coverage_per_test = True`)
- 러너가 한 번에 정확히 하나의 테스트만 수락하는 테스트 타겟(테스트별 커버리지를 지원하는 모든 타겟 유형에 해당)
- `origin` 원격 저장소가 포함된 Git 리포지토리의 워크스페이스를 기준으로, 깨끗한 체크아웃 상태에서 워크스페이스 루트에서 Struo를 실행합니다. 워크스페이스는 모노레포의 개별 제품과 같이 리포지토리의 하위 디렉터리일 수 있습니다
- **충분히 자주 전체 테스트 실행** 전체 테스트 실행은 기준점이 되며, 선택적 실행은 커밋 기록에서 가장 가까운 기준점과 비교하여 기준점이 없는 그래프 선택 테스트를 모두 실행합니다. 프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>이 어떤 CI 실행을 기준으로 삼을지 결정합니다. 기본적으로 기본 브랜치의 모든 실행이 기준점이 됩니다.

## 설정 {#setup}

모든 브랜치에서 동일한 명령어 실행:

```sh
struo test --all --coverage-selection
```

프로젝트의 <.localized_link href="/guides/features/selective-testing#branch-rules">브랜치 규칙</.localized_link>은 각 실행이 테스트 대상을 축소할지 전체를 실행할지, 그리고 각 테스트의 실행 내역을 기록하여 베이스라인으로 설정할지를 결정합니다.

> [!WARNING]
> **`--coverage-report`는 브랜치 규칙을 재정의합니다**
>
> `--coverage-report` 실행은 프로젝트의 브랜치 규칙과 관계없이 항상 모든 테스트를 실행하고 기준점을 기록합니다. 특정 작업만 의도적으로 다르게 동작하도록 설정할 때 사용합니다.

`--all`을 사용하면 기준선 이후의 모든 변경 사항이 대상이 됩니다. Struo는 그래프에서 타겟을 선택한 다음 각 타겟의 테스트에 대해 Tuist에 확인합니다. `--changed-path`를 사용할 때는 Struo가 자체 diff와 비교하므로 전달하는 경로가 전체 변경 사항이어야 합니다.

```sh
struo test --changed-path crates/core/src/palette.rs --coverage-selection
```

`coverage_per_test`이 없는 타겟은 좁혀지지 않습니다. 그래프에서 선택되면 항상 그렇듯이 전체가 실행됩니다.

### 이식 가능한 계획 {#portable-plans}

한 머신에서 결정하고 다른 곳에서 실행하려면 대신 계획을 내보내세요. 포터블 계획은 범위가 각 타겟의 전체 검색을 포함해야 하므로 전체 타겟만 제거합니다.

```sh
struo query test-plan --changed-path lib/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json
```

계획 파일은 추적되는 입력 외부나 gitignore된 디렉터리에 보관하세요. `--shards <count>`를 추가하여 실행할 내용이 남아 있는 타겟만 대상으로 하는 <.localized_link href="/guides/features/test-sharding/struo">호스팅된 샤드 실행</.localized_link>을 계획할 수 있습니다.

## 작동 방식 {#how-it-works}

결정을 내리기 전에 Struo는 Tuist가 아직 가지고 있지 않은 커밋, 체크아웃된 브랜치의 헤드, 그리고 커밋의 파일을 Tuist가 이미 알고 있는 커밋으로부터의 Git 원시 diff로 업로드합니다. 그런 다음 Tuist는 커밋 기록에서 가장 가까운 기준선을 찾아 두 커밋 자체를 diff하고 각 타겟을 결정합니다. diff가 Tuist에서 발생하므로 Tuist가 기록을 확인한 경우에만 얕은 복제가 작동합니다. Struo는 결정한 내용을 표준 오류에 출력합니다.

```text
Struo: coverage-based test selection: 5 of 231 tests selected, 226 skipped
```

- **정확한 배치.** Struo는 타겟의 나머지 테스트를 배치당 정확히 하나의 테스트씩 실행하며, 모든 테스트가 건너뛰어진 타겟은 제외합니다. 그래프 선택은 여전히 어떤 타겟이 후보인지 결정합니다.
- **항상 실행되는 항목.** 신규 테스트, 직전 실행에서 실패한 테스트, Struo가 추적할 수 없는 프로세스를 시작하는 등 커버리지가 기록되지 않은 테스트는 항상 실행됩니다. 변경된 테스트 파일은 타겟 전체가 아닌 해당 테스트를 실행한 스위트만 실행합니다. Rust 테스트의 스위트는 `tuist cargo test`에서의 모듈 경로와 같습니다: `theme::tests::palette`는 `theme::tests` 스위트의 `palette` 테스트입니다..
- **범위.** 각 타겟은 동일한 범위의 실행(컬렉터, 툴체인, 테스트 구성)에 대해 결정됩니다. 이 중 어느 하나라도 변경되면 처음부터 다시 시작하지만, 소스를 편집하거나 테스트를 추가하는 것은 영향을 주지 않습니다.
- **보고.** 결정된 각 타겟은 자체 테스트 실행으로 보고되며 결정 사항에 연결되므로, 실행의 **선택적 테스팅** 탭에는 각 테스트의 결정 사항과 그 이유가 표시되며, 프로젝트의 **테스트 선택** 페이지에는 시간 경과에 따른 건너뛰기 비율이 표시됩니다. 전체가 건너뛰어진 타겟은 테스트 없는 실행으로 보고됩니다.

때때로 커버리지가 적용되지 않을 수 있습니다. 이 경우 타겟의 그래프 선택 테스트가 모두 실행되며 Struo가 그 이유를 알려줍니다. 이는 최근 기준선이 없거나, 추적된 파일이 변경되었거나, Tuist가 체크아웃된 커밋의 파일이나 비교할 기준선 파일을 가지고 있지 않을 때 발생합니다(`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Struo: coverage-based test selection not applied to cargo_core_unit_tests: tracked_file_changed (Cargo.lock)
```

선택 기능으로 인해 실행이 실패하지는 않습니다. Tuist에 연결할 수 없거나 체크아웃에 커밋되지 않은 변경 사항이 있는 경우 경고와 함께 그래프에서 선택된 모든 테스트가 실행됩니다.

### 추적된 파일 {#tracked-files}

일부 파일은 커버리지에 표시되지 않으면서 테스트에 영향을 미칩니다. 이러한 파일 중 하나가 변경되면 해당 파일과 관련된 타겟의 모든 테스트가 실행됩니다.

- **워크스페이스 전체**: Struo가 그래프를 로드하기 위해 읽는 파일(예: `struo.star`, 로드하는 Starlark 파일, 타겟 종류가 읽는 매니페스트(Cargo 워크스페이스의 경우 `Cargo.toml` 및 `Cargo.lock`)), 그리고 타겟 종류가 선언하는 워크스페이스 파일(예: `rust-toolchain.toml` 및 `.cargo/config.toml`).
- **타겟별**: 타겟의 `coverage_sources` 외부에 있는 매니페스트, 데이터 파일, 함수가 없는 Rust 파일 등 커버리지 기록이 없는 입력은 추적되지 않습니다. 타겟의 테스트 파일도 추적 대상이 아닙니다. 각 테스트의 커버리지는 자신이 실행한 테스트 파일을 명시합니다.

파일이 모든 테스트를 실행하게 만들지 않으려면 타겟의 입력에서 제거하거나 `coverage_sources`로 이동하거나, `struo.star`의 `test_selection`로 제외합니다. 동일한 호출로 직접 파일을 추가할 수도 있습니다:

```python
# Changing these runs every test, on top of the files Struo tracks.
# A leading "!" excludes files, Struo's included.
test_selection(tracked_files = ["crates/core/migrations/**", "!docs/**"])
```

패턴은 워크스페이스 루트를 기준으로 하며 `*`를 사용합니다., `**`, `?` 및 `[...]`. 리포지토리 루트 하위에 있는 워크스페이스에서는 Struo가 워크스페이스 디렉터리를 접두사로 추가하므로, Tuist가 이를 리포지토리 경로와 매칭합니다.

### 커버리지 경로 {#coverage-paths}

여러 제품을 포함하는 저장소에서 `struo.star`의 `coverage(paths = ...)`는 선택 범위를 이 워크스페이스와 관련된 파일로 제한합니다. 이 범위를 벗어난 변경된 파일은 테스트를 선택하지 않으며 추적된 파일과 일치하지 않으므로, 다른 제품의 `mise.toml`을 편집해도 테스트가 실행되지 않습니다:

```python
coverage(paths = ["crates/**", "Cargo.toml", "Cargo.lock", "!crates/*/tests/fixtures/**"])
```

앞에 `!`가 붙으면 제외되며, 제외 규칙이 우선합니다. `paths`가 없으면 저장소의 모든 파일이 포함됩니다. 동일한 패턴은 <.localized_link href="/guides/features/test-code-coverage/struo">코드 커버리지</.localized_link>와 함께 저장되는 파일을 제한합니다..

Tuist는 실행 시 각 목록에 대해 최대 1,000개의 패턴을 허용합니다. 추적된 파일의 경우 이 수에는 Struo가 추가하는 타겟 입력이 포함됩니다. 목록이 1,000개에 도달하면 Struo는 경고를 출력하고 구성한 패턴을 우선적으로 유지한 채 나머지는 삭제합니다. 실행의 **설정** 탭에 동일한 경고가 표시됩니다. 삭제된 패턴과 일치했던 파일의 변경 사항은 더 이상 모든 테스트를 실행하지 않습니다.

> [!NOTE]
> **제한 사항**
>
> - 선택은 근사치입니다. 커버리지는 테스트가 실행하는 코드만 확인합니다. 실제 입력이 픽스처, 리소스, 네트워크 또는 환경인 테스트는 커버리지 대상 코드가 변경되지 않아도 실패할 수 있으므로, 기본 브랜치에서의 전체 실행이 중요합니다.
> - Rust 테스트 파일은 테스트가 실행한 코드를 통해서만 테스트의 증거에 도달합니다. 상수나 `mod` 선언만 포함된 테스트 파일은 아무런 증거에 도달하지 않으므로, 이를 변경해도 아무것도 선택되지 않습니다. 중요한 경우 `test_selection(tracked_files = ...)`으로 추적합니다.
> - 각 테스트는 테스트별 정확한 필터를 사용하는 것처럼 자체 프로세스에서 실행됩니다. 다른 테스트가 프로세스에 남긴 상태에 의존하는 테스트는 단독으로 실행된 것처럼 동작합니다.
> - 선택적 실행은 베이스라인이 되지 않으며 자체 커버리지를 보고하지 않습니다. Tuist의 <.localized_link href="/guides/features/test-code-coverage/struo">코드 커버리지</.localized_link>는 건너뛴 테스트의 커버리지를 베이스라인에서 이어받아 커밋의 수치가 온전하게 유지됩니다.
> - **예상 절약 시간** Test Selection 페이지에서 건너뛴 테스트의 소요 시간을 합산합니다. Rust 테스트는 타겟이 `report_time = False`로 설정되지 않는 한 각자의 시간을 보고하며, 시간을 보고하지 않는 테스트는 아무것도 추가하지 않습니다.
