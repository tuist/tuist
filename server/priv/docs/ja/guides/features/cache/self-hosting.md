---
{
  "title": "セルフホストキャッシュ",
  "titleTemplate": ":title | キャッシュ | ガイド | Tuist",
  "description": "セルフホストキャッシュノードをデプロイし、Tuistに接続します。"
}
---

# セルフホストキャッシュ {#self-hosted-cache}

セルフホストキャッシュノードを使用すると、ビルドアーティファクトとキャッシュメタデータを、ビルド出力の生成元および消費元のマシンに近い場所に保持できます。CI、開発者オフィス、リモートワークステーション、またはリージョンコンピューティングクラスター間でキャッシュレイテンシが重要な場合に使用します。

目標は、中央キャッシュがたまたま近くにある1つの環境だけでなく、あらゆる場所で低レイテンシなキャッシュを実現することです。各キャッシュノードはローカルディスクから読み書きを提供し、メッシュはピア間でアーティファクトとメタデータを複製するため、時間の経過とともに他の場所も同じキャッシュの恩恵を受けられるようになります。

> [!NOTE]
> Tuistのセルフホストキャッシュノードは、 [Kura](https://github.com/tuist/tuist/tree/main/kura)、Tuistの分散型キャッシュメッシュによって駆動されています。Kuraはキャッシュノードのデータプレーンです。キャッシュの読み書きを提供し、ローカル状態をディスクに保存し、アーティファクトとメタデータをピアノードに複製します。

## セルフホストキャッシュとTuistの統合 {#how-self-hosted-cache-fits-with-tuist}

Tuistのマネージドキャッシュは `https://<account>.cache.tuist.dev`を使用します。セルフホストTuistサーバーの場合、CLIはサーバーの `TUIST_CACHE_ENDPOINTS` 設定からキャッシュURLを取得します。これをメインのキャッシュサーバーまたはロードバランサーのURLに設定します。複数のURLが含まれている場合は、最初のURLが使用されます。

に接続されたプライベート/カスタムキャッシュノードの場合、 **ホスト型Tuistサーバー**, では、開発者シェルとCIに明示的なエンドポイントを設定します。

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

このオーバーライドは両方のサーバータイプで優先され、セルフホストTuistサーバーではオプションです。Xcodeキャッシュデーモンの場合は、 `tuist setup cache` を設定した後に再実行し、LaunchAgentが更新された環境を受け取るようにします。

セルフホストされたTuistサーバーは、静的な設定からエンドポイントを取得します。Tuistがホストするサーバーでは、ノードがクレデンシャルを使用して認証を行い、自身を登録します。ノードがどのように [リクエストを認可するか](#authorize-requests)を決定し、その後の2つのセクションのいずれかを使用してデプロイし、次に [ノードをTuistに接続する](#connect-nodes-to-tuist).

## リクエストの認可 {#authorize-requests}

`KURA_AUTH_TUIST_URL` は、ノードに対してトークンを検証するTuistサーバーを指示します。以下のデプロイ例ではこれが設定されるため、パブリックポートでのキャッシュリクエストには、アカウントの有効なTuistトークンが必要です。

> [!WARNING]
> **`KURA_AUTH_TUIST_URL` が設定されていないノードはオープンな状態になります。** そのポートにアクセスできる誰でもビルド成果物を読み取って上書きでき、開発者やCIのビルドに独自のコードを混入させることができます。セルフホストサーバーでは、<.localized_link href="/guides/server/self-host/server#network-trusted-access">ネットワーク内からの信頼済みアクセス</.localized_link> を介してネットワーク上の誰でもサインインせずにキャッシュの読み取りと上書きが可能になりますが、ノードは無効なトークンや他のアカウントへのリクエストは引き続き拒否します。いずれの場合も、信頼できるネットワークでのみ使用してください。

以下の3つの値が必要です。

- **TuistサーバーのURL:** `https://tuist.dev`、またはセルフホストサーバーのURL。
- **クライアントIDとシークレット**, 。ノードはこれらを使用してそのサーバーでトークンを検証します。Tuistがホストするサーバーでは、 [ノードクレデンシャルを生成し](#generate-a-node-credential)ます。セルフホストサーバーでは、<.localized_link href="/guides/cache/self-host#control-plane-client">ペアを自分で作成</.localized_link> し、サーバー側にも設定します。
- **アカウントの [永続的なテナント識別子](#match-the-tenant-identifier).** ノードは他のアカウントへのリクエストを拒否するため、認可を有効にするとデフォルト値の `default` は機能しません。

> [!WARNING]
> **アカウント名を変更すると、認可が有効なノードから全員がロックアウトされる可能性があります。** ノードが新しい名前を認識するまで、古い名前と新しい名前の両方でのリクエストを拒否します。`KURA_TENANT_ID` は元の値のままにしてください。 [登録した](#enroll-the-node-on-boot) ノードは自動的に新しい名前を認識しますが、登録にはダッシュボードで生成したクレデンシャルとTuist管理のキャッシュリージョンが必要です。それらがない場合（ほとんどのセルフホストサーバーが含まれます）、 [contact@tuist.dev](mailto:contact@tuist.dev) に、アカウント名を変更する前、またはすでに変更されたアカウントの認可を有効にする前にご連絡ください。

> [!IMPORTANT]
> `KURA_AUTH_TUIST_URL` はパブリックポートのみを保護します。ピアポート（これらの例では7443）はトークンを一切検証せず、そこにアクセスできる誰でもキャッシュの読み取り、書き込み、削除が可能です。他のノードのみがアクセスできるようにするか、 [mTLSで保護してください](#build-a-cache-mesh).

テナント `default` ですでに実行されているノードの認可を有効にするには、そのテナントも変更する必要があります。成果物はテナントごとに保存されるため、ノードはすでに持っている成果物を使用しなくなります。メッシュ構成の場合はすべてのノードを変更してください。ノードは互いに成果物をコピーするため、オープンなノードに書き込まれた成果物が他のノードに到達する可能性があります。

オープンな状態の間に信頼できない人物がキャッシュにアクセスできた可能性がある場合は、すべてのノードを停止し、すべてのデータボリュームを空にしてから、再度起動してください。他のノードが稼働中に空にしたノードは、古い成果物を再びコピーしてしまいます。ノードを登録済みの場合、Tuist管理のノードにもそれらの成果物が残っている可能性があるため、 [contact@tuist.dev](mailto:contact@tuist.dev) に事前にご連絡ください。

ネットワークですでにノードへのアクセスを制御している場合、またはローカルで試行している場合は、ノードをオープンなままにできます。`KURA_AUTH_ENABLED=false` を設定し、`KURA_AUTH_TUIST_URL` は未設定のままにします。すると、ノードにアクセスできる誰でもキャッシュの読み取り、上書き、クリーンアップが可能になります。

Helmチャートを使用する場合は、`auth.enabled` をデフォルトのままにし、valuesファイルで変数を設定します。`auth.enabled: false` だけでは設定されません。

```yaml
extraEnv:
  - name: KURA_AUTH_ENABLED
    value: "false"
```

> [!IMPORTANT]
> **各ノードで2つの変数のいずれかを設定します。** どちらも設定されていないノードもキャッシュを提供しますが、起動時に毎回警告をログに記録し、誰がリクエストしているか判別できないため `tuist clean --remote` を拒否します。今後のバージョンでは、いずれかがないと起動しなくなります。

## Kubernetesへのデプロイ {#deploy-on-kubernetes}

KuraはGitHub Container Registryを通じてHelmチャートとして配布されます。Kuraを `StatefulSet` としてデプロイします。これには永続ボリューム、ピア検出用のヘッドレスサービス、およびHTTPおよびgRPCトラフィック用の通常サービスが含まれます。

ノードのクレデンシャルをSecretに保存し、認可を有効にしてチャートをインストールします。

```bash
kubectl create namespace kura
kubectl --namespace kura create secret generic kura-credentials \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace kura \
  --version <version> \
  --set image.tag=<tag> \
  --set config.region=local \
  --set config.tenantId=<permanent-kura-tenant> \
  --set auth.enabled=true \
  --set auth.tuistUrl=https://tuist.dev \
  --set 'extraEnvFrom[0].secretRef.name=kura-credentials'
```

`auth.enabled` と `auth.tuistUrl` を一緒に設定します。URLだけではチャートは認可をオフのままにします。`auth.enabled` だけではノードが起動しません。

同じクラスター内のセルフホストTuistサーバーの場合は、メインのキャッシュエンドポイントを構成します。

```yaml
server:
  cacheEndpointUrl: "http://kura.kura.svc.cluster.local:4000"
```

これにより `TUIST_CACHE_ENDPOINTS` がサーバーPodに設定されます。開発者マシンとCIが到達できるアドレスを使用します。上記のクラスターローカルサービス名は、クラスター内で実行されているクライアントに適しています。

> [!IMPORTANT]
> 各Kuraノードは独自の `KURA_DATA_DIR`を所有する必要があります。Kuraはデータディレクトリにアプリケーションレベルのライターロックを取得し、正確に1つのプロセスがそれを所有することを想定しています。Kubernetesでは、Podごとに1つの永続ボリュームを使用します。Kubernetesの外では、複数のプロセスを同じマウントディレクトリに向けないでください。

## Kubernetesなしでのデプロイ {#deploy-without-kubernetes}

Kuraは、VMまたはベアメタルホスト上の通常のコンテナとして実行することもできます。このモードでは、プロセスの監視、永続ストレージ、ルーティング、およびピア検出はユーザーの責任となります。

最小限、各ノードには永続データディレクトリ、一時ディレクトリ、パブリックキャッシュポート（1つのリスナーがHTTPキャッシュAPIとREAPI gRPCの両方を提供）、内部ピアURL、および静的ピアリストまたは検出メカニズムのいずれかが必要です。

```bash
docker run -d --name kura \
  -p 4000:4000 \
  -p 7443:7443 \
  -v /var/lib/kura:/var/cache/kura \
  -e KURA_PORT=4000 \
  -e KURA_INTERNAL_PORT=7443 \
  -e KURA_TENANT_ID=<permanent-kura-tenant> \
  -e KURA_REGION=local \
  -e KURA_TMP_DIR=/var/cache/kura/tmp \
  -e KURA_DATA_DIR=/var/cache/kura \
  -e KURA_NODE_URL=http://kura-1.internal:7443 \
  -e KURA_PEERS=http://kura-1.internal:7443,http://kura-2.internal:7443 \
  -e KURA_OTEL_SERVICE_NAME=kura-1 \
  -e KURA_OTEL_DEPLOYMENT_ENVIRONMENT=production \
  -e KURA_AUTH_TUIST_URL=https://tuist.dev \
  -e KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  -e KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret> \
  ghcr.io/tuist/kura:<tag>
```

セルフホストTuistサーバーでは、開発者マシンとCIが到達できるメインのキャッシュURLを構成します。

```bash
TUIST_CACHE_ENDPOINTS=https://cache.example.com
```

## ノードをロードバランサーの背後に配置する {#load-balancers}

クライアントは各キャッシュエンドポイントURLをHTTPとgRPCの両方に使用します。HTTPはヘルスチェックとHTTPキャッシュAPIに、gRPCはモジュールキャッシュとBazelのリモートキャッシュに使用されます。クライアントとKuraの間のIngress、ロードバランサー、またはCDNは、両方を同じホスト名とポートで転送する必要があります。これはクライアントが受け取るすべてのエンドポイントに適用されます。CLIは最も応答が速いものを選択するためです。gRPCがKuraに到達しない場合、CLIはリモートモジュールキャッシュが利用できないことを警告し、ローカルモジュールキャッシュのみを使用します。

これらのパスプレフィックスをgRPC over HTTP/2としてKuraにルーティングし、その他すべてをHTTPとしてルーティングします。

| パスプレフィックス | 使用元 |
| --- | --- |
| `/build.bazel.remote.execution.v2.` | モジュールキャッシュ、Bazel |
| `/google.bytestream.` | モジュールキャッシュ、Bazel |
| `/build.bazel.remote.asset.v1.` | Bazel |
| `/google.devtools.build.v1.` | Bazelビルドイベント |

KuraはプレーンテキストのHTTP/2（h2c）を `KURA_PORT`、TLS経由のHTTP/2を `KURA_HTTPS_PORT` が設定されている場合 `KURA_PUBLIC_TLS_CERT_PATH` および `KURA_PUBLIC_TLS_KEY_PATH` が設定されている場合。ingress-nginxのようにプロキシがリクエスト間でアップストリーム接続を再利用する場合は、 `KURA_GATEWAY_GRPC_PORT` を設定し、代わりにそのポートにgRPCトラフィックを送信します。これはgRPCのみを提供するため、HTTP/1.1とgRPCのリクエストが接続を共有することはありません。

gRPCルートを次のように設定します。

- リクエストボディのサイズ制限はありません。アップロードは1回のリクエストで1つのファイルを送信し、最大2 GiBまで可能です。
- リクエストとレスポンスのバッファリングをオフにします。
- 読み取り、送信、およびアイドルタイムアウトを少なくとも300秒に設定します。

KuraはgRPCヘルスチェックサービスを提供しません。HTTP経由でノードのヘルスチェックを行うには `/ready`を使用します。ロードバランサーがgRPCヘルスチェックを必要とする場合は、 `/build.bazel.remote.execution.v2.Capabilities/GetCapabilities` を呼び出し、gRPCステータスコード `0` および `16`を受け入れます。認可が有効なノードは、トークンなしのリクエストに対して `16` (`UNAUTHENTICATED`).

### ingress-nginx {#load-balancers-ingress-nginx}

Helmチャートを使用する場合、HTTP Ingressを `/` に維持し、同じホストのgRPC Ingressを追加します。TLSを宣言するのはHTTP Ingressのみです。

```yaml
service:
  gatewayGrpcPort: 4001

ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.example.com
      secretName: kura-tls

grpcIngress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "GRPC"
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /build\.bazel\.remote\.execution\.v2\.
          pathType: ImplementationSpecific
        - path: /google\.bytestream\.
          pathType: ImplementationSpecific
        - path: /build\.bazel\.remote\.asset\.v1\.
          pathType: ImplementationSpecific
        - path: /google\.devtools\.build\.v1\.
          pathType: ImplementationSpecific
```

### AWS Application Load Balancer {#load-balancers-aws-alb}

gRPCターゲットグループにはHTTPSリスナーが必要です。そのリスナーでは：

1. デフォルトルールをプロトコルバージョン `HTTP1` を `KURA_PORT`のターゲットグループに転送し、HTTP経由で `/ready`.
2. でヘルスチェックを行います。プロトコルバージョン `gRPC`の2番目のターゲットグループを作成し、プロトコル `HTTP` を `KURA_GATEWAY_GRPC_PORT` （または `KURA_PORT`）またはプロトコル `HTTPS` を `KURA_HTTPS_PORT`で使用します。そのヘルスチェックは上記のように設定します。
3. パスパターン `/build.bazel.remote.execution.v2.*`, `/google.bytestream.*`, `/build.bazel.remote.asset.v1.*`、および `/google.devtools.build.v1.*` を2番目のターゲットグループに転送するルールを追加します。
4. ロードバランサーのアイドルタイムアウトを少なくとも300秒に延長します。

### CDN {#load-balancers-cdns}

ノードの前に配置するCDNはgRPCをサポートし、ファイアウォールルールでgRPCパスをブロックしてはなりません。クライアントは大きなアーティファクトを最大2 MiBのチャンクに分割してアップロードし、ノードがそれらを組み立てるため、大きなボディや長時間のアップロードを必要とするリクエストはありません。モジュールキャッシュとXcodeコンパイルキャッシュはこれを行いますが、Bazelは `--experimental_remote_cache_chunking` でビルドされた場合のみこれを行います（Bazel 8.7、および9.1以降）。そのフラグがない場合、Bazelは各出力を1回のリクエストでアップロードするため、CDNは大きなリクエストボディと、最も遅いリンクで最大の出力に必要な時間だけかかるアップロードも許可する必要があります。CDNがこれらの要件を満たせない場合は、クライアントにそれをバイパスするホスト名（例：DNSのみのレコード）を提供します。

#### Cloudflare {#load-balancers-cloudflare}

モジュールキャッシュは、どのプランでもプロキシされたCloudflareホスト名経由で機能します。ゾーンでは：

1. 以下で **Network**, を有効にする **gRPC**.
2. 以下で **SSL/TLS**, の暗号化モードを **Full** または **Full (strict)**. Cloudflareはポート443でオリジンに接続するため、オリジンはそこでTLSを提供し、ALPN経由でHTTP/2を提供する必要があります。
3. WAFのカスタムルールまたはマネージドルールで、上記のgRPCパスをブロックしないようにしてください。

Cloudflareは、オリジンが約2分間応答を開始しない場合にリクエストを終了します。 `--experimental_remote_cache_chunking` は最後のバイトが到着して初めて応答されるため、Cloudflareではそれ以上の時間がかかるアップロードは失敗します。

## ノードをTuistに接続する {#connect-nodes-to-tuist}

クライアントルーティングを設定し、ノードをTuistに登録して、アドレス、準備状態、使用状況がダッシュボードに表示されるようにします。

次の **セルフホスト型Tuistサーバー**, では、エンドポイントを静的に宣言します `TUIST_CACHE_ENDPOINTS`、上記のデプロイメントセクションで示されている通りです。CLIは最初に設定されたURLを使用します。 `TUIST_CACHE_ENDPOINT` は、個別のクライアントに対してそのURLをオーバーライドします。

次の **Tuistホスト型サーバー**, で `TUIST_CACHE_ENDPOINT` を開発者シェルとCIで設定して、キャッシュリクエストをノードにルーティングします。各ノードは生成した認証情報で認証を行い、アドレスを登録して準備状況をダッシュボードに報告します。このセクションではノードの登録について説明します。

> [!IMPORTANT]
> **Enterpriseプラン**
>
> セルフホスト型キャッシュノードはEnterpriseプランで利用可能です。 **セルフホスト型サーバー** セクションは、そのプランのアカウントにのみ表示されます。

### ノード認証情報を生成する {#generate-a-node-credential}

Tuistダッシュボードでアカウントを開き、 **キャッシュ**, に移動し、 **セルフホスト型サーバー**. を選択し、 **認証情報を生成** して、クライアントIDとシークレットを発行します。

認証情報は、作成したアカウントのトラフィックのみを許可します。

シークレットは一度だけ表示され、ダイアログを閉じると復元できなくなるため、ノードが読み取るシークレットストアに直接コピーしてください。認証情報を取り消すと、それを使用しているすべてのノードの認証が即座に停止されるため、使用中のものを取り消す前に代替品を生成してください。

### 起動時にノードをエンロールする {#enroll-the-node-on-boot}

エンロールは、ノードを立ち上げるための推奨方法です。 `KURA_ENROLL_ON_BOOT` を設定し、ノードにクレデンシャルと独自のピアURLを付与します。

```bash
KURA_ENROLL_ON_BOOT=true
KURA_AUTH_TUIST_URL=https://tuist.dev
KURA_CONTROL_PLANE_URL=https://tuist.dev
KURA_CONTROL_PLANE_CLIENT_ID=<client ID>
KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>
KURA_NODE_URL=https://kura-1.internal:7443
```

これらをノードの他の必須設定（ポート、リージョン、データおよび一時ディレクトリ、`KURA_OTEL_*` 変数）に追加します。`http://` のピアURLは登録済みノードの起動を妨げるため、`KURA_PEERS` は未設定のままにします。`KURA_TENANT_ID` も未設定のままにするか、永続的なテナントに設定します。登録しても、手動で設定した値は置き換えられません。

ノードを登録するには、コンテナとして実行します。Helmチャートには登録用の設定がなく、デフォルトの `http://` ピアURLは登録済みノードの起動を妨げます。

ノードはローカルでキーペアを生成するため、秘密鍵が外部に出ることはなく、署名済みピア証明書、アカウントCA、テナント識別子、ピアリストを受け取ります。これは通常手動で設定するすべての内容です。登録済みノードには `KURA_TENANT_ID`、`KURA_PEERS`、ピアTLS設定は不要です。ただし `KURA_AUTH_TUIST_URL` は必要です。登録しても [認証](#authorize-requests).

を未設定のままにし `KURA_INTERNAL_TLS_*` : エンロールにより、証明書マテリアルが `tls` ディレクトリに `KURA_DATA_DIR`書き込まれます。これらのパスを手動で設定するのは、エンロールせずに証明書を独自に用意する場合のみです。詳細は [キャッシュメッシュの構築](#build-a-cache-mesh).

アカウントのメッシュに初めて参加するノードは、リングのサービスメンバーになる前に、アカウントの既存キャッシュをプルします。データボリュームはキャッシュ全体を見込んでサイジングし、初回の参加時はワイドエリアリンク経由で時間がかかることを想定してください。ノードは `joining` と報告し、同期が完了するまでその状態を維持し、その後 `serving`.

### エンドポイントの公開 {#advertise-the-endpoint}

エンロールによりメッシュに参加します。登録により、ノードのクライアント向けアドレスと準備状態がTuistに報告されます。登録変数を設定します。

```bash
KURA_REGISTRATION_URL=https://tuist.dev/_internal/kura/mesh/registrations
KURA_ADVERTISED_HTTP_URL=https://kura-1.example.com:4443
```

ノードは180秒のリースに対して60秒ごとにハートビートを送信します。リースが期限切れになると、Tuistはその登録を利用不可とみなします。Tuistからノードへ直接呼び出すことはないため、インターネットから到達可能である必要はなく、クライアントから到達可能であれば十分です。

### ノードがサービスを提供していることを確認する {#verify-the-node-is-serving}

ダッシュボードの **キャッシュ** に戻ると、ノードは **登録済みノード** の下に、エンドポイント、リージョン、ステータス、最終ハートビートとともに表示されます。全く表示されないノードは、登録エンドポイントに到達していないか、認可に失敗しています。表示された後に消えるノードは、ハートビートの送信を停止したか、準備完了の報告を停止しています。

### アカウントの永続的なテナント識別子を使用する {#match-the-tenant-identifier}

`KURA_TENANT_ID` はアカウントの永続的なキャッシュ識別子です。名前変更の履歴がないアカウントの場合、これは小文字のアカウントハンドルと一致します。名前変更後は、置き換えノードを含めすべてのノードで元の値を維持してください。この値を変更すると別のストレージ名前空間が選択され、アカウント名を変更しても保存済みのアーティファクトは移行されません。アカウントの現在のURLから推測するのではなく、すでにリクエストを認証しているノードのテナントを再利用するか、登録（enrollment）時に返される `tenant_id` を使用してください。セルフホストサーバーでは、アカウントの `kura_tenant_id` データベースフィールドを参照することもできます。オープンノードから `default` をコピーしないでください。

コントロールプレーンは、ハートビートのテナントをクレデンシャルから解決されたアカウントと比較し、不一致がある場合は `409 tenant_mismatch`で拒否します。そのため、誤った値を持つノードは認証に成功しても、登録されることはありません。

> [!IMPORTANT]
> Helmチャートのデフォルト値は `default` です。ノードを登録する前に、アカウントのテナント識別子に置き換えてください。登録（enrollment）を行うコンテナは、登録処理で値が設定されるため、未設定のままにすることができます。

登録（enrollment）を行わないノードには `KURA_TENANT_ID` が必要であり、未設定では起動しません。変数が設定されていても空の場合、登録は無効になります。ダッシュボードには何も表示されず、エラーも報告されません。ノードが正常にもかかわらず、 **登録済みノード**, に表示されない場合は、まずこの変数を確認してください。

### クライアントが到達可能な公開URLを選択する {#choose-an-advertised-url}

クライアントが到達可能なアドレスを `KURA_ADVERTISED_HTTP_URL` と、TuistサーバーまたはCLIで設定されるキャッシュURLに使用します。

それを使用するように設定されたすべてのクライアントがその名前を解決し到達できる場合、内部のみのホスト名が適しています。異なるネットワーク上のクライアントには、共有の到達可能なアドレスを使用するか、各環境に対して到達可能なキャッシュノードを設定します。

## キャッシュメッシュの構築 {#build-a-cache-mesh}

キャッシュメッシュを使用すると、キャッシュが必要なコンピューティングの近くにキャッシュキャパシティを配置できます。企業は、メインのCIランナーの近くに1つのノード、ヨーロッパの開発者の近くに別のノード、米国オフィスまたはリージョナルビルドクラスターの近くにさらに別のノードを配置することができます。各ロケーションは最も近いノードに対して読み書きを行い、その間Kuraがバックグラウンドでアーティファクトとメタデータをレプリケートするため、後で他のロケーションで実行されるビルドが同じ出力を再利用できます。

メッシュは、ノードがKuraの内部ピアポートで相互に通信できる場合にのみ機能します。このピアプレーンは、Tuistクライアントが使用するパブリックキャッシュエンドポイントとは分離されています。Kuraはこれを使用して、メンバーシップの確認、新しく参加したノードへのバックフィル、およびローカル書き込みの受け入れ後のアーティファクトのレプリケーションを行います。

ピアプレーンを次の方法で保護することを強くお勧めします: [mTLS](https://en.wikipedia.org/wiki/Mutual_authentication) ノードがリージョン、クラウド、VPC、オフィス、またはキャッシュデプロイメントに対して完全にプライベートではないネットワーク間で通信する場合。mTLSを有効にすると、Kuraは設定されたCAによって署名された証明書を提示するピアに対してのみ、内部レプリケーションエンドポイントを提供します。ピア証明書は、ノードが相互に呼び出すために使用するDNS名をカバーする必要があり、ピアURLは内部ポートで `https://` を使用する必要があります。

> [!NOTE]
> Tuistがホストするコントロールプレーンに対して登録を行うノードは、登録時にピア証明書とアカウントCAを受け取るため、以下の手動ステップは登録を行わないメッシュに適用されます。

たとえば、これはプライベートCAと、小規模なメッシュ内のすべてのノードにマウントできる1つのピア証明書を生成します。DNS名を、ノードが使用する内部名に置き換えてください: `KURA_NODE_URL` および `KURA_PEERS`.

```bash
mkdir -p kura-peer-tls
cd kura-peer-tls

openssl ecparam -genkey -name prime256v1 -noout -out ca.key
openssl req -x509 -new -key ca.key -sha256 -days 3650 \
  -subj "/CN=kura-peer-ca" \
  -out ca.pem

openssl ecparam -genkey -name prime256v1 -noout -out tls.key
openssl req -new -key tls.key \
  -subj "/CN=kura-peer" \
  -out peer.csr

cat > peer.ext <<'EOF'
subjectAltName = DNS:kura-0.kura-headless.kura.svc.cluster.local,DNS:kura-1.kura-headless.kura.svc.cluster.local,DNS:kura-2.kura-headless.kura.svc.cluster.local,DNS:kura-1.internal,DNS:kura-2.internal
extendedKeyUsage = serverAuth,clientAuth
keyUsage = digitalSignature,keyEncipherment
EOF

openssl x509 -req -in peer.csr \
  -CA ca.pem \
  -CAkey ca.key \
  -CAcreateserial \
  -out tls.crt \
  -days 730 \
  -sha256 \
  -extfile peer.ext
```

### ノード間のキャッチアップ {#catch-up-between-nodes}

メッシュに参加または再参加するノードは、 **バックフィルを行います。**: 各ピアのエントリを新しい順にたどり、不足しているものをプルします。ライブレプリケーションは、ピアがビュー内にある間に行われた書き込みをカバーします。バックフィルパスは、ピアの最新のエントリから、ノードのセグメントリングホライズンと最後に完了したパスのうち古い方まで遡ります。これにより、ノードは最近のデータを保持することが保証されますが、すべてのデータを保持するわけではありません。 `KURA_BACKFILL_MARGIN_PERCENT` によって、ホライズンがどのくらい過去まで遡るかが設定されます。

メッシュを実行する前に知っておくべき2つの結果があります:

- ノードは、 `/ready` のセグメントリングが `KURA_BACKFILL_READY_RING_PERCENT` 一杯になった **または** 最初のバックフィルサイクルが完了すると、その時点でReadyを報告し、その後のプロセスの存続期間中Ready状態を維持します。その後のピアのフラップによって、サービスを提供しているノードがローテーションから外れることはありません。
- また、ピアが十分に長い時間到達不能になった場合にもサイクルは完了します。したがって、唯一のピアがダウンしているノードは、ほとんどまたはまったくデータを保持しないままReadyになります。このノードは、エラーではなくキャッシュミスを返します。 `/status/rollout` を報告します `backfill_initial_cycle` (`pending`, `complete` または `degraded`)、ロールアウトをその違いに基づいて制御したい場合。

**バックフィル変更をまたいだメッシュのアップグレード。** バックフィルより前のKuraリリースは、現在削除されている別のピアプロトコルを通じてキャッチアップを行っていました。バックフィルを実行するリリースにすべてのノードをロールしてください。 **その前に** バックフィルのみをサポートするリリースを導入する前に。2つのプロトコル上のノードは相互にキャッチアップできません。ウォームノードはボリュームからのサービスの提供を続けますが、ギャップを埋めるのを停止します。また、そのウィンドウで空のボリュームで開始するノードはReadyになりません。チャートは `KURA_BACKFILL_ENABLED=true` を自動的に設定するため、チャートを優先したアップグレードでこれがカバーされます。単一の `helm upgrade` でチャートとイメージを同時に移動する場合は、カバーされません。

mTLSに加えてネットワークレベルの制限を使用します。Kubernetesでは、Kuraを `StatefulSet` として実行し、Podごとに1つの永続ボリュームとピア検出用のヘッドレスサービスを使用します。次に、同じキャッシュデプロイメントに属するPod間でのみ内部ピアポートを許可します。たとえば、 `NetworkPolicy`を使用します。Kubernetes以外の場合は、各ノードに安定したDNS名またはIPアドレスを付与し、他のノードの内部URLでメッシュをシードし、ファイアウォールルールまたはセキュリティグループを使用して、キャッシュノードのみがピアポートに到達できるようにします。パブリックキャッシュトラフィックは、内部ピアプレーンではなく、パブリックHTTPまたはgRPCエンドポイント経由で受信する必要があります。

## 設定 {#configuration}

Helmチャートは、 `values.yaml`から共通のランタイム設定をレンダリングします。KubernetesなしでKuraを実行する場合は、同じ変数をプロセスに直接設定します。チャートが直接マッピングしない変数は、 `extraEnv` または `extraEnvFrom`.

| 環境変数 | 説明 | 必須 | デフォルト | Helm値 |
| --- | --- | --- | --- | --- |
| `KURA_PORT` | パブリックキャッシュポート。1つのリスナーがHTTPキャッシュAPI、ヘルスエンドポイント、およびBazel/Buck2 REAPI gRPC（h2c）を提供します。 | はい | デフォルトなし | `service.httpPort` |
| `KURA_INTERNAL_PORT` | Kuraピアが使用する内部HTTPまたはmTLSポート。 | はい | デフォルトなし | `peerTls.internalPort` |
| `KURA_TENANT_ID` | ノードのデフォルトテナント識別子。 | はい | デフォルトなし | `config.tenantId` |
| `KURA_REGION` | メトリクスおよびレプリケーション状態で使用されるリージョンラベル。 | はい | デフォルトなし | `config.region` |
| `KURA_TMP_DIR` | ステージングされたリクエストボディとマルチパートアセンブリ用の一時ディレクトリ。 | はい | デフォルトなし | 固定 `/var/cache/kura/tmp` |
| `KURA_TMP_DIR_MAX_BYTES` | ステージング時に受け入れられる最大バイト数 `KURA_TMP_DIR` リクエストにバックプレッシャーが適用される前。 | いいえ | `8589934592` | `config.tmpDirMaxBytes` |
| `KURA_DATA_DIR` | メタデータ状態とセグメントファイル用の永続ディレクトリ。 | はい | デフォルトなし | 固定 `/var/cache/kura` |
| `KURA_NODE_URL` | 他のピアがこのノードにアクセスするために使用する正規の内部URL。 | はい | デフォルトなし | PodのDNS名および `peerTls.internalPort` |
| `KURA_PEERS` | ディスカバリーが収束する前に使用されるシードピアリスト。 | いいえ | `KURA_NODE_URL` | StatefulSetのレプリカから派生 |
| `KURA_DISCOVERY_DNS_NAME` | 自動ピアディスカバリーに使用されるDNS名。 | いいえ | 無効 | 有効化条件 `config.discovery.enabled` |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` | ピアmTLSの検証に使用されるCA証明書。 | いいえ | 無効、または派生条件 `KURA_DATA_DIR` ノードの登録時 | `peerTls.enabled` および `peerTls.caCertFileName` |
| `KURA_INTERNAL_TLS_CERT_PATH` | 内部ピアmTLSリスナーが使用する証明書 | いいえ | 無効、または派生条件 `KURA_DATA_DIR` ノードの登録時 | `peerTls.enabled` および `peerTls.certFileName` |
| `KURA_INTERNAL_TLS_KEY_PATH` | 内部ピアmTLSリスナーが使用する秘密鍵 | いいえ | 無効、または派生条件 `KURA_DATA_DIR` ノードの登録時 | `peerTls.enabled` および `peerTls.keyFileName` |
| `KURA_PUBLIC_TLS_CERT_PATH` | 共同ホストHTTPSリスナーでTLSを終端するために使用される証明書（`KURA_HTTPS_PORT`). | いいえ | 無効 | `extraEnv` |
| `KURA_PUBLIC_TLS_KEY_PATH` | ペアとなる秘密鍵 `KURA_PUBLIC_TLS_CERT_PATH`. | いいえ | 無効 | `extraEnv` |
| `KURA_HTTPS_PORT` | 同じ共同ホストHTTP + gRPCインターフェースを提供するTLSポート（ALPNネゴシエーション）。パブリックTLSパスが設定されている場合にのみバインドされます | いいえ | `4443` | `extraEnv` |
| `KURA_GATEWAY_GRPC_PORT` | アップストリーム接続を再利用するプロキシ向けに、gRPC APIのみを提供するプレーンテキストHTTP/2ポート。詳細は [ノードをロードバランサーの背後に配置する](#load-balancers). | いいえ | 無効 | `service.gatewayGrpcPort` |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | リクエストおよびバックグラウンドI/Oのファイルディスクリプタ割り当て | いいえ | 自動算出 | `config.fileDescriptors.poolSize` |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | FDバックプレッシャーによりチェックアウトが失敗する前に、リクエストが待機する時間 | いいえ | `5000` | `config.fileDescriptors.acquireTimeoutMs` |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | ピン留めされたセグメント読み取りハンドルの最大数 | いいえ | 自動算出 | `config.fileDescriptors.segmentHandleCacheSize` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | シャットダウン時の実行中HTTPおよびgRPC処理の猶予ウィンドウ | いいえ | `240000` | `config.shutdown.drainCompletionTimeoutMs` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | Kuraがオプションのメモリ使用量の削減を開始するソフトメモリウォーターマーク | いいえ | 自動算出 | `config.memory.softLimitBytes` |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | Kuraがレプリケーションを一時停止し、ホットキャッシュをトリミングするハードメモリウォーターマーク | いいえ | 自動算出 | `config.memory.hardLimitBytes` |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | インメモリマニフェストキャッシュの最大サイズ | いいえ | 自動算出 | `config.memory.manifestCacheMaxBytes` |
| `KURA_MAX_KEYVALUE_BYTES` | リクエストごとのキーバリューペイロードの最大サイズ | いいえ | `1048576` | `config.memory.maxKeyvalueBytes` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | メタデータストア用に予約されるファイル記述子の上限 | いいえ | 自動算出 | `config.metadataStore.maxOpenFiles` |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | メタデータストアのバックグラウンドフラッシュおよびコンパクションの並列度 | いいえ | 自動算出 | `config.metadataStore.maxBackgroundJobs` |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | メタデータストアのリードキャッシュの容量 | いいえ | 自動算出 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | メタデータの書き込みバッファリング用に予約される総メモリ上限 | いいえ | 自動算出 | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | フラッシュ前の各メタデータ書き込みバッファのサイズ | いいえ | 自動算出 | `extraEnv` |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | メモリに保持されるメタデータ書き込みバッファの最大数 | いいえ | 自動算出 | `extraEnv` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | 進行中のマルチパートアップロードが期限切れになるまで保持される時間 | いいえ | `86400000` | `extraEnv` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | Kuraが期限切れのマルチパートアップロードをスキャンする頻度 | いいえ | `600000` | `extraEnv` |
| `KURA_BACKFILL_MARGIN_PERCENT` | バックフィルパスが遡る範囲を制限する、最新から数えた世代順セグメントリングの割合 | いいえ | `40` | `config.backfill.marginPercent` |
| `KURA_BACKFILL_READY_RING_PERCENT` | 最初のバックフィルサイクルをまだ実行中のノードが準備完了を報告するセグメントリングの充填率 | いいえ | 半分 `KURA_BACKFILL_MARGIN_PERCENT` | `config.backfill.readyRingPercent` |
| `KURA_BACKFILL_BATCH_BYTES` | 1つのバックフィルボディバッチを構成する際のバイト閾値、およびエントリが個別にフェッチされるサイズ | いいえ | `33554432` | `config.backfill.batchBytes` |
| `KURA_TOKIO_WORKER_THREADS` | Tokioワーカースレッドの数 | いいえ | 自動算出 | `extraEnv` |
| `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | OTLPトレースエンドポイント。トレースを無効にする場合は空にします | いいえ | 無効 | `config.telemetry.otlpTracesEndpoint` |
| `KURA_OTEL_SERVICE_NAME` | OpenTelemetryサービス名 | はい | デフォルトなし | HelmのPod名 |
| `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | OpenTelemetryのデプロイ環境 | はい | デフォルトなし | `config.telemetry.deploymentEnvironment` |
| `KURA_SENTRY_DSN` | パニックおよびエラーレポート用のSentry DSN | いいえ | 無効 | `extraEnv` または `extraEnvFrom` |
| `KURA_NODE_COUNTRY` | ノードが実行されるデータセンターのISO 3166-1 alpha-2国コード。エクスポートされたトレースには次のようにスタンプされます `geo.country.iso_code`. | いいえ | 派生元 `KURA_REGION` プレフィックスが国コードの場合 | `extraEnv` |
| `KURA_NODE_SUBDIVISION` | そのデータセンターのISO 3166-2区分（例: `US-CA`）。次のようにスタンプされます `geo.region.iso_code`. | いいえ | 未設定 | `extraEnv` |
| `KURA_AUTH_ENABLED` | 呼び出し元に有効なTuistトークンの提示を要求します。 `KURA_AUTH_TUIST_URL` を設定するだけで認証が有効になります。これを `false` に設定しても無効化されないため、認証なしでノードを実行するにはURLの設定を解除してください。URLが未設定の状態で `false` を指定すると、起動時の警告を表示せずに意図的にノードをオープンな状態に保ち、アクセス可能なすべてのユーザーがキャッシュをクリーンアップできるようにします。 | いいえ | 無効 | `auth.enabled`、または `false` の場合は `extraEnv` |
| `KURA_AUTH_TUIST_URL` | ノードが認証を行うTuistサーバー。これを設定するだけで認証が有効になります。 | 認証が有効な場合に必須 | デフォルトなし | `auth.tuistUrl` |
| `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` | そのサーバーへの呼び出しの接続タイムアウト | いいえ | `500` | `extraEnv` |
| `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` | そのサーバーへの呼び出しのリクエストタイムアウト | いいえ | `1500` | `extraEnv` |
| `KURA_AUTH_JWT_SECRET` | ノード自身がトークンを読み取ってラウンドトリップを省略するための共有シークレット。署名と検証の両方を行うため、ノードとサーバーが同じ信頼境界にある場合にのみ使用してください。セルフホストノードでは通常、未設定のままにします。 | いいえ | 無効 | `extraEnv` または `extraEnvFrom` |
| `KURA_AUTH_JWT_PUBLIC_KEY` | サーバーがキャッシュトークンの署名に使用する鍵ペアの公開側（1つ以上の連結されたPEMブロック）。トークンを生成することはできませんが、読み取ることはできます。インターネットから到達可能なノードが保持すべきものです。次のものと相互排他です `KURA_AUTH_JWT_SECRET`. | いいえ | 無効 | `extraEnvFrom` |
| `KURA_AUTH_JWT_ALGORITHM` | そのキーのアルゴリズム: `HS256`, `HS384` または `HS512` シークレットで、 `ES256` パブリックキーで。 | いいえ | `HS256` シークレットで、 `ES256` パブリックキーで | `extraEnv` |
| `KURA_AUTH_JWT_ISSUER` | トークンに含める必要があるIssuer。 | いいえ | 未チェック | `extraEnv` |
| `KURA_AUTH_JWT_AUDIENCES` | トークンに含める必要がある、カンマ区切りのaudience。 | いいえ | 未チェック | `extraEnv` |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | 認証および認可キャッシュのそれぞれに保持される最大エントリ数。 | いいえ | `100000` | `extraEnv` |
| `KURA_ENROLL_ON_BOOT` | 起動時に毎回コントロールプレーンにノードを登録し、ピア証明書のプロビジョニングと `KURA_TENANT_ID` および `KURA_PEERS`. | いいえ | 無効 | チャートではサポートされていません |
| `KURA_CONTROL_PLANE_URL` | ノードが登録するTuistサーバー。 | 登録時に必須 | デフォルトなし | `extraEnv` |
| `KURA_CONTROL_PLANE_CLIENT_ID` | ダッシュボードで生成されたノードクレデンシャルのクライアントID。 | 認証、登録、またはノード登録時に必要 | デフォルトなし | `extraEnv` または `extraEnvFrom` |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | とペアになるクライアントシークレット `KURA_CONTROL_PLANE_CLIENT_ID`. | 認証、登録、またはノード登録時に必要 | デフォルトなし | `extraEnv` または `extraEnvFrom` |
| `KURA_REGISTRATION_URL` | ノードがクライアント向けエンドポイントを通知するために登録ハートビートを送信する絶対URL。 | 登録時に必須 | デフォルトなし | `extraEnv` |
| `KURA_ADVERTISED_HTTP_URL` | コントロールプレーンがクライアントに渡す、クライアント向けキャッシュURL。アカウント内のすべてのクライアントから到達可能である必要があります。 | 登録時に必須 | デフォルトなし | `extraEnv` |
| `KURA_REGISTRATION_INTERVAL_MS` | 登録ハートビートの間隔。リースは複数のハートビート欠落を許容する幅を持つため、1回のハートビート欠落ではエンドポイントは削除されません。 | いいえ | `60000` | `extraEnv` |

内部ピアmTLSを有効にする場合は、 `KURA_INTERNAL_TLS_CA_CERT_PATH`, `KURA_INTERNAL_TLS_CERT_PATH`、および `KURA_INTERNAL_TLS_KEY_PATH` を一緒に設定します。 `KURA_NODE_URL` および `KURA_PEERS` はその後、 `https://` を内部ピアポートで使用する必要があります。
