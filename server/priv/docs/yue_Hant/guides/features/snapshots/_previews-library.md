### 調整比較設定 {#tune}

為咗容許細微嘅渲染差異，例如反鋸齒，你可以為預覽設定差異閾值：即係圖片被判定為有變更前，容許唔同嘅像素比例，範圍由 0 到 1。

```swift
import TuistSnapshots

#Preview {
    ProfileView()
        .snapshotDiffThreshold(0.02)
}
```

如果要排除預覽，請喺你嘅 `PreviewSnapshotTestCase` 子類別中覆寫 `includes(_:)`。

### 選項 {#options}

- `--no-snapshots` (`TUIST_TEST_SNAPSHOTS=false`)：喺 CI 關閉上傳。
- `--snapshot-set <name>` (`TUIST_TEST_SNAPSHOT_SET`)：圖片所屬嘅集合。預設為 Scheme。
