---
{
  "title": "GitLab CI",
  "titleTemplate": ":title · CIプロバイダー · Runners · 機能 · ガイド · Tuist",
  "description": "パイプラインタグでマシンを選択して、Tuist RunnersでGitLab CIジョブを実行します。"
}
---
# GitLab CI {#gitlab-ci}

パイプラインはGitLab内に保持されます。Tuistは各ジョブに対して隔離されたLinuxまたはmacOSマシンを提供し、そのログと結果をGitLabおよびTuistダッシュボードに報告します。GitLab 19.3以降が必要です。GitLab.comおよびパブリックHTTPS経由でアクセス可能なセルフマネージドインスタンスがサポートされています。

1. **GitLabランナーの作成** プロジェクトの **Settings → CI/CD → Runners**, でプロジェクトランナーを作成します。グループランナーを使用することもできます。ランナータグとして使用したいTuistプロファイルラベル（例：`tuist-linux`や`tuist-macos`）をすべて追加し、 **タグなしジョブの実行**. を無効にします。GitLabが表示する`glrt-`で始まる認証トークンを控えておきます。自分のマシンにランナーをインストールする必要はありません。
2. **Tuistでの接続** で **設定 → インテグレーション**, で **接続** をGitLab CIカードで選択します。GitLabのURLとランナー認証トークンを入力します。この接続は、異なるプロファイルを使用するジョブを提供できます。トークンは暗号化して保存され、再度表示されることはありません。オプションで、マージリクエストパイプラインがキャッシュボリュームを保存できるようにAPIアクセストークンを追加します。詳細は [マージリクエストパイプライン](#merge-request-pipelines).
3. **各ジョブでのマシン選択** ジョブの`tags`に正確に1つの<.localized_link href="/guides/features/runners/profiles">Tuistプロファイルラベル</.localized_link>を設定します。登録済みのGitLabランナーも同じタグを持っている限り、他のタグも許可されます。

   ```yaml
   # .gitlab-ci.yml
   linux-check:
     tags: [tuist-linux]
     script:
       - uname -a

   test:
     tags: [tuist-macos]
     script:
       - tuist test
     retry:
       max: 2
       when: runner_system_failure
   ```

4. **プッシュと確認** Tuistは1分以内にポーリングを開始します。ジョブは **Runners**, の下に、GitLabジョブへのリンク、ログ、およびマシンのメトリクスとともに表示されます。GitLabはジョブの実行中にログを受け取ります。Tuistはジョブ完了時にマスクされたログを受け取ります。

Tuistは各アサインメントから`CI_JOB_TAGS`を読み取り、接続されたTuistアカウント内でプロファイルを解決します。`CI_RUNNER_TAGS`からマシンを推測したり、デフォルトプロファイルを使用したりすることはありません。Tuistプロファイルタグが不足している、不明、または複数存在する場合、取得したジョブは失敗し、そのGitLabログに説明が記録されます。パイプライン変数で`CI_JOB_TAGS`をオーバーライドしないでください。

## 実行環境 {#execution-environment}

ジョブはGitLabの **shell executor** を隔離されたマシン内で使用します。チェックアウト、CI変数、`before_script`、, `script`, `after_script`、アーティファクト、およびキャンセルはGitLab Runnerによって処理されます。パイプラインの`image:`および`services:`設定はこのシェル環境を構成しません。<.localized_link href="/guides/features/runners/profiles">ランナーイメージ</.localized_link>にインストールされているツールを使用するか、スクリプト内でインストールしてください。

再利用可能なランナー認証トークンはTuistサーバーに保持されます。マシンはアサインされたジョブの認証情報のみを受け取ります。キャッシュ署名の付与は現在、GitLabジョブに対しては保留されています。カスタムLinuxキャッシュボリュームは、GitLabのAPIを通じてジョブのIDと保存権限を検証します。オーバーライド可能なCI変数は信頼を確立しません。

GitLabは、Tuistがジョブを取得するとすぐにそのジョブを実行中としてマークし、タイムアウトを開始します。Tuistがすでに取得したジョブがアカウントの同時実行数上限に達している間、それ以降のジョブはGitLabで待機状態のままになります。取得されたジョブは、ジョブのタイムアウト（最大12時間）までマシンを待ちます。その時間までにマシンが利用可能にならない場合、Tuistは`runner_system_failure`でアサインメントを失敗させ、上記の再試行ポリシーによりGitLabが再試行します。同じポリシーが、失われたランナーマシンにも適用されます。

## トークンのローテーションと接続解除 {#rotating-tokens-and-disconnecting}

接続のトークンを更新し、 **変更を保存** を選択してローテーションします。トークンを空白にすると、既存の認証情報が保持されます。

**接続解除** は取得を停止し、待機中のアサインメントを失敗させます。実行中のジョブは独自の認証情報で継続します。GitLabに接続できない場合、Tuistは無効化された接続を保持したまま、待機中のアサインメントのキャンセルを再試行します。これらのアサインメントが完了すると、接続は削除されます。

## キャッシュボリューム {#cache-volumes}

<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>を使用して、ジョブ間でXcode、モジュール、Gradleのキャッシュやその他のディレクトリを保持します。チェックアウト後、かつそれらを利用するコマンドの前に追加します。Xcodeキャッシュボリュームはコンパイル成果物をランナー上に保持します。ランナー間および開発者のマシンと共有するには、<.localized_link href="/guides/features/runners/cache-volumes#xcode-remote-cache">リモートXcodeキャッシュも有効にします</.localized_link>。.

### マージリクエストパイプライン {#merge-request-pipelines}

プロジェクトのプッシュ、スケジュール、およびWebパイプラインは、変更をキャッシュボリュームに保存します。マージリクエストパイプラインはキャッシュを使用し、接続にAPIアクセストークンが設定されている場合にのみ変更を保存します。

1. GitLabで、 **Reporter** ロールおよび `read_api` スコープを持つプロジェクトまたはグループのアクセストークンを作成します。グループトークンは、Tuistランナーで実行されるグループ内のすべてのプロジェクトに適用されます。
2. で **設定 → インテグレーション**, に貼り付け、 **APIアクセストークン** のGitLab CIカードに設定し、 **変更を保存**.

Tuistは次に、各マージリクエストパイプラインに紐づくマージリクエストを読み取ります。プロジェクト自身のブランチから作成されたマージリクエストのパイプラインは、変更をマージリクエストのソースブランチ配下に保存するため、ランナープロファイルの<.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">ブランチ設定</.localized_link>がそのブランチに適用されます。フォークからのマージリクエストが変更を保存することはありません。

マージトレインパイプラインは自身のマージリクエストに先行するマージリクエストもビルドするため、それらすべてが同じプロジェクトからのものである場合にのみ変更を保存します。マージリクエストを10件以上ビルドする場合、あるいはファストフォワードトレインにおいて先行するマージリクエストまたは自身のマージリクエストが複数のコミットをスカッシュせずに追加する場合は、何も保存されません。

Tuistがマージリクエストを読み取れない場合でもジョブは実行されキャッシュを利用しますが、変更は破棄されます。

## サンドボックスの事前ビルド {#sandbox-prebuilds}

同じAPIアクセストークンで、TuistがGitLabプロジェクト用に<.localized_link href="/guides/features/sandboxes#ready-macs">準備済みのMac</.localized_link>を整備できます。プロジェクトのデフォルトブランチの`tuist.toml`を読み取り、事前ビルドを実行するMacへクローンします。そのためには、トークンに`read_repository`スコープを追加します。詳細は<.localized_link href="/guides/features/sandboxes#gitlab-repositories">GitLabリポジトリ</.localized_link>を参照してください。.
