## 태그 {#tags}

번들을 업로드할 때 태그를 첨부하여 빌드 종류, 환경 또는 릴리스 채널을 구분하세요. 번들 태그는 빌드 인사이트 태그와 동일한 규칙을 따릅니다.

```bash
tuist inspect bundle App.ipa --tags paid production
```

CI에서는 쉼표로 구분된 태그를 다음으로 설정할 수도 있습니다. `TUIST_BUNDLE_TAGS`:

```bash
TUIST_BUNDLE_TAGS="paid,production" tuist inspect bundle App.ipa
```

명시적 `--tags` 환경 변수의 태그를 대체합니다. 태그에는 문자, 숫자, 하이픈, 밑줄을 포함할 수 있으며, 번들당 최대 10개, 태그당 최대 50자까지 사용할 수 있습니다. 동일한 옵션이 Android 번들에도 적용됩니다. `--json` 로컬에서만 유지되며 태그나 번들을 업로드하지 않습니다.

태그는 번들 이름 옆과 번들 상세 정보에 표시됩니다. 대시보드의 **태그** 필터를 사용하고 태그를 입력하여 번들 목록에 포함하거나 제외하세요. 필터 연산자가 **포함** 및 **포함하지 않음**: `paid` 일치하지 않음 `paid-extra`으로 표시되더라도 정확히 일치하며 대소문자를 구분합니다. CLI에서 필터링하려면:

```bash
tuist bundle list --tags paid production
```

CLI, API(`?tags=paid,production`) 및 MCP `list_bundles` 도구(`tags: ["paid", "production"]`)는 **모든** 지정된 태그를 포함한 번들을 반환합니다. API 업로드는 `bundle.custom_metadata.tags`을 허용하며, 목록 및 상세 응답은 `custom_metadata.tags`을 반환합니다.

태그가 없는 기존 번들은 이전과 동일하게 사용 가능합니다. 태그는 번들 목록을 필터링하며, 크기 차트나 자동 비교 및 임계값 기준을 변경하지 않습니다. `custom_metadata`기존 클라이언트는 태그 없이 번들을 계속 업로드하고 읽을 수 있습니다. 업데이트된 클라이언트는 다음을 생략하는 이전 서버의 응답도 읽을 수 있습니다.

## . {#understanding-sizes}

태그 저장 및 필터링에는 번들 태그를 지원하는 서버 버전이 필요합니다. 이전 서버는 업로드 메타데이터를 무시하고 태그 필터를 거부합니다. 업데이트된 클라이언트는 태그가 제공되지 않으면 업로드 메타데이터와 태그 쿼리 매개변수를 모두 생략합니다.

- **설치 크기**: Tuist는 분석된 모든 번들에 대해 다음 두 가지 값을 보고합니다.
- **다운로드 크기**: 기기에 설치된 후 앱이 차지하는 공간입니다. `.ipa` 다운로드 크기 `.xcarchive` 또는 `.app` (아카이브의 크기)이며,

또는 [입력의 경우 사용할 수 없습니다.](https://support.apple.com/en-us/102119)크기는 바이트 단위로 저장되며 십진법 규칙을 사용하여 표시됩니다. 여기서 1MB는 1,000,000바이트, 1GB는 1,000,000,000바이트이며, 이는 Apple이 스토리지 및 앱 크기를 보고하는 데 사용하는 규칙과 동일합니다. (자세한 내용은

## Apple 기기에서 스토리지 용량이 측정되는 방식 {#continuous-integration}

)을 참조하세요. 733,446,863바이트의 설치 크기는 733.4MB로 표시됩니다. <.localized_link href="/guides/server/authentication#continuous-integration">지속적 통합</.localized_link>.

시간에 따른 번들 크기를 추적하려면 CI에서 번들을 분석하세요. 먼저 CI가 `tuist init`, 또는 직접 핸들을 선언합니다:

::: code-group
```swift [Tuist.swift]
let tuist = Tuist(fullHandle: "my-account/my-project")
```
```toml [tuist.toml]
project = "my-account/my-project"
```
<!-- -->
:::

사용 <.localized_link href="/references/tuist-toml">`tuist.toml`</.localized_link> Swift 매니페스트가 없는 Gradle 프로젝트와 같은 프로젝트에 사용합니다. 두 파일이 모두 존재하는 경우, `Tuist.swift` 우선 적용됩니다.

GitHub Actions 워크플로 예시:

::: code-group
```yaml [Apple]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        run: tuist inspect bundle App.ipa
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
```yaml [Android]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        # .aab is recommended over .apk for more accurate size analysis
        run: tuist inspect bundle App.aab
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
<!-- -->
:::

설정 후 번들 크기가 시간에 따라 어떻게 변하는지 확인할 수 있습니다:

![번들 크기 그래프](/images/guides/features/bundle-size/bundle-size-graph.png)

## 풀/병합 요청 댓글 {#pullmerge-request-comments}

> [!WARNING]
> **Git 포지 통합 필요**
>
> 자동 풀/병합 요청 댓글을 받으려면 <.localized_link href="/guides/server/accounts-and-projects">Tuist 프로젝트</.localized_link> 를 Git 포지와 통합하세요: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, 또는 <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.

Tuist 프로젝트가 [GitHub](https://github.com)와 같은 Git 플랫폼에 연결되면, 실행할 때마다 풀/병합 요청에 직접 댓글을 게시합니다: `tuist inspect bundle`:

![검사된 번들이 포함된 GitHub 앱 댓글](/images/guides/features/bundle-size/github-app-with-bundles.png)

## 크기 임계값 {#size-thresholds}

> [!WARNING]
> **Git 포지 통합 필요**
>
> 크기 임계값을 사용하려면 [Tuist GitHub 앱](https://github.com/apps/tuist) 을 프로젝트에 연결하세요. 프로젝트의 통합 페이지에서 이 작업을 수행할 수 있습니다.

크기 임계값을 사용하면 기준 브랜치 대비 번들 크기가 설정된 백분율 또는 절대 크기를 초과하여 증가할 때 풀 요청을 차단할 수 있습니다. 임계값을 위반하면 Tuist는 PR 커밋에 GitHub Check Run을 생성하여 크기 증가가 해결될 때까지 병합을 차단합니다:

![번들 크기 임계값 초과를 보여주는 PR 상태 검사](/images/guides/features/bundle-size/github-pr-check-status.png)

Check Run은 기준 크기, 현재 크기, 그리고 설정된 단위의 변경량을 보여줍니다. 증가가 의도된 것이라면, GitHub UI에서 **수락** 버튼을 클릭하여 직접 수락할 수 있습니다:

![임계값 위반을 보여주는 GitHub Check Run](/images/guides/features/bundle-size/github-check-run-threshold.png)

### 설정 {#size-thresholds-configuration}

임계값을 설정하려면 프로젝트의 **설정 > 번들** 탭으로 이동하세요:

![번들 크기 임계값 설정](/images/guides/features/bundle-size/bundle-size-thresholds.png)

선택 **설치 크기** 또는 **다운로드 크기**, 그런 다음 **임계값 유형**:

- **백분율(%)**: 기준 크기에 상대적인 증가량을 제한합니다. 다음과 같은 소수점 백분율도 `0.47` 지원됩니다. 기존 백분율 임계값은 설정된 값과 동작을 유지합니다.
- **절대 크기(MB)**: 기준 크기와 무관하게 고정된 양만큼 증가량을 제한합니다. 다음 값을 입력하여 `1.5` 최대 1.5MB까지 증가를 허용합니다. MB는 십진수 단위를 사용합니다: 1MB = 1,000,000바이트. 값은 양의 정수 바이트로 해석되어야 합니다.

![절대 번들 크기 증가 임계값 구성](/images/guides/features/bundle-size/absolute-size-threshold.png)

두 유형 모두 구성된 **기준 브랜치** 의 최신 번들과 비교합니다. 이름과 번들 유형(예: `.app` 또는 `.ipa`)이 동일하고, 최소 하나의 플랫폼을 공유해야 하므로 시뮬레이터 `.app` 빌드는 시뮬레이터 `.app` 업로드와만 비교됩니다. 선택 사항인 **번들 이름** 은(는) 규칙을 해당 번들로 제한합니다. 검사는 증가량이 **초과할 때만** 실패합니다. 증가량이 동일하거나 크기가 변하지 않았거나 감소한 경우에는 통과합니다. 일치하는 기준이 없거나 선택한 지표에 대해 기록된 크기가 없으면 규칙이 건너뛰어집니다. 절대 한계에는 크기 0인 기준이 지원되지만, 백분율 증가는 정의되지 않으므로 백분율 한계는 계속 건너뛰어집니다.

### 수락 가능한 사용자 제한 {#size-thresholds-approvals}

기본적으로 저장소에 쓰기 권한이 있는 모든 사용자가 크기 증가를 수락할 수 있습니다. GitHub이 해당 사용자에게만 버튼을 표시하기 때문입니다. 이를 제한하려면 **수락 가능한 사용자** 에서 **설정 > 번들**:

- **모든 사용자**: 기본값입니다. 저장소에 쓰기 권한이 있는 모든 사용자입니다.
- **선택한 GitHub 사용자**: 추가한 GitHub 사용자 이름만

목록에 없는 사용자가 시도하면 설명과 함께 검사가 실패 상태로 남으며, 버튼은 사용할 수 있는 사용자를 위해 그대로 유지됩니다.
