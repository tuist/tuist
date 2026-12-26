---
{
  "title": "Gradle",
  "titleTemplate": ":title · スナップショット · 機能 · ガイド · Tuist",
  "description": "Tuist Gradleプラグインで、すべてのComposeプレビューをスナップショット化したり、PaparazziやRoborazziで記録した画像をアップロードしたりできます。"
}
---
# Gradleスナップショット {#gradle-snapshots}

> [!IMPORTANT]
> **要件**
>
> - アカウントでスナップショットが有効になっていること。現在は招待制となっています: [ご連絡いただくか、](mailto:contact@tuist.dev) または [Discordコミュニティ](https://discord.gg/VDX5Tq8x99) でアクセスをリクエストしてください。
> - <.localized_link href="/guides/install-gradle-plugin">Tuist Gradleプラグイン</.localized_link>.
> - [Paparazzi](https://github.com/cashapp/paparazzi) または [Roborazzi](https://github.com/takahirom/roborazzi) をスナップショット対象のモジュールに適用します。

Tuist Gradleプラグインは、PaparazziとRoborazziが記録した画像をアップロードし、Tuistがそれらを<.localized_link href="/guides/features/snapshots#how-it-works">ベースライン</.localized_link>と比較します。Paparazziを適用しているモジュールでは、プラグインがすべてのCompose `@Preview`をレンダリングするテストも生成するため、スナップショットテストを手動で記述する必要はありません。

## セットアップ {#set-up}

`settings.gradle.kts`でスナップショットを有効にする:

```kotlin
tuist {
    snapshots {
        enabled = true
        set = "android-phone" // Defaults to the Gradle project's path.
    }
}
```

## 実行 {#run}

CIでは、`./gradlew test`がプレビューをレンダリングしてアップロードし、変更がありかつ誰も承認していない場合はビルドが失敗します。ローカル実行では、未コミットの変更がアップロードされてしまうため、何もアップロードしません。CIでアップロードを無効にするには、`-Ptuist.snapshots=false`を渡します。

`recordPaparazziDebug`などのPaparazziおよびRoborazziの記録タスクは、スナップショットが有効な場合に常にアップロードを行います。

## オプション {#options}

`snapshots`ブロックでは、以下のオプションを指定できます。

- `enabled`: スナップショットをアップロードするかどうか。デフォルトは`false`.
- `set`: ビルドが比較されるセット。デフォルトはGradleプロジェクトのパス。
- `directory`: アップロードする画像を含むディレクトリ（Gradleプロジェクトからの相対パス）。デフォルトは、生成されたプレビューテストまたはスナップショットライブラリの書き込み先。
- `failOnChanges`: 誰も承認していない変更がある場合にビルドを失敗させるかどうか。デフォルトは`true`.
- `diffThreshold`: 画像が変更されたとみなされる前に許容される差異のあるピクセルの割合（0から1）。デフォルトは`0`.
- `previews { generateTests }`: Composeプレビューテストを生成するかどうか。デフォルトは`true`.
- `previews { packageTrees }`: プレビューをスキャンするパッケージ。デフォルトはAndroidネームスペース。
- `previews { includePrivatePreviews }`: プライベートな`@Preview`関数もレンダリングするかどうか。デフォルトは`false`.
- `previews { theme }`: プレビューをレンダリングするAndroidテーマ。デフォルトはPaparazziのテーマ。
