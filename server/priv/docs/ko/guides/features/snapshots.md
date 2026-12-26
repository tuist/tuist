---
{
  "title": "스냅샷",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Xcode 및 Gradle 프로젝트에서 시각적 리그레이션을 감지합니다. Tuist는 스냅샷 이미지를 저장하고, 각 PR을 베이스라인과 비교하며, 대시보드나 PR에서 변경 사항을 승인하거나 거부할 수 있게 해줍니다."
}
---
# 스냅샷 {#snapshots}

> [!중요]
> **초대 전용**
>
> 스냅샷은 현재 초대 전용으로 운영됩니다. [연락하거나](mailto:contact@tuist.dev) 또는 [디스코드 커뮤니티](https://discord.gg/VDX5Tq8x99) 에서 계정 액세스를 요청해 주세요.

스냅샷 테스트는 UI를 이미지로 렌더링하고 기준 이미지와 비교하여 시각적 리그레이션을 감지합니다. 기준 이미지를 저장소에 커밋하는 대신, 각 테스트 실행에서 렌더링된 이미지를 Tuist에 업로드합니다. Tuist는 이를 **베이스라인과**, 비교하여 대시보드에서 변경 사항을 보여주고, 누군가 변경 사항을 승인할 때까지 실행을 실패로 처리합니다.

- Git에 기준 이미지가 없으므로 체크아웃 크기가 작게 유지되며, PNG 파일의 충돌을 해결할 필요가 없습니다.
- 리뷰어는 코드와 함께 변경 사항을 확인할 수 있습니다. 나란히 비교, diff, 와이프 또는 어니언 스킨 오버레이 방식으로 확인 가능합니다.
- 변경 사항은 대시보드나 PR에서 승인 또는 거부되며, 승인은 브랜치가 병합되면 새로운 베이스라인이 됩니다.

## 작동 방식 {#how-it-works}

1. 테스트는 모든 SwiftUI 또는 Compose 미리보기 등을 이미지로 렌더링합니다.
2. Tuist CLI 또는 Gradle 플러그인이 이를 **스냅샷 빌드** 현재 커밋의 것으로 업로드합니다.
3. Tuist가 베이스라인을 선택합니다. 즉, 브랜치가 시작된 커밋에서의 기본 브랜치 빌드입니다.
4. 모든 이미지는 베이스라인과 비교되어 변경, 추가, 제거 또는 변경 없음으로 표시됩니다.
5. 빌드는 다음 중 하나의 판정을 받습니다.

| 판정 | 실행 | 조건 |
| --- | --- | --- |
| 베이스라인 | 통과 | 기본 브랜치에서 빌드되었으므로 이후 빌드는 이를 기준으로 비교합니다. 해당 페이지에서는 이전 커밋 이후 변경된 내용을 확인할 수 있습니다. |
| 통과됨 | 통과 | 이미지가 변경되거나 제거되지 않았습니다. 새 이미지는 검토가 필요 없습니다. |
| 검토 필요 | 실패 | 이미지가 변경되거나 제거되었으나 아직 검토되지 않았습니다. |
| 승인됨 | 통과 | 변경 사항이 승인되었습니다. |
| 거부됨 | 실패 | 누군가 변경 사항을 거부했습니다. |

빌드는 **세트**, 예를 들어 `ios-iphone`이나 `android-phone` 등이 있습니다. 기기 구성당 하나의 세트를 사용하면 크기가 다르게 렌더링된 이미지가 서로 비교되지 않습니다.

## 설정 {#set-up}

프로젝트에 사용할 통합을 선택하세요.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Snapshot every SwiftUI preview of an Xcode project with tuist xcodebuild test."
    link="/guides/features/snapshots/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Snapshot every SwiftUI preview of a Tuist generated project with tuist test."
    link="/guides/features/snapshots/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Snapshot every Compose preview, or upload what Paparazzi and Roborazzi record, with the Tuist Gradle plugin."
    link="/guides/features/snapshots/gradle"
/>
</.home_cards>

> [팁]
> **Tuist Runners에서 가장 빠름**
>
> <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>에서는 스냅샷 이미지가 러너 자체 스토리지에 저장되므로 업로드와 베이스라인 다운로드가 기본 스토리지로 인해 지연되지 않습니다. 이에 따라 5,000개 이미지로 초기 베이스라인을 구축할 때 46초 대신 약 13초만 소요됩니다.

## 대시보드에서 변경 사항 검토 {#dashboard}

모든 스냅샷 빌드는 **테스트 → 스냅샷** 아래 프로젝트 대시보드에 페이지가 있습니다. 빌드의 판정, 브랜치, 커밋, 풀 리퀘스트, 베이스라인을 보여주며 상태와 그룹별로 이미지를 나열합니다. 다음 버튼을 사용해 **변경 승인** 또는 **변경 거부** 버튼으로 빌드를 검토하세요. 검토 결과는 나중에 변경할 수 있습니다.

![검토가 필요한 스냅샷 빌드. 변경된 이미지와 베이스라인이 나란히 표시됩니다.](/images/guides/features/snapshots/review.png)

다음 모드 간에 전환할 수 있습니다. **나란히 보기**, **Diff**, , 변경된 픽셀을 강조하며, **Wipe**, , 베이스라인과 새 이미지 사이를 슬라이드로 전환하고, **Onion**, , 두 이미지를 서서히 겹쳐 보여줍니다. 각 이미지는 전체 화면으로 열 수 있습니다.

![베이스라인과 새 이미지 사이를 슬라이드로 전환하는 Wipe 모드](/images/guides/features/snapshots/wipe.png)

## 풀 리퀘스트에서 변경 사항 검토 {#pull-request}

<.localized_link href="/guides/integrations/gitforge/github">GitHub 앱</.localized_link>을 설치하면 풀 리퀘스트의 모든 스냅샷 빌드에 `tuist/snapshots (<set>)`라는 이름의 검사가 생성됩니다. 변경 사항을 검토해야 하거나 검토자가 거부한 경우, 이 검사가 필수로 설정되어 있다면 실패하여 병합을 차단합니다.

![변경 사항이 거부되어 스냅샷 검사가 실패한 풀 리퀘스트의 병합 상자](/images/guides/features/snapshots/github-pr-checks.png)

이 검사는 세트에서 변경, 추가, 삭제된 이미지 수를 계산하고 대시보드의 빌드로 연결되는 링크를 제공합니다. GitHub를 떠나지 않고도 검사 페이지에서 변경 사항을 승인하거나 거부할 수 있습니다. 검사 결과에는 검토자의 이름이 업데이트되며, 거부된 빌드도 나중에 승인할 수 있습니다.

![변경 사항이 거부된 후 GitHub의 스냅샷 검사 및 이를 승인할 수 있는 버튼](/images/guides/features/snapshots/github-check-run.png)

승인해도 테스트가 다시 실행되지 않으며 검사를 통과한 것으로 처리됩니다. 동일한 브랜치의 이후 빌드는 변경 사항이 정확히 동일하기만 하면 승인이 유지되므로, CI를 다시 실행하거나 검토된 이미지를 건드리지 않는 커밋을 푸시해도 통과됩니다. 이미지에 다른 변경 사항이 있으면 새로 검토해야 합니다. 브랜치가 병합되면 기본 브랜치의 빌드가 새 베이스라인이 됩니다.
