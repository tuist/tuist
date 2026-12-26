---
{
  "title": "Entire",
  "titleTemplate": ":title | Git フォージ | 統合 | ガイド | Tuist",
  "description": "Entire Trails で Tuist のビルド、テスト、バンドル、プレビューのインサイトを公開します。"
}
---
# Entire 統合 {#entire}

Tuist は、オープンおよびドラフトの [Trails](https://docs.entire.com/guides/trails/overview) の [Entire](https://entire.com) リポジトリに公開できます。各 Trail には実行レポート、失敗および不安定なテストに対する変更全体での発見、そして新しいインサイトが到着するたびに Tuist が更新するサマリーコメントを含む Tuist ゲートが設けられます。

プラグインをインストールしても、ビルドやテストは実行されません。既存のワークフローは引き続き結果を Tuist にアップロードし、統合によってそれらの結果が Trails に反映されます。

## セットアップ {#setup}

Tuist アカウントの管理者がプラグインをインストールし、<.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> や <.localized_link href="/guides/integrations/gitforge/origin">Origin</.localized_link> の統合と同様に、リポジトリを Tuist プロジェクトに接続します。

1. アカウントの **設定 → 統合**.
2. Entire カードで、 **Entire プラグインをインストール**. Tuist と共有したい Entire プロジェクトとリポジトリを選択します。

   ![アカウントの統合から Entire プラグインをインストール](/images/guides/integrations/gitforge/entire/integrations.png)

3. Tuist に戻り、 **新しいプロジェクト接続を追加**. で **接続するリポジトリを選択**, TuistプロジェクトとEntireリポジトリを選択し、次を選択 **接続を作成**. Tuistプロジェクトが1つしかない場合は、自動的に選択されます。

   ![TuistプロジェクトをEntireリポジトリに接続する](/images/guides/integrations/gitforge/entire/add-project-connection.png)

4. 既存の認証済みTuistコマンド（例: <.localized_link href="/guides/server/authentication#account-tokens">アカウントトークン</.localized_link>を使用）で、CIからの結果のアップロードを継続できます。Tuistは各Trailの現在のヘッドコミットに結果を照合するため、Entire固有のフラグは不要です。

Tuistプロジェクトは、GitHubとの接続を維持したままEntireにもパブリッシュでき、EntireリポジトリがGitHubリポジトリをミラーリングしている場合に便利です。この統合には、TuistのCIエグゼキューターは不要で、CIプロバイダーを変更する必要もありません。

## レポートと権限 {#reports-and-permissions}

プラグインをインストールする際、Trailを検索してレポートをパブリッシュするために必要な権限を付与します:

| 権限 | 用途 |
| --- | --- |
| リポジトリコンテンツ: 読み取り | Trailイベントを受信し、ヘッドコミットを持つオープンおよびドラフトのTrailを検索します。 |
| Checks: 書き込み | TrailのヘッドコミットにTuistゲートをパブリッシュします。 |
| Findings: 書き込み | 失敗したテストと不安定なテストをFindingsとしてパブリッシュし、新しいレポートで置き換えられるFindingsを解決します。 |
| Discussions: 書き込み | サマリーコメントを投稿および更新します。これがなくても、TuistはゲートとFindingsをパブリッシュします。 |

Tuistは、ソースコードへの書き込みアクセスやTrailをマージする権限を必要としません。

Tuistは各Trailに次の3つのものをパブリッシュします:

- **ゲート:** Tuistのチェックは **Gates** に、実行レポートとTuist上のプロジェクトへのリンクとともに表示されます。Tuistプラグインの下にリストされ、GitHubミラーの **Checks** ゲートとは別に表示されます。アップロードされた結果ではTuistはすべての想定されるCIジョブが完了したかどうかを判断できないため、`neutral`の結論で完了し、Entireでは合格として表示されます。発見事項がある場合でもマージはブロックされないため、合格・不合格の強制にはCIプロバイダーの必須チェックを維持してください。
- **発見事項:** 失敗したテストと不安定なテストは、Tuist上のテストケースにリンクする変更全体に対する発見事項として表示されます。発見事項はEntireのAgentレビューゲートの判定には影響しません。
- **サマリーコメント:** GitHubやOriginのプルリクエストコメントと同様、各プロジェクトはTrailごとに1つのTuist Run Reportコメントを保持します。削除すると、次のレポートで再度投稿されます。

新しい結果が届くと、TuistはTrailの現在のヘッドコミットに対して更新されたレポートを公開し、置き換えた発見事項を解決します。Entireへの公開応答が失われた場合を含め、リトライによって重複するレビュー、発見事項、またはコメントが作成されることはありません。Trailを開く、または再度開くと、そのヘッドコミットに対してすでにアップロードされた結果が取得されます。現在のヘッドコミットに対する結果が存在しない場合、Tuistは新しいものを公開しないため、古いコミットのゲートでは新しいヘッドの要件を満たすことはできません。クローズまたはマージされたTrailは更新されません。

Entireカードにはプロジェクトとリポジトリの接続が一覧表示されます。プロジェクト接続の **管理 → 接続を解除** を選択すると、プラグインをアンインストールせずにレポートを停止できます。すでに公開されたレポートはEntireに残り、再接続すると新しいレポートが開始されます。プラグインのリポジトリアクセスを変更またはアンインストールするには、プロジェクトの **Plugins** Entire内の設定を使用します。

## セルフホストサーバー {#server-configuration}

独自のTuistサーバーをホストする場合は、まずデプロイ用にEntireプラグインを登録して設定します。<.localized_link href="/guides/server/self-host/server#platform-entire">Entireのセルフホスティング手順</.localized_link>に従い、上記のセットアップステップに戻ってアカウントとプロジェクトを接続します。
