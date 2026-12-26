---
{
  "title": "생성된 Xcode 프로젝트",
  "titleTemplate": ":title · 불안정한 테스트 · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist로 생성된 Xcode 프로젝트에서 불안정한 테스트를 감지, 관리 및 격리합니다."
}
---
# 생성된 Xcode 프로젝트 {#generated-xcode-project-flaky-tests}

> [!중요]
> **요구 사항**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode 테스트 인사이트</.localized_link> 구성됨(자동 생성된 scheme에는 `tuist inspect test` post-action이 포함되며, 사용자 지정 scheme에는 이를 추가해야 합니다).

<!-- @snippet: ./_intro -->

![불안정한 테스트 페이지](/images/guides/features/test-insights/flaky-tests-page.png)

## 불안정한 테스트 감지 작동 방식 {#how-it-works}

Tuist는 다음 두 가지 방식으로 불안정한 테스트를 감지합니다.

### 테스트 재시도 {#test-retries}

재시도 기능을 사용하여 테스트를 실행하면 Tuist가 각 시도 결과를 분석합니다. 테스트가 일부 시도에서는 실패하고 다른 시도에서는 통과하면 불안정한 테스트로 표시됩니다.

`tuist test`를 통해 `-retry-tests-on-failure` 또는 `-test-iterations` 전달:

```sh
tuist test MyScheme -- -retry-tests-on-failure -test-iterations 3
```

![불안정한 테스트 케이스 세부 정보](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## 불안정한 테스트 격리 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

격리된 테스트는 다음 두 가지 모드 중 하나입니다.

- **음소거**: 테스트는 계속 실행되지만 `tuist test`가 실패를 마스킹합니다. 실패는 여전히 불안정한 테스트 감지기에 전달되므로 빌드를 중단하지 않고도 테스트를 계속 관찰할 수 있습니다. 적극적으로 조사 중인 테스트에 이 모드를 선택하세요.
- **건너뜀**: xcodebuild가 `-skip-testing <identifier>`를 수신하므로 테스트가 시작되지 않습니다. 새로운 결과를 생성하지 않으며 다시 활성화할 때까지 불안정한 테스트 대시보드에서 제외됩니다. 테스트가 손상되었거나 느리거나, 너무 지속적으로 불안정하여 실행하는 것이 CI 시간 낭비일 때 이 모드를 선택하세요.

<!-- @snippet: ./_quarantined-passing -->

### 테스트 실행 {#running-tests}

`tuist test`는 두 모드를 자동으로 따릅니다.

```sh
tuist test
```

건너뛴 테스트는 `-skip-testing`으로 xcodebuild에 전달되어 시작되지 않습니다. 음소거된 테스트는 정상적으로 실행되며, 실패하더라도 결과 빌드 상태에서는 마스킹됩니다.

격리를 완전히 우회하고 음소거 및 건너뛴 테스트를 포함하여 모든 테스트를 실행하려면:

```sh
tuist test --skip-quarantine
```

## 신규 테스트 스트레스 테스트 {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

테스트 케이스는 프로젝트의 기본 브랜치나 이후 병합된 커밋에서 지난 90일 동안 CI에서 실행되지 않았을 때 신규로 간주됩니다. 병합 대기열이 있는 경우, 대기열에서 실행한 테스트 케이스는 대기열의 커밋이 병합되면 인식되며, 대기열에서 제외되면 신규 상태로 유지됩니다. 커밋은 Tuist가 CI에서 수집하는 <.localized_link href="/guides/features/test-insights/xcode#git-history">Git 기록</.localized_link>을 통해 매칭됩니다.

<!-- @snippet: ./_stress-modes -->

두 모드 모두에서 <.localized_link href="/guides/features/selective-testing/generated-xcode-project">선택적 테스팅</.localized_link>은 다음 실행 시 신규 불안정한 테스트 케이스가 있는 테스트 대상을 건너뛰지 않습니다. 대상이 다시 실행되고 게이트가 모든 재실행을 통과할 때까지 테스트 케이스를 다시 스트레스 테스트합니다.

passthrough 인자 앞에 전달하거나, `TUIST_TEST_STRESS_NEW_TESTS`를 설정하여 CI 레인별로 모드를 변경합니다.

```sh
tuist test --stress-new-tests report
```

<!-- @snippet: ./_stress-reruns -->

재실행 시 첫 번째 패스에서 빌드한 내용을 재사용합니다.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
