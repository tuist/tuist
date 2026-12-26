---
{
  "title": "Gradle 테스트 인사이트",
  "titleTemplate": ":title · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 대시보드에서 Gradle 테스트 분석을 추적하여 테스트 성능을 모니터링하세요."
}
---
# Gradle 테스트 인사이트 {#gradle-test-insights}

> [!중요]
> **요구 사항**
>
> - <.localized_link href="/guides/get-started/gradle-project">Gradle 프로젝트 시작하기</.localized_link>에서 설명하는 대로 `dev.tuist` Gradle 플러그인이 적용되어 있어야 합니다..

Tuist의 Gradle 플러그인은 각 테스트 작업 실행 후 테스트 결과를 자동으로 업로드하여, Tuist 대시보드에서 테스트 성능과 불안정한 테스트에 대한 가시성을 제공합니다.

플러그인이 적용되면 테스트 인사이트가 자동으로 수집됩니다. 추가 구성은 필요하지 않습니다.

Tuist 대시보드에서 테스트 인사이트를 확인하고 시간에 따른 변화를 살펴볼 수 있습니다.

![테스트 인사이트가 표시된 대시보드](/images/guides/features/build-insights/tests-dashboard.png)

## 추적 항목 {#what-is-tracked}

플러그인은 다음을 포함하여 모든 Gradle `Test` 작업의 결과를 수집합니다.
- 개별 테스트 케이스의 합격/불합격 상태 및 소요 시간
- 테스트 스위트 및 클래스 구조
- 실행 간 불안정한 테스트 감지

테스트가 실행한 코드도 업로드하려면 <.localized_link href="/guides/features/test-code-coverage/gradle">코드 커버리지</.localized_link>를 켜세요.

## 업로드 동작 구성 {#configure-upload-behavior}

기본값:
- 로컬 빌드의 경우 테스트 결과가 백그라운드에서 업로드됩니다.
- 수명이 짧은 에이전트에서 텔레메트리 손실을 방지하기 위해 CI 실행의 경우 테스트 결과가 포그라운드에서 업로드됩니다.

`settings.gradle.kts`의 `tuist` 블록에서 `uploadInBackground`를 사용하여 이 동작을 재정의할 수 있습니다.:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

### Git 기록 {#git-history}

CI에서 플러그인은 테스트 실행을 보고할 때 체크아웃의 커밋 기록도 업로드합니다. 커밋 SHA, 상위 커밋, 커밋 날짜, 그리고 실행 및 해당 PR의 기본 브랜치가 있던 브랜치입니다. 파일 내용, 커밋 메시지, 작성자는 업로드되지 않습니다. 이를 통해 Tuist는 어떤 커밋이 기본 브랜치에 병합되었는지(예: 병합 큐에서 테스트한 커밋) 알 수 있습니다. 플러그인은 체크아웃에 이미 있는 기록을 읽으며, 체크아웃에 기본 브랜치가 없는 경우 원격 저장소에 최신 커밋을 요청합니다(`git ls-remote`). 코드 커버리지 외에는 기록을 가져오지 않습니다. 코드 커버리지가 활성화된 경우, PR이 분기된 위치를 찾고 Tuist에 이미 있는 커밋에 도달하기 위해 파일 내용 없이 얕은 체크아웃을 깊은 체크아웃으로 변환하므로, 상위 커밋 없이 커밋이 업로드되는 일은 절대 없습니다.

| 변수 | 효과 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Git 기록을 읽거나 업로드하지 않습니다. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 원격 저장소와 통신하지 않고 체크아웃만 읽습니다. |
| `TUIST_GIT_BRANCH=<branch>` | CI 제공업체와 체크아웃의 브랜치 정보보다 우선하여 실행의 브랜치 이름을 지정합니다. 브랜치가 아닌 커밋을 체크아웃하여 그렇지 않으면 브랜치 정보가 없는 실행을 하는, Tuist가 인식하지 못하는 CI 시스템에서 설정하세요. |
