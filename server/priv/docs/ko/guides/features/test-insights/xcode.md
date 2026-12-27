---
{
  "title": "Xcode 테스트 인사이트",
  "titleTemplate": ":title · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "Tuist 테스트 인사이트로 Xcode 테스트 분석을 추적하여 느리고 불안정한 테스트를 식별하세요."
}
---
# Xcode 테스트 인사이트 {#xcode-test-insights}

Tuist 테스트 인사이트는 Xcode 테스트 분석을 제공하여 느린 테스트를 식별하거나 실패한 CI 실행을 빠르게 파악함으로써 테스트 스위트의 상태를 모니터링할 수 있게 해줍니다. 테스트 스위트가 커질수록 테스트가 점차 느려지거나 간헐적으로 실패하는 것과 같은 경향성을 파악하기가 점점 어려워집니다. Tuist 테스트 인사이트는 빠르고 안정적인 테스트 스위트를 유지하는 데 필요한 가시성을 제공합니다.

테스트 인사이트를 사용하면 다음과 같은 질문에 답할 수 있습니다.
- 테스트가 느려졌나요? 어떤 테스트인가요?
- 어떤 테스트가 불안정해서 주의가 필요한가요?
- CI 실행이 실패한 이유는 무엇인가요?

## 설정 {#setup}

테스트 추적을 시작하려면 scheme의 테스트 post-action에 `tuist inspect test` 명령어를 추가하세요.

![테스트 분석을 위한 Post-action](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

다음을 사용하는 경우 [Mise](https://mise.jdx.dev/), 스크립트는 post-action 환경에서 `tuist`를 활성화해야 합니다.
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Mise 및 프로젝트 경로**
>
> 환경의 `PATH` 환경 변수는 scheme post action에 상속되지 않으므로 Mise의 절대 경로를 사용해야 합니다.
> 이 경로는 Mise를 설치한 방식에 따라 다릅니다. 또한 프로젝트의 target에서 빌드 설정을 상속받아
> $SRCROOT가 가리키는 디렉터리에서 Mise를 실행할 수 있도록 해야 합니다.

Tuist 계정에 로그인되어 있는 동안에는 테스트 실행이 추적됩니다. Tuist 대시보드에서 테스트 인사이트를 확인하고 시간에 따른 변화를 살펴볼 수 있습니다.

![테스트 인사이트가 표시된 대시보드](/images/guides/features/build-insights/tests-dashboard.png)

전체 경향성 외에도 CI에서 실패나 느린 테스트를 디버깅할 때와 같이 각 개별 테스트를 자세히 살펴볼 수 있습니다.

![테스트 세부 정보](/images/guides/features/build-insights/test-detail.png)

## 생성된 프로젝트 {#generated-projects}

> [!NOTE]
> 자동으로 생성된 scheme에는 `tuist inspect test` post-action이 자동으로 포함됩니다.
>
> 자동 생성된 scheme에서 테스트 인사이트 추적을 원하지 않는 경우, 다음을 사용하여 비활성화하세요. [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 생성 옵션을 사용하세요.

사용자 정의 scheme이 포함된 생성된 프로젝트를 사용하는 경우, 테스트 인사이트를 위한 post-action을 설정할 수 있습니다.

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

Mise를 사용하지 않는 경우, 스크립트를 다음과 같이 단순화할 수 있습니다.

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## 지속적 통합 {#continuous-integration}

CI에서 테스트 인사이트를 추적하려면, CI가 <.localized_link href="/guides/server/authentication#continuous-integration">인증되었는지</.localized_link> 확인해야 합니다..

또한 다음 중 하나를 수행해야 합니다.
- `xcodebuild` action을 호출할 때 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 명령어를 사용합니다.
- `xcodebuild` 호출 시 `-resultBundlePath`를 추가합니다.

`-resultBundlePath` 없이 `xcodebuild`가 프로젝트를 테스트하면 필요한 result bundle 파일이 생성되지 않습니다. `tuist inspect test` post-action은 테스트를 분석하기 위해 이 파일들이 필요합니다.

### Git 기록 {#git-history}

CI에서 Tuist는 체크아웃의 커밋 기록도 업로드합니다. 여기에는 커밋 SHA, 부모 커밋, 커밋 날짜, 그리고 실행된 브랜치와 해당 PR의 기본 브랜치가 포함됩니다. 파일 내용, 커밋 메시지, 작성자는 업로드되지 않습니다. 이를 통해 Tuist는 어떤 커밋이 기본 브랜치에 병합되었는지(예: merge queue가 테스트한 커밋) 파악할 수 있습니다. Tuist는 체크아웃이 이미 가지고 있는 기록을 읽으며, 체크아웃에 기본 브랜치가 없는 경우 원격 저장소에서 최신 커밋을 요청합니다(`git ls-remote`). 코드 커버리지 외에는 기록을 가져오지 않습니다. 코드 커버리지 사용 시에는 파일 내용 없이 얕은 체크아웃을 깊게 하여 PR이 분기된 위치를 찾고 Tuist가 이미 가지고 있는 커밋에 도달하므로, 부모 커밋 없이 커밋이 업로드되는 일은 없습니다.

| 변수 | 효과 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Git 히스토리를 읽거나 업로드하지 않습니다. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 원격 저장소와 통신하지 않고 체크아웃만 읽습니다. |
| `TUIST_GIT_BRANCH=<branch>` | 실행의 브랜치 이름을 지정하며, CI 제공자와 체크아웃의 브랜치 이름보다 우선합니다. Tuist가 인식하지 못하는 CI 시스템에서 브랜치 대신 커밋을 체크아웃해 실행에 브랜치 정보가 없는 경우 이 값을 설정하세요. |
