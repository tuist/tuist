---
{
  "title": "Struoリモート実行",
  "titleTemplate": ":title · ランナー · 機能 · ガイド · Tuist",
  "description": "TuistのLinuxリモート実行ワーカーで、対象となるStruoグラフコマンドアクションを実行します。"
}
---
# Struoリモート実行 {#struo-remote-execution}

<a id="once-remote-execution"></a>

共有キャッシュにより、他のマシンですでに完了した作業の繰り返しを回避できます。リモート実行は、対象となるキャッシュミスもお使いのコンピュータから移行します。StruoはTuistの使い捨てLinuxワーカーにグラフコマンドアクションをスケジュールし、同じプロジェクトキャッシュを通じてその出力を取得します。

> [!NOTE]
> リモート実行は現在、招待制となっています。 [お問い合わせ](mailto:contact@tuist.dev) アカウントへのアクセスをリクエストするにはお問い合わせください。

> [!IMPORTANT]
> **必要条件**
>
> - リモート実行が有効で、利用可能な実行容量を持つTuistアカウント。
> - Struo 4.4.0 以降。
> - ワーカーイメージ、キャッシュエンドポイント、同時実行数、および絶対実行ディレクトリを公開する互換性のあるサーバー。ディレクトリを省略するサーバーは、現在のStruoクライアントと互換性がありません。Struoは作業のアップロード前に停止します。
> - 公開されたワーカーイメージ内の `linux/amd64` で実行できるコマンドとツールチェーン。

これはグラフアクションを実行するものであり、CIジョブ全体を実行するものではありません。Struoを設定しても、GitHubやGitLabのワークフローオーケストレーションはインストールされません。

## セットアップ {#setup}

<.localized_link href="/guides/get-started/struo-project">Struo を始める</.localized_link>を完了します。キャッシュと実行には同じ Tuist プロバイダーを選択し、`struo.star` でサービスが公開するワーカーイメージをピン留めしてください。:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    execution_image = "sha-REPLACE_WITH_THE_IMAGE_TAG",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    execution = {"provider": "tuist"},
)
```

プロジェクトのキャッシュを読み書きできる認証情報で認証し、リモート実行をリクエストします。

```bash
struo build --remote MyTarget
```

ターゲットとイメージタグを独自のものと置き換えます。Struoは作業をアップロードする前に、公開されたイメージ、実行ディレクトリ、キャッシュの宛先、およびアカウント容量をチェックします。キャッシュと実行は同じプロジェクトを指している必要があります。

## ワーカー向けのアクションを準備する {#prepare-actions-for-workers}

- 入力と出力を宣言します。出力はアクションの作業ディレクトリ配下に保持する必要があります。
- ツールは、開始するコンピュータ上の絶対パスではなく、ワーカーイメージ内で解決します。
- 繰り返し実行しても安全なアクションを使用します。ワーカーの障害やサービスの再起動により、別の実行が発生する可能性があります。
- タイムアウトはサービスの10分間のアクション制限内に収めます。ネットワーク拒否を含むサポートされていない要件は、ローカルでサイレントに実行されるのではなく、失敗します。

Struoはアカウントの公開されたアクション同時実行数を尊重し、サービスキューが満杯のときはバックオフします。イメージを変更すると、ビルド構成とキャッシュされた結果が分離され、互換性のないワーカーイメージ間での再利用が防止されます。

## リモート実行の検査 {#inspect-remote-execution}

プロジェクトサイドバーには **リモート実行** ページがあります。その **アナリティクス** カードには、<.localized_link href="/guides/features/cache/bazel-cache#running-actions-and-usage">アクションの実行と使用量</.localized_link>で説明されているように、選択した期間の実行と総実行時間が表示されます。Struo 2.19.0以降のリリースでは、各リモートアクションが属するStruo実行に名前が付けられるため、ページにはキューと実行時間のグラフも表示され、リモートアクション、結果、およびタイミングを持つ実行が一覧表示されます（実行中の実行が最初に表示されます）。実行は **ビルド実行**. でそのページを開きます。古いクライアントからの実行と、リモートキャッシュから応答されたアクションは、ここにはカウントされません。現在実行中およびキューイングされているリモートアクションは、`get_remote_execution_activity` MCPツールとそのRESTエンドポイントから利用できます。どちらもワーカーレーンではなく、実行サービスから提供されます。

詳細については、 [Struoのリモート実行ガイド](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-runners#run-actions-on-tuist-workers) のキューイング、認証の更新、およびキャッシュエンドポイントのオーバーライドを参照してください。結果の実行を検査するには、<.localized_link href="/guides/features/build-insights/struo">Struoビルドインサイト</.localized_link>に従ってください。
