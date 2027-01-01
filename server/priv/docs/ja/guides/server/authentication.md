---
{
  "title": "認証",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "CLIからTuistサーバーへの認証方法を学びます。"
}
---
# 認証 {#authentication}

サーバーとやり取りするには、CLIはリクエストを認証する必要があります。認証方式として [Bearer認証](https://swagger.io/docs/specification/authentication/bearer-authentication/)がサポートされています。CLIは、ユーザーとして、アカウントとして、またはOIDCトークンを使用して認証できます。

## ユーザーとして認証する {#as-a-user}

ローカルマシンでCLIを使用する場合は、ユーザーとして認証することをお勧めします。ユーザーとして認証するには、次のコマンドを実行します。

```bash
tuist auth login
```

このコマンドを実行すると、Webベースの認証フローが開始されます。認証が完了すると、CLIは長期有効なリフレッシュトークンと短期有効なアクセストークンを `~/.config/tuist/credentials` に保存します。このディレクトリ内の各ファイルは、認証対象のドメインを表し、デフォルトでは `tuist.dev.json` になります。このディレクトリに保存される情報は機密性が高いため、 **必ず安全に保管してください**.

CLIはサーバーへのリクエスト時に自動的に認証情報を参照します。アクセストークンの有効期限が切れている場合、CLIはリフレッシュトークンを使用して新しいアクセストークンを取得します。

> [!NOTE]
> 組織でシングルサインオンを使用している場合は、ブラウザでエンタープライズログインオプションを選択し、業務用メールアドレスを入力します。Tuistは、既存の組織メンバーシップまたは<.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">検証済みのログインメールドメイン</.localized_link>からプロバイダーを見つけることができます。.

## OIDCトークン {#oidc-tokens}

OpenID Connect（OIDC）をサポートするCI環境では、Tuistは長期有効なシークレットを管理することなく自動的に認証できます。サポートされているCI環境で実行すると、CLIはOIDCトークンプロバイダーを自動的に検出し、CIから提供されたトークンをTuistのアクセストークンと交換します。

### サポートされているプロバイダー {#supported-ci-providers}

Tuistは以下のCIプロバイダーを認識し、リポジトリ接続を通じてそのトークンをプロジェクトにマッピングします。

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) Orbは、Tuistアカウントに接続したAmpワークスペースを通じて認証を行います。 [Claude Codeセッション](#claude-code-sessions) Tuist Sandboxesで実行するために接続したClaude Code環境、および [Devinセッション](#devin-sessions) Tuist Sandboxesでそれらを実行するDevin統合を通じて認証を行います。

OpenID Connectトークンを発行するその他のアイデンティティプロバイダーは、 [ワークロードID信頼ポリシー](#workload-identity-trust-policies) をアカウント内の現在および将来のすべてのプロジェクトに対して一度設定することで認証できます。例えば、 [Bitrise](#bitrise) または [Fly.io Machines](#flyio-machines).

### OIDC認証の設定 {#setting-up-oidc-authentication}

GitHub ActionsおよびCircleCIの場合:

1. **リポジトリをTuistに接続する**: <.localized_link href="/guides/integrations/gitforge/github">GitHub統合ガイド</.localized_link>に従って、GitHubリポジトリをTuistプロジェクトに接続します。

2. **IDトークンを付与する**: GitHub Actionsでは、ジョブに `permissions: id-token: write` を付与します。CircleCIでは、プロジェクトのOIDCを有効にします。Tuist 4.218.0以降、CLIがサインインしておらず `TUIST_TOKEN` も設定されていない場合、CLIはCI環境を検出し、最初のリクエストでIDトークンを交換するため、ログイン手順は不要です。それより前のバージョンでは最初に `tuist auth login` が必要であり、明示的にサインインして交換が拒否された場合に早期に失敗させるために引き続き実行できます。

プロバイダー固有の設定例については、<.localized_link href="/guides/integrations/continuous-integration">継続的インテグレーションガイド</.localized_link>を参照してください。

### Amp orbs {#amp-orbs}

[Amp](https://ampcode.com) Orbは、Ampワークスペースを識別するOIDCトークンを発行できます。ワークスペースをTuistアカウントに一度接続するだけで、そのワークスペースの任意のOrb内のTuist CLIと `tuist_ex` Mixタスクは、保存されたトークンやログイン手順なしに自動的にサインインします。

1. IDを確認する: Orbで実行されるワークスペースのスレッドで、 `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID` を実行します。.
2. Tuistアカウントで、 **設定 → 統合**, 選択 **ワークスペースを接続** AmpカードでワークスペースIDを貼り付けます。1つのAmpプロジェクトのOrbのみを許可するには、プロジェクトIDも貼り付けます。アカウントの管理者またはオーナーである必要があります。
3. ワークスペースのOrbでTuistを使用します。サインインされていない場合、CLIまたはMixタスクがOrbを検出し、`amp orb id-token --audience https://tuist.dev`でトークンを生成してTuistセッションと交換します。`tuist auth login`と`mix tuist.login`は、同じ交換を明示的に実行します。

の信頼設定と同様に、 [AmpのOIDCガイド](https://ampcode.com/manual/orbs/oidc)に記載されているのと同様、TuistはすべてのトークンでAmpの署名を検証し、audienceが`https://tuist.dev`であり、`token_use`が`exchanged`であり、`workspace_id`が接続されたワークスペースと一致し、プロジェクトに限定された接続の場合は`project_id`がそのプロジェクトと一致する場合にのみ受け入れます。`sub`は、`workspace:<workspace-id>:project:<project-id>:…`というクレームと同じワークスペースを、プロジェクト接続の場合は同じプロジェクトを指している必要があります。これはデフォルトで`amp orb id-token`が生成するものです。

接続によって許可されたすべてのOrbは、キャッシュのアップロードを含め、アカウントが所有する現在および将来のすべてのプロジェクトへのCIアクセス権を取得します。また、`account:sandboxes:write`スコープも取得するため、<.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link>を作成し、アカウントのメンバーのようにその中でコマンドを実行できます。たとえば、LinuxのOrbからmacOSのサンドボックスでビルドを行う場合などです。さらに、`account:remote_builds:write`スコープも取得するため、`tuist xcodebuild --remote`または`tuist gradle --remote`を使用してアカウントのプロジェクトの<.localized_link href="/guides/features/remote-builds">リモートビルド</.localized_link>を開始、追跡、およびキャンセルできますが、ランナープロファイル、シークレット、またはボリュームを変更することはできません。そのアクセス権を信頼できるメンバーのみが所属するワークスペースを接続してください。IDは慎重に確認してください。Tuistは、接続するワークスペースにあなたが所属していることを確認できません。ワークスペースが複数のTuistアカウントに接続されている場合、Orbはサインインするアカウントを`TUIST_OIDC_ACCOUNT`に設定する必要があります。Ampプロジェクトの環境でこれを設定すると、サインインがあなたのアカウントに固定されます。ワークスペース外のスレッドにはワークスペースIDがなく、接続を使用できません。新しいサインインを停止するには、Ampカードからワークスペースを切断してください。すでに発行されたセッションは、1時間後に期限切れになるまで有効です。セッションにはリフレッシュトークンが必要ありません。セッションが期限切れになりそうなとき、Orb内のCLIが新しいAmpトークンを生成して再度交換するため、ワークスペースが接続されている限り、長時間実行されるOrbはサインイン状態を維持します。

ワークスペースを接続する前に作成したAmp発行者の信頼ポリシーは、`TUIST_OIDC_ACCOUNT`を設定しても引き続き機能します.

### Claude Codeセッション {#claude-code-sessions}

セルフホスト環境内の各Claude Codeクラウドセッションには、Anthropicが署名したIDトークン（`CLAUDE_CODE_SESSION_ACCESS_TOKEN`）が付与されます。<.localized_link href="/guides/features/sandboxes/claude#claude-code">Tuistサンドボックスで実行するために接続</.localized_link>した環境では、Tuistがそれを`TUIST_OIDC_TOKEN`としてセッションに渡すため、Tuist CLIと`tuist_ex` Mixタスクは自動的にサインインします。

TuistはAnthropicの署名を検証し、トークンがセッショントークン（`ccr:role`が`session_worker`）であり、そのaudienceで指定された環境がTuistアカウントに接続されて有効になっている場合にのみトークンを受け入れます。接続された環境のすべてのセッションは、キャッシュのアップロードを含め、アカウントが所有する現在および将来のすべてのプロジェクトへのCIアクセス権を取得し、アカウントのメンバーのようにサンドボックスを作成・使用したり、リモートビルドを開始したりできます。したがって、Claude組織が環境の使用を許可したユーザーは誰でも、あなたのキャッシュに公開し、ビルド用のMacなどサンドボックスを起動し、リモートビルドを開始できます。セッションのTuistセッションは、1時間後またはIDトークンの期限切れのいずれか早い方まで有効です。トークンはセッション開始時に使用されたもので、デフォルトでは4時間持続するため、それより長いセッションは、次のメッセージで新しいランナー上で再開されるまでTuistアクセス権を失います。新しいサインインを停止するには、環境を切断または無効にしてください。

### Devinセッション {#devin-sessions}

各Devinセッションには、Devinによって署名されたIDトークンがあります。<.localized_link href="/guides/features/sandboxes/devin">Devin統合</.localized_link>の`tuist-linux`および`tuist-macos`アウトポストでTuistが実行するセッションでは、Tuist CLIとGradleプラグインがセッションのトークンを取得し、Devinと交換してTuist宛てのトークンを取得し、保存されたトークンやログインステップなしで自動的にサインインします。

TuistはDevinの署名を検証し、audienceが`tuist`であり、Devin組織がTuistアカウントに接続されているものであり、かつTuistがそのセッション用にサンドボックスを実行している場合にのみトークンを受け入れます。セッションは、キャッシュのアップロードを含め、アカウントが所有する現在および将来のすべてのプロジェクトへのCIアクセス権を取得しますが、サンドボックスやリモートビルドへのアクセス権は取得しません。これは、Devin組織がセッションの開始を許可したすべてのユーザーがそれにアクセスできるためです。新しいサインインを停止するにはDevinを切断してください。すでに発行されたセッションは、1時間後に期限切れになるまで有効です。

### ワークロードID信頼ポリシー {#workload-identity-trust-policies}

信頼ポリシーを使用すると、デプロイプラットフォーム、Kubernetesクラスター、または自己管理CIシステムなど、別のIDプロバイダーからのワークロードが、長期有効なTuistシークレットなしでプロジェクトにアクセスできます。プロバイダーは以下の条件を満たす必要があります。

- パブリックアドレスでHTTPS経由で到達可能であること。Tuistはリダイレクトに従わず、セルフホストのTuistサーバーからのものを含め、プライベートまたは内部ネットワークアドレスには接続しません。
- 非対称鍵（例：`RS256`または`ES256`）で署名されたJWTを発行すること。署名されていないトークンや共有シークレット（`HS256`など）で署名されたトークンは拒否されます。
- 署名キーを固定のHTTPS URLでJSON Web Key Set（JWKS）として公開すること。レスポンスは最大64 KiBで、最大20個のキーを含む必要があります。
- すべてのトークンに有効期限（`exp`）を含めること。

GitHub ActionsおよびCircleCIのissuerは、上記のリポジトリベースのフロー用に予約されており、信頼ポリシーでは使用できません。

> [!NOTE]
> セルフホスト環境への展開では、ワークロードIDを設定したりジョブをそれらに移行したりする前に、データベースマイグレーションを適用し、稼働中のすべてのTuistサーバーレプリカをアップグレードしてください。その後、CLIまたはElixir統合を `TUIST_OIDC_TOKEN` と `TUIST_OIDC_ACCOUNT` をサポートするバージョンにアップグレードします。既存のGitHub ActionsおよびCircleCIのジョブは引き続きリポジトリベースの認可を使用し、アカウントハンドルを必要としません。本番ジョブを切り替える前に、意図したワークロードでの短期トークンの交換とキャッシュ操作を確認してください。新しい交換を停止するには、ポリシーを削除します。すでに発行されたTuistアクセストークンの有効期限が切れるまで、最大1時間かかります。ポリシーを削除しても、それらのトークンは即座には取り消されません。

#### ポリシーの作成 {#create-a-trust-policy}

Tuistダッシュボードで、アカウントの **「設定」** > **認証** を開き、 **ワークロードID** セクションを見つけます。アカウントの管理者（または個人アカウントのオーナー）である必要があります。各アカウントは最大20個のポリシーを持つことができます。アカウント全体のCIアクセスのためにIDを一度設定します。プロジェクトの選択は不要です。

横のスイッチを使用して **ワークロードID** のポリシーフォームを開きます。アカウントに保存されたIDがある場合、スイッチはオンになり、保存後もオンのままです。IDがないアカウントではオフになります。このセクションは **SCIMプロビジョニング** の下に表示されます。フォームを非表示にしても下書きは保持され、ワークロード認証は無効になりません。保存されたIDのカードとセットアップドキュメントへのリンクは表示されたままです。各カードには、IDの名前、発行者とJWKSのURL、audience、正確なJSONクレーム、アカウント全体のスコープ、作成時刻が表示されます。カードのアクションを使用してIDを削除します。

選択 **カスタムプロバイダー** して以下のフィールドに入力するか、 **Fly.io Machines** を選択して、組織のスラッグと数値の組織IDおよびアプリケーションIDから生成します。Flyテンプレートは、生成されたissuer、JWKS URL、およびclaimsを **詳細設定**. 以下で編集可能な状態に保ちます。テンプレートやヘルパー値を変更しても、手動で編集したフィールドは保持されます。issuer、JWKS URL、またはclaimsがテンプレートをオーバーライドする場合、Tuistは **詳細設定** を展開して警告を表示し、保存されるポリシーを確認できるようにします。Flyヘルパーなしで続行するには、 **カスタムプロバイダー** に戻ります。テンプレートは設定を入力するだけで、Tuistがトークンを検証する方法は変更しません。

| フィールド | 説明 |
| --- | --- |
| 名前 | ポリシーを識別するためのラベル。アカウント内で一意である必要があります。 |
| Issuer URL | トークンの`iss` claim。末尾のスラッシュを含め、完全に一致する必要があります。 |
| JWKS URL | プロバイダーの署名キーのHTTPS URL。TuistはこのURLを直接使用し、プロバイダーのOpenID Connect discovery documentは読み取らないため、プロバイダーのドキュメントまたは`<issuer>/.well-known/openid-configuration`から`jwks_uri`をコピーしてください。. |
| Audience | トークンが発行される対象のaudience。デフォルトは`tuist`です。トークンの`aud`はこれと等しいか、`aud`がリストの場合はこれを含む必要があります。他のサービス向けに発行されたトークンがここでリプレイされないよう、Tuistのみが受け入れる値を使用してください。 |
| Claims | トークンに含まれる必要がある1から10個のclaimsを持つJSONオブジェクト。例: `{"sub": "system:serviceaccount:ci:builder"}`。JSON入力は8 KiBに制限されています。値は文字列、符号付き64ビット整数、またはブール値でなければならず、型を含めて完全に一致する必要があります。`"123"`は`123`と一致しません。ネストされたオブジェクト、リスト、および`iss`などの時間またはトークンclaims, `aud`, `exp`, `nbf`, `iat`、および`jti`は許可されていません。 |

各ポリシーは、 **アカウントが所有する現在および将来のすべてのプロジェクト**, へのCIアクセスを、個別のプロジェクトを選択せずに付与します。最初のプロジェクトを作成する前にIDを設定できます。これはアカウントの管理権限や他のアカウントへのアクセスを付与するものではありません。

一致するclaimsを持つトークンを取得できるすべてのワークロードがそれらのプロジェクトすべてにアクセスできるため、プロバイダーが保証し、誰も再利用できないclaimsを選択してください。削除後に名前を変更したり再登録したりできる名前よりも、安定した数値IDを優先してください。

> [!WARNING]
> 共有IDプロバイダーでは、ポリシーを組織またはテナント **および** 目的のアプリケーション、プロジェクト、またはサービスアカウントにバインドしてください。`main`などのブランチ名、`production`などの環境、または一般的なロールだけではIDの境界にはなりません。別のテナントが同じ値を持つトークンを取得する可能性があります。たとえば、GitLab.comのポリシーには、`ref`だけでなく、目的のプロジェクトの安定した`project_id`を含める必要があります。一致するトークンはキャッシュ書き込みを含むアカウント全体のCIアクセスを付与するため、無関係なワークロードを信頼するポリシーはキャッシュポイズニングを許可する可能性があります。

Tuistは、issuer、audience、有効期限、not-before時間（最大60秒のクロックスキューを許容）、およびすべてのclaimを確認した後、トークンに署名したキーを自身のJWKS URLに保持するポリシーに対してのみアクセスを付与します。発行される1時間のCIトークンはアカウント全体に適用され、プロジェクトIDのスナップショットではありません。発行後にアカウントに作成または転送されたプロジェクトが含まれます。プロジェクトの承認には引き続き現在のアカウント所有権が必要であるため、プロジェクトを転送すると、そのアカウントのトークン下でのアクセスは削除されます。

#### ワークロードの認証 {#authenticate-a-workload}

1. ポリシーのaudienceを使用して、プロバイダーからIDトークンをリクエストします。
2. `TUIST_OIDC_TOKEN`をそのトークンに、`TUIST_OIDC_ACCOUNT`をプロジェクトを所有するTuistアカウントのハンドルに設定します。アカウントはすべての信頼ポリシー交換に必要です。これは検索場所を選択するだけで、それ自体では何も付与しません。
3. Tuistを実行します。`TUIST_TOKEN`または有効な保存済み認証情報が利用できない場合、CLIとElixirインテグレーションはトークンを自動的に交換します。`tuist auth login`と`mix tuist.login`は同じ交換を明示的に行います。

結果として得られるTuistアクセストークンは`ci`スコープグループのみを持ち、選択したアカウントが所有する現在および将来のすべてのプロジェクトをカバーします。アカウント内の20を超えるポリシーが同じトークンに一致する場合、または2つを超える異なるJWKS URLを使用する場合、交換は失敗します。

Tuistはこれらのセッションを更新しません。アクセストークンは1時間後に期限切れになり、リフレッシュトークンはありません。プロバイダーのIDトークンは数分間しか有効でないことが多いので、古い`TUIST_OIDC_TOKEN`を保持することは更新戦略にはなりません。1時間以上実行されるジョブの場合は、Tuistセッションが期限切れになる前に新しいIDトークンをリクエストし、再度ログインしてください。ポリシーを削除すると新しい交換は停止しますが、すでに発行されたアクセストークンは期限切れになるまで有効です。

Tuistは、専用かつサイズ制限のあるキャッシュに、プロバイダーの署名キーを正常に取得した後、最大15分間キャッシュします。エントリはより早く削除され、再度取得される場合があります。取得に失敗した場合はキャッシュされません。プロバイダーがキーをローテーションする場合は、そのキーでトークンに署名する少なくとも15分前にJWKSで新しいキーを公開する必要があります。キャッシュセットにないキーで署名されたトークンは、キャッシュが期限切れになるまで拒否されるためです。キーID（`kid`）のないトークンは、JWKSに条件を満たす署名キーが1つだけ含まれている場合にのみ受け入れられます。JWKSにキーIDが存在する場合、それは最大256バイトの文字列でなければなりません。

> [!NOTE]
> `TUIST_OIDC_TOKEN`は汎用トークン入力であり、サーバーの信頼を回避する方法ではありません。これはCIプロバイダーの検出よりも優先され、サーバーは引き続き、一致する信頼ポリシーを持つ組み込みプロバイダーとIDのみを受け入れます。Tuistの認証情報を期待する`TUIST_TOKEN`にIDトークンを入れないでください。

交換が失敗した場合は、issuer、audience、およびポリシー内のすべてのclaimがトークンと完全に一致していること、JWKS URLがトークンに署名したキーを提供していること、ポリシーが削除されていないこと、および`TUIST_OIDC_ACCOUNT`がプロジェクトを所有するアカウントを指定していることを確認してください。どのIDが信頼されているかを公開しないようにするため、Tuistはこれらのすべてのケースに対して同じエラーを返します。

### AIエージェントプラットフォーム {#ai-agent-platforms}

その **AIエージェントプラットフォーム（Workload Authorization Grant）** テンプレートは、別の種類のポリシーを作成します。このポリシーは、Claude Managed Agentsなどのエージェントプラットフォームを信頼します。このプラットフォームのエージェントは、CIアクセス用ではなく、MCPサーバーを介してアカウントへの読み取り専用アクセスと引き換えにWorkload Authorization Grantsを交換します。設定にはissuer URLと、プラットフォームが署名する`tenant`などの少なくとも1つのクレームを指定します。Tuistは発行者の鍵を検出し、このインスタンス宛てのグラントにおいて`aud_tenant`がアカウントを指定していることを要求します。詳細は [AIエージェントプラットフォーム上のエージェント](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Bitriseビルドは信頼ポリシーを通じて認証されます。BitriseのIDトークンが指定するリポジトリはBitriseアプリの設定から取得されますが、これは任意のアプリ管理者が任意のリポジトリに設定できるため、TuistはBitriseに対してリポジトリごとにアクセスを許可しません。代わりに、独自のBitriseワークスペースまたはアプリを信頼します。

1. Bitriseのワークスペーススラッグは、 **ワークスペース設定**, または、プロジェクトのURLにあるアプリスラッグを確認してください。
2. issuer `https://token.builds.bitrise.io`、JWKS URL `https://token.builds.bitrise.io/.well-known/jwks`、audience `tuist`、およびワークスペースまたはアプリを指定するクレーム（例: `{"workspace_slug": "<workspace-slug>"}`）を使用して信頼ポリシーを作成します。, `{"app_slug": "<app-slug>"}`、または `{"sub": "app:<app-slug>:workflow:<workflow>"}`。Tuistは、これらのいずれも指定しないBitriseポリシーを拒否します。
3. Bitriseワークフローに、 **Get OIDC Identity Token** ステップをaudience `tuist` で追加し、`TUIST_OIDC_ACCOUNT` をTuistアカウントハンドルに設定します。

> [!重要]
> 2027年1月10日まで、事前に連絡済みの一部のアカウントにおけるBitriseビルドは、`TUIST_OIDC_ACCOUNT` を設定していない場合でも、Bitriseアプリ名と一致するGitHubリポジトリに接続されたプロジェクトへのアクセスを継続して許可されます。それ以外のすべてのBitriseビルドにはトラストポリシーが必須となり、2027年1月11日以降は、当該アカウントのビルドにもトラストポリシーが必須となります。

他の信頼ポリシーと同様に、一致するBitriseビルドはキャッシュ書き込みを含め、アカウント内の現在および将来のすべてのプロジェクトへのCIアクセスを取得します。`repository_*`, `branch` または `workflow` クレームのみに依存しないでください。Bitriseユーザーはそれらの値を自由に選択できるためです。アプリがフォークからのプルリクエストをビルドする場合は、`from_fork` クレームに独自のビルドのトークンが持つ正確な値を追加して、他のユーザーのコードのビルドが一致しないようにします。`TUIST_OIDC_ACCOUNT` の設定には、Tuist 4.215.0以降、`tuist_ex`、またはGradleプラグインが必要です。ワークフロー全体に対して設定します。たとえば、`bitrise.yml` の `app: envs:` 以下に設定します。.

### Fly.io Machines {#flyio-machines}

[Fly.ioはOIDCワークロードIDをサポートしています](https://docs.fly.io/reference/openid-connect/)。Machineは、Fly APIトークンや長期間有効なTuistシークレットなしで、ローカルの`/.fly/api` Unixソケットから短寿命の署名済みIDトークンをリクエストできます。Flyトークンはソースリポジトリではなく組織とアプリケーションを識別するため、GitHubリポジトリを接続する代わりに信頼ポリシーを使用します。

1. Fly Machine内で発行されたIDトークンから、issuer（`iss`）、組織ID（`org_id`）、およびアプリケーションID（`app_id`）を取得します。issuerは`https://oidc.fly.io/<organization-slug>`です。組織名やアプリ名ではなく、数値のIDを使用してください。
2. [信頼ポリシーを作成する](#create-a-trust-policy) を使用して **Fly.io Machines** テンプレートを使用し、組織のスラッグと両方の数値IDを入力します。これにより以下の値が自動入力され、IDは文字列として保持されます。次のものを使用して手動で入力することもできます: **カスタムプロバイダー**; claim内のIDの引用符はそのままにしてください。

   | フィールド | 値 |
   | --- | --- |
   | Issuer URL | `https://oidc.fly.io/<organization-slug>` |
   | JWKS URL | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | Audience | `tuist` |
   | Claims | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. Machine内で、`TUIST_OIDC_ACCOUNT`をプロジェクトを所有するTuistアカウントハンドル（Flyの組織スラッグではありません）に設定し、audienceを`tuist`としてトークンをリクエストし、`TUIST_OIDC_TOKEN`を使用して`tuist auth login`に渡します。:

```bash
set -euo pipefail
export TUIST_OIDC_ACCOUNT="my-tuist-account"

TUIST_OIDC_TOKEN="$(curl --fail --silent --show-error \
  --unix-socket /.fly/api \
  -X POST http://localhost/v1/tokens/oidc \
  -H 'Content-Type: application/json' \
  --data '{"aud":"tuist"}')"
export TUIST_OIDC_TOKEN

tuist auth login
unset TUIST_OIDC_TOKEN
```

初期設定では、トークンをエクスポートした後、unsetする前に、ローカルでIDフィールドのみを確認できます。これにより設定用のclaimがデコードされます。Tuistは認証中に署名を別途検証します。

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

トークン自体を出力したりコミットしたりしないでください。許可されたFlyアプリ内のすべてのMachineは、Tuistアカウントの現在および将来のすべてのプロジェクトに対して認証できます。追加のアプリごとに個別のポリシーを作成してください。Fly IDトークンは約10分で期限切れになるため、長時間稼働するMachineでは、1時間のTuistセッションが期限切れになる前に新しいトークンをリクエストし、`tuist auth login`を再度実行してください。

### OIDCトークンのスコープ {#oidc-token-scopes}

OIDCトークンには`ci`スコープグループが付与されます。GitHub ActionsおよびCircleCIの場合、これによりリポジトリに接続されたすべてのプロジェクトへのアクセス権が提供されます。接続されたAmpワークスペース、接続されたClaude Code環境、Devinセッション、およびBitriseを含むワークロードID信頼ポリシーの場合、これにより選択したアカウントが所有する現在および将来のすべてのプロジェクトへのアクセス権が提供されますが、プロジェクトの作成、プロジェクト管理、ランナー管理、またはアカウントメンバーの管理権限は付与されません。詳細は [スコープグループ](#scope-groups) を参照して、`ci`スコープに含まれる内容の詳細を確認してください。

> [!TIP]
> **セキュリティ上の利点**
>
> OIDC認証は、長期間有効なトークンよりも安全です。その理由は次のとおりです。
> - ローテーションや管理が不要なシークレット
> - トークンは短寿命
> - 認証がリポジトリIDまたは明示的に許可されたワークロードIDに紐付けられる


## Gradleプラグインの認証 {#gradle-plugin-authentication}

GradleプラグインはTuist CLIの認証状態を使用し、個別のログインフローは定義しません。CLIで一度認証すると、プラグインはそれらの認証情報を再利用します。CIでは、以下で説明するように、CLIなしでOIDCを使用して認証することもできます。

`project`や`url`を含むプロジェクトおよびサーバーの設定については、標準の<.localized_link href="/references/tuist-toml">tuist.tomlリファレンス</.localized_link>を使用してください。.

ローカルで使用する場合は、次のコマンドを実行します。

```bash
tuist auth login
```

CIで使用する場合は、次のいずれかを使用します。

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">OIDC認証</.localized_link>（利用可能な場合に推奨）
- <.localized_link href="/guides/server/authentication#continuous-integration">アカウントトークン認証</.localized_link>（`TUIST_TOKEN`経由）

OIDCを使用すると、プラグインはログイン手順もランナー上のTuist CLIも必要としません。GitHub Actions（`permissions: id-token: write` 付き）およびCircleCIでは、 [Bitrise信頼ポリシー](#bitrise)、 [Devinセッション](#devin-sessions)、または<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">ワークロードID信頼ポリシー</.localized_link>からの `TUIST_OIDC_TOKEN` と `TUIST_OIDC_ACCOUNT` を使用して、`TUIST_TOKEN` も保存された認証情報も存在しない場合に、プラグイン自体がIDトークンを交換します。ビルド中はセッションをメモリに保持し、認証情報ファイルに書き込むことはありません。`TUIST_TOKEN` は保存された認証情報より優先され、両方ともOIDCより優先されます。

自社ホストのTuistサーバーの場合、`tuist.toml`でサーバーURL（例：`url = "https://tuist.your-company.com"`）を定義し、通常のログインフローを実行します。URLは、プラグインで使用されるものと同じ設定ファイルから解決されます。

認証を設定したら、通常通りGradleのキャッシュコマンドとタスクを実行します。

## アカウントトークン {#account-tokens}

OIDCをサポートしないCI環境や、権限をきめ細かく制御したい場合は、アカウントトークンを使用できます。アカウントトークンを使用すると、トークンがアクセスできるスコープとプロジェクトを正確に指定できます。

### アカウントトークンの作成 {#creating-an-account-token}

アカウントトークンを作成する最も簡単な方法は、ダッシュボードから作成することです。

1. Tuistダッシュボードで組織を開きます。
2. 移動 **「設定」** > **「トークン」**.
3. 選択 **トークンを生成**.
4. 名前、オプションの有効期限、プロジェクトアクセス、およびトークンに必要なスコープを選択します。
5. ダイアログを閉じる前に、生成されたトークン値をコピーします。トークン値が表示されるのは一度だけです。

CLIからアカウントトークンを作成することもできます。スクリプトや自動化に便利です。

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!重要]
> `account-handle`を、トークンにアクセスさせたいプロジェクトを所有するアカウントのハンドルに置き換えます。これは個人アカウントではなく、組織アカウントの場合があります。

このコマンドは以下のオプションを受け付けます。

| オプション | 説明 |
| --- | --- |
| `--scopes` | 必須。トークンに付与するスコープのスペース区切りリスト。 |
| `--name` | 必須。トークンの一意の識別子（1〜32文字、英数字、ハイフン、アンダースコアのみ）。 |
| `--expires` | オプション。トークンの有効期限。`30d`（日）、`6m`（月）、`1y`（年）などの形式を使用します。指定しない場合、トークンは無期限になります。 |
| `--projects` | トークンを特定のプロジェクトハンドルに制限します。指定しない場合、トークンはすべてのプロジェクトにアクセスできます。 |

### 利用可能なスコープ {#available-scopes}

| スコープ | 説明 |
| --- | --- |
| `account:audit_log:read` | アカウントの<.localized_link href="/guides/server/accounts-and-projects#audit-log">監査ログ</.localized_link>を確認してください。トークンにはすべてのプロジェクトへのアクセス権限が必要です。 |
| `account:cache:read` | アカウントスコープのキャッシュされたバイナリをダウンロード |
| `account:cache:write` | アカウントスコープのキャッシュされたバイナリをアップロード |
| `account:members:read` | アカウントメンバーを読み取る |
| `account:members:write` | アカウントメンバーを管理 |
| `account:pulse:write` | トークンをDSNキーとして使用して、Sentry SDKからアカウントのPulseにエラーを送信 |
| `account:registry:read` | Swiftパッケージレジストリから読み取る |
| `account:registry:write` | Swiftパッケージレジストリに公開 |
| `account:remote_builds:write` | アカウントのプロジェクトの<.localized_link href="/guides/features/remote-builds">リモートビルド</.localized_link>を開始、追跡、およびキャンセルできますが、ランナープロファイル、シークレット、またはボリュームを管理することはできません |
| `account:runners:read` | ランナージョブ、ワークフロー、プロファイル、およびボリュームを読み取る |
| `account:runners:write` | ランナープロファイルを管理し、ランナーボリュームを削除 |
| `account:sandboxes:write` | サンドボックスを作成し、アカウントメンバーのようにその中でコマンドを実行 |
| `account:secrets:read` | アカウントの<.localized_link href="/guides/features/remote-builds#secrets">ボルト</.localized_link>、シークレット、それらの受信先、およびログを一覧表示できます。値自体は表示されません。 |
| `account:secrets:write` | アカウントのボルトの作成と削除、シークレットの値の変更と削除、ボルトの連携解除ができます。シークレットの追加やボルトの連携は、サインイン済みのユーザーのみ可能です。 |
| `project:previews:read` | プレビューをダウンロード |
| `project:previews:write` | プレビューをアップロード |
| `project:admin:read` | プロジェクトとその設定を読み取る |
| `project:admin:write` | プロジェクトの作成、更新、削除。プロジェクトの作成には、すべてのプロジェクトへのアクセス権を持つトークンが必要です。 |
| `project:cache:read` | キャッシュされたバイナリのダウンロード |
| `project:cache:write` | キャッシュ済みバイナリのアップロードとリモートキャッシュのクリーンアップ |
| `project:bundles:read` | バンドルの表示 |
| `project:bundles:write` | バンドルのアップロード |
| `project:tests:read` | テスト結果の読み取り |
| `project:tests:write` | テスト結果のアップロード |
| `project:builds:read` | ビルド分析の読み取り |
| `project:builds:write` | ビルド分析のアップロード |
| `project:runs:read` | コマンド実行の参照（セッションアーカイブを除く） |
| `project:runs:write` | コマンド実行の作成・更新、およびセッションアーカイブのダウンロード |

### スコープグループ {#scope-groups}

スコープグループは、複数の関連するスコープを単一の識別子で付与する便利な方法です。スコープグループを使用すると、含まれるすべての個別のスコープが自動的に展開されて適用されます。

`ci` グループと CI OIDC 認証ではリモートキャッシュの読み書きができます。2027年1月4日以降はクリーンアップができなくなるため、CI パイプラインから `tuist clean --remote` を削除してください。`tuist cache` は不足分のみをアップロードします。意図的にクリーンアップを行う場合は、プロジェクトトークン、または `project:cache:write` スコープを付与して作成したアカウントトークンを使用してください。

| スコープグループ | 含まれるスコープ |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### 継続的インテグレーション {#continuous-integration}

OIDCをサポートしないCI環境では、`ci`スコープグループを持つアカウントトークンを作成して、CIワークフローを認証します。ダッシュボードで、 **CI** トークン生成時にプリセットを選択します。

CLIからも同じトークンを作成できます。

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

これにより、一般的なCI操作（キャッシュ、プレビュー、バンドル、テスト、ビルド、実行）に必要なすべてのスコープを持つトークンが作成されます。生成されたトークンをCI環境のシークレットとして保存し、`TUIST_TOKEN`環境変数として設定してください。

### アカウントトークンの管理 {#managing-account-tokens}

アカウントダッシュボードで **「設定」** > **「トークン」** を開き、アカウントトークンを表示し、トークンのスコープとプロジェクトへのアクセスを確認し、ローテーション時にトークンを失効させます。

アカウントのすべてのトークンを一覧表示するには:

```bash
tuist account tokens list account-handle
```

名前でトークンを失効させるには:

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### アカウントトークンの使用 {#using-account-tokens}

アカウントトークンは環境変数 `TUIST_TOKEN` として定義されることを想定しています。:

```bash
export TUIST_TOKEN=your-account-token
```

> [!TIP]
> **アカウントトークンを使用するタイミング**
>
> アカウントトークンを使用するのは、以下のような場合です:
> - OIDCをサポートしないCI環境での認証
> - トークンが実行できる操作のきめ細やかな制御
> - アカウント内の複数のプロジェクトにアクセスできるトークン
> - 自動的に失効する有効期限付きトークン
