---
{
  "title": "Bazel 불안정한 테스트",
  "titleTemplate": ":title · 불안정한 테스트 · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "불안정한 Bazel 테스트를 감지하고 실패를 뮤트하며 격리된 대상을 건너뜁니다."
}
---
# Bazel 불안정한 테스트 {#bazel-flaky-tests}

> [!IMPORTANT]
> **필수 조건**
>
> - `tuist bazel setup`을 통해 구성된 <.localized_link href="/guides/features/test-insights/bazel">Bazel 테스트 인사이트</.localized_link>.

<!-- @snippet: ./_intro -->

## 불안정한 테스트 감지 방식 {#how-it-works}

Tuist는 Bazel의 `test.xml` 보고서에 있는 개별 테스트 케이스를 사용하여, CI에서 재시도 간 그리고 동일한 커밋과 대상 선택의 실행 간 불일치 결과를 감지합니다. 로컬 실행 결과도 계속 표시되지만 테스트 케이스를 자동으로 불안정한 테스트로 표시하지는 않습니다.

### 테스트 재시도 {#test-retries}

재시도는 선택 사항이며 격리와 독립적입니다. `--flaky_test_attempts=3`은 다음을 최대  **총 3회의 Bazel 시도** 까지 활성화하며, 추가 재시도 3회가 아닙니다. `.bazelrc`의 기존 재시도 구성을 유지하거나 명시적으로 전달하세요.

```sh
tuist bazel test -- --flaky_test_attempts=3 //app:tests
```

Tuist가 결과를 관찰하려면 재시도가 실제로 실행되어야 합니다. Bazel 대상의 불안정한 테스트 요약만으로는 어떤 개별 케이스가 불안정했는지 식별할 수 없습니다.

### 교차 실행 감지 {#cross-run-detection}

실행을 비교하려면 커밋 및 브랜치 메타데이터가 필요합니다. 빌드 환경에서 이 정보를 제공하지 않는 경우 직접 전달해야 합니다.

```sh
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

케이스는 <.localized_link href="/guides/features/test-insights/bazel">Bazel 테스트 인사이트</.localized_link>에 설명된 대로 대상 레이블, 클래스 이름(없을 경우 스위트 이름), 테스트 이름으로 식별됩니다..

<!-- @snippet: ./_managing -->

## 불안정한 테스트 격리 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

`tuist bazel test`는 호출 전에 격리 정책을 가져와 기본 `bazel test` 실행에 적용합니다. 일반 `bazel test`도 테스트 결과를 보고하지만 격리는 적용하지 않습니다.

```sh
tuist bazel test -- //app:tests
```

`--` 뒤의 인수는 `bazel test`로 전달됩니다. `--path`를 사용하여 프로젝트 및 작업 디렉터리를 선택하고, `--bazel`을 사용하여 `bazelisk`와 같은 다른 실행 파일을 선택하세요. `--config=ci`와 같은 명명된 Bazel 구성은 선택 사항이며 동일하게 작동합니다.

### 뮤트 {#mute}

기본 격리 워크플로로  **뮤트** 를 사용하세요. 뮤트된 케이스는 계속 실행되고 실패도 계속 표시되며, 정상적인 형제 케이스는 여전히 결과에 영향을 미칩니다. Tuist는 보고서가 실패한 각 대상의 모든 실패를 뮤트된 케이스로 돌리는 경우에만 Bazel의 테스트 실패 종료 코드를 성공으로 변경합니다. 빌드 오류, 시간 초과, 중단된 실행, 누락되거나 불완전한 보고서, 그리고 뮤트된 집합 외부의 실패는 Bazel의 실패 상태를 유지합니다.

### 건너뛰기 {#skip}

건너뛰기는 Bazel 대상 단위로 작동합니다. Bazel은 모든 테스트 프레임워크에서 개별 케이스를 필터링할 수 없으므로, 하나의 케이스를 건너뛰면 정상 케이스를 포함한 전체 대상이 제외됩니다. 대신  **뮤트** 를 사용하는 것이 좋습니다. 전체 대상을 제외하려는 목적이 아니라면 말입니다. 명령어는 제외된 모든 대상 레이블을 출력하므로 빌드 로그에서 격리 정책에 의해 제외된 내용을 확인할 수 있습니다.

건너뛴 대상이 더 이상 존재하지 않는 경우, Tuist는 경고에서 이를 알리고 해당 제외를 적용하지 않고 실행합니다. 오래된 케이스를 다음 상태로 되돌리세요:  **활성화됨** 하여 정책을 영구적으로 제거하세요. 남아 있는 테스트 대상이 없으면 Bazel은 일반적인 "테스트를 찾을 수 없음" 종료 상태를 유지합니다.

<!-- @snippet: ./_quarantined-passing -->

### 격리된 테스트 다시 실행 {#running-quarantined-tests-again}

문제를 조사하거나 수정 사항을 검증하려면 격리 정책을 무시하세요.

```sh
tuist bazel test --no-quarantine -- --nocache_test_results //app:tests
```

케이스를 다음 상태로 되돌려  **활성화됨** 으로 설정하여 후속 일반 실행에 대상을 포함시킵니다. 건너뛴 케이스는 명시적으로 포함될 때까지 새로운 실행을 생성하지 않으므로, 새로운 실행 성공을 기반으로 하는 자동화는 이를 복구하기 전에 검증 실행이 필요합니다.

### 제한 사항 {#limitations}

- 명시적 `--build_event_json_file` 또는 `--target_pattern_file`은 활성 격리와 함께 사용할 수 없습니다. 대상 패턴을 직접 전달하세요.
- Tuist가 격리 정책을 가져올 수 없는 경우, 명령어는 테스트 실행 전에 중단됩니다. 부분 정책을 적용하지 않습니다. 의도적으로 정책 없이 실행하려면 `--no-quarantine`을 사용하세요.
- 이전 스위트 기반 ID로 기록된 뮤트와 일치하는 실패는 차단 상태로 유지되며, 명령어는 다시 적용할 정책을 이름으로 지정합니다.

Bazel의  [테스트 필터](https://bazel.build/docs/user-manual#test-filter), [명령어 옵션](https://bazel.build/reference/command-line-reference), 그리고 [빌드 이벤트 설명](https://bazel.build/remote/bep-glossary) 내부 동작에 대한 것입니다.

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
