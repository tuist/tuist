---
{
  "title": "Struoキャッシュ",
  "titleTemplate": ":title · Cache · Features · Guides · Tuist",
  "description": "Tuistのリモートキャッシュを使用して、Struoのアクション結果を開発者マシンやCI間で共有します。"
}
---
# Struoキャッシュ {#struo-cache}

<a id="once-cache"></a>

Struoはローカルで結果を再利用できますが、開発者のローカルキャッシュはチームメンバーや新しいCIワーカーには届きません。Tuistは共有リモートキャッシュを提供するため、同じ作業を1台のマシンで実行するだけで済みます。

## セットアップ {#setup}

<.localized_link href="/guides/get-started/struo-project#connect-the-project">Struoの利用を始める</.localized_link>を完了したら、リポジトリのルートにある`struo.star`のキャッシュバインディングを確認してください:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

認証: `struo auth login --provider tuist`。Tuistの実行ファイルや追加のキャッシュプラグインは必要ありません。同じプロバイダーが [キャッシュ可能なスクリプト](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) と [グラフターゲット](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

Struoによってキャッシュ可能と宣言された作業のみが再利用できます。作業が依存する入力、出力、および環境を宣言してください。リモートキャッシュを設定しても、任意のコマンドが再現可能になるわけではありません。

## 共有再利用の検証 {#verify-shared-reuse}

入力と設定が一致する2台のマシンで、同じキャッシュ可能なスクリプトまたはグラフターゲットを実行します。

```bash
struo build MyApplication
```

1台目のマシンが共有キャッシュを生成します。ローカルキャッシュにその結果がない2台目のマシンで、ヒットと復元された出力がリモート再利用を確認します。1台目のマシンでのみコマンドを繰り返しても、ローカルヒットを示すだけであり、Tuistが結果を提供したことを示すものではありません。

## キャッシュアクティビティの検査 {#inspect-cache-activity}

開く **Struo Cache** をTuistプロジェクトで開き、アクションキャッシュのヒット、転送、レイテンシ、およびスループットを確認します。実行の **Cache** ビューを開き、報告されたアクションの決定とコンテンツオブジェクトのアクティビティを確認します。

アクション結果とコンテンツオブジェクトは異なる疑問に答えます。アクション結果がない場合、Struoがその作業を行う必要があることを意味し、コンテンツオブジェクトのリクエストは入力または出力を転送します。Blobのダウンロードを、実行されたアクションやアクションキャッシュのヒットとして扱わないでください。

実行のアクショングラフと構造化エラーについては、 <.localized_link href="/guides/features/build-insights/struo">Struoビルドインサイト</.localized_link>.

## 継続的インテグレーション {#continuous-integration}

使用 `TUIST_TOKEN` またはStruoのヘッドレスOIDCログインを使用します。詳細は <.localized_link href="/guides/integrations/continuous-integration#struo">継続的インテグレーションでのStruo</.localized_link>を参照してください。認証情報は安全に管理してください。アカウントの `struo.star`.

アカウントの <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">キャッシュアップロードポリシー</.localized_link> によって、結果を公開できるユーザーが決定されます。読み取り専用の開発者は、キャッシュライターになることなく、CIで生成されたエントリを利用できます。

詳細は [StruoのTuist統合](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) の接続リトライとトラブルシューティングを参照してください。リトライによって、中断されたアップロードを再開可能になるわけではありません。
