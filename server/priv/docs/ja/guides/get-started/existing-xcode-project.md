---
{
  "title": "Xcodeプロジェクト",
  "titleTemplate": ":title · はじめに · ガイド · Tuist",
  "description": "プロジェクト生成を採用せずに、既存のXcodeプロジェクトをTuistに接続して、Xcodeコンパイルキャッシュ、ビルドおよびテストのインサイト、バンドルサイズの追跡、プレビューリンクを利用します。"
}
---
# Xcodeプロジェクト {#existing-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/existing-xcode-project
```

:::

`.xcodeproj` や `.xcworkspace` をそのまま維持し、プロジェクト生成を採用せずにTuistの機能を取り入れたい場合は、この手順に従ってください。以下の各セクションでは、まず現在の課題を説明し、その隙間を埋める機能について解説します。

## 前提条件

- macOS **Xcode 26以降** （コンパイルキャッシュと最新のインサイトに必要です）。
- <.localized_link href="/guides/install-tuist">Tuistコマンドラインインターフェース</.localized_link>.

## プロジェクトの接続

エージェント駆動のセットアップの場合は、`build_system: "xcode"` を指定して <.localized_link href="/guides/get-started#account-and-project">MCPアカウントとプロジェクトの作成</.localized_link> に従ってください。返された `account/project` をリポジトリの `Tuist.swift` 内の `fullHandle` として設定し、既存のオプションを維持したまま、既存のXcodeプロジェクトには `project: .xcode()` を使用します。異なるTuistサーバーを使用する場合は、そこに `url` を設定します。ネイティブビルド認証には、認可された `TUIST_TOKEN` またはサポートされているワークロードIDを指定します。MCP認証ではCLIにサインインされません。この手順にはmacOSとTuist CLIが必要ですが、ビルド認証情報が利用可能な場合はブラウザログインは不要です。

代わりにインタラクティブなセットアップを行う場合:

リポジトリのルートで `tuist init` を実行します。 **`<YourApp>` を統合** Tuistがワークスペースを検出したら選択し、ブラウザで認証してプロジェクトを所有するアカウントを選択します。Tuistはルートに `Tuist.swift` を書き込み、プロジェクトハンドルを固定することで、チームメンバーやCIが同じ接続を共有できるようにします。これをコミットします。

MCPの代わりにCLIプロビジョニングを選択する場合は、まずCLIを認証してから、非インタラクティブ形式を使用します。

```bash
tuist init --build-system xcode --name <project-handle> --account <account>
```

以下の手順はすべて任意であり、独立して実行できます。

## Xcodeコンパイルキャッシュ

Xcode 26にはファイルごとのコンパイルキャッシュが同梱されていますが、そのストアはマシンの `DerivedData` 内に保存されます。クリーンビルドはローカルにそれを生成します。チームメンバーやCIランナーはそのストアを見ることができないため、ゼロから再ビルドすることになります。

`tuist setup cache` は、Xcodeのコンパイルキャッシュを共有Tuistキャッシュネットワークに向けます。これにより、いずれかの開発者マシンまたはCI実行でキャッシュヒットが発生すると、同じリビジョンをビルドする他のすべてのマシンがその恩恵を受けられます。

```bash
tuist setup cache
```

このコマンドは、共有キャッシュを使用するためにXcodeが必要なビルド設定を出力します。プロジェクトは編集されないため、<.localized_link href="/guides/features/cache/xcode-cache#configure-xcode-build-settings">Xcodeビルド設定の構成</.localized_link> で説明されているように、それらをプロジェクトのビルド設定または `.xcconfig` ファイルに追加します。.

Xcodeでビルドし、次に同じリビジョンを2台目のマシンまたはCIランナーでビルドします。2回目のビルドはわずかな時間で完了し、Xcodeのビルドレポートにコンパイルキャッシュヒットが表示されます。

## ビルドインサイト

Xcodeはログとビルドレポートにターゲットごとのビルド時間を記録します。いずれも実行間やマシン間で集計されることはありません。1つのPRで発生したビルド時間の劣化は、通常、CI全体の遅延としてのみ表面化し、どのターゲットが原因で、いつ発生したかについての明確なシグナルは得られません。

ビルドインサイトは、すべてのビルドの時間とフェーズのタイミングを記録し、ダッシュボードでトレンドを確認できるようにします。これはスキーマに対する1行のポストアクションです。

1. Xcodeで: **Product → Scheme → Edit Scheme…**
2. 展開 **Build → Post-actions**, クリック **+**, 選択 **New Run Script Action**.
3. 以下で **ビルド設定の提供元:**, アプリターゲットを選択します。
4. Tuistのインストール方法に応じた行を貼り付けます。
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
   ```
   ```bash [Homebrew]
   tuist inspect build
   ```
   <!-- -->
   :::

   Xcodeのスキーマスクリプトはシェルの `PATH` を継承しないため、miseのシムは単独では見つかりません。上記のMiseの行は、絶対パスでmiseを呼び出し、`$SRCROOT` から設定を読み込むように指示することで、プロジェクトに固定されているバージョンを選択します。
5. 1度ビルドします。ビルドはダッシュボードの **ビルド** 数秒でタブに切り替えます。

## テストインサイト

Xcodeのテストログは、テストごとの結果を1回の実行ごとに一覧表示します。実際に必要な実行をまたいだシグナル、つまりテストの失敗頻度、先週からどれくらい遅くなったか、特定のシミュレーターでのみ失敗するかどうかを集約しません。10回のCI実行で信頼できるテストから不安定なテストへと変化していく様は、単に運が悪かっただけの1回の実行と同じように見えてしまいます。

テストインサイトは、各テストの結果と所要時間を記録し、実行をまたいで結果を関連付けます。遅いテスト、失敗、不安定なテストは、ダッシュボードの **テスト** タブに表示されます。

1. **Product → Scheme → Edit Scheme…**
2. **Test → Post-actions → +** → **New Run Script Action**.
3. **ビルド設定の提供元:** アプリのターゲット。
4. 以下を貼り付けます:
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
   ```
   ```bash [Homebrew]
   tuist inspect test
   ```
   <!-- -->
   :::
5. テストアクションを1回実行します。結果はダッシュボードの **テスト** タブに表示されます。

## バンドルインサイト

IPAのインストールサイズとダウンロードサイズは、アセットが追加されたりシンボルがリンクされたりするたびに変化します。Xcodeは、必要に応じて **Product → Show Archive**, でサイズを報告しますが、系列としては報告しません。大きなアセットを追加するPRは、マージキュー内の他のPRと区別がつきません。

バンドルインサイトは、分析された各ビルドのインストールサイズとダウンロードサイズを記録し、ブランチごとのしきい値を超えた場合にPRチェックを失敗させることができます。ビルドステップの直後にこれをCIに追加します:

```bash
tuist inspect bundle App.ipa
```

開く **バンドルインサイト** をダッシュボードで開き、トレンドを確認してしきい値を設定します。

## Previews

TestFlightは、共有するたびにビルドとレビューの往復が発生します。署名済みの`.ipa`を直接送信するには、プロビジョニングプロファイルに受信者のUDIDが必要です。どちらも、現在のブランチをちょっと試したいデザイナーやQAにとっては便利ではありません。

Previewsは、ビルドを共有可能なリンクに変換し、1つのコマンドでシミュレーターやデバイス上で実行できるようにします:

```bash
tuist xcodebuild build -scheme App -workspace App.xcworkspace -configuration Debug -sdk iphonesimulator
tuist share App
```

リンクを送信します。受信者は`tuist run <url>`またはTuist macOSアプリでそれを実行します。

## チーム全体で活用する

キャッシュとインサイトは、プロジェクトに接続する人数が増えるほどその効果が高まります。ダッシュボードのアカウント設定からチームメンバーを組織に招待し、<.localized_link href="/guides/integrations/authentication/sso">シングルサインオン</.localized_link>（Google、Okta、Microsoft）を設定することで、オンボーディングを1クリックで完了させ、ユーザーごとの`tuist auth login`を不要にします.

## 次のステップ

このパスでは物足りなくなったら、最も大きなステップはTuistによるプロジェクト生成です。これは実際大きな変更（`.xcodeproj`の代わりにSwiftマニフェストでターゲットを記述）ですが、モジュールキャッシュと選択的テストを可能にするものです。<.localized_link href="/guides/get-started/generated-xcode-project">生成されたXcodeプロジェクト</.localized_link>ガイドで全体像を解説しています。
