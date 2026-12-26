---
{
  "title": "Rust 코드 커버리지",
  "titleTemplate": ":title · 코드 커버리지 · 기능 · 가이드 · Tuist",
  "description": "Rust 프로젝트의 Cargo 테스트 라인 커버리지를 업로드하고 파일, 패키지, 커밋별로 추적하세요."
}
---
# Rust 코드 커버리지 {#rust-code-coverage}

코드 커버리지는 테스트가 코드의 어떤 줄을 실행했는지 보여줍니다. Tuist는 LLVM의 소스 기반 커버리지를 사용하여 모든 `cargo test` 실행의 라인 커버리지를 측정하고, 커밋의 실행 결과를 프로젝트, 각 패키지, 각 파일에 대해 하나의 수치로 통합합니다. 대시보드의 **코드 커버리지** 페이지에서는 이를 커밋별 및 각 브랜치의 추세로 보여줍니다.

> [!IMPORTANT]
> **요구 사항**
>
> - <.localized_link href="/guides/get-started/rust-project">Rust 프로젝트 설정</.localized_link>을 따르세요.
> - Tuist 4.221.0-rc.1 이상
> - Rust 툴체인의 LLVM 도구(`llvm-tools`). Tuist는 rustup이 관리하는 툴체인에 이를 설치합니다.
> - Git 저장소에 있는 프로젝트

## 설정 {#setup}

### 커버리지 사용 {#turn-coverage-on}

워크스페이스 루트의 `Cargo.toml`에 다음을 추가하세요.:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
```

대신 `tuist.toml`에서 Tuist를 구성하는 경우, `[test_insights.coverage]`에 `upload = true`를 추가하세요.

그런 다음 평소와 같이 테스트를 실행하세요.

```sh
tuist cargo test --workspace
```

Tuist는 `-C instrument-coverage`로 저장소의 크레이트를 빌드하고, 테스트를 실행한 후 테스트 결과와 함께 커버리지를 업로드합니다. 테스트의 출력 및 종료 코드는 변경되지 않습니다. 단일 실행에 대해 설정을 재정의하려면 `TUIST_COVERAGE_UPLOAD=1` 또는 `TUIST_COVERAGE_UPLOAD=0`을 설정하세요..

커버리지는 Tuist가 커버리지를 수집하는 각 실행과 함께 업로드하는 Git 기록에 의존하며, 이를 통해 커밋이 해당 브랜치에 배치됩니다. Git 저장소 외부에서의 실행은 테스트 결과는 업로드하지만 커버리지는 업로드하지 않습니다. 브랜치가 아닌 커밋 체크아웃에서의 실행은 브랜치가 없으므로 커밋을 브랜치에 배치하지 않습니다. Tuist가 인식하지 못하는 CI 시스템에서는 <.localized_link href="/guides/features/test-insights/rust#continuous-integration">지속적 통합</.localized_link>에서 설명하는 대로 `TUIST_GIT_BRANCH`를 사용하여 브랜치 이름을 지정하세요.

### 커버리지 경로 {#coverage-paths}

기본적으로 Tuist는 테스트가 실행되는 저장소의 모든 파일을 측정합니다. 모노레포처럼 저장소에 다른 프로젝트도 포함된 경우, `paths`를 사용하여 커버리지 및 <.localized_link href="/guides/features/selective-testing/rust#monorepos">커버리지 기반 테스트 선택</.localized_link>을 프로젝트에 속한 파일로 제한하세요.:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**", "!crates/generated/**"]
```

`tuist.toml`의 `[test_insights.coverage]`에 `paths`를 추가하세요..

- **패턴.** 루트 `Cargo.toml`의 디렉터리인 워크스페이스 루트를 기준으로 하는 글롭입니다. <.localized_link href="/guides/features/selective-testing/rust#tracked-files">추적된 파일</.localized_link>과 동일합니다. 따라서 `**`는 전체 워크스페이스를 의미하고 `../shared/**`는 형제 디렉터리를 참조합니다. `*`와 `?`는 디렉터리 내에 머물며, `**`는 임의의 개수의 디렉터리와 일치합니다.
- **제외.** `!`로 시작하는 패턴은 일치하는 파일을 제외하며 다른 패턴보다 우선합니다. 제외 항목만 있는 목록은 나머지 모든 파일을 유지합니다.
- **경로 의존성.** `paths`에 제외가 아닌 패턴이 하나 이상 있는 경우, 저장소 내에 있고 워크스페이스 멤버가 아닌 워크스페이스 크레이트의 모든 `path` 의존성의 `src` 디렉터리가 자동으로 추가됩니다. 워크스페이스 멤버는 추가되지 않습니다. 이들은 패턴이 설명하는 프로젝트이기 때문입니다.

`paths` 외부의 파일은 업로드되거나 저장되지 않으므로 어떤 수치, 파일 목록 또는 선택이 읽는 테스트별 기록에도 나타나지 않습니다. 선택은 추적된 파일을 확인하기 전에 `paths` 외부의 변경된 파일을 삭제하므로, Tuist의 기본 추적된 파일은 경로 내부에서만 일치합니다(<.localized_link href="/guides/features/selective-testing/rust#monorepos">모노레포</.localized_link> 참조). `paths`를 생략하면 아무것도 필터링되지 않습니다.

`paths`를 변경해도 커밋이 불완전해지거나 전체 실행이 강제되지 않습니다. 추가한 파일은 이를 측정하는 다음 실행부터 카운트되기 시작합니다.

### 샤드 실행 {#sharded-runs}

<.localized_link href="/guides/features/test-sharding/rust">테스트를 샤딩</.localized_link>하면, 커버리지가 켜진 상태로 실행되는 모든 샤드는 자체 타겟의 커버리지를 보고하며, Tuist는 실행의 샤드를 하나의 수치로 병합합니다. 샤드는 의도적으로 스위트의 일부를 실행하므로 커밋의 커버리지가 불완전해지지 않습니다.

### CI에서 각 커밋 완료 {#complete-each-commit}

커밋의 커버리지는 종종 여러 작업(샤드별 또는 기능 세트별)에서 발생합니다. Tuist는 마지막 작업이 보고된 시점을 알 수 없으므로 이를 직접 알려야 합니다. 커밋에 대한 모든 테스트 작업이 완료되면, 이들에 모두 의존하는 작업에서 다음을 실행하세요.

```sh
tuist coverage complete
```

예를 들어 GitHub Actions의 경우:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

기본적으로 의존하는 작업이 실패하거나 건너뛰어지면 해당 작업도 건너뛰어집니다. `!cancelled()`는 이를 무시하고 실행하므로 실패한 테스트의 커버리지도 계속 보고됩니다. 모든 테스트가 실행되기도 전에 취소된 워크플로의 커밋을 완료해 버리는 `always()`보다 이를 사용하는 것이 좋습니다. 다른 CI 제공업체에서는 테스트 작업의 결과와 관계없이 작업이 실행되도록 설정하세요.

명령은 체크아웃의 `HEAD`, 즉 테스트가 실행된 커밋에서 커밋을 읽습니다. 다른 커밋을 지정하려면 `--commit <sha>`를 전달하세요. 커밋이 완료될 때까지 커버리지는 **진행 중** 으로 표시되며 해당 브랜치의 추세에 포함되지 않습니다.

테스트가 실행된 커밋을 완료하세요. GitHub의 `pull_request` 이벤트에서 이는 `actions/checkout`이 체크아웃하는 병합 커밋을 의미하며, 풀 리퀘스트의 헤드 커밋이 아닙니다. 따라서 테스트 잡에서 해당 커밋을 체크아웃하지 않는 한 `--commit`에 `github.event.pull_request.head.sha`를 전달하지 마세요.

아무것도 커밋을 완료하지 않으면, Tuist는 마지막 업로드 후 2시간이 지나면 커밋을 완료합니다. 이후에 도착한 커버리지도 여전히 집계됩니다. 그때까지 최근 커밋들이 모두 포함했던 스킴이 누락되어 있다면, 해당 커밋은 **불완전**.

## 작동 방식 {#how-it-works}

### Tuist가 측정하는 대상 {#what-tuist-measures}

- **패키지.** 각 Cargo 패키지는 대시보드의 타겟이며 자체 커버리지를 가집니다.
- **제품 코드만.** 통합 테스트, 벤치마크, 예시(`tests/`, `benches/` 및 `examples/` 디렉터리와 해당 종류의 타겟)는 테스트 코드입니다. Tuist는 이를 저장하지만 모든 수치에서는 제외합니다. `#[cfg(test)]` 모듈의 유닛 테스트는 소스 파일의 일부이므로, `cargo llvm-cov`에서와 같이 해당 파일의 줄 수에 포함됩니다..
- **함수.** 각 줄은 바로 위에서 시작되는 함수에 속합니다. 제네릭 함수는 여러 타입으로 인스턴스화되더라도 한 번만 계산됩니다.
- **문서 테스트** 평소와 동일하게 실행되지만 측정되지는 않습니다.

커버리지 범위를 테스트로 지정한 경우(`[test_insights.coverage]`의 `scope = "test"` 또는 `TUIST_TEST_COVERAGE_SCOPE=test`), Tuist는 각 테스트가 실행한 코드도 기록하여 <.localized_link href="/guides/features/selective-testing/rust">커버리지 기반 테스트 선택</.localized_link>에 활용합니다. 테스트를 구분하기 위해 해당 실행에서는 `cargo test -- --exact <name>` 명령과 마찬가지로 테스트 바이너리의 각 테스트를 독립된 프로세스에서 시작하며, 테스트가 패키지에서 실행하는 프로그램(`CARGO_BIN_EXE_<name>`)의 코드도 해당 테스트의 실행으로 집계됩니다. 테스트는 여전히 CPU당 하나 또는 `--test-threads`로 지정한 수까지 병렬로 실행됩니다..

### 건너뛴 테스트 {#skipped-tests}

<.localized_link href="/guides/features/selective-testing/rust">커버리지 기반 테스트 선택</.localized_link>에서 건너뛴 테스트는 이월됩니다. Tuist는 해당 테스트를 건너뛰기로 결정한 이전 실행의 커버리지 정보를 채워 넣으므로 커밋의 수치는 온전히 유지됩니다.

실행 자체의 인수가 테스트 이름 필터, `--skip` 등과 같이 테스트를 제외하는 경우,, `--ignored`, `-p`, `--exclude`, `--lib` 또는 `--test`를 사용하면 커밋의 커버리지는 **불완전**, 아무것도 제외하지 않은 해당 커밋의 다른 실행도 함께 실행되지 않는 한 그렇습니다. 모든 테스트 바이너리가 실행되기 전에 `cargo test`를 중지시키는 실패도 동일한 영향을 미칩니다. 나머지 바이너리를 계속 실행하려면 `--no-fail-fast`를 추가하세요.

일부 테스트는 의도적으로 제외되며 커밋을 불완전하게 만들지 않습니다.

- **<.localized_link href="/guides/features/test-insights/flaky-tests/rust">격리</.localized_link>로 건너뛴 테스트.** 마치 제거된 것처럼 제외되므로, 해당 테스트만 커버한 줄은 커버되지 않은 것으로 계산됩니다.
- **다른 샤드의 타겟**, 테스트를 샤딩할 때.
- **무시된 테스트** (`#[ignore]`), 기본적으로 실행되지 않습니다.

### 커밋되지 않은 변경 사항 {#uncommitted-changes}

추적되는 파일에 커밋되지 않은 변경 사항이 있는 체크아웃에서의 실행은 해당 커밋의 것이 아닌 코드를 측정하므로, 그 커버리지는 커밋에 반영되지 않습니다. 실행 시 경고가 표시되고 변경된 파일 목록이 제공됩니다. CI 작업이 소스 옆에 쓰는 빌드 결과물이나 커버리지 보고서와 같은 파일은 Git이 추적하지 않는 한 변경 사항으로 간주되지 않습니다. 오직 이러한 실행만으로 커밋을 측정한 경우, 해당 커버리지는 **불완전**, 상태가 되며, `tuist coverage complete`가 그 이유를 알려줍니다.

### 완전 및 불완전 커밋 {#commit-status}

대시보드의 각 커밋에는 상태가 있습니다.

| 상태 | 의미 |
| --- | --- |
| 진행 중 | 실행에서 커버리지를 보고했지만, 아직 해당 커밋에 대해 `tuist coverage complete`가 실행되지 않았으며 마지막 업로드가 2시간이 채 되지 않았습니다. |
| 완전 | 해당 커밋 실행의 모든 테스트가 실행되었거나 의도적으로 제외되었습니다. |
| 불완전 | 일부 커버리지를 확인할 수 없으므로 수치는 하한선입니다. |
| 측정되지 않음 | 해당 커밋에 대해 커버리지를 보고한 실행이 없습니다. |

브랜치의 추세에는 완전한 커밋만 포함됩니다.

## 성능 영향 {#performance-impact}

계측된 코드는 약간 더 느리게 실행되며, 테스트당 프로세스를 시작하면 각 테스트에 약간의 오버헤드가 추가됩니다. Tuist는 리포지토리의 크레이트만 계측합니다. 종속성은 일반 빌드와 정확히 동일하게 빌드되며 캐시에서 계속 가져옵니다. Tuist는 대상 디렉터리에 자체 크레이트의 두 변형을 모두 유지하므로, 코드가 변경되지 않는 한 커버리지 포함 및 제외 실행 간 전환 시 다시 빌드하지 않습니다.

## 제한 사항 {#limitations}

- **타겟별 `rustflags`를 사용하는 커스텀 `rustc-wrapper`.** 프로젝트에서 자체 `rustc-wrapper`를 설정하면, Tuist는 대신 Cargo의 `build.rustflags`에 `-C instrument-coverage`를 추가합니다. Cargo 설정 파일의 `target.<triple>.rustflags` 항목이 이를 재정의하므로, 해당 플래그를 직접 추가해야 합니다. 테스트에서 커버리지를 기록하지 않은 실행은 이를 표시합니다.
- **타겟 러너 구성** Tuist는 자체 러너를 통해 테스트 바이너리를 실행합니다. Cargo 설정 파일의 `target.<triple>.runner`가 이를 대체합니다. 실행의 커버리지는 여전히 업로드되지만, Tuist는 어떤 테스트 바이너리가 무엇을 실행했는지 구분할 수 없습니다. `CARGO_TARGET_<TRIPLE>_RUNNER` 환경 변수를 통해 설정된 러너는 각 테스트 바이너리의 커버리지는 유지하지만 각 테스트의 커버리지는 유지하지 않으므로, 이러한 실행은 테스트 선택을 위한 데이터가 기록되지 않습니다.
- **포크 풀 리퀘스트에는 커버리지 없음** 커버리지는 Tuist로 인증된 실행에 대해서만 업로드되며, CI는 일반적으로 포크에서 생성된 풀 리퀘스트에 시크릿과 ID 토큰을 제공하지 않습니다.

## 커버리지 조회 {#querying}

대시보드의 **코드 커버리지** 페이지에는 각 커밋의 수치, 패키지 및 파일, 그리고 각 파일에 포함된 함수가 표시됩니다. 동일한 데이터는 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 서버</.localized_link>를 통해 에이전트에서도 확인할 수 있습니다..
