---
{
  "title": "Xcode 프로젝트",
  "titleTemplate": ":title · 시작하기 · 가이드 · Tuist",
  "description": "프로젝트 생성을 도입하지 않고도 기존 Xcode 프로젝트를 Tuist에 연결하여 Xcode 컴파일 캐시, 빌드 및 테스트 인사이트, 번들 크기 추적, 미리보기 링크를 활용하세요."
}
---
# Xcode 프로젝트 {#existing-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/existing-xcode-project
```

:::

프로젝트 생성을 도입하지 않고 Tuist의 기능을 활용하면서 `.xcodeproj`이나 `.xcworkspace`을 그대로 유지하려면 이 경로를 따르세요. 아래 각 섹션은 현재 부족한 부분으로 시작해, 그 빈틈을 메워주는 기능을 차례로 안내합니다.

## 필수 조건

- macOS **Xcode 26 이상** (컴파일 캐시 및 최신 인사이트에 필요합니다).
- <.localized_link href="/guides/install-tuist">Tuist 명령줄 인터페이스</.localized_link>.

## 프로젝트 연결

Agent 기반 설정의 경우 `build_system: "xcode"`를 사용하여 <.localized_link href="/guides/get-started#account-and-project">MCP 계정 및 프로젝트 생성</.localized_link>을 따르세요. 반환된 `account/project`를 저장소의 `Tuist.swift`에 `fullHandle`로 설정하되, 기존 옵션은 유지하고 기존 Xcode 프로젝트에는 `project: .xcode()`를 사용하세요. 다른 Tuist 서버를 사용하는 경우 그곳에 `url`을 설정합니다. 네이티브 빌드 인증을 위해 승인된 `TUIST_TOKEN` 또는 지원되는 워크로드 ID를 제공하세요. MCP 인증은 CLI에 로그인하지 않습니다. 이 경로는 macOS와 Tuist CLI가 필요하지만, 빌드 자격 증명이 있는 경우 브라우저 로그인은 필요하지 않습니다.

대화형 설정을 원할 경우:

저장소 루트에서 `tuist init`을 실행하세요.  **`<YourApp>` 통합** 을 선택한 후 브라우저에서 인증하고 프로젝트를 소유할 계정을 선택하세요. Tuist는 루트에 프로젝트 핸들을 고정하는 `Tuist.swift`를 작성하여 팀원과 CI가 동일한 연결을 공유하도록 합니다. 이를 커밋하세요.

MCP 대신 CLI 프로비저닝을 선택하는 경우, 먼저 CLI를 인증한 후 비대화형 형식을 사용하세요.

```bash
tuist init --build-system xcode --name <project-handle> --account <account>
```

아래 내용은 모두 선택 사항이며 독립적입니다.

## Xcode 컴파일 캐시

Xcode 26에는 파일별 컴파일 캐시가 포함되어 있지만, 해당 저장소는 머신의 `DerivedData` 내부에 존재합니다. 클린 빌드는 로컬에서 이를 채우지만, 팀원과 CI 러너는 해당 저장소를 볼 수 없기 때문에 처음부터 다시 빌드해야 합니다.

`tuist setup cache`는 Xcode의 컴파일 캐시를 공유 Tuist 캐시 네트워크로 연결합니다. 이를 통해 개발자 머신이나 CI 실행에서 발생한 캐시 히트는 동일한 리비전을 빌드하는 다른 모든 머신에도 적용됩니다.

```bash
tuist setup cache
```

이 명령은 공유 캐시를 사용하는 데 필요한 Xcode 빌드 설정을 출력합니다. 프로젝트를 직접 수정하지 않으므로, <.localized_link href="/guides/features/cache/xcode-cache#configure-xcode-build-settings">Xcode 빌드 설정 구성</.localized_link>에 설명된 대로 프로젝트의 빌드 설정이나 `.xcconfig` 파일에 추가하세요..

Xcode에서 빌드한 다음, 두 번째 머신이나 CI 러너에서 동일한 리비전을 빌드하세요. 두 번째 빌드는 훨씬 짧은 시간에 완료되며 Xcode의 빌드 보고서에 컴파일 캐시 히트가 표시됩니다.

## 빌드 인사이트

Xcode는 로그와 빌드 보고서에 타겟별 빌드 소요 시간을 기록합니다. 이 두 값 모두 실행 간 또는 머신 간에 집계되지 않습니다. 하나의 PR에서 발생한 빌드 시간 저하는 전체적으로 느려진 CI로만 나타날 뿐, 어떤 타겟이 원인이 되었는지 또는 언제 발생했는지에 대한 명확한 신호는 제공되지 않습니다.

빌드 인사이트는 모든 빌드의 소요 시간과 단계별 시간을 기록하여 대시보드에서 추세를 확인할 수 있게 합니다. 스키마에 한 줄의 사후 작업을 추가하면 됩니다.

1. Xcode에서: **Product → Scheme → Edit Scheme…**
2. 펼치기 **Build → Post-actions**, 클릭 **+**, 선택 **New Run Script Action**.
3. 다음 **빌드 설정 제공 대상:**, 에서 앱 타겟을 선택하세요.
4. Tuist 설치 방식에 맞는 줄을 붙여넣으세요.
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
   ```
   ```bash [Homebrew]
   tuist inspect build
   ```
   <!-- -->
   :::

   Xcode의 스키마 스크립트는 셸의 `PATH`를 상속하지 않으므로 mise의 심을 단독으로 찾을 수 없습니다. 위의 Mise 줄은 절대 경로를 사용하여 mise를 호출하고 `$SRCROOT`에서 구성을 로드하도록 요청하여 프로젝트에 고정된 버전을 선택합니다.
5. 한 번 빌드하세요. 빌드 결과는 대시보드의 **빌드** 탭으로 몇 초 만에 전환됩니다.

## 테스트 인사이트

Xcode의 테스트 로그는 실행별로 테스트 결과를 하나씩 나열합니다. 실제로 필요한 교차 실행 신호, 즉 테스트가 얼마나 자주 실패하는지, 지난주에 얼마나 느려졌는지, 특정 시뮬레이터에서만 실패하는지 등을 집계하지 않습니다. 10번의 CI 실행 동안 안정적에서 불안정한 상태로 변해가는 테스트는 단 한 번의 우발적인 실패와 동일해 보입니다.

테스트 인사이트는 모든 테스트의 결과와 소요 시간을 기록하고 실행 간 결과를 상관관계로 분석합니다. 느린 테스트, 실패, 불안정한 테스트는 대시보드의 **테스트** 탭에 표시됩니다.

1. **Product → Scheme → Edit Scheme…**
2. **Test → Post-actions → +** → **New Run Script Action**.
3. **빌드 설정 제공 대상:** 앱 타겟.
4. 붙여넣기:
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
   ```
   ```bash [Homebrew]
   tuist inspect test
   ```
   <!-- -->
   :::
5. 테스트 작업을 한 번 실행하세요. 결과는 대시보드의 **테스트** 탭에 표시됩니다.

## 번들 인사이트

IPA의 설치 및 다운로드 크기는 에셋이 추가되고 심볼이 링크될 때마다 변합니다. Xcode는 다음 메뉴에서 요청 시 크기를 보고합니다: **Product → Show Archive**, 시리즈 형태가 아닌 단일 값으로만 제공합니다. 대규모 에셋을 추가하는 PR은 병합 대기열의 다른 PR과 구별되지 않습니다.

번들 인사이트는 분석된 모든 빌드의 설치 및 다운로드 크기를 기록하며, 브랜치별 임계값을 초과하면 PR 검사를 실패시킬 수 있습니다. 빌드 단계 바로 다음에 CI에 이를 추가하세요:

```bash
tuist inspect bundle App.ipa
```

열기 **번들 인사이트** 에서 트렌드를 확인하고 임계값을 구성하세요.

## Previews

TestFlight는 공유할 때마다 빌드 및 검토 왕복 과정을 추가합니다. 서명된 `.ipa`를 직접 전송하려면 프로비저닝 프로필에 수신자의 UDID가 필요합니다. 이 두 방법 모두 현재 브랜치를 단순히 시도해 보고자 하는 디자이너나 QA에게 편리하지 않습니다.

Previews는 빌드를 공유 가능한 링크로 변환하여 하나의 명령으로 시뮬레이터나 디바이스에서 실행할 수 있게 합니다:

```bash
tuist xcodebuild build -scheme App -workspace App.xcworkspace -configuration Debug -sdk iphonesimulator
tuist share App
```

링크를 전송하세요. 수신자는 `tuist run <url>` 또는 Tuist macOS 앱으로 실행합니다.

## 팀원 초대

캐시와 인사이트는 프로젝트에 연결된 사람 수에 비례하여 그 효과가 커집니다. 대시보드의 계정 설정에서 팀원을 조직에 초대하고, <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link>(Google, Okta, Microsoft)을 설정하여 온보딩이 사람별 `tuist auth login`이 아닌 클릭 한 번으로 이루어지도록 하세요..

## 다음 단계

이 경로를 넘어선다면, 가장 큰 단계는 Tuist로 생성하는 프로젝트입니다. 이는 실질적인 변경 사항이지만(`.xcodeproj` 대신 Swift 매니페스트로 타겟을 설명), 모듈 캐시와 선택적 테스팅을 가능하게 합니다. <.localized_link href="/guides/get-started/generated-xcode-project">Generated Xcode project</.localized_link> 가이드에서 전반적인 내용을 다룹니다.
