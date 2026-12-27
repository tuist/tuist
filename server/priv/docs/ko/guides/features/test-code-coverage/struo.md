---
{
  "title": "Struo 코드 커버리지",
  "titleTemplate": ":title · 코드 커버리지 · 기능 · 가이드 · Tuist",
  "description": "Struo 테스트 타겟의 라인 커버리지와 각 테스트가 실행한 코드를 업로드하여 파일별, 타겟별, 커밋별로 추적하세요."
}
---
# Struo 코드 커버리지 {#struo-code-coverage}

코드 커버리지는 테스트가 코드의 어떤 라인을 실행했는지 보여줍니다. Struo는 타겟의 각 테스트를 격리된 환경에서 측정하고 실행한 모든 타겟의 커버리지를 업로드하며, Tuist는 커밋의 실행 결과를 프로젝트, 각 타겟, 각 파일에 대해 하나의 수치로 통합합니다. 대시보드의 **코드 커버리지** 페이지에서는 커밋별 및 각 브랜치의 추이로 이를 보여줍니다.

> [!중요]
> **요구 사항**
>
> - <.localized_link href="/guides/get-started/struo-project">Struo 시작하기</.localized_link>를 완료하고, `infrastructure(...)` 호출로 Tuist 프로젝트를 설정하세요.
> - Struo 4.4.0 이상
> - 테스트별 커버리지를 지원하는 테스트 타겟 종류(다음 참조: [지원되는 타겟](#supported-targets))
> - `origin` 원격 저장소가 있는 Git 저장소 내에 워크스페이스를 구성하고, 워크스페이스 루트에서 Struo를 실행합니다. 워크스페이스 루트는 저장소의 하위 디렉터리일 수 있습니다.

## 설정 {#setup}

### 타겟의 커버리지 활성화 {#turn-coverage-on}

`struo.star`에서 측정하려는 테스트 타겟에 `coverage_per_test = True`를 설정하고, 커버리지를 집계할 제품 소스를 `coverage_sources`에 나열하세요.:

```python
cargo_workspace(
    name = "Crates",
    srcs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml", "crates/*/src/**/*"],
    manifest = "Cargo.toml",
    lockfile = "Cargo.lock",
    coverage_per_test = True,
    coverage_sources = ["crates/*/src/**/*.rs"],
)
```

Cargo, SwiftPM, Xcode, Nx, Turborepo와 같은 워크스페이스 종류는 생성한 테스트 타겟으로 옵트인 설정을 전달합니다. Cargo 워크스페이스는 생성된 각 테스트에 대해 테스트 바이너리가 컴파일하는 `coverage_sources`만 전달하므로, 하나의 목록으로 전체 워크스페이스를 설명할 수 있습니다.

`coverage_sources`는 타겟의 커버리지를 측정하는 기준 범위입니다. 이 범위를 벗어나는 파일은 업로드되지 않으며, 선택적 테스팅에서 테스트를 건너뛰는 데 사용되지도 않습니다. 테스트 코드는 이 범위에서 제외하세요.

동일한 저장소에 있는 다른 제품의 파일을 저장된 커버리지에서 제외하려면, `struo.star`의 `coverage(paths = ...)` 호출에 이 워크스페이스의 파일을 나열하세요. 패턴은 워크스페이스 루트를 기준으로 하며, 앞에 `!`를 붙이면 제외됩니다. Tuist는 저장소 루트 기준으로 파일 이름을 지정하므로, `luft/`에 있는 워크스페이스는 `luft/crates/core/src/lib.rs`로 보고합니다.:

```python
coverage(paths = ["crates/**", "!crates/*/tests/fixtures/**"])
```

### 전체 실행 보고 {#report-a-full-run}

모든 테스트를 실행하고 커버리지를 보고합니다.

```sh
struo test --all --coverage-report
```

Struo는 측정된 타겟의 각 테스트를 자체 프로세스에서 실행하고, 타겟의 기본 수집기를 사용해 커버리지를 수집한 후, 각 타겟당 하나의 실행 결과를 커버리지 및 각 테스트가 실행한 코드와 함께 Tuist에 게시합니다. `--all`을 사용하면 다른 빌드 시스템에서 `tuist coverage complete`가 하는 것처럼 커밋의 커버리지를 완료로 표시하므로, 커밋이 **코드 커버리지** 페이지에 나타납니다. 테스트의 출력 및 종료 코드는 변경되지 않으며, 보고 문제에 대해서는 경고만 출력되고 실행이 실패하지 않습니다.

기본 브랜치의 모든 커밋에 대해 실행하세요. 이 전체 실행 결과는 <.localized_link href="/guides/features/selective-testing/struo">커버리지 기반 테스트 선택</.localized_link>이 비교하는 기준선이 됩니다.

## 지원되는 타겟 {#supported-targets}

`coverage_per_test`는 Go, pytest, RSpec, Minitest, Jest, Vitest, Rust libtest, JVM 및 Android 호스트 테스트, ExUnit, CTest, Zig, Bazel, ShellSpec, Apple 호스트 테스트 번들에서 사용할 수 있습니다. 각 종류에 대한 참고 사항은 [Struo 문서](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) 에 수집기 및 필수 조건이 나열되어 있습니다. 예를 들어 Rust 테스트는 툴체인의 `llvm-tools` 구성 요소가 필요하며, Linux에서는 `strace`도 필요합니다..

## 작동 방식 {#how-it-works}

### Tuist가 저장하는 내용 {#what-tuist-stores}

- **타겟.** 각 Struo 테스트 타겟은 대시보드의 타겟이 되며 자체 커버리지를 가집니다. 실행의 스코프는 버전이 지정된 범위(`struo.coverage.v2.<digest>`)로, 타겟의 수집기와 구성을 식별하므로 동일한 방식으로 측정된 실행끼리만 비교됩니다.
- **라인.** 각 파일의 실행 가능한 라인과 각 라인이 실행된 횟수, 그리고 측정된 커밋 시점의 파일 Git blob이 포함됩니다.
- **함수.** LLVM 기반 수집기(Rust)의 경우, 각 파일의 함수와 첫 번째 라인, 호출 횟수, 커버된 라인이 포함됩니다. 이름은 디맹글링되며, 제네릭 함수는 `tuist cargo test`에서와 같이 어떤 타입으로 인스턴스화되든 한 번만 계산됩니다. 어떤 테스트에서도 호출되지 않은 함수도 0%로 표시됩니다.
- **테스트별 증거.** 각 테스트가 실행한 파일로, <.localized_link href="/guides/features/selective-testing/struo">테스트 선택</.localized_link>이 이를 기준으로 결정합니다. Rust의 경우 실행된 테스트 파일(`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`)이 포함됩니다. 이들은 `tuist cargo test`에서와 같이 라인 없이 테스트 코드로 저장되며, 커버리지 수치에서는 제외됩니다.

대용량 보고서는 오브젝트 스토리지로 전송됩니다. 서버의 인라인 임계값을 초과하는 커버리지나 증거는 Tuist가 서명한 URL로 압축되어 업로드되며, 실행 결과는 데이터 자체 대신 업로드 경로를 참조합니다.

### Git 히스토리 {#git-history}

각 보고 실행 시 Tuist의 기록 범위 내에 있는 커밋, 체크아웃된 브랜치의 헤드, 그리고 커밋 파일이 업로드됩니다. 파일은 Tuist가 이미 알고 있는 커밋에 대한 Git 원본 diff 또는 첫 커밋의 전체 트리로 전송되므로, 커밋 하나당 몇 킬로바이트만 소모됩니다. 이 과정을 통해 커밋이 브랜치에 매핑되며, Tuist가 선택을 위해 커밋을 비교할 수 있습니다.

### 커버리지가 보고되지 않는 경우 {#when-coverage-isnt-reported}

Struo는 변경 사항이 없는 커밋에서 전체 타겟을 측정한 실행의 커버리지만 보고합니다.

- **실패한 테스트.** 실패가 포함된 실행은 커버리지를 게시하지 않습니다.
- **커밋되지 않은 변경 사항.** 추적 중인 파일에 커밋되지 않은 변경 사항이 있는 체크아웃은 해당 커밋의 코드가 아닌 코드를 측정하므로, 커버리지가 보고되지 않습니다.
- **부분 실행.** 일부 테스트로 범위를 좁혀 실행하면, 좁혀진 대상에 대해서는 아무것도 보고하지 않습니다.
- **선택적 실행.** `--coverage-selection` 실행은 실행한 테스트와 결정 사항만 보고하고 커버리지는 보고하지 않습니다. 건너뛴 테스트의 커버리지는 Tuist가 기준선에서 그대로 가져옵니다.

무시되거나 Struo가 추적할 수 없는 프로세스를 시작하는 테스트는 자체 커버리지가 없습니다. 해당 대상의 나머지 부분은 여전히 보고되지만, 해당 테스트만 실행하는 코드 줄은 커버된 것으로 계산되지 않으며 <.localized_link href="/guides/features/selective-testing/struo">테스트 선택</.localized_link> 시 항상 실행됩니다. Struo는 이에 해당하는 테스트 수를 출력합니다. 측정할 수 있는 테스트가 없는 대상은 아무것도 보고하지 않습니다.

## 커버리지 조회 {#querying}

대시보드의 **코드 커버리지** 페이지에는 각 커밋의 커버리지 수치와 타겟, 파일, 그리고 각 파일에 포함된 함수가 표시됩니다. 동일한 데이터는 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 서버</.localized_link>를 통해 에이전트에서도 확인할 수 있습니다..
