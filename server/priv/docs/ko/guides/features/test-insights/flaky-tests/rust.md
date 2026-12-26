---
{
  "title": "Rust 불안정한 테스트",
  "titleTemplate": ":title · 불안정한 테스트 · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "CI 기록을 사용하여 불안정한 Cargo 테스트를 감지하고 조사합니다."
}
---
# Rust 불안정한 테스트 {#rust-flaky-tests}

Tuist는 일관성 없는 Cargo 테스트 결과를 감지하고 다음에서 조사할 수 있도록 도와줍니다: **테스트 → 불안정한 테스트**.

> [!IMPORTANT]
> **요구 사항**
>
> - <.localized_link href="/guides/features/test-insights/rust">Rust 테스트 인사이트</.localized_link> 구성.

## 불안정한 테스트 감지 작동 방식 {#how-it-works}

Tuist는 동일한 커밋에 대한 CI 실행을 비교합니다. 한 번의 실행에서는 통과하고 다른 실행에서는 실패하는 테스트는 불안정한 테스트로 표시될 수 있습니다. Tuist가 인식하지 못하는 CI 시스템에서는 실행이 CI 실행으로 인식되도록 `CI=true`를 설정하세요: <.localized_link href="/guides/features/test-insights/rust#continuous-integration">지속적 통합</.localized_link> 참조.

일반적인 명령을 통해 각 실행을 보고합니다:

```sh
tuist cargo test --workspace
```

Cargo는 실패한 테스트를 자동으로 재시도하지 않습니다. 동일한 커밋에서 CI 작업을 다시 실행하면 교차 실행 감지를 위한 또 다른 결과를 제공할 수 있습니다.

<!-- @snippet: ./_managing -->

## 불안정한 테스트 격리 {#quarantining}

테스트 세부 정보 페이지에서 테스트를 무음 처리하거나 건너뛰거나, 다음에서 격리를 구성하세요: **자동화**. 다음 `tuist cargo test`는 프로젝트의 현재 격리 상태를 가져옵니다:

- **무음 처리됨** 테스트는 계속 실행되어 실제 결과를 보고하지만, 실패해도 명령이 실패하지는 않습니다. 다른 테스트 실패, 컴파일 오류, 충돌 및 불완전한 결과는 여전히 정상적으로 실패 처리됩니다.
- **건너뜀** 테스트는 실행에서 제외되고 격리된 건너뛰기로 보고됩니다. 일치 항목에는 패키지, 타겟, Rust 모듈 경로 및 테스트 이름이 포함되므로 이름이 유사한 테스트는 독립적으로 유지됩니다.

무음 처리는 선택한 워크스페이스 패키지 및 기능을 유지하며, 무음 처리된 타겟이 실패한 후에도 선택한 모든 타겟을 실행합니다. 건너뛰기 격리에는 하나의 선택된 패키지가 필요합니다. 다중 패키지 워크스페이스 명령 대신 `tuist cargo test -p store`를 사용하세요. Tuist는 명령을 좁히면 Cargo의 통합 종속성 기능이 변경될 수 있으므로 다중 패키지 건너뛰기를 거부합니다.

격리는 <.localized_link href="/guides/features/test-sharding/rust">샤딩된 Cargo 실행</.localized_link>에도 적용됩니다. Tuist가 상태를 가져올 수 없는 경우 경고하고 격리 없이 실행하며, 실패는 억제되지 않습니다. 의도적으로 격리 없이 실행하려면:

```sh
TUIST_TEST_SKIP_QUARANTINE=1 tuist cargo test --workspace
```

### 제한 사항 {#limitations}

- 적용에는 표준 libtest 하네스와 캡처된 기본 출력이 필요합니다. quiet, verbose, 대체 형식 또는 캡처되지 않은 출력을 사용하는 명령은 격리를 적용해야 할 때 실패합니다.
- 타겟 속성이 모호한 경우 `-p <package>`를 사용하여 정확한 워크스페이스 패키지를 선택하세요. 사용자 지정 하네스, 패키지/타겟 이름 글롭 및 해결되지 않은 패키지 선택은 지원되지 않습니다.
- 독테스트도 무음 처리하거나 건너뛸 수 있지만, Rustdoc의 테스트 필터링은 모든 가능한 예제 이름 쌍을 구별할 수 없습니다. 예제를 건너뛰면 활성화된 예제도 건너뛰어지거나 부분적인 독테스트 제외에 `--exact`를 사용하는 경우, Tuist는 건너뛴 예제를 실행하거나 활성화된 테스트를 조용히 생략하는 대신 진단과 함께 실패합니다. 조사하는 동안에는 위의 오버라이드를 사용하세요.

## 새 테스트 스트레스 테스트 {#stress-testing-new-tests}

Tuist는 새로운 Cargo 테스트에 스트레스 테스트를 수행하지 않습니다. Cargo 테스트 필터를 사용하여 조사하는 동안 실패한 테스트를 반복하세요:

```sh
tuist cargo test -p store rejects_invalid_token
```

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
