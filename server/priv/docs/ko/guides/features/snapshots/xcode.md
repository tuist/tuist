---
{
  "title": "Xcode",
  "titleTemplate": ":title · Snapshots · Features · Guides · Tuist",
  "description": "Xcode 프로젝트의 모든 SwiftUI 프리뷰를 스냅샷으로 저장하고 Tuist에서 변경 사항을 검토하세요."
}
---
# Xcode 스냅샷 {#xcode-snapshots}

> [!IMPORTANT]
> **요구 사항**
>
> - 계정에 스냅샷 기능이 활성화되어 있어야 합니다. 현재는 초대 전용입니다: [문의해 주시거나](mailto:contact@tuist.dev) 커뮤니티 Slack에서 [디스코드 커뮤니티](https://discord.gg/VDX5Tq8x99) 액세스를 요청합니다.
> - Tuist에 <.localized_link href="/guides/get-started/existing-xcode-project">연결된 프로젝트</.localized_link>.
> - 이

tuist/snapshots [tuist/snapshots](https://github.com/tuist/snapshots) 라이브러리는 앱의 모든 SwiftUI 미리보기를 이미지로 렌더링하므로 스냅샷 테스트를 직접 작성할 필요가 없습니다. `tuist xcodebuild test`는 실행 후 이미지를 업로드하며, Tuist는 이를 <.localized_link href="/guides/features/snapshots#how-it-works">베이스라인</.localized_link>과 비교합니다..

## 설정 {#set-up}

1. Xcode에서 `https://github.com/tuist/snapshots` 패키지를 `0.1.0` 버전으로 추가합니다..
2. 앱에서 호스팅하는 유닛 테스트 타겟(예: `AppSnapshotTests`)을 생성하고, 패키지의 `TuistSnapshotsTesting` 제품을 링크합니다.
3. 해당 타겟에 테스트 클래스를 추가합니다. 모든 미리보기는 자체 테스트가 됩니다:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. 타겟을 실행하는 스킴(예: `AppSnapshots`)을 추가합니다. 스킴은 스냅샷 세트의 이름이 됩니다.

## 실행 {#run}

`tuist xcodebuild test`를 통해 테스트를 실행합니다. 다른 기기에서는 크기가 다른 이미지가 렌더링되므로 항상 동일한 시뮬레이터를 사용해야 합니다:

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

CI에서는 테스트가 렌더링한 이미지가 실행 후 업로드되며, 이미지가 변경되었는데 아무도 승인하지 않으면 명령이 실패합니다. 로컬 실행에서는 커밋되지 않은 변경 사항이 업로드되므로 아무것도 업로드하지 않습니다.

<!-- @snippet: ./_previews-library -->
