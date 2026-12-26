### 调整对比设置 {#tune}

为了容忍抗锯齿等细微的渲染差异，你可以为预览指定一个差异阈值：即允许发生变化的像素比例，取值范围在 0 到 1 之间，超过此比例则判定图像已更改。

```swift
import TuistSnapshots

#Preview {
    ProfileView()
        .snapshotDiffThreshold(0.02)
}
```

若要排除某些预览，请在 `PreviewSnapshotTestCase` 子类中重写 `includes(_:)` 方法。

### 选项 {#options}

- `--no-snapshots` (`TUIST_TEST_SNAPSHOTS=false`): 在 CI 中关闭上传功能。
- `--snapshot-set <name>` (`TUIST_TEST_SNAPSHOT_SET`): 图像所属的集合。默认为 scheme。
