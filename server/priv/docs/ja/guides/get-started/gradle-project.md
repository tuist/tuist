---
{
  "title": "Gradleプロジェクト",
  "titleTemplate": ":title · はじめに · ガイド · Tuist",
  "description": "GradleプロジェクトをTuistに接続して、共有リモートビルドキャッシュ、CIをまたいだビルドおよびテストのインサイト、バンドルサイズの追跡、プレビューリンクを利用しましょう。"
}
---
# Gradleプロジェクト {#gradle-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/gradle-project
```

:::

既存のGradleプロジェクトをTuistに接続するには、この手順に従ってください。`dev.tuist` Gradleプラグインは、GradleのローカルビルドキャッシュをTuistのリモートキャッシュに接続し、`./gradlew`コマンドを一切変更することなく、ビルドとテストのデータをダッシュボードにアップロードします。

以下の各セクションでは、まず現在の課題を説明し、そのギャップを埋める機能について順を追って解説します。

## 前提条件

- `settings.gradle.kts` または `settings.gradle` を含むGradleプロジェクト).
- Gradle 8.12.1以降。プラグインに認可された `TUIST_TOKEN` が渡される場合、Tuist CLIは任意です。

## プロジェクトの接続

エージェント駆動のセットアップの場合は、<.localized_link href="/guides/get-started#account-and-project">MCPアカウントとプロジェクトの作成</.localized_link> に従い `build_system: "gradle"` を指定してから、`get_gradle_integration_guide` を呼び出します。これには、リポジトリの設定、個別のビルド認証情報、およびMCPレポートの検証が含まれます。スコープ付きの `TUIST_TOKEN` を使用する場合、この手順ではブラウザログインもTuist CLIも不要です。

同等の手動セットアップでは、返されたハンドルを使用してルートディレクトリの `tuist.toml` に `project = "account/project"` と記述し、以下の設定プラグインを適用します。別のTuistサーバーを使用する場合は、そのファイルに `url` を設定します。認証情報はファイルに記述しないでください。

代わりに <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> を使用して対話形式でセットアップする場合は:

Gradleプロジェクトのルートディレクトリから `tuist init` を実行します。 **Gradleプロジェクトを統合**, を選択し、ブラウザで認証を行って、プロジェクトを所有するアカウントを選択します。

```bash
tuist init
```

MCPの代わりにCLIセットアップを選択する場合は、まずCLIを認証し、次に非対話形式を使用します。

```bash
tuist init --build-system gradle --name <project-handle> --account <account>
```

Tuistはリポジトリのルートにプロジェクトハンドルを含む `tuist.toml` を作成し、`plugins { ... }` ブロックを出力します。これを `settings.gradle.kts` の先頭に貼り付けます。:

<!-- @snippet: ../_gradle-plugin-block -->

`./gradlew help` で動作確認を行います。Gradleはエラーなく読み込まれるはずです。プラグインが見つからない場合は、ブロックが `build.gradle.kts` ではなく `settings.gradle.kts` にあることを確認してください。.

以下の内容はすべて任意であり、独立して設定できます。

## リモートビルドキャッシュ

Gradleのローカルビルドキャッシュは、タスクの出力を生成したマシンに保存します。同じブランチで作業する2人の開発者は、それぞれの `~/.gradle` 内のキャッシュを利用しますが、お互いのキャッシュを共有することはできません。また、CIはジョブごとに毎回空の新しいキャッシュを利用します。

Tuistリモートキャッシュは、Gradleがすでにマシン間で使用しているのと同じキー/バリュープロトコルを拡張したものです。タスクの出力は、最初に実行したマシンでアップロードされ、同じ入力に遭遇した他の誰でもダウンロードできます。`gradle.properties` で有効化します。:

```properties
org.gradle.caching=true
```

次に、2つの環境でビルドします。

```bash
./gradlew clean build --build-cache --info
```

キャッシュ可能なタスクは、2回目の実行時に `FROM-CACHE` と報告します。ダッシュボードで **キャッシュ** を開き、キャッシュヒット率の推移を確認します。

## ビルドインサイト

Gradleはビルド終了時にタスクのタイミング情報を出力し、`--profile` を使用するとビルドごとのHTMLレポートを書き出します。いずれも実行をまたいだ集計は行いません。一連のコミットを通じて遅くなったタスクも、単一のビルドのレポートでは以前と変わらないように見えます。

`dev.tuist` プラグインを適用すると、各ビルドのタスクタイミング情報が自動的にダッシュボードにアップロードされるため、追加の設定は不要です。ダッシュボードの **ビルド** を、次の `./gradlew build` 後に開いて傾向を確認します。

## テストインサイト

Gradleのテストレポートは、`build/reports/tests/` 以下にビルドごとに保存されます。10回のCI実行で断続的に失敗するテストも、個別のレポートでは、たまたま1回失敗しただけの安定したテストのように見えます。

テストインサイトは、`./gradlew test` の各実行におけるすべてのタスクの結果と所要時間を記録し、実行をまたいで結果を関連付けます。不安定なテスト、遅いテスト、および失敗は、ダッシュボードの **テスト** タブに表示されます。不安定なテストが蓄積した場合は、ダッシュボードから隔離して、マージがブロックされないようにします。

このプラグインは、 **ストレステストモード** もサポートしており、ビルドで導入されたテストケースを再実行し、マージ前に不安定であることが判明したものをフラグ立てします。`settings.gradle.kts` の `tuist` 拡張機能に追加してください。:

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

## コードカバレッジ

JaCoCoはテストタスクおよびマシンごとにカバレッジレポートを生成します。コミットに対するCIジョブのレポートを統合したり、ブランチ全体のカバレッジの増減を示す機能はありません。

このプラグインはJaCoCoを使用してJVMおよびAndroidのユニットテストを計測し、テスト実行ごとにカバレッジをアップロードします。Tuistは、シャードを含むコミットの実行結果を1つの数値に集約します。`settings.gradle.kts`の`tuist`拡張機能で有効化してください。:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

開く **コードカバレッジ** ダッシュボードで、コミットごとおよびファイルごとに確認できます。CIでのコミットの完了とRobolectricの設定については、<.localized_link href="/guides/features/test-code-coverage/gradle">Gradleのコードカバレッジ</.localized_link>を参照してください。

## バンドルインサイト

Android Gradle Pluginは、生成された`.aab`のサイズをビルド出力に報告します。この数値はブランチとともに消え、リリース間のサイズ比較は手作業での集計作業になります。Play Consoleも同じ数値を報告しますが、アーティファクトのアップロード後に限られます。

バンドルインサイトは、すべての`.aab`（推奨）または`.apk`のインストールサイズとダウンロードサイズを記録し、ブランチごとのしきい値を超えた場合にPRチェックを失敗させることができます。ビルドステップの直後、CIにこれを追加してください。

```bash
tuist inspect bundle App.aab
```

開く **バンドルインサイト → Android** ダッシュボードで、トレンドを確認し、しきい値を設定します。

## プレビュー

Play Consoleの内部テストトラックでは、共有ごとにレビューと反映の遅延が発生します。生の`.apk`をSlackやメールで送信する方が高速ですが、特定のメッセージがどのビルドを指しているかが分からなくなります。

このプラグインは、別のCLIアップロードなしで、アプリケーションバリアントを直接ビルドして公開できます。

```bash
./gradlew :app:tuistShareDebug --track nightly
```

`tuistShare<Variant>`タスクを要求すると、その呼び出しが公開対象になります。通常のビルドでプレビューがアップロードされることはありません。サポートされるAPK、署名、およびインストールについては、<.localized_link href="/guides/features/previews/gradle">Gradleプレビュー</.localized_link>を参照してください。

## チームを巻き込む

キャッシュヒット、インサイト、ストレステストの恩恵は、プロジェクトに参加する人数が増えるほど複合的に大きくなります。ダッシュボードのアカウント設定からチームメンバーを組織に招待し、<.localized_link href="/guides/integrations/authentication/sso">シングルサインオン</.localized_link>（Google、Okta、Microsoft）を設定して、オンボーディングを人ごとの`tuist auth login`ではなくクリック一つで完了できるようにしましょう。.

CIには個人ログインを使用しないでください。CIプロバイダーのOIDC IDで認証するか、 **CI** プリセットを使用してダッシュボードでアカウントトークンを作成し、`TUIST_TOKEN`として設定してください。詳細は<.localized_link href="/guides/server/authentication#gradle-plugin-authentication">Gradleプラグインの認証</.localized_link>を参照してください。.

## プラグインの完全なリファレンス

ここで説明した内容は、GradleプロジェクトでTuistの価値を引き出すための最小限の構成です。`tuist`拡張ブロック、`stressNewTests`モード、およびCI認証の設定オプションについては、 [Gradleプラグインのインストール](https://tuist.dev/en/docs/guides/install-gradle-plugin) リファレンスを参照してください。
