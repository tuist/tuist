---
{
  "title": "Xcodeテストインサイト",
  "titleTemplate": ":title · テストインサイト · 機能 · ガイド · Tuist",
  "description": "Tuist Test InsightsでXcodeのテスト分析を追跡し、遅いテストや不安定なテストを特定します。"
}
---
# Xcodeテストインサイト {#xcode-test-insights}

Tuist Test Insightsは、Xcodeのテスト分析機能を提供し、遅いテストの特定や失敗したCI実行の迅速な理解を通じて、テストスイートの健全性を監視します。テストスイートが成長するにつれ、テストの徐々に遅くなる傾向や断続的な失敗などのトレンドを発見することがますます難しくなります。Tuist Test Insightsは、高速で信頼性の高いテストスイートを維持するために必要な可視性を提供します。

Test Insightsを使用すると、次のような疑問に答えることができます。
- テストは遅くなっているか？どれが遅いのか？
- どのテストが不安定で、注意が必要か？
- なぜCI実行は失敗したのか？

## セットアップ {#setup}

テストの追跡を開始するには、スキーマのテストポストアクションに `tuist inspect test` コマンドを追加して利用します。

![テストを検査するためのポストアクション](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

もし [Mise](https://mise.jdx.dev/)を使用している場合、スクリプトはポストアクション環境で `tuist` を有効化する必要があります。
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Miseとプロジェクトパス**
>
> 環境の `PATH` 環境変数はスキーマのポストアクションに継承されないため、Miseの絶対パスを使用する必要があります。
> これはMiseのインストール方法によって異なります。さらに、プロジェクト内のターゲットからビルド設定を継承することを忘れないでください。そうすることで
> $SRCROOTで指定されるディレクトリからMiseを実行できます。

Tuistアカウントにログインしている限り、テスト実行が追跡されます。Tuistダッシュボードでテストインサイトにアクセスし、その経時変化を確認できます。

![テストインサイトを含むダッシュボード](/images/guides/features/build-insights/tests-dashboard.png)

全体的なトレンドに加えて、CIでの失敗や遅いテストのデバッグ時など、各テストの詳細を深く掘り下げることもできます。

![テストの詳細](/images/guides/features/build-insights/test-detail.png)

## 生成されたプロジェクト {#generated-projects}

> [!NOTE]
> 自動生成されたスキーマには、 `tuist inspect test` ポストアクションが自動的に含まれます。
>
> 自動生成されたスキーマでテストインサイトの追跡が必要ない場合は、 [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 生成オプションを使用して無効にします。

カスタムスキーマを持つ生成済みプロジェクトを使用している場合は、テストインサイト用のポストアクションを設定できます。

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

Miseを使用していない場合、スクリプトは次のように簡略化できます。

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## 継続的インテグレーション {#continuous-integration}

CIでテストインサイトを追跡するには、CIが<.localized_link href="/guides/server/authentication#continuous-integration">認証済み</.localized_link>であることを確認する必要があります。.

さらに、次のいずれかが必要です。
- `xcodebuild` アクションを呼び出す際に、<.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> コマンドを使用する。
- `xcodebuild` の呼び出しに `-resultBundlePath` を追加する。

`xcodebuild` が `-resultBundlePath` なしでプロジェクトをテストする場合、必要な結果バンドルファイルは生成されません。 `tuist inspect test` ポストアクションは、テストを分析するためにこれらのファイルを必要とします。

### Git履歴 {#git-history}

CI上で、Tuistはチェックアウトのコミット履歴（コミットSHA、その親、コミット日付、および実行とそのプルリクエストのベースブランチが属していたブランチ）もアップロードします。ファイルの内容、コミットメッセージ、または作成者はアップロードされません。これは、Tuistにどのコミットがデフォルトブランチにマージされたか、たとえばマージキューがテストしたコミットなどを伝えます。Tuistはチェックアウトがすでに持っている履歴を読み取り、チェックアウトにベースブランチがない場合は、リモートに最新のコミットを要求します（`git ls-remote`）。コードカバレッジ以外では、履歴を取得しません。コードカバレッジを使用する場合、プルリクエストが分岐した場所を見つけ、Tuistがすでに持っているコミットに到達するために、ファイルの内容なしで浅いチェックアウトが深くされます。そのため、コミットはその親なしでアップロードされることはありません。

| 変数 | 効果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Git履歴の読み取りやアップロードは一切行いません。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | リモートに接続せず、チェックアウトのみを読み取ります。 |
| `TUIST_GIT_BRANCH=<branch>` | 実行のブランチ名を、CIプロバイダーやチェックアウトの情報よりも優先して指定します。Tuistが認識しないCIシステムで、ブランチではなくコミットをチェックアウトするため、そのままでは実行のブランチ名が取得できない場合に設定します。 |
