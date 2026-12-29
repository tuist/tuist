### 調整比對設定 {#tune}

為了容許微小的渲染差異（如反鋸齒），可為預覽設定差異閾值：即允許不同的像素比例（範圍從 0 到 1），超過該比例才會將影像視為已變更。

```swift
import TuistSnapshots

#Preview {
    ProfileView()
        .snapshotDiffThreshold(0.02)
}
```

若要排除預覽，請在 `PreviewSnapshotTestCase` 子類別中覆寫 `includes(_:)`。

### 選項 {#options}

- `--no-snapshots` (`TUIST_TEST_SNAPSHOTS=false`)：在 CI 中停用上傳。
- `--snapshot-set <name>` (`TUIST_TEST_SNAPSHOT_SET`)：影像所屬的集合。預設為 scheme。
