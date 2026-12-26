### 比較の調整 {#tune}

アンチエイリアスなどの小さなレンダリング差異を許容するには、プレビューに差分閾値を指定します。これは、画像が変更されたとみなされる前に許容されるピクセルの割合（0から1の間）です。

```swift
import TuistSnapshots

#Preview {
    ProfileView()
        .snapshotDiffThreshold(0.02)
}
```

プレビューを除外するには、`PreviewSnapshotTestCase`サブクラスで`includes(_:)`をオーバーライドします。

### オプション {#options}

- `--no-snapshots` (`TUIST_TEST_SNAPSHOTS=false`): CIでのアップロードを無効にします。
- `--snapshot-set <name>` (`TUIST_TEST_SNAPSHOT_SET`): 画像が属するセット。デフォルトはスキームです。
