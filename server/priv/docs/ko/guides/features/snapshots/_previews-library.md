### 비교 조건 조정 {#tune}

안티앨리어싱과 같은 미세한 렌더링 차이를 허용하려면 프리뷰에 diff 임계값을 지정하세요. 이 값은 0에서 1 사이의 픽셀 비율로, 이미지가 변경된 것으로 간주되기 전까지 허용되는 차이 비율을 나타냅니다.

```swift
import TuistSnapshots

#Preview {
    ProfileView()
        .snapshotDiffThreshold(0.02)
}
```

특정 프리뷰를 제외하려면 `PreviewSnapshotTestCase` 하위 클래스에서 `includes(_:)`를 오버라이드하세요.

### 옵션 {#options}

- `--no-snapshots` (`TUIST_TEST_SNAPSHOTS=false`): CI에서 업로드를 비활성화합니다.
- `--snapshot-set <name>` (`TUIST_TEST_SNAPSHOT_SET`): 이미지가 속한 세트입니다. 기본값은 스킴입니다.
