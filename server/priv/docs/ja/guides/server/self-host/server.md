---
{
  "title": "Server",
  "titleTemplate": ":title | セルフホスティング | Server | Guides | Tuist",
  "description": "Tuistサーバーを独自のインフラにデプロイする方法について説明します。"
}
---
# サーバー {#server}

インフラストラクチャをより細かく制御したい組織向けに、Tuistサーバーのセルフホスト版を提供しています。このバージョンでは、Tuistを独自のインフラにホストできるため、データのセキュリティとプライバシーを確保できます。

> [!警告]
> **ライセンスが必要**
>
> Tuistのセルフホストには、正式な有料ライセンスが必要です。Tuistのオンプレミス版は、Enterpriseプランの組織でのみ利用できます。このバージョンに関心がある場合は、 [contact@tuist.dev](mailto:contact@tuist.dev).

## リリースサイクル {#release-cadence}

TuistサーバーとKuraキャッシュサーバーは、3つのGHCRイメージチャネルを通じて提供されます。 **canary** ( `main` へのコミットごと), **release candidate** (毎週月曜日に作成され、1週間テストされます)、および **stable** (翌月曜日に昇格されます)。stableリリースのみが `:latest` を更新し、デフォルトで解決されます。canaryとrelease candidateは、タグをピン留めすることでオプトインするGitHubのプレリリースです。ServerとKuraは同じ週次のリリースサイクルに従い、<.localized_link href="/cli/release/channels">Tuist CLIのリリーススケジュール</.localized_link>と同期して進行します。.

Tuistは [セマンティックバージョニング](https://semver.org/) に従い、予測可能なバージョニングと互換性を確保しています。メジャーバージョンは、セルフホストユーザーとの調整が必要なTuistサーバーの破壊的変更に使用されます。メジャーバージョンアップは滅多に行われませんが、万一必要な場合は、スムーズに移行できるよう協力いたします。

各チャネルの作成方法、デプロイメントでのチャネルのピン留め方法、およびステージング環境で次期リリースをテストしている間、本番環境を安定したslow-movingラインに維持するための推奨戦略については、<.localized_link href="/guides/server/self-host/release/channels">リリースチャネル</.localized_link>のページを参照してください。

## ブラウザセッションのアップグレード {#browser-session-upgrade}

ブラウザセッションは、認証されたページリクエストまたはLiveViewの操作が7日間ない場合、または認証から30日後のいずれか早い方に失効します。「ログイン状態を保持」は同じサーバー側セッションを復元するだけで、いずれの期限も延長しません。アクティビティは1分ごとにチェックポイントされるため、アイドル状態のセッションは最大59秒早く失効する可能性があります。WebSocketのハートビート、自動再接続、およびバックグラウンド更新ではアクティビティは更新されません。これらの期限は、マシンクレデンシャルやAPIトークンの有効期間には影響しません。

アップグレードされたアプリケーションプロセスを開始する前に、追加的な `users_tokens` マイグレーションを実行してください。既存の行はバックフィルされません。作成時間が非アクティブ期間と絶対有効期限を決定し、SSOが強制される組織にアクセスする前に新たに認証する必要があります。コールバックのプロバイダー、issuerまたは検証済みWorkspace、およびカスタムSSO接続はサーバー側に保存され、組織の現在の設定と比較されます。リンクされたアカウントは、セッション認証の証明にはなりません。

ポリシーが適用されたとみなす前に、すべてのWebレプリカをアップグレードしてください。古いバイナリは以前の60日間のセッションをそのまま受け入れ、新しいLiveViewの境界を強制しません。バージョンが混在していてもスキーマは互換ですが、ポリシーは同等ではありません。ユーザーは再度サインインする必要があります。古いバイナリへのロールバックはこれらの制御を弱体化させます。スキーマのロールバックが必要な場合は、新しいフィールドを読み取るすべてのバイナリを停止してからフィールドを削除してください。再認証を回避するために、古いセッションを延長したり、由来を推測したりしないでください。

## 認証アプリMFA {#authenticator-app-mfa}

サーバーにはネイティブの認証アプリ（TOTP）による二要素認証が含まれています。ダッシュボードにはまだリンクがありませんが、今後のリリースで設定画面へのエントリーポイントが追加されます。有効化フラグ、ホストサービスの依存関係、またはIDプロバイダーのクレデンシャルは不要で、必要なのはPostgreSQL、以下のマイグレーション、TOTP認証アプリ、およびすべてのサービングレプリカで共有される安定した暗号化キー（`TUIST_SECRET_KEY_ENCRYPTION`、フォールバックは `TUIST_SECRET_KEY_BASE`）のみです。サーバーと認証アプリの時刻を同期させてください。MFAの検証と、5分間に5回までの失敗コードの共有バジェットには、RedisではなくPostgreSQLの行ロックが使用されます。

セットアップには、過去5分以内のサインイン、TOTP認証アプリへのセットアップキーの入力、およびアプリで生成されたコードの確認が必要です。10個の使い捨てリカバリーコードが一度表示されますので、安全に保管してください。認証因子の無効化にも、最近のサインインと、未使用の認証アプリまたはリカバリーコードが必要です。認証因子を変更すると、他のブラウザセッションは取り消されます。パスワードのリセットではMFAは削除されませんが、1つ例外があります。SCIMプロビジョニングによって作成または名前が変更されたアカウントのアドレスの所有を誰かが初めて証明した場合、Tuistはそれ以前に登録された認証アプリを削除します。これは、組織側でそのアプリを登録していた可能性があるためです。オーナーがすでにアカウントを所有していた場合、すでにリンクされているサインインで戻ってきた場合、または所属組織の信頼されたログインドメイン、あるいは `TUIST_OPERATOR_EMAIL_DOMAIN` にアドレスを持っている場合、アプリはそのまま残ります。それ以外の場合、この実装では認証因子を紛失した際の、メールのみによる認証や管理者によるバイパスは提供されません。

登録後、フェデレーテッドサインインを含むすべての新しいブラウザサインインでは、セッションの受け取りまたはブラウザベースのCLI/デバイス認証を完了する前に、ネイティブの第二ファクターが必要です。直接のパスワードおよびApple APIログインは、登録済みユーザーを拒否し、ブラウザサインインを使用するよう指示します。登録済みユーザーの新しいメールエージェント要求には、MFAで検証されたブラウザセッションが必要です。メールボックスのみのレガシー要求は拒否されます。既存のAPIトークン、マシンクレデンシャル、ワークロードID、およびそれらの更新ルールは変更されません。これはオプションのユーザーごとのサポートであり、組織全体のMFA義務付けでも、IDプロバイダー独自のMFAポリシーの検証でもありません。組織のSSOでは、ネイティブファクターに加えて、正しく設定されたプロバイダー/issuerが引き続き必要です。

登録、サインイン、リカバリーコードの使用、またはMFAの無効化にメールは必要ありません。ファクター変更の通知はベストエフォートで行われます。配信に失敗しても、完了した変更が取り消されることはありません。

別の追加マイグレーションである `user_mfa` と/`users_tokens.mfa_verified_at` を新しいバイナリより前に実行してください。TOTPシークレットは既存のVault暗号化キーを使用するため、そのキーとバックアップを保持してください。以下のアップグレードを完了させてください。 **MFA登録を許可する前に、すべての認証提供レプリカの**. 古いバイナリはネイティブMFAをバイパスできるため、登録後のポリシー互換なロールバック対象にはなりません。MFAスキーマを削除すると、登録状態とリカバリー状態が破棄されます。先にリーダーを停止し、暗号化されたバックアップを保持してください。バージョン混在時のスキーマ互換性は、MFAまたはブラウザセッション制御のいずれかが適用されていることの証拠にはなりません。

## OAuthのアップグレードとロールバックの境界 {#oauth-upgrade-and-rollback-boundary}

既存のインストールにおけるOAuthエンティティキャッシュの削除には、段階的なアップグレードが必要です。OAuthキャッシュの無効化を停止するバージョンをデプロイする前に、まず権限を持つ読み取り互換性リリースをデプロイしてください: [#14040](https://github.com/tuist/tuist/pull/14040) から **すべてのOAuthリーダーおよびライター**. この互換性ステージは、まず **1.355** リリースラインで利用可能です。`ghcr.io/tuist/tuist:1.355.0-rc.1` に含まれています。本番環境では、プロモート後に安定した `1.355.x` リリースを使用してください。1.354以前のインストールは、削除を含む後のリリースにアップグレードする前に、このステージを完了する必要があります。1.355ラインは互換性のみに留め、無効化の削除をバックポートしないでください。

元の互換性コミットは `ghcr.io/tuist/tuist:sha-c8e54471a425` としても利用可能です。別のイメージが互換性ステージとして適しているのは、権限を持つ読み取りを保持し、 **従来の無効化を維持している** 場合のみです。古いコンシューマーが残っている間、トラフィックを提供する前に、リフレッシュトークンルックアップインデックスを含む、そのステージの通常のデータベースマイグレーションを実行してください。

各環境のすべてのWebレプリカ、バックグラウンドワーカー、スケジュールされたジョブ、および個別にピン留めされたプロセッサイメージを確認してください。互換性のロールアウトが完了するのを待ち、無効化を削除する前にキャッシュ読み取りバイナリが残っていないことを確認してください。自動アップグレード時にフローティングイメージタグがこのステージをスキップしないようにしてください。古いコンシューマーのない新規インストールには、中間デプロイは不要です。

> [!警告]
> **権限を持つ読み取りロールバックターゲットを維持する**
>
> 無効化が削除された後、通常のローリングロールバックは #14040 または他の権限を持つ読み取りバージョンをターゲットにする必要があります。保持されたOAuthキャッシュエントリは、無効化なしのプロセスがすべて停止した後でも古くなっている可能性があり、再起動されたキャッシュ読み取りレプリカはピアからそれらをインポートする可能性があります。
>
> さらにロールバックするには、 **すべての** 無効化なしのOAuthコンシューマーを停止およびドレインし、次に **すべての** 保持されているBorutaキャッシュ参加者をクリアまたは置換してから、キャッシュ読み取りコンシューマーを開始します。保持されている参加者が再参加しないようにしてください。イングレスのドレインのみ、またはWebレプリカの再起動のみでは不十分です。キャッシュをクリアしたりデータベースマイグレーションを自動的にロールバックしたりするのではなく、この回復についてTuistサポート窓口と調整してください。

## マルチレプリカクラスタリング {#multi-replica-clustering}

サポートされているマルチレプリカWebデプロイメントには、認証の権限としてではなく、レプリカ間のPhoenix PubSubおよびOban PG通知のためにErlangクラスタリングが必要です。`server.cluster.enabled` がfalseの場合、チャートは1つ以上のレプリカに成長できるオートスケーラーを含め、複数のレプリカを拒否します。以前に受け入れられた非クラスターデプロイメントは、ガードを回避するのではなく、このアップグレードを計画する必要があります。メンバーシップを変更する前に、無効化の削除を含む<.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">OAuthアップグレードシーケンス</.localized_link>を完了してください。

シークレットマネージャーを使用してリリース名前空間にプライベートcookie Secretを作成し、その名前とキーを設定します。

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

cookieは高いエントロピーを持ち、参加するすべてのWebレプリカで共有されている必要があります。公開イメージに埋め込まれたcookieは絶対に使用しないでください。配布cookieを所持していると、そのノードでリモート実行が許可されます。分散リリースの起動は、DNS検出なしで明示的に設定された `RELEASE_DISTRIBUTION=name` または `sname` を含め、欠落しているプライベート `RELEASE_COOKIE` または無効なポートを拒否するようになりました。非チャートデプロイメントは `TUIST_CLUSTER_DNS_SERVICE` も設定する必要があります。, `TUIST_CLUSTER_APP_NAME` およびPod IP/ノード名を一貫して設定してください。現在、検出にはIPv4 Aレコードが使用されています。

通常のサーバー接続 `helm upgrade` では、`cookieExistingSecret` を空にするとcookie Secretが作成され、後続のアップグレードでその現在の値が再利用されます。オフラインの `helm template`、Argo CD、およびライブSecretルックアップを持たない他のGitOpsレンダラーは、その生成された値を保持できないため、個別に管理された安定したSecretによってサポートされる `cookieExistingSecret` を使用する必要があります。ライブクラスターのローテーションのためにcookieキーを暗黙に変更しないでください。cookieのローテーションには、すべての参加者の調整されたマイグレーション/再起動が必要です。Secretの更新だけでは既存のプロセスは更新されません。

イメージに組み込まれたcookieからの最初のロールアウトは、すべてのWebレプリカがプライベートSecretを使用するまで、古い/新しいメンバーシップの分離された島を形成します。リアルタイム更新のマイグレーションウィンドウを計画してください。後続のローリングデプロイメントは混合バージョンクラスターを形成するため、実際の古い/新しいバージョン間でPubSub、Oban通知、およびピア置換を評価してください。これらの通知は永続的な配信保証ではありません。互換性のあるバージョンにロールバックするときは、権限を持つ読み取りロールバックイメージを保持し、同じプライベートcookieを維持してください。

EPMD（TCP 4369）および設定された配布ポートは、信頼されたサーバーピア間でのみ許可し、テナントワークロードやパブリックネットワークからは絶対に許可しないでください。環境での実際のイングレス/エグレスの分離を確認してください。NetworkPolicyをレンダリングしても、適用やバックエンドの到達性が証明されるわけではありません。継続的な負荷の下にある2レプリカのカナリアは、プロモーション前に参加、ローリング置換、および障害/回復をパスする必要があります。DNSはピアの検出に使用され、一時的な失敗や部分的な応答で健全なノードを切断するために使用されるものではありません。実際のノード損失とOTPパーティション防止は引き続き適用されます。libclusterは、接続を閉じずに保持コールバックに対して成功した「切断」操作をログに記録する場合があります。そのログ行だけでなく、ノードのアップ/ダウンイベントまたは `Node.list()` から実際のメンバーシップを確立してください。

## 継続的デプロイメント {#continuous-deployment}

本番環境は安定したマイナーライン（例: `ghcr.io/tuist/tuist:1.351`）にピン留めし、日常的なアップグレードではバックポートされた修正のみをリリースすることをお勧めします。安定ラインは、リリース候補チャネルで1週間のソークテストを経た後、毎週月曜日の06:00 UTCにプロモートされます。カナリアまたは現在のリリース候補タグ上のステージング環境は、リグレッションがユーザーに到達する前に検出します。推奨されるピン留め戦略については、<.localized_link href="/guides/server/self-host/release/channels">リリースチャネル</.localized_link>を参照してください。

マニフェストを変更せずに新しい機能が安定化次第取り込みたい場合は、`:latest` にピン留めしてください。このタグは毎週月曜日の朝に1回移動するため、それに応じてデプロイウィンドウをスケジュールしてください。以下は、そのペースで最新の安定イメージをチェックしてデプロイするGitHub Actionsワークフローの例です。

```yaml
name: Update Tuist Server
on:
  schedule:
    - cron: '0 8 * * 1' # Mondays 08:00 UTC, after the weekly stable promote
  workflow_dispatch: # Allow manual runs

jobs:
  update:
    runs-on: ubuntu-latest
    steps:
      - name: Check and deploy latest version
        run: |
          # Your deployment commands here
          # Example: docker pull ghcr.io/tuist/tuist:latest
          # Deploy to your infrastructure
```

<span id="network-trusted-report-publishing"></span>
<span id="network-trusted-cache-access"></span>

## ネットワーク信頼アクセス {#network-trusted-access}

セルフホスト環境では、信頼されたネットワーク上の開発者がサインインなしでインサイトの送信、キャッシュの使用、またはその両方を行えるようにできます。ダッシュボードと管理機能には引き続き認証が必要です。

必要な機能のみを有効にします:

| サーバー環境変数 | サインインなしで許可 |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | ビルドおよびテストのインサイトを送信 |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | キャッシュされたビルド成果物の読み取りと書き込み |

両方の設定は **デフォルトでオフです**, 独立しており、プライベートプロジェクトを含むすべてのアカウントとプロジェクトにインスタンス全体で適用されます。これらはホスト版Tuistでは利用できず、セルフホスティングライセンスの代わりにはなりません。

以前の `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` という名前は、`TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` が設定されていない場合の互換性フォールバックとして残っています。

> [!警告]
> これらの設定は、厳格に管理されたオフィスネットワークまたはVPN境界の内側でのみ有効にしてください。有効化されたエンドポイントにアクセスできるユーザーは誰でもレポートを送信でき、キャッシュアクセスが有効な場合はキャッシュされた成果物の読み取りや上書きが可能です。これにより、テレメトリの偽造、キャッシュポイズニング、キャパシティ枯渇が発生する恐れがあります。レポートのレスポンスによって、プライベートプロジェクトのハンドルやビルドシステムが漏洩する可能性もあります。TuistはVPNメンバーシップを検証したり、転送されたIPヘッダーをメンバーシップの証明として信頼したりしません。

### インスタンスの設定 {#network-trusted-instance-configuration}

1. ファイアウォールまたはプライベートイングレスを使用して、Tuistサーバー、すべてのKura HTTP/gRPCリスナー、およびBazel BESイングレスを信頼されたネットワークに制限します。
2. クライアントをアップグレードする前に、すべてのサーバーとKuraレプリカをアップグレードしてください。`KURA_AUTH_TUIST_URL`とそのコントロールプレーン認証情報を使用してKura認証を有効にしておきます。これを無効にすると、これらの制限が回避されます。キャッシュエンドポイントは<.localized_link href="/guides/features/cache/self-hosting">セルフホストキャッシュガイド</.localized_link>を使用して設定します。.
3. 上記の目的の変数を関連するすべてのTuistサーバーレプリカに設定し、再起動または再デプロイします。設定を有効にするのは正確な値 `true` のみです。ダッシュボードのトグルや個別のKuraフラグはありません。

### クライアントの設定 {#network-trusted-client-configuration}

互換性のある各クライアントに、最終的なセルフホストサーバーのURLとプロジェクトを設定します。クライアントは、認証情報がない場合にどの機能が有効になっているかを自動的に検出します。クライアント側のオプトインは不要です。検出はリダイレクトに従いません。既存の認証情報は引き続き使用され、無効な認証情報または更新に失敗した認証情報は、匿名フォールバックではなくエラーを引き起こします。回復するには、再度サインインするか、明示的にサインアウトしてください。

インサイトアクセスを有効にする前に、認証情報を共有するすべてのツールを、破損または拒否された認証情報を保持し、読み取り不可能な認証情報ディレクトリを拒否し、署名なしレポートからGitオリジンを省略するバージョンにアップグレードします。古いツールは認証情報を削除し、意図せず匿名フォールバックを許可する可能性があります。サーバーのみのアップグレードではこれを修正できません。サーバーに検出サポートがない場合、または古いバージョンにロールバックされた場合は、クライアントは認証を行う必要があります。以前の `TUIST_NETWORK_TRUSTED_PUBLISHING` クライアント設定は適用されなくなりました。

- **インサイト:** アーカイブ、添付ファイル、カバレッジ、シャードプランニング、または既存のレポートへのアクセスなしで、完了したXcode、Gradle、Elixir/Mix、およびBazelレポートのみを送信します。アクタークレームは未検証です。署名なしテレメトリは、信頼されたテストエビデンスや自動化を駆動しません。<.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, <.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link>、および<.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link>ガイドで、クライアントの設定とプライバシーの詳細を確認できます。
- **キャッシュ:** CLIコンパイル/モジュールキャッシング、Bazelキャッシング、およびGradleタスクキャッシングをサポートします。キャッシュのパージとリモートアセットのダウンロードには引き続き認証情報が必要です。サポートのないクライアントは認証を継続する必要があります。
- **Bazel:** レポートには明示的な `TUIST_BAZEL_BES_BACKEND` と互換性のあるKuraが必要です。キャッシュとレポートのオプションは独立して有効化されます。認証情報またはいずれかの設定を変更した後は `tuist bazel setup` を再実行し、コンパイルキャッシュの設定変更後は `tuist cache config` を再実行してください。

レポートリクエストは、プロジェクトごとに8 MB、1分あたり60リクエスト、1日あたり10,000リクエストに制限されています。レポートは、保持できるアイテム数（20,000タスクやテストケースなど）および全体的なJSON構造によっても制限されます。大規模なリポジトリでは、`TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES`（サーバーの50 MBリクエスト制限まで）と、すべてのアイテムおよび構造制限を乗算する `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` を使用してこれらの制限を引き上げることができます。制限を超えたレポートはHTTP 413で応答されます。制限を引き上げると、信頼されたネットワーク上の誰でも比例して大きなリクエストを送信できるようになるため、イングレスのボディ制限も合わせて調整してください。複数のレプリカでデプロイメント全体のクォータを構成するには、共有Valkeyを設定します。そうでない場合、制限はプロセスごとになります。設定された共有クォータバックエンドが利用できない場合、署名なしレポートは拒否されます。イングレスの接続、ボディ、およびレート制限も追加してください。

### ネットワーク信頼アクセスの無効化 {#disable-network-trusted-publishing}

関連する変数を `false` に設定し、再起動します **関連するすべてのサーバーレプリカ**. 古いレプリカは、置き換えられるまで認証情報なしのリクエストの受け入れを継続する場合があります。キャッシュアクセスは、最後のレプリカが切り替わってから60秒以内に新しいリクエストに対して停止します。転送中の転送はキャンセルされません。即時の取り消しが必要な場合は、まずイングレスでトラフィックをブロックしてください。既存のレポートは通常の可視性と保持期間を維持し、認証されたクライアントは引き続き動作します。

## ランタイム要件 {#runtime-requirements}

このセクションでは、Tuistサーバーを独自のインフラストラクチャでホストするための要件について説明します。

### 互換性マトリックス {#compatibility-matrix}

Tuistサーバーはテスト済みであり、以下の最低バージョンと互換性があります:

| コンポーネント | 最低バージョン | 備考 |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse | {{minimum_supported_clickhouse_version}} | 分析に必要 |

### Docker仮想化イメージの実行 {#running-dockervirtualized-images}

サーバーは [Docker](https://www.docker.com/) イメージを [GitHubのContainer Registry経由で配布しています。](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

これを実行するには、インフラストラクチャがDockerイメージの実行をサポートしている必要があります。ほとんどのインフラストラクチャプロバイダーはこれをサポートしています。なぜなら、Dockerは本番環境でソフトウェアを配布および実行するための標準的なコンテナとなっているからです。

### Postgresデータベースが {#postgres-database}

Dockerイメージの実行に加えて、 [Postgresデータベースが](https://www.postgresql.org/) リレーショナルデータの保存に必要です。ほとんどのインフラストラクチャプロバイダーは、そのサービスにPostgresデータベースを含んでいます（例： [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **マイグレーション**
>
> Dockerイメージのエントリポイントは、サービスを開始する前に、保留中のスキーママイグレーションを自動的に実行します。


### ClickHouseデータベース {#clickhouse-database}

Tuist は [ClickHouse](https://clickhouse.com/) を使用して、大量の分析データを保存およびクエリします。ClickHouseは **必須です** 。ビルドインサイトなどの機能に必須です。ClickHouseをセルフホストするか、ホステッドサービスを使用するかを選択できます。

> [!NOTE]
> **マイグレーション**
>
> Dockerイメージのエントリポイントは、サービスを開始する前に、保留中のClickHouseスキーママイグレーションを自動的に実行します。

バンドルされているDocker ComposeおよびHelmに組み込まれたClickHouse設定は、ClickHouseのテキストログレベルをイメージのデフォルトである`trace`から`information`に下げます。これが`system.text_log`のボリュームの大部分を占めています。どちらの設定も、ClickHouse独自の`system.*`オペレーションログテーブルの上限を設定できます。これらはデフォルトでは無制限ですが、デフォルトではオフになっています。詳細は以下を参照してください。外部ClickHouseデプロイメントは、これらのオペレーションログをClickHouseサービスで直接設定する必要があります。

#### ClickHouseレプリケーショントポロジ {#clickhouse-replication-topology}

Tuistの背後にあるマルチレプリカClickHouseは、ClickHouse Cloudでのみサポートされています。セルフマネージドClickHouseはシングルレプリカです。

インジェストマイグレーションはプレーンな`MergeTree`エンジンを出力します。Cloud上ではこれが透過的に`SharedMergeTree`になるため、書き込みは共有オブジェクトストレージに保存され、任意のレプリカ数で動作します。セルフマネージドClickHouseでは、`MergeTree`は1つのレプリカのローカルディスクにのみ書き込みます。マルチレプリカセットアップでは、接続ユーザーの`database_replicated_allow_only_replicated_engine`の設定に応じて、インジェストがレプリカ間でサイレントに分割されるか、`UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.`エラーでCREATEが拒否されます。

セルフマネージドClickHouseでは、1つのレプリカを持つ1つのシャードで実行し、ClickHouseデータディレクトリの定期バックアップを取得してください。ノードが失われた場合にフォールバックできる2つ目のレプリカはありません。

#### オペレーションログの保持期間の上限設定 {#capping-operational-log-retention}

保持期間は`system.text_log`に適用できます, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, 、`system.asynchronous_metric_log`、および`system.part_log`.

これを有効にすることは、すでにデータを持つインスタンスに対する一度限りの一方的なステップです。そのため、どちらのバンドルもデフォルトでこれを有効にしません。保持期間を少しでも設定すると、それらのテーブル定義が設定と一致しなくなるため、ClickHouseは各テーブルをリネームして脇に置き、以下で説明するように新しいテーブルを作成します。 [置き換えられたログテーブル](#superseded-log-tables)。残された世代にはこれまでに蓄積されたすべてのデータが保持されており、独自の保持設定はないため、同じステップで回収しない限り、ディスク上に永久に残り続けます。また、新しいウィンドウはそれ以降に書き込まれる行にのみ適用されます。両方を同時に有効にしてください。

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

この単一の`helm upgrade`は自己完結しています。`ttlDays`を空白から設定値に変更すると、ドロップインマウントが追加され、ClickHouseポッドがロールアウトされるからです。ポッドが再起動し、テーブルが置き換えられ、アップグレード後のJobがそれらを削除します。Jobが実行される前にポッドがロールアウトされるように、`helm upgrade --wait`を使用してデプロイしてください。そうしないと、Jobが確認した後に世代が表示され、次の`helm upgrade`でそれらが回収されることになります。

Docker Composeを使用する場合、`docker-compose.yml`の`clickhouse`サービスで`clickhouse-log-ttl.xml`ボリュームのコメントを解除し、`.env`に両方の変数を設定します。:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

領域を回収したら、`supersededTables`を削除できます。/`CLICKHOUSE_SUPERSEDED_LOG_TABLES`を`ignore`に戻します。これにより、後のClickHouseアップグレードで履歴が自動的に破棄されるのを防ぎます。

#### 置き換えられたログテーブル {#superseded-log-tables}

ClickHouseは起動時に、各システムログテーブルがまだ設定と一致しているかどうかを確認します。一致しない場合、既存のテーブルを`system.<name>_0`、次に`_1`という名前に変更します。, `_2`のようにリネームし、新しいテーブルを作成します。これは、保持期間を変更したとき、およびシステムログのスキーマが変更されるClickHouseのアップグレード時に発生します。

テーブルの名前変更はデータをコピーしないため、追加のディスク容量を消費しません。置き換えられたテーブルのその後どうなるかは、元のテーブルによって異なります。置き換えられた時点でアクティブなテーブルが持っていた保持設定が維持されるためです。初めて保持を有効にしたとき、置き換えられるテーブルには保持設定がないため、これまで蓄積されたすべての履歴が保持され、無期限に保存されます。その後ウィンドウを変更すると、すでにTTLを持つテーブルが置き換えられるため、それらは自動的に期限切れとなり、空のテーブルが残ります。ClickHouseはテーブル自体を削除することはないため、長期間稼働するインスタンスではどちらにせよテーブルが蓄積していきます。

置き換えられたテーブルはデフォルトで保持されるため、アップグレードによって運用履歴が自動的に破棄されることはありません。代わりにそれらを削除するには、ポリシーを`delete`に設定します。これは`docker compose up`時および各`helm upgrade`時に実行されます。:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

Helmチャートを使用する場合は、同じポリシーを値として設定します。

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

置き換えられたテーブルを削除すると、そのディスク領域が回収されます。アクティブなテーブルや、置き換えられた後に書き込まれた行が影響を受けることはありません。

ポリシーを変更せずに一度だけ領域を回収するには、手動でテーブルを削除します。

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

`system`データベースは`Atomic`エンジンを使用しており、通常の`DROP TABLE`は`database_atomic_delay_before_drop_table_sec`（デフォルトでは8分）だけ遅延されます。`SYNC`はデータを即座に削除します。ディスクがいっぱいでこれらを削除したい場合には、これが望ましい動作です。


### ストレージ {#storage}

また、ファイル（フレームワークやライブラリのバイナリなど）を保存するためのソリューションも必要です。Tuistサーバーは、サーバーが所有する成果物に対して、S3互換ストレージとAzure Blob Storageをサポートしています。

> [!TIP]
> **最適化されたキャッシュ**
>
> 主な目的がキャッシュレイテンシの削減である場合、サーバー全体をセルフホストする必要はないかもしれません。セルフホストのKuraノードをCI環境や開発者ネットワークの近くにデプロイし、ホスト型のTuistサーバーまたはセルフホストサーバーに接続できます。
>
> <.localized_link href="/guides/cache/self-host">セルフホストキャッシュガイド</.localized_link>を参照してください。.


### セルフホストKuraノード {#self-hosted-cache-nodes}

セルフホストのTuistサーバーでセルフホストKuraノードを使用するには:

1. Tuistサーバーで`KURA_CONTROL_PLANE_CLIENT_ID`と`KURA_CONTROL_PLANE_CLIENT_SECRET`を設定します。クライアントIDは **UUIDである必要があります。**. <.localized_link href="/guides/cache/self-host#control-plane-client">セルフホストキャッシュガイド</.localized_link>のコマンドを使用してUUIDとランダムなシークレットを生成し、デプロイのシークレットに保存します。
2. <.localized_link href="/guides/cache/self-host">セルフホストキャッシュガイド</.localized_link>に従ってKuraノードをデプロイし、同じコントロールプレーンの認証情報を使用します。
3. 各Kuraノードに`KURA_REGISTRATION_URL`と`KURA_ADVERTISED_HTTP_URL`を設定します。登録のハートビートにより、サーバーはCLIに通知できる、準備ができておりクライアント向けであるKuraエンドポイントを把握します。

## 設定 {#configuration}

サービスの設定は、実行時に環境変数を通じて行われます。これらの変数は機密性が高いため、暗号化して安全なパスワード管理ソリューションに保存することをお勧めします。Tuistはこれらの変数を細心の注意を払って取り扱い、ログに決して表示されないようにします。

> [!NOTE]
> **起動時のチェック**
>
> 起動時に必要な変数が検証されます。不足しているものがある場合、起動は失敗し、エラーメッセージに不足している変数の詳細が表示されます。


### 組織アナリティクス {#organization-context}

セルフホストサーバーでは、デフォルトで組織アナリティクスが無効になっています。ローカルで日次カウントを算出するには、`TUIST_ORGANIZATION_CONTEXT_ENABLED=1` を設定し、サーバーとワーカーを再起動してください。認可されたエージェントは、次のツールを通じてカウントをリクエストできます。 [`get_organization_context` MCPツール](/guides/features/agentic-coding/mcp).

毎日UTC 04:17に、バックグラウンドジョブがClickHouseから過去7日分のCIテストおよびXcodeビルドのアクティビティを読み取り、PostgreSQL内のスナップショットを置き換えます。コンテキストは初回の更新後に利用可能になります。Tuistは48時間より古いスナップショットを無視します。

### ライセンスの設定 {#license-configuration}

オンプレミスユーザーにはライセンスが付与されるため、それを環境変数として公開する必要があります。ライセンスは、デプロイの検証と、サービスが契約条件に従って実行されていることを確認するために使用されます。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | サービスレベル契約に署名した後に提供されるライセンス。標準のライセンスキー、またはサーバーが外部サービスに接続できないエアギャップ環境で使用されるBase64エンコードされた証明書のいずれかを受け付けます。 | はい | | `******` |

> [!警告]
> **有効期限**
>
> ライセンスには有効期限があります。有効期限が30日を切ると、サーバーと連携するTuistコマンドの使用時にユーザーへ警告が表示されます。ライセンスの更新をご希望の場合は、以下までお問い合わせください: [contact@tuist.dev](mailto:contact@tuist.dev).


### 基本環境設定 {#base-environment-configuration}

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | インターネットからインスタンスにアクセスするためのベースURL | はい | | <https://tuist.dev> |
| `TUIST_SECRET_KEY_BASE` | 情報の暗号化に使用するキー（例: Cookie内のセッション） | はい | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | ハッシュ化されたパスワードを生成するためのペッパー | いいえ | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | ランダムトークンを生成するためのシークレットキー | いいえ | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | ローテーション前に発行されたトークンを引き続き検証する、以前の `TUIST_SECRET_KEY_TOKENS`。有効期限（30日）が過ぎたら削除してください | いいえ | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | 旧キーがリフレッシュトークン以外を検証しなくなったとき。旧キーが漏洩した場合は、旧構成で稼働している最後のサーバーが停止してから24時間後に設定してください。 | いいえ | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | 機密データのAES-GCM暗号化用キー。32バイトを超える値は最初の32バイトに切り詰められます。`TUIST_SECRET_KEY_ENCRYPTION_KEYS`の使用を推奨します | いいえ | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | カンマ区切りの `id:base64` 暗号化キーで、それぞれ32バイトです（`openssl rand -base64 32`）。最初のキーが新しいデータを暗号化し、他のキーと `TUIST_SECRET_KEY_ENCRYPTION`（id `V1`）は引き続き既存のデータを復号します。既存のデータを現在のキーに移行するには、`bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` を使用します | いいえ | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | `TUIST_SECRET_KEY_ENCRYPTION_KEYS` の最初のキー以外で、新しいデータを暗号化するキーのID | いいえ | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | クライアントシークレットの代わりに `private_key_jwt` を使用してOAuth2 SSOプロバイダーに対してTuistを認証できるようにする、PEM形式で連結された1つ以上のRSA秘密鍵（2048ビット以上）。最初のキーで署名を行い、すべてのキーは `/.well-known/sso-client-jwks.json` で、各証明書は `/.well-known/sso-client-certificates/<kid>.pem` で公開されます。ローテーションするには、新しいキーを追加して組織に登録させ、それを先頭に移動します。この設定がない場合、組織はクライアントシークレットのみを使用できます。 | いいえ | | |
| `TUIST_USE_IPV6` | `1` の場合、アプリがIPv6アドレスを使用するように設定されます | いいえ | `0` | `1`|
| `TUIST_LOG_LEVEL` | アプリに使用するログレベル | いいえ | `info` | [ログレベル](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | `https://github.com/apps/<slug>` から取得したGitHubアプリのスラッグ。アプリのインストールに必要です。<.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link>を参照してください | いいえ | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | 自動PRコメントの投稿などの追加機能を有効にするためにGitHubアプリに使用されるbase64エンコードされた秘密鍵 | いいえ | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | 自動PRコメントの投稿などの追加機能を有効にするためにGitHubアプリに使用される秘密鍵 **特殊文字に関する問題を回避するため、代わりにbase64エンコードされたバージョンを使用することを推奨します** | いいえ | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | メールアドレスが `@<this-domain>` で終わり、かつその制御権を証明したユーザーは、運用URL（`/ops/*`）にアクセスできます。未設定の場合、誰もアクセスできません。詳細は [オペレーション](#operations) | いいえ | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | サーバーインスタンスを識別するためにダッシュボードのナビバーにバッジとして表示されるラベル（例：バージョン番号やブランチ名） | いいえ | 開発環境のGitブランチ | `v1.2.3` |
| `TUIST_WEB` | Webサーバーエンドポイントを有効にする | いいえ | `1` | `1` または `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | サインインなしでビルドおよびテストのインサイトを提出できるようにします。詳細は [ネットワーク信頼アクセス](#network-trusted-access) のセットアップとセキュリティ要件を参照してください。 | いいえ | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | サインインなしで提出されるレポートの、圧縮または非圧縮時の最大ボディサイズ。サーバーの50MBリクエスト制限は引き続き適用されます。詳細は [ネットワーク信頼アクセス](#network-trusted-access). | いいえ | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | サインインなしで提出されるレポートのアイテムおよび構造の制限を乗算します。詳細は [ネットワーク信頼アクセス](#network-trusted-access). | いいえ | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | サインインなしでキャッシュの読み取りと書き込みを許可します。詳細は [ネットワーク信頼アクセス](#network-trusted-access) のセットアップとセキュリティ要件を参照してください。 | いいえ | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | トレースを送信するOpenTelemetry CollectorのgRPCエンドポイント | いいえ | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | ログをプッシュするLoki互換エンドポイントのベースURL（例：Grafana AlloyまたはLoki） | いいえ | | `http://localhost:3100` |

> [!警告]
> **アプリをHTTPSで提供する**
>
> セッションCookieには`Secure`フラグが設定されているため、プレーンな`http://`ではブラウザによって破棄され、ユーザーはサインインできません。サーバーの手前でTLSを終端し（内部CAからの証明書を持つリバースプロキシで十分です）、`TUIST_APP_URL`を`https://`のURLに設定してください。これは内部またはVPNのみのデプロイメントでも同様です。

#### リバースプロキシの背後にあるクライアントアドレス {#client-addresses-behind-a-reverse-proxy}

サーバーはクライアントアドレスごとにサインインとAPIレート制限のキーを管理し、リクエストをログに記録します。リバースプロキシの背後では、`X-Forwarded-For`からそのアドレスを読み取り、プライベートネットワーク（RFC 1918、キャリアグレードNAT、ループバック、リンクローカル、またはIPv6ユニークローカルアドレス）上のプロキシが書き込んだ情報のみを信頼します。ヘッダー内の最も右側にあるパブリックアドレスを取得するため、クライアントがヘッダーを送信して自分のアドレスを選択することはできません。`203.0.113.7:51234`のようにポートを含むエントリも読み取られます。

プロキシがパブリックアドレスからサーバーに接続する場合、サーバーはヘッダーを無視し、すべてのリクエストがプロキシから来たとみなされるため、すべてのクライアントが1つのレート制限バジェットを共有します。クライアントごとの制限を維持するには、プロキシをプライベートネットワーク経由でサーバーに接続してください。以前のバージョンでは、任意の接続から最も左側の`X-Forwarded-For`エントリを取得していました。

Kubernetesクラスター内の他のワークロードなど、信頼できないものがそのプライベートネットワーク経由でサーバーに到達できる場合、それらはこれらのヘッダーを自分で送信し、自分のアドレスを選択できます。`TUIST_TRUSTED_PROXIES`をプロキシに設定します。アドレス、CIDR範囲、およびDNS名のカンマ区切りリストとして指定すると、サーバーはそれらからの転送ヘッダーのみを信頼します。DNS名は5秒ごとに解決されるため、Ingress ControllerのPodを選択するヘッドレスServiceは、Podが置き換えられてもリストを最新に保ちます。例：`TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`。他のピアからのリクエストは、そのピアから来たものとしてカウントされます。

`TUIST_TRUSTED_PROXIES`が設定されると、どのアドレスにも解決されない名前はプロキシを信頼しません。すべてのプライベートピアを信頼するフォールバックは行われないため、プロキシを経由するすべてのリクエストはプロキシから来たものとしてカウントされ、すべてのクライアントが1つのレート制限バジェットを共有します。その間、サーバーは1分ごとにエラーをログに記録します。DNSサーバーに到達できない場合、サーバーは名前の最後のアドレスを最大5分間保持します。名前が存在しないという回答が返された場合、サーバーはすぐにそれらを破棄します。起動時、サーバーは名前が解決されるまで最大3秒待ち、その後それらを信頼せずに起動し、再試行を続けます。変数を設定する前にServiceを作成してください。

### データベース設定 {#database-configuration}

データベース接続の設定には、以下の環境変数が使用されます。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | PostgresデータベースにアクセスするためのURL。URLには認証情報を含める必要があります | はい | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | Tuistのアプリケーションテーブルで使用されるPostgreSQLスキーマ。データベースポリシーで`public`スキーマの使用が許可されていない場合に設定します。スキーマ名は引用符なしのPostgreSQL識別子である必要があります。 | いいえ | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | `Tuist.Release.migrate`でのみ使用されるオプションのPostgres URL。`DATABASE_URL`がより権限の限られた実行時ロールを指している場合は、これを所有者ロールのURLに設定します。 | いいえ | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | マイグレーション完了後にアプリケーションテーブルの権限を付与すべき実行時Postgresロール。Webサーバーがスキーマ所有者として接続すべきでない場合は、これを`TUIST_MIGRATION_DATABASE_URL`と共に使用します。 | いいえ | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | ClickHouseデータベースにアクセスするためのURL。URLには認証情報を含める必要があります | いいえ | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | trueの場合、 [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) を使用してデータベースに接続します。`TUIST_DATABASE_SSL_VERIFY`が有効でない限り、サーバー証明書は検証されません | いいえ | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | trueの場合、データベースサーバー証明書は信頼されたCAにチェーンし、`DATABASE_URL`のホストと一致する必要があります。`TUIST_USE_SSL_FOR_DATABASE`が必要です。有効にすることを推奨します | いいえ | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | データベースサーバーの検証に使用されるCA証明書を含むPEMファイルへのパス。未設定の場合、オペレーティングシステムの信頼ストアが使用されます | いいえ | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | 接続プール内でオープンに保持する接続数 | いいえ | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | プールからチェックアウトされたすべての接続がキュー間隔より長くかかったかどうかをチェックする間隔（ミリ秒単位） [(詳細情報)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | いいえ | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | プールが新しい接続のドロップを開始すべきかどうかを決定するために使用するキュー内のしきい値時間（ミリ秒単位） [(詳細情報)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | いいえ | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | ClickHouseバッファーのフラッシュ間の時間間隔（ミリ秒単位） | いいえ | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | 強制フラッシュ前のClickHouseバッファーの最大サイズ（バイト単位） | いいえ | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | 実行するClickHouseバッファープロセスの数 | いいえ | `5` | `5` |

デフォルトでは、Tuistはデータベース接続を暗号化しますが、サーバー証明書は検証しないため、ネットワークパス上の攻撃者がデータベースになりすます可能性があります。検証するには`TUIST_DATABASE_SSL_VERIFY=1`を設定します。Amazon RDSやGoogle Cloud SQLのようにプロバイダーが独自のCAで証明書に署名している場合は、CAバンドルをダウンロードしてコンテナにマウントし、`TUIST_DATABASE_SSL_CA_CERT_FILE`でそれを指定します。`DATABASE_URL`のホストは、証明書内の名前またはIPアドレスと一致する必要があります。検証を有効にすると、これらのチェックに失敗した証明書はすべてのデータベース接続を失敗させるため、有効にした後はサーバーログで`Bad Certificate`または`Unknown CA`を確認してください。

`TUIST_DATABASE_SCHEMA`が`public`でない場合、リリースマイグレーションはEctoマイグレーションチェーンを実行する前に、スキーマがまだ存在しなければ作成します。マイグレーションロールがスキーマを作成できない場合は、事前にスキーマを作成し、マイグレーションロールをその所有者にしてください。

Tuistはセッションの`search_path`を設定することで、接続をカスタムスキーマに向けます。プールまたはプロキシされたPostgresセットアップ（例えばPgBouncerや、起動パラメータを制限するマネージドデータベース）の中にはこれを適用せず、セッションが`public`にフォールバックするものがあり、マイグレーション中に`permission denied for schema public`として表面化します。このようなセットアップ経由で接続する場合は、プロキシに関係なくすべてのセッションがそのスキーマで開始されるように、ロール自体にスキーマをピン留めします。

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### 認証環境設定 {#authentication-environment-configuration}

認証は以下を通じてサポートされています： [アイデンティティプロバイダー（IdP）](https://en.wikipedia.org/wiki/Identity_provider). この機能を利用するには、選択したプロバイダーに必要なすべての環境変数がサーバー環境に存在することを確認してください。 **不足している変数** があると、Tuistはそのプロバイダーをバイパスします。

#### メールとパスワード {#email-and-password}

メールとパスワードによるサインインおよびセルフサービス登録は組み込まれており、デフォルトで有効になっています。アイデンティティプロバイダーを必須にしたいインスタンス（たとえばSSOを強制する場合）では、これらを完全に無効にできます。これにより、ログイン画面からメール/パスワードフォーム、サインアップリンク、パスワードリセットフローが削除され、CLIが使用するメール/パスワードエンドポイント（`tuist auth`).

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | メールとパスワードを使用してサインインおよび登録できるかどうか。`0`に設定すると、ログインページからメール/パスワードフォーム、サインアップリンク、パスワードリセットフローが削除され、一致するサーバー側エンドポイントが閉じられます | いいえ | `1` | `0` |

#### 設定済みのアイデンティティプロバイダーを無効にする {#disabling-a-configured-identity-provider}

デフォルトでは、プロバイダーが設定されていると、サインインオプションとして表示されます。プロバイダーの設定を維持したまま（認証情報は設定されたまま）ログインおよびサインアップページから削除するには、対応するレバーを`0`に設定します。GitHub、Google、Appleの場合、これによりサインインコールバックも閉じられるため、エンドツーエンドでその方法は利用できなくなります。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | GitHubをサインインに使用できるかどうか（ [GitHub](#github) セクションを参照。アプリがサインイン時に認証情報を共有する理由については） | いいえ | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | Googleをサインインに使用できるかどうか | いいえ | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | 設定済みのOktaプロバイダーをサインインオプションとして表示するかどうか | いいえ | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | Appleをサインインに使用できるかどうか | いいえ | `1` | `0` |

#### GitHub {#github}

認証には [GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) の使用を推奨しますが、 [OAuth App](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app)も使用できます。サーバー環境に、GitHubが指定するすべての必須環境変数を含めるようにしてください。変数が不足していると、TuistはGitHub認証をスキップします。GitHubアプリを適切に設定するには：
- GitHubアプリの一般設定で：
    - `Client ID`をコピーし、`TUIST_GITHUB_APP_CLIENT_ID`として設定します
    - 新しい`client secret`を作成してコピーし、`TUIST_GITHUB_APP_CLIENT_SECRET`として設定します
    - `Callback URL`を`http://YOUR_APP_URL/users/auth/github/callback`として設定します. `YOUR_APP_URL`にはサーバーのIPアドレスを指定することもできます。
- 以下の権限が必要です:
  - リポジトリ:
    - プルリクエスト: 読み取りと書き込み
  - アカウント:
    - メールアドレス: 読み取り専用

`Permissions and events` の `Account permissions` セクションで、`Email addresses` の権限を `Read-only` に設定します.

次に、Tuistサーバーが実行される環境で、以下の環境変数を公開する必要があります:

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHubアプリケーションのクライアントID | はい | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | アプリケーションのクライアントシークレット | はい | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | GitHubをサインインに使用できるかどうか。プラットフォーム統合（PRコメントなど）用に設定したGitHubアプリは、クライアント認証情報をサインインと共有するため、それ以外の場合はログインオプションとして表示されます。アプリを維持したままログインページからGitHubを削除するには、`0` に設定します | いいえ | `1` | `0` |

#### Google {#google}

Googleを使用した認証の設定には、 [OAuth 2](https://developers.google.com/identity/protocols/oauth2)を使用します。そのためには、OAuthクライアントIDタイプの新しい認証情報を作成する必要があります。認証情報を作成する際、アプリケーションタイプとして「Web Application」を選択し、名前を`Tuist`とし、リダイレクトURIを`{base_url}/users/auth/google/callback`に設定します。ここで`base_url`はホストされているサービスが実行されているURLです。アプリを作成したら、クライアントIDとシークレットをコピーし、それぞれ環境変数`GOOGLE_CLIENT_ID`と`GOOGLE_CLIENT_SECRET`として設定します。

> [!NOTE]
> **同意画面のスコープ**
>
> 同意画面の作成が必要な場合があります。その際、`userinfo.email`と`openid`のスコープを追加し、アプリを内部アプリとしてマークしてください。


#### Okta {#okta}

Oktaでの認証を有効にするには、 [OAuth 2.0](https://oauth.net/2/) プロトコルを使用します。 [アプリを作成](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) Oktaで<.localized_link href="/guides/integrations/authentication/sso#okta">こちらの手順</.localized_link>に従って行ってください.

Oktaアプリケーションの設定中にクライアントIDとシークレットを取得したら、以下の環境変数を設定する必要があります:

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | Oktaに対して認証を行うためのクライアントID。数値は組織IDである必要があります | はい | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | Oktaに対して認証を行うためのクライアントシークレット | はい | | |

数値の`1`は、組織のIDに置き換える必要があります。通常は1ですが、データベースで確認してください。

### ストレージ環境設定 {#storage-environment-configuration}

 TuistはAPI経由でアップロードされたアーティファクトを保存するためにストレージを必要とし、 **サポートされているストレージソリューションのいずれかを設定することが** Tuistを効果的に運用するために不可欠です。

サーバーのアーティファクトバックエンドを選択するには、`TUIST_OBJECT_STORAGE_PROVIDER`を設定します。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | サーバーのアーティファクトストレージバックエンド。S3互換ストレージには`s3`を、Azure Blob Storageには`azure_blob`を使用します。 | いいえ | `s3` | `azure_blob` |

#### S3準拠ストレージ {#s3compliant-storages}

アーティファクトの保存には、S3準拠のストレージプロバイダーであればどれでも使用できます。ストレージプロバイダーとの連携を認証および設定するには、以下の環境変数が必要です。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID`または`AWS_ACCESS_KEY_ID` | ストレージプロバイダーに対して認証を行うためのアクセスキーID | はい | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY`または`AWS_SECRET_ACCESS_KEY` | ストレージプロバイダーに対して認証を行うためのシークレットアクセスキー | はい | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION`または`AWS_REGION` | バケットが配置されているリージョン | いいえ | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT`または`AWS_ENDPOINT` | ストレージプロバイダーのエンドポイント | はい | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | アーティファクトが保存されるバケットの名前 | はい | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | S3のHTTPS接続を検証するためのPEMエンコードされたCA証明書。自己署名証明書や内部の認証局を使用するエアギャップ環境で役立ちます。 | いいえ | システムCAバンドル | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | ストレージプロバイダーへの接続を確立するためのタイムアウト（ミリ秒単位） | いいえ | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | ストレージプロバイダーからデータを受信する際のタイムアウト（ミリ秒単位） | いいえ | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | ストレージプロバイダーへの接続プールのタイムアウト（ミリ秒単位）。タイムアウトを無効にするには `infinity` を使用します | いいえ | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | プール内の接続の最大アイドル時間（ミリ秒単位）。接続を無期限に維持するには `infinity` を使用します | いいえ | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | プールあたりの最大接続数 | いいえ | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | 使用する接続プールの数 | いいえ | システムスケジューラーの数 | `4` |
| `TUIST_S3_PROTOCOL` | ストレージプロバイダーへの接続時に使用するプロトコル（`http1` または `http2`) | いいえ | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | URLをバケット名をサブドメイン（仮想ホスト）として構築するかどうか | いいえ | `false` | `1` |

> [!NOTE]
> **環境変数からのAWS Web ID認証**
>
> ストレージプロバイダーがAWSで、Web IDトークンを使用して認証したい場合は、環境変数 `TUIST_S3_AUTHENTICATION_METHOD` を `aws_web_identity_token_from_env_vars` に設定します。すると、Tuistは通常のAWS環境変数を使用してそのメソッドで認証を行います。


#### Google Cloud Storage {#google-cloud-storage}
Google Cloud Storageの場合は、 [こちらのドキュメント](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) に従って `AWS_ACCESS_KEY_ID` と `AWS_SECRET_ACCESS_KEY` のペアを取得してください。`AWS_ENDPOINT` は `https://storage.googleapis.com` に設定する必要があります。その他の環境変数は、他のS3準拠ストレージの場合と同じです。

#### Azure Blob Storage {#azure-blob-storage}

Azure Blob Storageの場合は、`TUIST_OBJECT_STORAGE_PROVIDER=azure_blob` を設定し、Azureストレージアカウントの資格情報を構成します。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Azure Storageアカウント名 | はい | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | Azure Blob RESTリクエストとSAS URLの署名に使用されるストレージアカウントアクセスキー | はい | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | サーバーの成果物が保存されるコンテナー | はい | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Blobサービスエンドポイント。省略すると `https://<account>.blob.core.windows.net` が使用されます | いいえ | アカウント名から派生 | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | 署名付きリクエストとSAS URLに使用されるAzure Blob REST APIバージョン | いいえ | `2020-12-06` | `2020-12-06` |

Helm チャートを使用する場合は、`server.storage.provider=azure_blob` を設定し、`server.azureBlob.*` を入力します。オプションのキャッシュおよびレジストリミラーのワークロードは引き続き S3 互換ストレージを想定しているため、チャートの最上位の `objectStorage` 設定は S3 互換のままになります。これらのワークロードが無効化されており、サーバーが Azure Blob を使用する場合は、組み込みの MinIO サービスのデプロイを回避するために、`objectStorage.mode=external` を設定し、外部オブジェクトストレージのエンドポイントと認証情報は空のままにします。

#### アーティファクトの保持 {#artifact-retention}

セルフホストインスタンスでは、デフォルトでアーティファクトのクリーンアップは無効になっています。サポートされている各アーティファクトタイプには、それぞれ独自の環境変数があります。変数に正の整数の日数を設定すると、そのアーティファクトタイプのクリーンアップが有効になります。変数を未設定または空白のままにすると、そのアーティファクトタイプのクリーンアップのみが無効になります。

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

Helm チャートでは、同じウィンドウをマップとして設定します。

```yaml
server:
  artifactRetentionDays:
    cacheArtifacts: 30
    appPreviews: 30
    buildArchives: 60
    runArtifacts: 30
    testAttachments: 30
    shardBundles: 14
```

6 つのキーはすべてオプションです。この例では、サポートされているすべてのアーティファクトタイプを独立した保持ウィンドウで有効にしています。キーを省略するか、その値を空白のままにすると、そのアーティファクトタイプのクリーンアップは無効のままになります。セルフホストの保持ウィンドウに 30 日という上限はありません。設定された値が正の整数でない場合、サーバーは起動時に失敗します。

保持変数を変更した後は、サーバーを再起動してください。キューに入れられたセルフホストのクリーンアップバッチは、ファイルを削除する前に現在の設定を確認するため、変数を未設定または空白にする、またはそのウィンドウを増やすことで、再起動後の保留中のジョブからファイルが保護されます。

| 環境変数 | オブジェクトストレージから削除されるアーティファクトファイル |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Xcode キャッシュ、レガシーなコンテンツアドレス可能ストレージキャッシュ、モジュールキャッシュ、および Gradle キャッシュファイル |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | アプリプレビュービルドとアイコン |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | 現在およびレガシーなビルドアーカイブ |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | 結果バンドル、呼び出しレコード、セッションアーカイブなど、期限切れのランのアーティファクトプレフィックスの下に保存されているすべてのオブジェクト |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | テスト実行の添付ファイル |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | テストシャードバンドル |

スケジュールされたクリーンアップは、アーティファクトのブロブのみを削除します。対応する PostgreSQL および ClickHouse の行は保持されるため、ビルド、テスト、ラン、プレビュー、およびシャードのメタデータは、ダウンロードの期限が切れた後もダッシュボードに表示されたままになります。この設定は ClickHouse テーブルの保持ルールを変更するものではありません。

### メール設定 {#email-configuration}

Tuist では、ユーザー認証およびトランザクション通知（パスワードのリセット、アカウント通知など）にメール機能が必要です。現在、 **メールプロバイダーとしてサポートされているのは** Mailgun のみです。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | Mailgun で認証するための API キー | はい* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | メールの送信元ドメイン | はい* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | 「From」フィールドに表示されるメールアドレス | はい* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | ユーザーからの返信に対するオプションの返信先アドレス | いいえ | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | 新規ユーザー登録時のメール確認をスキップします。有効にすると、ユーザーは自動的に確認され、登録後すぐにログインできます | いいえ | メールが未設定の場合は `true`、設定済みの場合は `false` | `true`, `false`, `1`, `0` |

\* メール設定変数は、メールを送信する場合にのみ必要です。設定されていない場合、メール確認は自動的にスキップされます

> [!NOTE]
> **SMTP サポート**
>
> 一般的な SMTP サポートは現在利用できません。オンプレミス環境へのデプロイで SMTP サポートが必要な場合は、 [contact@tuist.dev](mailto:contact@tuist.dev) 要件についてご相談いただくため。


> [!NOTE]
> **エアギャップ環境でのデプロイ**
>
> インターネットアクセスやメールプロバイダーの設定がないオンプレミス環境では、デフォルトでメール確認が自動的にスキップされます。ユーザーは登録後すぐにログインできます。メールが設定されている場合でも確認をスキップしたい場合は、`TUIST_SKIP_EMAIL_CONFIRMATION=true` を設定します。メールが設定されている場合にメール確認を必須にするには、`TUIST_SKIP_EMAIL_CONFIRMATION=false` を設定します。.

> [!NOTE]
> **メールのクォータとパスワードリセットリンク**
>
> メールが設定されている場合、招待メール（新規作成、一括作成、再送信）は、受信者ごとに5分に1通、および組織ごと・招待者ごとに50通のバースト（1時間あたり50通ずつ回復）に制限されます。招待をキャンセルしてもクォータは回復せず、招待APIはクォータ枯渇時に `429` と `Retry-After` を返します。複数のレプリカがある場合は、デプロイメント全体のクォータに共有 Valkey を設定してください。設定されているが利用できない場合、招待メールは拒否されます。パスワードリセットリンクは15分で有効期限が切れます。


### Git プラットフォームの設定 {#git-platform-configuration}

Tuist は<.localized_link href="/guides/server/authentication">Git プラットフォームと連携</.localized_link>して、プルリクエストへの自動コメント投稿などの追加機能を提供できます。

#### GitHub {#platform-github}

セルフホストされた Tuist サーバーでは、`https://tuist.dev` で実行されている GitHub App をインストールできません。GitHub App は登録したサーバーに紐付けられるため、あなたのデプロイメントには github.com 上に独自の App が必要です。

##### アプリの登録 {#platform-github-registering-the-app}

[GitHub App の作成](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) を GitHub 組織の所有として作成します。OAuth App を作成した場合を除き、認証用に作成した App を再利用できます。以下の設定を行い、`YOUR_APP_URL` を `TUIST_APP_URL` の値に置き換えてください。:

| 設定 | 値 |
| --- | --- |
| コールバック URL | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` と `YOUR_APP_URL/integrations/github/connect/callback` |
| セットアップ URL | `YOUR_APP_URL/integrations/github/setup` |
| 更新時のリダイレクト | 有効 |
| Webhook URL | `YOUR_APP_URL/webhooks/github` |
| Webhook シークレット | 任意のランダムな文字列。これを `TUIST_GITHUB_APP_WEBHOOK_SECRET` として設定します。 |

以下のリポジトリ権限を付与します:

| 権限 | アクセス |
| --- | --- |
| コンテンツ | 読み取り専用 |
| メタデータ | 読み取り専用 |
| イシュー | 読み取りと書き込み |
| プルリクエスト | 読み取りと書き込み |
| Checks | 読み取りと書き込み |

次の **メンバー: 読み取り専用** 組織権限も付与します。github.com でのセットアップ中、Tuist は組織のインストールを接続する人物が、リポジトリへのアクセス権を持つ単なるメンバーではなく、アクティブな GitHub 組織のオーナーであることを確認します。

アプリを`Check run`にサブスクライブする, `Pull request`、および`Issue comment`イベント。

無効のままにする **インストール時にユーザー認証（OAuth）を要求する** 無効にして、GitHubがインストーラーをセットアップURLに送信するようにします。Tuistは、追加の`/integrations/github/authorize`コールバックを使用して別の認証ステップを開始し、インストールの所有権を検証します。LuftからGitHubアカウントを接続する場合、`/integrations/github/connect/callback`コールバックを使用して、サインインしているTuistユーザーがどのGitHubユーザーであるかを把握します。Tuistが保持するのはGitHubのユーザーIDとログイン名のみで、トークンは保持しません。GitHubでインストールが開始されると、インストーラーはTuist組織を選択します。GitHub組織でのインストールでは常にこの選択が表示されます。Tuistで開始されたインストールは、その組織を保持します。

##### サーバーの設定 {#platform-github-configuring-the-server}

次の環境変数を設定してから、サーバーを再起動します。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | アプリのスラッグ。公開ページのURL`https://github.com/apps/<slug>`の最後のパスコンポーネントです | はい | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | インストールの所有権を検証するために使用される数値のApp ID | はい | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHubアプリケーションのクライアントID | はい | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | アプリケーションのクライアントシークレット | はい | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | GitHubアプリケーションのbase64エンコードされた秘密鍵。プラットフォームによる改行の扱いに影響されにくい `TUIST_GITHUB_APP_PRIVATE_KEY` の利用が推奨されます。 | はい | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | GitHubアプリケーションに設定されたWebhookシークレット | いいえ | | `a4c1e0f2b8d6...` |

> [重要]
> **必要なAppの認証情報をすべて設定**
>
> 「 **Install GitHub App** 」ボタンは、`TUIST_GITHUB_APP_NAME` が設定されるまで組織のインテグレーションページで無効のままになります, `TUIST_GITHUB_APP_CLIENT_ID`, `TUIST_GITHUB_APP_CLIENT_SECRET`、および秘密鍵がすべて設定されている必要があります。数値の `TUIST_GITHUB_APP_ID` もインストールの所有権を確認するために必要です。インストールURLにはApp slugが埋め込まれているため、特に `TUIST_GITHUB_APP_NAME` が欠落していると、GitHubから404エラーが返されるリンクが生成されます。

サーバー再起動後、組織の管理者は <.localized_link href="/guides/integrations/gitforge/github">GitHubインテグレーションガイド</.localized_link> に従ってAppをインストールし、リポジトリをプロジェクトに接続します。.

##### Appの認証情報のローテーション {#platform-github-rotating-credentials}

サーバーは実行のたびにこれらの環境変数からAppの認証情報を読み取ります。そのため、すべてのサーバーおよびプロセッサレプリカが新しい値で再起動することで、認証情報のローテーションが有効になります。

- **秘密鍵:** GitHub上のAppの設定で新しい秘密鍵を生成します。GitHub Appは複数の有効なキーを保持できるため、古いキーも引き続き利用可能です。`TUIST_GITHUB_APP_PRIVATE_KEY_BASE64`（または`TUIST_GITHUB_APP_PRIVATE_KEY`）を更新し、すべてのレプリカを再起動します。ローリング再起動中は古いキーで稼働しているレプリカも引き続き動作し、古いキーで発行されたインストールトークンは、レプリカが新しいキーで稼働すると再利用されなくなります。すべてのレプリカの再起動が完了したら、GitHub上の古いキーを削除してください。
- **Webhookシークレット:** GitHubは一度に1つのシークレットを使用して配信に署名を行います。GitHub上のシークレットと`TUIST_GITHUB_APP_WEBHOOK_SECRET`を同時に更新してから再起動してください。更新中に拒否された配信は、Appの **詳細** 設定に表示され、そこから再配信できます。
- **クライアントシークレット:** GitHubで2つ目のクライアントシークレットを生成し、`TUIST_GITHUB_APP_CLIENT_SECRET`を更新してすべてのレプリカを再起動した後、GitHub上の古いクライアントシークレットを削除します。GitHubは両方のシークレットが存在する間はどちらでも受け付けます。

マニフェストフロー経由で登録されたGitHub Enterprise Server Appsの認証情報ローテーションは、代わりにインテグレーションページから行います。<.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">GitHubインテグレーションガイド</.localized_link>を参照してください。.

##### OIDC認証の前提条件 {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC認証</.localized_link> は、CIトークン内のリポジトリクレームをプロジェクトに接続されたリポジトリに対して解決します。接続はインストール済みのGitHub Appを通じてのみ作成できます。CIワークフローでOIDC認証を行う前に、上記の設定を完了させてください。

Tuistサーバーは、署名キーを取得するために、CIプロバイダーのOIDC発行者へのアウトバウンドアクセスも必要とします。

| CIプロバイダー | ホスト |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([信頼ポリシー](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

##### GitHub Enterprise Server {#platform-github-enterprise-server}

上記の環境変数は、Tuistのgithub.comアプリを設定するためだけのものです。代わりにTuistをGitHub Enterprise Server（GHES）インスタンスと統合するには、組織の管理者がインテグレーションページの **Enterprise server** タブに切り替え、GHESのベースURLを入力します。TuistがGitHubの [App manifest flow](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) を通じて、GHESインスタンスに新しいTuistアプリを登録する手順を案内します。新しいアプリの認証情報はインストールごとに暗号化されて保存されるため、追加の`TUIST_GITHUB_APP_*`環境変数は必要ありません。

#### Origin {#platform-origin}

セルフホストのTuistサーバーには、デプロイのURLと署名鍵で設定された独自のOriginアプリが必要です。インストールと認証情報を独立させておくために、Tuist環境ごとに個別のアプリを登録してください。

##### アプリの登録 {#platform-origin-registering-the-app}

1. Ed25519をサポートするOpenSSLを使用して、Ed25519署名キーペアを生成します。

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. アプリを [Origin app settings](https://cursor.com/codebase/settings/apps)に作成します。`origin-app-public.pem`の内容を公開署名鍵として登録します。`origin-app-private.pem`は秘密に保管し、Tuistサーバーに提供します。Cursorにはアップロードしないでください。
3. `YOUR_APP_URL`をTuistデプロイのHTTPSベースURLに置き換えて、以下の設定を構成します。

   | 設定 | 値 |
   | --- | --- |
   | Homepage URL | `YOUR_APP_URL` |
   | Redirect URI | `YOUR_APP_URL/integrations/origin/setup` |
   | Webhook URL | `YOUR_APP_URL/webhooks/origin` |

4. `app_`で始まる登録済みのApp IDをコピーします。.

Tuistはインストール時に以下の権限を要求します。

| スコープ | 用途 |
| --- | --- |
| `repository:pull_requests:read` | プルリクエストとその現在のヘッドコミットを検索します。 |
| `repository:pull_requests:reviews:write` | レポートコメントの読み取り、投稿、更新。Originには、対応するレビュー読み取り権限が含まれています。 |
| `repository:metadata:read` | リポジトリの検出とデフォルトブランチの読み取り。Originによって自動的に付与されます。 |

オプションのリポジトリWebhookイベントは選択しないままにします。インストールライフサイクル通知で十分であり、ソースコードへのアクセス、マージ権限、およびチェック実行権限は必要ありません。

##### サーバーの設定 {#platform-origin-configuring-the-server}

次の環境変数を設定してから、サーバーを再起動します。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | Origin app settingsからコピーしたApp ID。 | はい | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | `BEGIN PRIVATE KEY`および`END PRIVATE KEY`の行とすべての改行を含む、`origin-app-private.pem`の完全な内容。 | はい | | `-----BEGIN PRIVATE KEY-----...` |

秘密鍵はデプロイのシークレットマネージャーに保存します。複数行のPEM形式を保持してください。この設定はbase64エンコードされた代替値を受け付けません。鍵をソースコントロールにコミットしたり、ログに公開したりしないでください。両方の変数は同じ登録済みアプリに属している必要があります。

Tuistサーバーには`api.cursor.com`への送信HTTPSアクセスが必要です。CursorはWebhook URLにリクエストを配信できる必要があり、管理者はブラウザでリダイレクトURIに戻れる必要があります。登録された両方のURLは、デプロイのHTTPSベースURLと一致している必要があります。

##### アプリのインストール {#platform-origin-installing-the-app}

サーバーを再起動したら、管理者が **「設定」→「インテグレーション」**, を開き、 **「接続」** を選択し、アプリが適切なOriginアカウントとリポジトリにアクセスすることを承認します。このフロー全体でTuist組織は保持されます。代わりにOriginから直接インストールを開始した場合は、管理者にログインと接続するTuist組織の選択が求められます。その後、 **「新しいプロジェクト接続を追加」** を選択して、Tuistプロジェクトをネイティブリポジトリにリンクします。

プロジェクト接続と結果アップロードの要件については、<.localized_link href="/guides/integrations/gitforge/origin">Originインテグレーションガイド</.localized_link>に従ってください。アプリをインストールしてもビルドやテストのワークフローは開始されません。それらのワークフローは引き続きTuistサーバーに結果を報告します。

#### Entire {#platform-entire}

セルフホストのTuistサーバーには、デプロイのURLと署名キーで設定された独自のEntireプラグインが必要です。Entireプラグインにはパートナー登録が必要なので、開始する前にEntireに連絡してください。インストールと認証情報を独立した状態に保つため、各Tuist環境ごとに別のプラグイン、または少なくとも別の署名キーを登録してください。

##### プラグインの登録 {#platform-entire-registering-the-plugin}

1. Ed25519をサポートするOpenSSLを使用して、Ed25519署名キーペアを生成します。

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. Entireの [プラグイン登録ガイド](https://docs.entire.com/guides/api/plugins/register)に従ってプラグインを登録します。プラグインの署名キーとして、`entire-plugin-public.pem` の内容、またはそれを公開するJWKS URLを共有します。`entire-plugin-private.pem` は秘密にしてください。これはEntireではなくTuistサーバーに提供します。
3. 次のURLを設定します。`YOUR_APP_URL` はTuistデプロイのHTTPSベースURLに置き換えてください。

   | 設定 | 値 |
   | --- | --- |
   | インストール後URL | `YOUR_APP_URL/integrations/entire/callback` |
   | Webhook URL | `YOUR_APP_URL/webhooks/entire` |

4. Entireが確認するプラグインスラッグと、提供されるWebhook署名キーURLを控えておきます。

次の権限をリクエストします。

| 権限 | 用途 |
| --- | --- |
| `contents:read` | Trailイベントを受信し、ヘッドコミットを持つオープンおよびドラフトのTrailを検索します。 |
| `checks:write` | Tuistゲートを公開します。 |
| `findings:write` | 失敗したテストおよび不安定なテストのファインディングを公開および解決します。 |
| `discussions:write` | サマリーコメントを投稿および更新します。この権限を付与していないインストールでも、ゲートとファインディングは受信されます。 |

リポジトリへの書き込みアクセスは必要ありません。既存の登録に権限を追加する場合は、Entireに更新を依頼し、インストールで新しい権限が付与されていることを確認してください。Entireの [Checks](https://docs.entire.com/guides/api/plugins/report-checks), [Findings](https://docs.entire.com/guides/api/plugins/trail-findings)、および [Trailコメント](https://docs.entire.com/guides/api/plugins/trail-comments.md) の契約を参照してください。

##### サーバーの設定 {#platform-entire-configuring-the-server}

次の環境変数を設定してから、サーバーを再起動します。

| 環境変数 | 説明 | 必須 | デフォルト | 例 |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | Entireによって確認されたプラグインスラッグ。 | はい | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | `entire-plugin-private.pem`の完全な内容。`BEGIN PRIVATE KEY`および`END PRIVATE KEY`の行とすべての改行を含む。 | はい | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | 登録時にEntireから提供されるWebhook署名キーURL。 | はい | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | JWKSを通じて署名キーを登録した際のキーID。 | いいえ | | |
| `TUIST_ENTIRE_CORE_URL` | インストールリクエストに使用されるEntire Core URL。 | いいえ | `https://eu.auth.entire.io` | |

秘密鍵をデプロイのシークレットマネージャーに保存し、複数行のPEM形式を維持してください。ソースコントロールにコミットしたり、ログに出力したりしないでください。Tuist Helmチャートを使用する場合、代わりにPEMを1Passwordのボールトに`ENTIRE_PLUGIN/private_key`として保存し、`server.config.managedSecrets`と共に`server.config.entirePluginKey.enabled`を有効にできます。アイテム名とフィールド名は`server.config.entirePluginKey.item`と`.field`で設定可能です。このマッピングはスラッグやWebhook署名キーURLを設定するものではありません。

Tuistサーバーには、Entire Coreおよびリポジトリを提供するリージョン別のEntire APIホストへのアウトバウンドHTTPSアクセスが必要です。これらはすべて`entire.io`または`entire.com`配下にあります。TuistはインストールレシートとWebhook署名を検証し、短命なリポジトリスコープトークンを発行しますが、レポートリンクにトークンを埋め込むことはありません。

##### 統合の有効化 {#platform-entire-enabling-the-integration}

アプリケーションをデプロイする前にサーバーのマイグレーションを適用し、次に`entire_trails`機能フラグをグローバルに有効にして、すべてのアカウントまたは選択したアカウントにこの統合を提供します。フラグを有効にしても、Entireでプラグインをインストールできるユーザーは変更されません。プラグインを所有するEntireプロジェクト以外で提供する場合は、Entireの担当者に許可を依頼してください。この統合はTuistのCI実行設定とは独立しています。

アプリケーションをロールバックする場合は、`entire_trail_reports`テーブルを保持してください。これにより、後続のアップグレードで進行中のパブリケーションを復旧できます。

次に、管理者がプラグインをインストールし、<.localized_link href="/guides/integrations/gitforge/entire">Entire統合ガイド</.localized_link>に従ってリポジトリをプロジェクトに接続します。プラグインをインストールしてもビルドやテストのワークフローは開始されません。それらのワークフローは引き続きTuistサーバーに結果をレポートします。

## ローカルでのテスト {#testing-locally}

インフラストラクチャにデプロイする前に、ローカルマシンでTuistサーバーをテストするために必要なすべての依存関係を含む包括的なDocker Compose設定を提供しています。

- PostgreSQL 15
- 分析用ClickHouse 26.5
- 調整用ClickHouse Keeper
- S3互換ストレージ用MinIO
- ローカルセルフホストキャッシュテスト用Kura
- データベース管理用pgweb

> [!注意]
> **ライセンスが必要**
>
> 有効な`TUIST_LICENSE`環境変数は、ローカル開発インスタンスを含め、Tuistサーバーを実行するために法的に必要です。ライセンスが必要な場合は、以下のアドレスまでお問い合わせください。 [contact@tuist.dev](mailto:contact@tuist.dev).


**クイックスタート:**

1. 設定ファイルをダウンロードします。
   ```bash
   curl -O https://tuist.dev/server/self-host/docker-compose.yml
   curl -O https://tuist.dev/server/self-host/clickhouse-config.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-level.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-ttl.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-keeper-config.xml
   curl -O https://tuist.dev/server/self-host/.env.example
   ```

2. 環境変数を設定します。
   ```bash
   cp .env.example .env
   # Edit .env and add your TUIST_LICENSE, TUIST_SECRET_KEY_BASE, and authentication credentials
   ```

   同梱のClickHouseサービスは、以下のオプションの運用ログ制御を受け付けます。

   | 環境変数 | 説明 | デフォルト | 例 |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | `text_log`などのClickHouse `system.*`ログテーブルの保持期間（日数）, `query_log`, `trace_log`, `metric_log`および`part_log` | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | ClickHouseサーバーロガーおよび`system.text_log`のレベル | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | ClickHouseがシステムログテーブルを置き換える際に残す`<name>_N`テーブルの処理方法。`ignore`はそれらを保持し、`delete`は削除します。 | `ignore` | `delete` |

3. すべてのサービスを起動:
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   Apple Siliconでは、Docker DesktopがTuistおよび依存関係イメージの`linux/arm64`バリアントを自動的にプルします。デバッグのためにamd64エミュレーションを強制するには、`DOCKER_DEFAULT_PLATFORM=linux/amd64`を指定してComposeを実行します。.

   同梱されているcomposeファイルは、永続データに名前付きDockerボリュームを使用しています。これらをホストバインドマウントに置き換える場合は、
   最初にホストディレクトリを作成し、コンテナユーザーが書き込みできるようにします。特にClickHouseおよび
   ClickHouse Keeperのデータディレクトリに対してこれを行ってください。

4. <http://localhost:8080> でサーバーにアクセス

**サービスエンドポイント:**
- Tuist Server: <http://localhost:8080>
- Kuraキャッシュ (1つのポートでHTTP + REAPI gRPC): <http://localhost:4000>
- MinIO Console: <http://localhost:9003> (認証情報: `tuist` / `tuist_dev_password`)
- MinIO API: <http://localhost:9002>
- pgweb (PostgreSQL UI): <http://localhost:8081>
- Prometheus Metrics: <http://localhost:9091/metrics>
- ClickHouse HTTP: <http://localhost:8124>

**一般的なコマンド:**

サービスの状態を確認:
```bash
docker compose ps
# or: podman compose ps
```

ログを表示:
```bash
docker compose logs -f tuist
```

サービスを停止:
```bash
docker compose down
```

すべてをリセット (すべてのデータを削除):
```bash
docker compose down -v
```

**設定ファイル:**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - 完全なDocker Compose設定
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - ClickHouse設定
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - ClickHouse Keeper設定
- [.env.example](/server/self-host/.env.example) - 環境変数ファイルの例

## Helmを使用したKubernetes {#kubernetes-with-helm}

Tuistは、Kubernetesにデプロイするための公式Helmチャートを提供しています。このチャートには、Tuistサーバーと、必要に応じて外部プロバイダーに置き換えることができる組み込みのインフラストラクチャ依存関係がパッケージ化されています。キャッシュについては、独自のチャートを使用してKuraノードをデプロイし、<.localized_link href="/guides/features/cache/self-hosting">セルフホストキャッシュガイド</.localized_link>で説明されているように、`server.cacheEndpointUrl`でサーバーをそれらに向けます。このチャートはレガシーキャッシュサービスをデプロイしなくなりました。アップグレード時には、valuesから`cache:`ブロックを削除してください。

### チャートのインストール {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

特定のチャートバージョンを固定するには:

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### ライセンス {#helm-license}

`server.license.key`の値は、標準のライセンスキーと、エアギャップ環境用のBase64エンコードされたライセンス証明書の両方を受け付けます。サーバーはどちらであるかを自動検出します。

`--set`でライセンスを渡す方法は、クイックインストールに有効です。valuesをバージョン管理で管理している場合は、ライセンスをHelmの外部で管理するKubernetes Secret (Vault、Sealed Secrets、SOPSなどを使用) に保存し、そのSecretをチャートに指定します。

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

`existingSecretKeys.key`以下のエントリは、ライセンス値を保持するSecret内のフィールド名を指定します。これはライセンスキー、またはエアギャップ環境用のBase64エンコードされたライセンス証明書です。`existingSecretKeys`以下の各エントリのデフォルトはチャート独自のキー名であるため、上記の`certificateBase64`のように、Secretに含まれないエントリは空の文字列に設定してください。そうしないと、Podが存在しないキーを参照して起動に失敗します。チャートをインストールまたはアップグレードする前に、リリース名前空間にSecretを作成してください。

ライセンスは1つのソースのみを通じて設定してください: `server.license.key`または`server.license.existingSecret`。どちらも設定されていない場合、またはソースが組み合わされている場合、チャートのレンダリングは失敗します。`server.extraEnv`を通じて渡されたライセンスはソースとしてカウントされないため、代わりに`existingSecret`を使用してください。

### インフラストラクチャ依存関係 {#helm-infrastructure-dependencies}

このチャートは3つのインフラストラクチャ依存関係を管理します: `postgresql`, `clickhouse`、および `objectStorage`。それぞれデフォルトは **埋め込み** モードであり、チャートはこれらをクラスター内にデプロイすることを意味します。代わりに独自の外部インスタンスを指定するには、依存関係の `mode` を `external` に設定し、`values.yaml` に接続の詳細を記入します。たとえば、外部 PostgreSQL データベースを使用するには:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    host: your-db-host
    port: 5432
    database: tuist
    username: tuist
    password: your-password
```

PostgreSQL の認証情報を Helm 外で管理している場合は、チャートを
既存の Kubernetes Secret に向けます:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    port: 5432
    database: tuist
    existingSecret: tuist-postgresql
    existingSecretKeys:
      host: host
      username: username
      password: password
```

チャートは Secret からホスト、ユーザー名、パスワードを読み取り、
Kubernetes の環境変数置換を通じて `DATABASE_URL` を構成するため、パスワードは
Helm マニフェストにレンダリングされません。Secret のパスワード値は URL セーフであるべきです
データベース URL に補間されるためです。

同じパターンが `clickhouse` と `objectStorage` にも適用されます。設定可能なフィールドの完全なセットについては、チャートの `values.yaml` の各セクションにある `external` ブロックを参照してください。

### 共有スケジューリングとラベル {#helm-shared-scheduling-and-labels}

チャートは `global` 配下に共有 Pod 設定の小さなセットを公開しており、オペレーターはワークロードごとに同じ値を繰り返すことなく、デプロイメントをクラスターに適合させることができます:

```yaml
global:
  podLabels:
    environment: production
  imagePullSecrets:
    - name: ghcr-pull-secret
  nodeSelector:
    nodepool: apps
  tolerations:
    - key: dedicated
      operator: Equal
      value: apps
      effect: NoSchedule
```

これらの設定は、以下を行う必要がある場合に使用します:

- クラスター固有のラベルをすべての Pod に追加する
- プライベートレジストリからミラーリングされたイメージをプルする
- 専用ノードプールをターゲットにする
- Tuist ワークロード用に予約されたテイント付きノードに Pod を許可する

### ワークロード ID とサービスアカウント {#helm-workload-identity}

チャートはアプリケーションワークロードごとにサービスアカウントをスコープ化するため、必要な場合にのみ ID を付与できます:

- `server.serviceAccount` は Tuist サーバーのデプロイメントとマイグレーションジョブに適用されます

たとえば、サーバーが EKS 上の外部 S3 バケットを使用する場合、埋め込みデータベースに同じ IAM ロールをアタッチすることなく、サーバーワークロードに対して IRSA を有効にできます:

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### 互換性のオーバーライド {#helm-compatibility-overrides}

チャートはストレージおよびメッシュ固有の調整をオプトイン方式に保ち、デフォルトをポータブルに維持します:

```yaml
clickhouse:
  embedded:
    service:
      nativePort: 9100
    systemLogs:
      ttlDays: 7
      supersededTables: delete
      level: warning
```

これらのオーバーライドは、クラスターで必要とされる場合にのみ使用してください:

- `clickhouse.embedded.service.nativePort` のデフォルトは ClickHouse の標準ネイティブサービスポートである `9000` であり、サービスメッシュやプラットフォームのリザーブがそのポートと競合する場合に変更できます。
- `clickhouse.embedded.systemLogs.ttlDays` はデフォルトでは空であり、`system.text_log` などの埋め込み内部ログテーブルに対して ClickHouse の無制限の保持をそのままにします, `system.query_log`, `system.trace_log`, `system.metric_log`、および `system.part_log` です。これを設定するとそれらのテーブルが一度上書きされるため、`supersededTables: delete` と合わせて採用してください。<.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">運用ログの保持上限の設定</.localized_link>も参照してください。.
- `clickhouse.embedded.systemLogs.level` のデフォルトは、埋め込み ClickHouse サーバーロガーおよび `system.text_log` に対して `information` です。`ttlDays` と異なり、これはテーブル定義の一部ではないため、変更してもテーブルが上書きされることはありません。
- `clickhouse.embedded.systemLogs.supersededTables` のデフォルトは `ignore` であり、ClickHouse がシステムログテーブルを上書きする際に残す `<name>_N` テーブルをどうするかを決定します。各 `helm upgrade` 時にそれらを削除するには、`delete` に設定します.
- `ttlDays` と `level` の編集は、両方とも `subPath` マウントであり、ConfigMap が変更されてもチャートが StatefulSet をローリングしないため、次回再起動時に ClickHouse Pod に反映されます。

### オブザーバビリティ {#helm-observability}

チャートにはオプションのオブザーバビリティスタック（OpenTelemetry Collector、Prometheus、Grafana、Loki、Tempo）が含まれています。これは **デフォルトで無効になっています**. `values.yaml` で有効にするには:

```yaml
# values.yaml
observability:
  enabled: true
```

有効にすると、Grafana はログ、トレース、メトリクスのドリルダウンが事前設定された状態で利用できます。外部オブザーバビリティの場合は、これを無効のままにし、`server.extraEnv` 経由でエンドポイントを構成します:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### 値のリファレンス {#helm-values-reference}

設定可能な値の完全なリストについては、チャートの [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## デプロイメント {#deployment}

公式 Tuist Docker イメージは以下の場所で利用できます:
```
ghcr.io/tuist/tuist
```

公開されているイメージには `.xcactivitylog` アーカイブ用の埋め込み Linux ビルド処理が含まれているため、セルフホスト型デプロイメントは追加のサービスを実行せずにビルドを処理できます。`ProcessBuildWorker` Oban ジョブは各サーバー Pod 上でインプロセスで実行されます。ビルド処理を専用レプリカセットにオフロードしたい場合（たとえば、Web ティアとは独立して解析スループットをスケーリングする場合）、Helm チャートで `processor.enabled: true` を設定します。チャートは同じイメージをキュー専用のコンシューマー（`TUIST_PROCESSOR_MODE=true`）としてデプロイします。詳細は [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) すべての設定項目について。

> [!NOTE]
> `.xcresult` の解析は Xcode の `xcresulttool` に依存しているため、macOS でのみ実行できます。CLI はセルフホスト環境においてこれを透過的に処理します。`tuist test` はデフォルトで **ローカル** 処理モードを `tuist.dev` 以外のサーバーに対して使用し、開発者マシン（ビルド自体にすでに Xcode がインストールされています）で xcresult を解析して、構造化された結果をアップロードします。テスト結果は追加のインフラなしで取り込まれます。

### Docker イメージのプル {#pulling-the-docker-image}

次のコマンドを実行してイメージを取得できます。

```bash
docker pull ghcr.io/tuist/tuist:latest
```

このイメージは `linux/amd64` と `linux/arm64` の両方に対して公開されているため、Docker はホストのネイティブな Linux アーキテクチャを自動的に選択します。

または、特定のバージョンをプルします。
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### Docker イメージのデプロイ {#deploying-the-docker-image}

Docker イメージのデプロイプロセスは、選択したクラウドプロバイダーと組織の継続的デプロイのアプローチによって異なります。 [Kubernetes](https://kubernetes.io/)などのほとんどのクラウドソリューションやツールは Docker イメージを基本単位として利用しているため、このセクションの例は既存のセットアップに適切に適合するはずです。

> [!警告]
> デプロイパイプラインでサーバーが稼働していることを検証する必要がある場合は、`/ready` に `GET` HTTP リクエストを送信し、レスポンスで `200` ステータスコードをアサートできます。


#### Fly {#fly}

アプリをデプロイするには [Fly](https://fly.io/)で、`fly.toml` 設定ファイルが必要です。継続的デプロイ（CD）パイプライン内で動的に生成することを検討してください。以下に参考例を示します。

```toml
app = "tuist"
primary_region = "fra"
kill_signal = "SIGINT"
kill_timeout = "5s"

[experimental]
  auto_rollback = true

[env]
  # Your environment configuration goes here
  # Or exposed through Fly secrets

[processes]
  app = "/usr/local/bin/hivemind /app/Procfile"

[[services]]
  protocol = "tcp"
  internal_port = 8080
  auto_stop_machines = false
  auto_start_machines = false
  processes = ["app"]
  http_options = { h2_backend = true }

  [[services.ports]]
    port = 80
    handlers = ["http"]
    force_https = true

  [[services.ports]]
    port = 443
    handlers = ["tls", "http"]
  [services.concurrency]
    type = "connections"
    hard_limit = 100
    soft_limit = 80

  [[services.http_checks]]
    interval = 10000
    grace_period = "10s"
    method = "get"
    path = "/ready"
    protocol = "http"
    timeout = 2000
    tls_skip_verify = false
    [services.http_checks.headers]

[[statics]]
  guest_path = "/app/public"
  url_prefix = "/"
```

次に、`fly launch --local-only --no-deploy` を実行してアプリを起動します。その後のデプロイでは、`fly launch --local-only` を実行する代わりに、`fly deploy --local-only` を実行する必要があります。Fly.io ではプライベートな Docker イメージのプルが許可されていないため、`--local-only` フラグを使用する必要があります。


## Prometheus メトリクス {#prometheus-metrics}

Tuist は、セルフホストインスタンスのモニタリングを支援するために、`/metrics` で Prometheus メトリクスを公開しています。これらのメトリクスには以下のものが含まれます。

### Finch HTTP クライアントメトリクス {#finch-metrics}

Tuist は [Finch](https://github.com/sneako/finch) を HTTP クライアントとして使用し、HTTP リクエストに関する詳細なメトリクスを公開しています。

#### リクエストメトリクス
- `tuist_prom_ex_finch_request_count_total` - Finch リクエストの総数（カウンター）
  - ラベル: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - HTTP リクエストの所要時間（ヒストグラム）
  - ラベル: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - バケット: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s
- `tuist_prom_ex_finch_request_exception_count_total` - Finch リクエスト例外の総数（カウンター）
  - ラベル: `finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### コネクションプールキューメトリクス
- `tuist_prom_ex_finch_queue_duration_milliseconds` - コネクションプールキューでの待機時間（ヒストグラム）
  - ラベル: `finch_name`, `scheme`, `host`, `port`, `pool`
  - バケット: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - 使用されるまでの接続のアイドル時間（ヒストグラム）
  - ラベル: `finch_name`, `scheme`, `host`, `port`, `pool`
  - バケット: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 5s
- `tuist_prom_ex_finch_queue_exception_count_total` - Finchキューの例外の総数（カウンター）
  - ラベル: `finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### 接続メトリクス
- `tuist_prom_ex_finch_connect_duration_milliseconds` - 接続の確立に要した時間（ヒストグラム）
  - ラベル: `finch_name`, `scheme`, `host`, `port`, `error`
  - バケット: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s
- `tuist_prom_ex_finch_connect_count_total` - 接続試行の総数（カウンター）
  - ラベル: `finch_name`, `scheme`, `host`, `port`

#### 送信メトリクス
- `tuist_prom_ex_finch_send_duration_milliseconds` - リクエストの送信に要した時間（ヒストグラム）
  - ラベル: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - バケット: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - 送信前に接続がアイドル状態だった時間（ヒストグラム）
  - ラベル: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - バケット: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms

すべてのヒストグラムメトリクスは `_bucket`、, `_sum`、および `_count` のバリアントを提供し、詳細な分析に使用できます。

### その他のメトリクス

Finchメトリクスに加えて、Tuistは以下のメトリクスも公開します:
- BEAM仮想マシンのパフォーマンス
- カスタムビジネスロジックのメトリクス（ストレージ、アカウント、プロジェクトなど）
- データベースのパフォーマンス（Tuistホスト型インフラを使用する場合）

## オペレーション {#operations}

Tuistは、インスタンスを管理するために使用できるユーティリティセットを `/ops/` 以下に提供しています。

> [!警告]
> **認可**
>
> メールアドレスのドメインが `TUIST_OPERATOR_EMAIL_DOMAIN` に一致するユーザーのみが `/ops/` エンドポイントにアクセスできます。変数が未設定の場合、誰もアクセスできません。メールボックスを制御しているドメインに設定してください。
>
> ユーザーは、確認メールまたはパスワードリセットメールに従う、Google、GitHub、またはAppleでサインインする、ワンタイムコードを入力する、またはエージェントサインインの検証済みメールアドレスを提示するなどして、自分のアドレスの管理権限を証明している必要があります。メールプロバイダーなしがデフォルトの場合、自動確認されたアカウントは、この証明を行うまで対象になりません。アカウント作成後、アドレスが `TUIST_OPERATOR_EMAIL_DOMAIN` に含まれている間のみ証明が記録されるため、変数を設定または変更した後、そのドメインでアドレスを証明していないオペレーターは再度証明を行う必要があります。これらのプロバイダーのいずれかでサインインして作成されたアカウント、またはエージェントサインインを介して作成されたアカウントは、作成時に証明を保持しています。メールプロバイダーがない場合、パスワードで登録されたアカウントはこれらのプロバイダーのいずれかをリンクできないため、Google、GitHub、またはAppleでサインインしてオペレーターアカウントを作成するか、メールプロバイダーを設定してください。
>
> このチェックが存在する前に作成されたアカウントはまだその証明を記録していないため、既存のオペレーターはパスワードをリセットするか、これらのプロバイダーのいずれかで一度サインインすることでアクセスを回復できます。
>
> その証明を持たないオペレーターのドメイン内のアカウントが初めてその方法でアドレスを証明すると、アドレスを登録した人物が実際の所有者ではない可能性があるため、Tuistはパスワード、パスキー、組織のシングルサインオンプロバイダーへのリンクを削除し、ブラウザとCLIからサインアウトさせます。そのようなアカウントでのパスワードリセットも、新しいパスワードの設定を除いて同じ動作をします。アカウントに設定された認証アプリは残ります。所有者のものでない場合は、代わりに削除してください。オペレーターのドメイン外の確認済みアカウントは資格情報を保持します。所有者はプロバイダーでサインインを続けるか、リセットを通じて新しいパスワードを設定します。
>
> SCIMプロビジョニングによって作成または名前変更されたアカウントは、所有者が証明を提供するまで権限の証明がありません。


- **エラー (`/ops/errors`):** アプリケーションで発生した予期しないエラーを確認できます。これはデバッグや問題の原因を理解するのに役立ちます。問題が発生している場合、この情報の共有をお願いすることがあります。
- **ダッシュボード (`/ops/dashboard`):** アプリケーションのパフォーマンスと状態（メモリ消費量、実行中のプロセス、リクエスト数など）に関するインサイトを提供するダッシュボードを確認できます。このダッシュボードは、使用しているハードウェアが負荷を処理するのに十分かどうかを理解するのに非常に役立ちます。
