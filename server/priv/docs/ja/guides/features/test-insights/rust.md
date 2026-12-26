---
{
  "title": "Rustテストインサイト",
  "titleTemplate": ":title · テストインサイト · 機能 · ガイド · Tuist",
  "description": "Tuistダッシュボードで、Rustのドキュメントテストを含むCargoのテスト結果を追跡します。"
}
---
# Rustテストインサイト {#rust-test-insights}

Tuistは、ユニットテスト、結合テスト、ドキュメントテストを含む`cargo test`の個々のテスト結果をレポートします。Rustの依存関係や追加のテストランナーは必要ありません。

> [!重要]
> **前提条件**
>
> - <.localized_link href="/guides/get-started/rust-project">Rustプロジェクトのセットアップ</.localized_link>に従ってください.

## テスト実行のレポート {#report-your-test-runs}

```sh
tuist cargo test --workspace
```

miseのCargoラッパーを設定すると、これまで通り`cargo test`と入力できます。Cargoは通常通り引数、出力、終了コードを使用してテストをコンパイルし、実行します。レポートの失敗がテストの結果を変更することはありません。

通常通り、パッケージを選択したりテストをフィルタリングしたりできます。

```sh
tuist cargo test -p store
tuist cargo test authentication
```

## Tuistが追跡するもの {#what-is-tracked}

- 完了したテストスイートにおける、合格、失敗、および無視されたテスト。
- ユニットテスト、結合テスト、およびドキュメントテスト。
- スイート全体の実行時間と、Tuist が各テストを独立したプロセスで実行する場合の個々のテストの実行時間。
- 利用可能なブランチ、コミット、CI、およびランナーのメタデータ。

フィルタリングされたテストと、失敗後に実行されなかったテストは、合格としてレポートされることはありません。結果は **テスト** ダッシュボードに表示されます。

## 継続的インテグレーション {#continuous-integration}

TuistはGitHub Actions、GitLab CI、Bitrise、CircleCI、Buildkite、およびCodemagicを認識し、各実行をそのCIジョブにリンクします。他のCIシステムでは、`CI`環境変数が設定されている場合に実行がCI実行としてカウントされます。ほとんどのCIシステムはこれを設定しますが、Fly.io Machinesなど設定されていない環境では手動で設定してください。不安定なテストの検出は、CI実行のみを比較します。

ブランチではなくコミットをチェックアウトするジョブでは、Gitに名前を付けるブランチがないため、その実行にはブランチがありません。Tuistが認識するCIシステムでは、ブランチはプロバイダーから取得されます。それ以外の環境では、`TUIST_GIT_BRANCH`で名前を指定します。:

```sh
CI=true TUIST_GIT_BRANCH=main tuist cargo test --workspace
```

## パッケージ、モジュール、およびテストケース {#test-hierarchy}

TuistはCargoパッケージとターゲットごとに結果をグループ化します。Rustのモジュールパスは、ターゲット内の個々のテストをグループ化します。

| ダッシュボードのラベル | Rustでの意味 | 例 |
| --- | --- | --- |
| モジュール | Cargoパッケージとターゲット | `store::api` |
| テストスイート | Rustモジュールパス | `api::authentication` |
| テストケース | 個々のテスト | `rejects_invalid_token` |

ドキュメントテストは、`store::doctest/store`のような別のモジュールを使用します。その名前にはソースの場所が含まれるため、例を移動するとその識別子が変更される可能性があります。

## ドキュメントテストと所要時間 {#cargo-test}

ドキュメントテストは、`compile_fail`を含む通常のテストコマンドで実行されます。, `should_panic`、および`no_run`の例。ドキュメントテストのみを実行するには：

```sh
tuist cargo test --doc
```

Tuist は、コードカバレッジを収集するテストターゲットや、隔離または選択的テストによってテストがスキップされるターゲットにおいて、各テストを独立したプロセスで実行し、その時間を計測します。それ以外の場合、安定した libtest はスイート全体の時間のみを報告し、個々のテストの時間は報告しません。計測できなかった時間はテストケース別の実行時間履歴および実行時間分析から除外されますが、テストの結果は引き続き信頼性と実行回数の集計に反映されます。

## レポートの制限 {#reporting-limits}

個々の結果は、Cargo/libtestのデフォルト出力から収集されます。`--no-run`を使用するコマンド、, `--list`、quietまたはCargo-verboseの出力、代替フォーマット、またはキャプチャされていないテスト出力は、個々のテストレポートなしで通常通り実行されます。カスタムハーネス、不完全なサマリー、曖昧なターゲットの帰属、および過度に大きなレポートはアップロードされません。

ワークスペースパッケージに同じ名前の結合ターゲットがある場合は、`-p <package>`で1つを選択します。レポートは正確なワークスペースパッケージ名をサポートします。依存パッケージ、バージョン指定のセレクター、およびグロブは通常通り実行されますが、レポートされません。絶対的なドキュメントテストのパスは、チェックアウトパスをテストの識別子から除外するために省略されます。

Tuistは結果の収集と並行して出力をストリーミングします。この動作は自動色検出に影響を与える可能性があります。Cargo終了後も出力パイプを開き続けるバックグラウンドプロセスが存在すると、レポートが省略される場合がありますが、Cargoの終了ステータス自体は変化しません。

## 信頼性と選択 {#reliability-and-selection}

<.localized_link href="/guides/features/test-insights/flaky-tests/rust">不安定なテストの検出と隔離</.localized_link>機能を使用して不安定なテストを調査し、ミュートやスキップを行います。<.localized_link href="/guides/features/test-sharding/rust">テストシャーディング</.localized_link>により、Cargoターゲット全体をCIワーカーに分散できます。<.localized_link href="/guides/features/test-code-coverage/rust">コードカバレッジ</.localized_link>を有効にすると、テスト実行の行カバレッジを追跡できます。なお、カバレッジに基づくテスト選択とビルド1回での分散は、通常のCargoテスト実行では利用できません。

## トラブルシューティング {#troubleshooting}

トラブルシューティング

```sh
TUIST_DEBUG=1 tuist cargo test --workspace
```
