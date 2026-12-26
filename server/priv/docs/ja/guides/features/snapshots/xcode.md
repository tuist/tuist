---
{
  "title": "Xcode",
  "titleTemplate": ":title · スナップショット · 機能 · ガイド · Tuist",
  "description": "XcodeプロジェクトのすべてのSwiftUIプレビューをスナップショット化し、Tuistで変更を確認します。"
}
---
# Xcodeスナップショット {#xcode-snapshots}

> [!重要]
> **要件**
>
> - アカウントでスナップショットが有効になっていること。現在は招待制となっています: [お問い合わせ](mailto:contact@tuist.dev) 、または [Discordコミュニティ](https://discord.gg/VDX5Tq8x99) でアクセスをリクエストしてください。
> - Tuistに<.localized_link href="/guides/get-started/existing-xcode-project">接続されたプロジェクト</.localized_link>.
> - プレビューのレンダリングにはiOS 17またはmacOS 14が必要です。

この [tuist/snapshots](https://github.com/tuist/snapshots) ライブラリは、アプリ内のすべてのSwiftUIプレビューを画像としてレンダリングするため、スナップショットテストを手動で記述する必要はありません。`tuist xcodebuild test`は実行後に画像をアップロードし、Tuistがそれを<.localized_link href="/guides/features/snapshots#how-it-works">ベースライン</.localized_link>と比較します。.

## セットアップ {#set-up}

1. Xcodeで、`https://github.com/tuist/snapshots`パッケージをバージョン`0.1.0`から追加します。.
2. アプリがホストするユニットテストターゲット（例: `AppSnapshotTests`）を作成し、パッケージの`TuistSnapshotsTesting`プロダクトをリンクします。
3. そのターゲットにテストクラスを追加します。各プレビューが独自のテストになります:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. ターゲットを実行するスキーム（例: `AppSnapshots`）を追加します。スキームがスナップショットセットの名前になります。

## 実行 {#run}

`tuist xcodebuild test`を通じてテストを実行します。異なるデバイスでは異なるサイズの画像がレンダリングされるため、常に同じシミュレータで実行してください:

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

CIでは、テストがレンダリングした画像が実行後にアップロードされ、画像が変更されており、かつ誰も変更を承認していない場合にコマンドが失敗します。ローカル実行では、未コミットの変更がアップロードされてしまうため、何もアップロードされません。

<!-- @snippet: ./_previews-library -->
