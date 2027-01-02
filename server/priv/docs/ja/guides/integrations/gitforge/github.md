---
{
  "title": "GitHub",
  "titleTemplate": ":title | Git forges | Integrations | Guides | Tuist",
  "description": "TuistとGitHubを連携させて、ワークフローを強化する方法を学びましょう。"
}
---
# GitHub連携 {#github}

Gitリポジトリは、ほとんどのソフトウェアプロジェクトの中核を担っています。TuistはGitHubと連携することで、プルリクエスト上で直接Tuistのインサイトを提供し、デフォルトブランチの同期などの設定の手間を省きます。

## セットアップ {#setup}

組織の `Integrations` タブでTuist GitHubアプリをインストールする必要があります。
![Integrationsタブを示す画像](/images/guides/integrations/gitforge/github/integrations.png)

GitHubから直接アプリをインストールすることもできます。必要に応じてTuistにログインし、GitHubアプリを認可してTuistがインストールへのアクセスを検証できるようにし、連携するTuist組織を選択します。アプリをインストールするGitHub組織（または個人用GitHubアカウント）の所有者である必要があります。選択可能なのは、あなたが管理者であるTuist組織とあなたの個人用Tuistアカウントのみです。Tuistが選択画面をスキップするのは、アプリが個人用GitHubアカウントにインストールされており、選択肢が個人用Tuistアカウントのみの場合です。GitHub組織の場合、個人用アカウントが唯一の選択肢であっても、Tuistは常に確認を求めます。チームのTuist組織がリストに表示されていない場合は、 **組織を作成する**, その組織の管理者にあなたを管理者に追加するよう依頼してください。リストはページが開いている間に更新されるため、Tuistに戻ってから10分以内に選択すれば、最初からやり直すことなく組織が表示されます。Tuistから開始した場合、組織はすでに選択されており、このステップはスキップされます。

その後、GitHubリポジトリとTuistプロジェクト間のプロジェクト接続を追加できます。

![プロジェクト接続の追加を示す画像](/images/guides/integrations/gitforge/github/add-project-connection.png)

アプリのインストール後、ダッシュボードを使わずにプロジェクトを連携することもできます。

- **CLI:** `tuist project repository connect owner/name` で連携し、`tuist project repository disconnect` で連携を解除します。
- **REST API:** `/api/projects/{account_handle}/{project_handle}/vcs-connection` に対する `PUT` および `DELETE`.
- **Model Context Protocol:** `connect_project_repository` および `disconnect_project_repository` ツール。

リポジトリは、GitHubアプリのインストールでアクセスできるものである必要があり、プロジェクトはリポジトリのデフォルトブランチを採用します。アカウントトークンには `project:admin:write` スコープが必要です。

> [!TIP]
> **IP許可リスト**
>
> GitHub組織で [IP許可リスト](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) またはGitHubインスタンスがファイアウォールの内側にある場合は、連携機能がリポジトリと通信できるように、Tuistの<.localized_link href="/guides/server/network#outbound-ip-addresses">送信元IPアドレス</.localized_link>を許可リストに追加してください。

### GitHub Enterprise Server {#github-enterprise-server}

TuistはセルフホストのGitHub Enterprise Server（GHES）インスタンスとも連携します。GitHub連携カードで、 **Enterprise server** タブに切り替え、GHESのベースURL（例：`https://github.example.com`）を入力して、インストールをクリックします。

GitHubアプリは単一のGitHubインスタンスにスコープされるため、Tuistはgithub.comのアプリをあなたのGHESで再利用できません。代わりに、インストールボタンをクリックすると、GitHubの [App manifest flow](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest)に従って進みます。GHESは、管理者の操作を経てインスタンスに新しいTuistアプリを登録し、その新しいアプリの認証情報をTuistに返します。Tuistはこれらの認証情報をインストールごとに暗号化して保存し、それ以降のすべてのAPI呼び出し、Webhook署名、およびリポジトリへのリンクに使用します。

Tuistサーバーの追加設定は不要です。マニフェストフローがすべてを自動的に生成およびプロビジョニングします。

#### アプリの権限とWebhookイベント {#github-app-permissions}

Tuistには以下の **リポジトリ権限** PRコメント、バンドルサイズチェック、およびカバレッジチェックの場合:

| 権限 | アクセス | 用途 |
|---|---|---|
| メタデータ（`metadata`) | 読み取り専用 | 基本的なリポジトリメタデータ。GitHubがすべてのAppに要求します |
| プルリクエスト (`pull_requests`) | 読み取りと書き込み | ヘッドコミットのSHAを含むプルリクエストの読み取り、およびPRコメントの一覧表示、投稿、更新 |
| チェック (`checks`) | 読み取りと書き込み | バンドルサイズチェックやカバレッジチェックを含む、チェック実行の作成と更新 |
| Contents (`contents`) | 読み取り専用 | プライベートリポジトリでのカバレッジチェックとパッチカバレッジのための、コミットの読み取りと比較 |

Tuistは、バンドルサイズチェックとカバレッジチェックのアクションを処理するために、`check_run` Webhookイベントを使用します。マニフェストフローにより、このサブスクリプションは自動的に設定されます。

Appが次の権限なしで登録されていた場合、 **Contents**, プライベートリポジトリではカバレッジチェックやパッチカバレッジが提供されず、 **プロジェクト設定 → コードカバレッジ** カバレッジゲートが有効な間、そのように表示されます。GitHub Enterprise ServerインスタンスのApp設定で権限を追加し、Appがインストールされている場所で承認してください。

2026年11月より前に登録されたアプリは、以下の権限も要求していました **Issues** （読み取りと書き込み）、および `Pull request` と `Issue comment` イベント。Tuistはこれらをレポートやチェックには使用しません。Appの設定でこれらを削除できます。権限の削除は、Appを再インストールしなくても有効になります。

#### Workflowsのアプリ権限 {#github-app-workflows}

<.localized_link href="/guides/features/workflows">Workflows</.localized_link>には、マニフェストフローの要求を超える追加の権限が必要です。インスタンスのアプリ設定でこれらを追加し、その後、アプリがインストールされている場所で新しい権限を承認してください：

- **Contents** (`contents`）、読み取り専用）を、Appがまだ持っていない場合は、プッシュの受信とプライベートリポジトリのクローン用に追加してください。
- 実行を開始する`Push`および`Pull request`イベント。

#### 認証情報のローテーション {#rotating-credentials}

Tuistは、インスタンス用のアプリのプライベートキーとWebhookシークレットを保存します。組織の管理者は、アプリを再インストールすることなく、組織の統合ページにあるGitHubカードから両方を置き換えることができます。

- **プライベートキー:** GitHubインスタンスのアプリ設定で、新しいプライベートキーを生成します。 **プライベートキーを置き換える…**, をクリックし、ダウンロードしたPEMファイルをダイアログに貼り付けて確認します。Tuistは、GitHubがアプリのキーを受け入れたことを確認してから保存します。次に、アプリ設定で古いキーを削除します。GitHubアプリは複数のアクティブなキーを持つことができるため、この2つのステップの間に動作が停止することはありません。
- **Webhookシークレット:** をクリック **Webhookシークレットをローテーション…** をクリックし、ダイアログで確認します。Tuistは新しいシークレットを生成し、GitHub APIを通じてアプリに設定します。デフォルトでは、Tuistは以前のシークレットで署名された配信をさらに1時間受け入れます。GitHubが更新の確認に失敗した場合、ページには **シークレットの更新を確認できませんでした**. をクリック **更新を再試行** API接続を確認してから実行します。Tuistは、ページの再読み込み後を含め、保存された置換を再送信します。応答が不確かな場合でも、古い設定を復元することはありません。
- **Webhookシークレットの漏洩が疑される場合:** を選択 **古いシークレットをすぐに無効化する** をローテーションダイアログで確認前に選択します。Tuistは、GitHubが置換を確認できない場合でも、オーバーラップなしで古いシークレットの受け入れを停止します。これにより、再試行するまで配信が中断される可能性があります。別のシークレットを生成せずに既存のオーバーラップを終了するには、 **無効化…** の **以前のシークレット** 行でクリックし、確認します。GitHubは失敗したWebhookを自動的に再配信しません。復旧後、アプリの詳細設定から影響を受けた配信を再配信してください。

TuistはアプリのOAuthクライアントシークレットを保存しません。アプリ設定でクライアントシークレットを削除できます。

セルフホストTuistサーバーでgithub.com上のAppを手動で設定するには、<.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">セルフホスティングガイド</.localized_link>を参照してください。.

#### ブラウザとAPIのURLを分離 {#separate-browser-and-api-urls}

エンジニアが内部ホスト名経由でGitHub Enterpriseにアクセスし、サードパーティサービスが外部プロキシを使用する場合、インストールをクリックする前に両方のアドレスを設定してください。

| フィールド | 例 | 使用元 |
|---|---|---|
| **サーバーURL** | `https://github.internal.company.com` | Appの登録とインストール、およびTuistからGitHubへのリンク用のブラウザ |
| **API URL** | `https://github-proxy.company.com/api/v3` | マニフェストコードの交換、アクセストークン、リポジトリアクセス、PRコメント、およびチェック用のTuistサーバー |

API URLは、`/api/v3`またはプロキシによって公開される同等のパスを含む、完全なREST APIベースURLです。Tuistは明示的なAPI URLに`/api/v3`を追加しません。ブラウザとTuistの両方で1つのホスト名が機能する場合は空のままにしてください。既存の接続は`<Server URL>/api/v3`を使用し続けます。.

両方のアドレスは次の **同じGitHub Enterpriseインスタンスにルーティングする必要があります。**. ブラウザはServer URLに到達できればよく、APIプロキシに到達する必要はありません。TuistのサーバーはAPI URLに到達できればよく、内部ブラウザホスト名に到達する必要はありません。

外部プロキシの場合:

- Tuistのサーバーによって信頼される証明書と、パブリックIPアドレスに解決されるパブリックDNSを持つHTTPSを使用してください。API URLのオーバーライドはTuistのプライベートIP/SSRF保護をバイパスしません。オーバーライドは`github.com`や`*.github.com`エンドポイントではなく、Enterpriseインスタンスをターゲットにする必要があります。
- Tuistのすべての<.localized_link href="/guides/server/network#outbound-ip-addresses">送信IPアドレス</.localized_link>を許可リストに追加.
- Tuistが使用するREST APIエンドポイントを転送します。これには`POST /api/v3/app-manifests/{code}/conversions`が含まれます, `POST /api/v3/app/installations/{installation_id}/access_tokens`、およびコメントとチェック用のリポジトリAPIエンドポイント。これらはGitHubのアップストリームパスです。プロキシが異なるプレフィックスを公開する場合は、それに合わせて変更してください。
- HTTPリダイレクトやインタラクティブなサインインページを介さず、GitHubにリクエストを転送します。TuistはEnterprise APIのリダイレクトを自動的に追跡しないため、パブリックIPチェックをバイパスすることはできません。マニフェスト変換エンドポイントは、TuistがAppのクレデンシャルを取得する前のセットアップ中に到達可能である必要があります。GitHub Actionsのログダウンロードは例外です。TuistはHTTPS経由でのみ署名付きアーカイブリダイレクトに従い、すべての宛先をチェックしてパブリックIPにピン留めし、インストーレーショントークンを転送しません。

GitHubは内部ホスト名を使用してページネーションリンクを返す場合があります。Tuistは設定されたGitHubインスタンスからのリンクをAPI URL上にリベースし、プロキシのパスプレフィックスを保持します。無関係なオリジンへのリンクは拒否されます。

別途、GitHubは`https://tuist.dev/webhooks/github`（またはセルフホストTuistサーバー上の`/webhooks/github`）にwebhookを配信できる必要があります。エンジニアはブラウザコールバックを完了するためにTuistに戻れる必要があります。API URLはいずれの宛先も変更しません。

組織管理者は、既存のEnterpriseインテグレーションのAPI URLを **API URLを保存** インテグレーションカードのボタンを使用して変更またはクリアすることもできます。Appの再インストールやプロジェクトの再接続は不要です。クリアすると`<Server URL>/api/v3`が復元されます。保存するとURL形式が検証されますが、プロキシの接続性は検証されません。インストルックアップはキャッシュされるため、webhook処理が変更されたアドレスを使用するまでに最大1分かかる場合があります。すでに処理中のリクエストは引き続き以前のアドレスを使用する可能性があります。

> [!NOTE]
> **ホストされたTuistサーバーではEnterpriseプランのみ**
>
> ホストされたTuistサーバー（`https://tuist.dev`）では、GitHub Enterprise Serverインテグレーションは以下の **Enterprise** プランの組織にのみ提供されます。セルフホストTuistデプロイメントでは、どのプランでも使用できます。

## プル/マージリクエストコメント {#pull-merge-request-comments}

GitHubアプリはTuistの実行レポートを投稿します。これにはPRのサマリーが含まれ、最新の<.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">プレビュー</.localized_link>または<.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">テスト</.localized_link>へのリンクが含まれます。:

Tuistは結果が届くたびに1つのコメントを更新します。Gradleビルドはルートプロジェクトとリクエストされたタスクのセットごとに個別に表示され、同じタスクを再実行するとその実行の前の結果が置き換えられます。完全なビルド履歴はTuistで引き続き利用できます。

コメントはデフォルトで有効になっており、既存の統合のレポート機能は維持されます。プロジェクトのコメントをオフまたはオンにするには、次の場所を開きます。 **プロジェクト設定 → 連携** に移動し、 **GitHub → 実行レポートコメント**. 設定はプロジェクトごとに存在します。リポジトリの接続は引き続き組織の設定で管理されます。

コメントを無効にしても、ビルドまたはテストのアップロード、GitHub Actionsのジョブサマリー、リポジトリの接続、またはその他のGitHub連携機能は無効になりません。既存のコメントは削除されません。

![プルリクエストのコメントを示す画像](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [!NOTE]
> **要件**
>
> コメントは、CI実行が<.localized_link href="/guides/server/authentication#continuous-integration">認証されている</.localized_link>場合にのみ投稿されます。.

> [!NOTE]
> **`GITHUB_REF`**
>
> PRコミットではなく、例えばGitHubのコメントによってトリガーされるカスタムワークフローを使用している場合、`GITHUB_REF`変数が`refs/pull/<PR_NUMBER>/merge`または`refs/pull/<PR_NUMBER>/head`のいずれかに設定されていることを確認する必要があるかもしれません。.
>
> `GITHUB_REF`環境変数をプレフィックスとして、`tuist share`などの関連コマンドを実行できます。 <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## プルリクエストのアーティファクト {#pull-request-artifacts}

GitHub.comでは、Tuistは実行レポートを [プルリクエストのアーティファクト](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts)として公開します。これはプルリクエストの **Artifacts** タブで開き、まず注意が必要な項目から表示されます。

- **テストの失敗**, にはエラー内容と、過去30日間の他のCI実行で各テストが合格した回数が表示されます。
- **不安定なテスト** は同じコミットで失敗と成功を繰り返したもので、最後に不安定になった時期も表示されます。
- **テストのない変更行**, はコード内に表示されます。

その後に、モジュールとファイル別のプレビュー、テスト実行、ビルド、カバレッジが続きます。

![テスト、カバレッジ、ビルドのサマリーと不安定なテストを含む、プルリクエストのアーティファクトとしてのTuist実行レポート](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

プルリクエストのアーティファクトはパブリックプレビュー中のため、レポートを表示したいユーザーは各自のGitHubアカウントで有効化する必要があります。

1. GitHubでプロフィール画像をクリックし、 **Feature preview**.
2. を選択 **Pull Request Artifacts**, をクリックし、 **Enable**.

プルリクエストのコメントは他の全員およびGitHub Enterprise Serverで引き続き利用できます。 **実行レポートコメント** で **プロジェクト設定 → 連携** 無効にすると、両方が無効になります。

## GitHub Actionsのジョブサマリー {#github-actions-job-summary}

Tuist CLIとGradleプラグインは、テストとビルドの結果を [ジョブサマリー](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/) に書き込みます。サマリーにはTuistの完全なレポートへのリンクが含まれており、不安定なテストやバンドルサイズの差分などの詳細なインサイトを確認できます。

Gradleの場合、正常にアップロードされた各ビルドまたはテストレポートは、`gradle/actions/setup-gradle`などのツールによって書き込まれた他のコンテンツを保持しつつ、独自のサマリーを追加します。これにはジョブサマリーサポートを含むプラグインバージョンが必要です。古いGradleプラグインバージョンは、GitHubアプリのPRコメントを通じてのみレポートします。ジョブサマリーにはGitHubアプリの接続は不要であり、 **実行レポートコメント** を無効にしても影響はありません。

GitHub Actionsのサマリー宛先が利用可能な場合、Gradleは`uploadInBackground`が有効になっていても、終了前にアップロードとサマリーを待ちます。GitHubはワークフローステップが完了したときにサマリーをキャプチャします。

![GitHub ActionsのジョブサマリーにTuistの実行レポートを示す画像](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

これは特に [マージキュー](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue)と組み合わせて使用する際に役立ちます。マージキューの実行はプルリクエストに紐付けられないためコメントは投稿されませんが、ジョブサマリーには引き続き結果が表示されます。

> [!NOTE]
> **要件**
>
> ジョブサマリーにはレポートの正常なアップロードが必要です。ホストされたTuistサーバーでは、CI実行が<.localized_link href="/guides/server/authentication#continuous-integration">認証されている</.localized_link>必要があります。セルフホストインスタンスでは、ネットワーク信頼レポート公開が有効になっている場合、認証情報不要のレポートも受け入れ可能です。
