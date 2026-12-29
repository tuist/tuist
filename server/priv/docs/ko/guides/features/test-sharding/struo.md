---
{
  "title": "Struo 테스트 샤딩",
  "titleTemplate": ":title · 테스트 샤딩 · 기능 · 가이드 · Tuist",
  "description": "Tuist를 통해 Struo 테스트 배치를 계획하고, CI 워커에 분배한 뒤 통합 테스트 실행 결과를 확인하세요."
}
---
# Struo 테스트 샤딩 {#struo-test-sharding}

<a id="once-test-sharding"></a>

테스트 스위트가 단일 머신의 한계를 넘어설 때, Struo는 Tuist에 요청하여 발견된 테스트 배치를 CI 워커에 분배할 수 있습니다. 워커는 Struo를 통해 할당을 실행하고, Tuist는 이들의 보고서를 하나의 테스트 실행으로 통합합니다.

> [!중요]
> **필수 조건**
>
> - <.localized_link href="/guides/get-started/struo-project">Struo 시작하기</.localized_link>를 완료하세요.
> - 사용 [Struo 1.0.0](https://github.com/tuist/struo/releases/tag/1.0.0) 이상, `struo query test-plan --shards` 및 `struo test --shard-plan`과 함께.
> - 선택한 테스트 타겟에 대한 완전한 검색이 완료되어 있어야 하며, 워커에서 동일한 체크아웃 및 테스트 환경을 사용할 수 있어야 합니다.

Tuist CLI 래퍼는 필요하지 않습니다. Struo는 네이티브 Tuist 제공자 및 자격 증명을 사용합니다.

## 테스트 검색 {#discover-your-tests}

계획 수립 전, 선택한 테스트를 실행하여 검색을 완료하세요:

```bash
struo test MyTests --format json
```

사용 가능한 배치 세분화는 러너에 따라 다릅니다. 일부 테스트 타겟은 파일 또는 케이스 배치를 지원하지만, 다른 타겟은 타겟 수준으로 유지됩니다.  [Struo의 테스트 가이드](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-sharding) 에서 검색 및 배치 기능을 확인하세요.

## 호스팅된 계획 생성 {#create-a-hosted-plan}

계획 작업에서 이 CI 실행이 공유하는 참조를 사용하세요:

```bash
struo query test-plan --shards 4 --reference "$CI_EXECUTION_ID" --format json
```

응답에는 호스팅된 계획 ID와 실제 워커 인덱스가 포함됩니다:

```json
{"shard_plan_id":"<UUID>","shards":[0,1,2,3]}
```

4개의 항목이 포함되어 있다고 가정하지 말고, `shards`에서 CI 매트릭스를 구축하세요. 빈 계획은 빈 ID와 배열을 반환하므로 워커를 시작할 필요가 없습니다. 계획을 좁히려면 `--target`을 전달하거나, Struo의 그래프 기반 선택을 사용하려면 `--changed-path`를 반복해서 전달하세요.

참조는 기본적으로 `TUIST_SHARD_REFERENCE` 또는 감지된 CI 실행으로 설정됩니다. 환경에 지원되는 CI 식별자가 없는 경우 명시적으로 전달하세요.

## 각 샤드 실행 {#execute-each-shard}

각 워커에 반환된 계획 ID와 자체 인덱스를 제공하세요:

```bash
struo test --shard-plan "$SHARD_PLAN_ID" --shard-index "$SHARD_INDEX" --jobs 4
```

대안으로, `TUIST_SHARD_PLAN_ID`와 `TUIST_SHARD_INDEX`를 설정할 수 있습니다. 워커는 정확한 UUID 바인딩 계획을 다운로드하고 할당된 배치만 실행합니다. 빈 할당은 아무것도 실행하지 않으며, 누락된 결과, 실패한 프로세스, 중단된 작업은 파티션을 통과할 수 없습니다.

이것은 미리 컴파일된 테스트 빌드 아카이브가 아닌 테스트 계획을 분배합니다. 워커에서 필요한 소스, 도구 및 검색을 준비하세요. 공유 캐싱을 사용하면 적격 빌드 작업을 반복하지 않을 수 있습니다.

## 재실행 및 결과 {#reruns-and-results}

재실행의 경우 `--shard-attempt`를 증가시키거나 `TUIST_SHARD_ATTEMPT`를 설정하세요. 그렇지 않으면 Struo가 GitHub 실행 시도를 사용한 후 기본값인 1을 사용합니다. `--shard-report-revision`의 기본값은 0이며, 동일한 시도 내에서 보고서를 수정할 때 증가시킬 수 있습니다. 이 카운터는 테스트의 재시도와는 별개입니다.

열기 **테스트 → 샤드** 를 열어 계획, 밸런스, 보고된 워커를 확인한 다음 통합 테스트 실행을 열어 개별 결과를 확인하세요. Struo의 스케줄링 단위는  **배치**; 로 표시되며, 케이스는 기본 타겟, 스위트 및 테스트 이름을 유지합니다.

보고서 세부 정보 및 커버리지 제한 사항에 대해서는 <.localized_link href="/guides/features/test-insights/struo">Struo 테스트 인사이트</.localized_link>를 참조하세요.
