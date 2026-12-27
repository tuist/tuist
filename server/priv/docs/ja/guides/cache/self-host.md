---
{
  "title": "セルフホスト",
  "titleTemplate": ":title | キャッシュ | ガイド | Tuist",
  "description": "Tuistキャッシュノードをセルフホストし、Tuistホストのメッシュと複製する方法について学びます。"
}
---

# キャッシュのセルフホスト {#self-host-cache}

Tuistのキャッシュは **ノードのメッシュ** として機能し、互いにアーティファクトを複製します。キャッシュノードを独自のインフラストラクチャ上で実行することで、キャッシュを開発者やCIの近くに配置し、キャッシュが本来提供するはずの速度を低下させていたネットワーク距離を短縮できます。

セルフホストノードは、単一のコンテナ（`ghcr.io/tuist/kura`）であり、ローカルディスクにアーティファクトを保存し、ピアメッシュに参加すると内部ピアポート経由でメッシュの他のノードと通信します。Tuistは **コントロールプレーン**: として機能し、トラフィックを認証し、管理キャッシュ容量をプロビジョニングし、使用量を計測します。Tuistがノードに直接介入することはありません。

> [!NOTE]
> キャッシュノードのセルフホストには **Enterpriseプランが必要です。**.
>
> ノードは、ホストされたTuistサーバー（`https://tuist.dev`）またはセルフホストされたTuistサーバーのいずれかに接続します。Tuistサーバー自体のセルフホストには、別のサーバーライセンスが必要です。詳細は <.localized_link href="/guides/server/self-host/server">サーバーのセルフホストガイドを参照してください。</.localized_link>.

## 2つのトポロジー {#topologies}

セルフホストノードの実行方法には2通りあり、どちらになるかは完全に、アカウントで **Tuist管理** のキャッシュリージョンも実行しているかどうかによって決まります。

### ブリッジ: Tuistホストのメッシュ + 独自のノード {#topology-bridged}

アカウントは少なくとも1つのTuist管理キャッシュリージョンを実行しており、セルフホストノードは **そのメッシュに参加します。**. ノードへの書き込みは管理メッシュに継続的に伝播し、ノードは参加時に管理メッシュの既存キャッシュからウォームアップされます。これにより、ランナー（主に書き込みを行う）の近くに低レイテンシのキャッシュが配置され、その書き込みが共有キャッシュに供給されます。なお、管理メッシュの他の場所で **ノードが参加した** 後に書き込まれた新しいアーティファクトは、まだそのノードに継続的に伝播されません。これは今後予定されている機能強化です。

共有され、常に稼働している管理キャッシュを諦めずに、オンプレミスキャッシュの速度を求めたい場合に最適な選択肢です。

### スタンドアロン: 独自のノードのみ {#topology-standalone}

アカウントは **管理キャッシュリージョンを実行して** いません。ノードは独自のインフラストラクチャ上に独立したメッシュを形成します。Tuistはノードの存在を認識しているため（使用量は計測されます）、 **Tuist管理のメッシュとデータが交換されることは**, ありません。そのようなメッシュが存在しないためです。ピアのメンバーシップと複製は、すべて独自のノード内で行われます。

```mermaid
graph LR
  subgraph Bridged
    direction LR
    M[Tuist-managed mesh] <-->|replicate| N1[Your node]
  end
  subgraph Standalone
    direction LR
    N2[Your node] <-->|replicate| N3[Your node]
  end
```

設定の主な違いは、 **ブリッジ** トポロジーが **エンロールメント**, を使用する点です。これは、ノードが起動時にキーペアを生成し、Tuistがメッシュ証明書を発行するのに対し、 **スタンドアロン** トポロジーにはTuist発行のメッシュ証明書がない点です。単一のスタンドアロンノードはピアTLSを無効にして実行できます。マルチノードのスタンドアロンメッシュは、ユーザーが提供するピアTLSマテリアルを使用します。

## CLIエンドポイントの設定 {#cli-endpoint}

Tuistのマネージドキャッシュは `https://<account>.cache.tuist.dev`。セルフホストTuistサーバーでは、CLIはサーバーの `TUIST_CACHE_ENDPOINTS` 設定からキャッシュURLを取得します。メインのキャッシュサーバーまたはロードバランサーのURLに設定します。複数のURLが含まれている場合は、最初のものが使用されます。

プライベートまたはカスタムキャッシュノードを **ホスト型Tuistサーバー**, に接続する場合は、開発者シェルとCIで明示的なエンドポイントを構成します。

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

このオーバーライドはどちらのサーバータイプでも優先され、セルフホストTuistサーバーではオプションです。Xcodeキャッシュデーモンの場合は、設定後に `tuist setup cache` を再実行して、LaunchAgentが更新された環境を受け取るようにします。複数のノードの場合は、ロードバランサーまたはDNSルーティング名を使用します。

## 前提条件 {#prerequisites}


- DockerおよびDocker Compose（または任意のコンテナランタイム）
- 実行中のTuistサーバー（ホスト型またはセルフホスト）
- キャッシュ用のディスク。ブリッジノードはアカウントの **全体** のメッシュを初回参加時にプルするため、データボリュームのサイズを適切に設定してください。

## コントロールプレーンクライアントの提供 {#control-plane-client}

ノードはコントロールプレーンクライアントの認証情報を使用して、キャッシュリクエストの認証（トークンイントロスペクション）、ダッシュボードへのレポート、および使用量の配信を行います。これは **ではなく** セルフホストTuistサーバーでクライアントがノードにルーティングされる方法です（ [クライアントがノードに到達する方法](#routing)).

を参照）。完全にセルフホストされたデプロイメントの場合は、 **UUIDクライアントID** とランダムなシークレットを生成し、Tuistサーバーと各Kuraノードの両方で同じペアを構成します。

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

それらの値を `KURA_CONTROL_PLANE_CLIENT_ID` および `KURA_CONTROL_PLANE_CLIENT_SECRET` としてTuistサーバー環境に設定し、以下のKura構成で同じ値を使用します。登録ハートビートには `KURA_TENANT_ID`（アカウントの永続的なキャッシュID）が含まれるため、サーバーはアカウント名が変更された後もノードを正しいアカウントに紐付けることができます。

> [!WARNING]
> クライアントIDは、 `kura_` プレフィックスのないUUIDである必要があります。UUID以外のIDは、トークンイントロスペクションをHTTP `400`で失敗させます。両サービスの認証情報が一致している場合でも同様です。

ホスト型 `tuist.dev` サーバーに接続している場合、またはUIからローテーションできるアカウントごとの認証情報が必要な場合は、アカウントの **キャッシュ** ページを開き、 **認証情報を生成**, を選択して、 `client_id` と一度限りの `secret`をコピーします。ホスト型サーバーでは、セルフホストノードの認証情報を生成するにはEnterpriseプランが必要です。

## 永続テナントを選択 {#permanent-tenant}

`KURA_TENANT_ID` は永続的なストレージおよびピアIDであり、最初はアカウントの元のハンドルから派生します。名前が変更されたことのないアカウントの場合、現在のハンドルと一致します。 **アカウント名の変更後も元の値を保持する**, 。置換ノードや別のノードを同じメッシュに追加する場合も含まれます。たとえば、 `original` を `renamed` としても、 `KURA_TENANT_ID=original` 各ノードにそのまま残ります。これを変更すると異なるオブジェクトキーの名前空間が選択されます。アカウント名を変更しても、保存されたアーティファクトやピア ID は移行されません。

認可が有効なノードは新しい名前も認識する必要があり、さもなければ両方の名前に対するリクエストを拒否します。アカウント名を変更する前に、<.localized_link href="/guides/features/cache/self-hosting#authorize-requests">リクエストの認可</.localized_link>を確認してください。

以下の例の `<permanent-kura-tenant>` は、新しい名前ではなく永続的なテナントに置き換えてください。既存の正しく設定されたノードのテナントを再利用するか、エンロールメント時に返される `tenant_id` を使用してください。セルフホストTuistサーバーの管理者は、アカウントの `kura_tenant_id` データベースフィールドを確認できます。名前が変更されたアカウントのURLから値を推測しないでください。

有効なデプロイメントレベルのコントロールプレーン認証情報を使用すると、登録とピア検出は **409 Conflict** を `error: "tenant_mismatch"` および `expected_tenant_id` を返します。これは、ノードがその永続的なテナントと異なる現在または保持されているハンドルを提供する場合です。ノードの登録や、別のストレージ ID への暗黙的な置換は行われません。無効な認証情報や不明なテナントの場合も引き続き **401 Unauthorized** を、テナントを明かさずに返します。ノードがすでに異なるテナントでデータを書き込んでいる場合は、変更前にその構成とストレージの履歴を確認してください。エラーレスポンスはストレージの移行を実行しません。

## クライアントがノードに到達する方法 {#routing}

キャッシュ URL を [上記のように設定し、](#cli-endpoint) 開発者マシンと CI がノードにアクセスできるようにします。ダッシュボードで各ノードのアドレスと準備状況を報告するには、 `KURA_REGISTRATION_URL` および `KURA_ADVERTISED_HTTP_URL` をノードで設定します。

## ブリッジセットアップ {#bridged-setup}

ノードは起動時に登録されます。ローカルでキーペアを生成し（秘密鍵がインフラ外に出ることはありません）、証明書署名要求を送信して、署名済み証明書、アカウント CA、および管理対象メッシュのゲートウェイアドレスを受信します。 **TLS マテリアルは一切提供しません**. 。登録処理でマウントされたボリュームに書き込まれます。

```yaml
# docker-compose.yml
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"   # HTTP cache: your developers and CI point here
      - "7443:7443"   # mesh peer port
    environment:
      # Enroll and join the managed mesh
      KURA_ENROLL_ON_BOOT: "1"
      KURA_CONTROL_PLANE_URL: "https://tuist.dev"
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_TENANT_ID: "<permanent-kura-tenant>"

      # Report the node’s address and readiness to the dashboard
      KURA_REGISTRATION_URL: "https://tuist.dev/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"   # where your CLI/CI reach the cache
      KURA_NODE_URL: "https://kura.acme.internal:7443"         # this node's peer identity on your network
      KURA_REGION: "office"

      # Ports and storage. KURA_PORT serves both the HTTP cache API and REAPI
      # gRPC (h2c) on one listener. Enrollment writes the TLS files into
      # KURA_INTERNAL_TLS_* on first boot.
      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
      KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
      KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"

      # Authenticate the HTTP cache API. The Tuist hook ships in the image at
      # this path; it introspects each token against the control plane using the
      # control-plane client above, so only valid Tuist tokens for this account
      # can read or write. No JWT verifier secret is involved.
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.dev"
    volumes:
      - kura-tls:/tls            # empty; enrollment populates it
      - kura-data:/var/cache/kura
volumes:
  kura-tls: {}
  kura-data: {}
```

提供するもの: コントロールプレーンクライアント、2 つのアドレス（`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`）をネットワーク上に配置し、2 つの空の書き込み可能ボリュームを用意します。その他のすべて（キーペア、証明書、アカウント CA、管理対象メッシュのアドレス）は起動時に自動的にプロビジョニングされます。

## スタンドアロンセットアップ {#standalone-setup}

管理対象リージョンがない場合、Tuist が発行するメッシュ CA は存在しないため、登録は適用されません（登録エンドポイントは `503 ca_unavailable`を返します）。ノードは、トークン認証、ダッシュボード登録のハートビート、および使用状況のレポートに Tuist サーバーを使用します。

```yaml
# docker-compose.yml for a single node connected to a self-hosted Tuist server
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"
      - "7443:7443"
    environment:
      KURA_TENANT_ID: "<permanent-kura-tenant>"
      KURA_NODE_URL: "http://kura-1.acme.internal:7443"
      KURA_PEERS: ""   # single node: disable static peer discovery
      KURA_REGION: "office"

      # Authenticate cache requests against the self-hosted Tuist server.
      # Use the same values configured on the Tuist server, or a per-account
      # credential from the Cache page.
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.acme.internal"

      # Register the client-facing cache URL with the Tuist server.
      KURA_REGISTRATION_URL: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"

      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"
    volumes:
      - kura-data:/var/cache/kura
volumes:
  kura-data: {}
```

単一ノードの場合、ピア TLS は未設定のままにし、 `KURA_PEERS` を空の文字列に設定します。 `KURA_PEERS` が未設定の場合、Kura は `KURA_NODE_URL` から静的ピア検出をシードし、その URL の `/_internal/status` エンドポイントを定期的にチェックします。ピア TLS が無効な場合、 `KURA_NODE_URL` は `http://` スキームを使用する必要があります。これは、ノードがプライベートネットワーク名を介して到達可能な場合でも同様です。

`KURA_CONTROL_PLANE_URL` は、この例では必要ありません。認可と使用状況レポーターの両方が `KURA_AUTH_TUIST_URL` を Tuist のベース URL として使用するためです。 `KURA_ADVERTISED_HTTP_URL` ダッシュボードでノードのクライアント向けアドレスを識別します。設定 `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` をTuistサーバー上で設定し、CLIがキャッシュリクエストにそのアドレスを使用するようにします。

### Helmを使用したKubernetes {#standalone-helm}

セルフホストのTuistサーバーがKubernetes上で動作している場合、スタンドアロンのKuraチャートを使用してKuraをインストールし、同じコントロールプレーン設定を渡します。 `extraEnv`。Tuistサーバーチャートは、このKuraチャートをサブチャートとしてインストールしません。

まず、デプロイメントレベルのKura認証情報を使用してTuistサーバーチャートを設定します。

```yaml
# tuist-values.yaml
server:
  extraEnv:
    - name: KURA_CONTROL_PLANE_CLIENT_ID
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-id
    - name: KURA_CONTROL_PLANE_CLIENT_SECRET
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-secret
```

次に、同じSecretを使用して同じ名前空間にKuraをインストールします。

```yaml
# kura-values.yaml
replicaCount: 1

config:
  tenantId: "<permanent-kura-tenant>"
  region: "office"

ingress:
  enabled: true
  className: nginx
  hosts:
    - host: kura.acme.internal
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.acme.internal
      secretName: kura-tls

extraEnv:
  - name: KURA_CONTROL_PLANE_CLIENT_ID
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-id
  - name: KURA_CONTROL_PLANE_CLIENT_SECRET
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-secret
  - name: KURA_AUTH_ENABLED
    value: "1"
  - name: KURA_AUTH_TUIST_URL
    value: "https://tuist.acme.internal"
  - name: KURA_REGISTRATION_URL
    value: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
  - name: KURA_ADVERTISED_HTTP_URL
    value: "https://kura.acme.internal"
```

```bash
kubectl create namespace tuist
kubectl -n tuist create secret generic kura-control-plane \
  --from-literal=client-id="<client_id>" \
  --from-literal=client-secret="<secret>"

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace tuist \
  -f kura-values.yaml
```

KuraがTuistサーバーとは異なる名前空間で動作する場合は、 `kura-control-plane` Secretを両方の名前空間に作成または同期します。

未設定のまま `extension.enabled` イメージに同梱されているTuistフックを使用する場合は未設定のままにします。そのチャートの値は、ConfigMapからカスタムフックをマウントするためのものです。チャートは `KURA_NODE_URL`, `KURA_PEERS`、ヘッドレスサービス、永続化、およびプローブをレンダリングします。 `replicaCount: 1`の場合、生成されるピアURLはポッド自体の安定したDNS名であるため、クラスター内で到達可能なままとなり、上記のシングルノード警告は発生しません。複数のレプリカの場合、チャートはStatefulSetのDNSからピアリストを生成します。 `peerTls` を有効にし、内部ピアプレーンでmTLSを使用する場合はTLS Secretを指定します。

複数のスタンドアロンノードを実行するには、 **独自のピアTLS** をマウントします。場所は `/tls` （CAと、ノードごとのリーフ証明書およびキー。ノード同士が信頼できるようにCAを共有します）に設定し、 `KURA_NODE_URL` を `https://...:<KURA_INTERNAL_PORT>`に変更し、 `KURA_PEERS`:

```yaml
environment:
  KURA_NODE_URL: "https://kura-1.acme.internal:7443"
  KURA_PEERS: "https://kura-2.acme.internal:7443,https://kura-3.acme.internal:7443"
  KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
  KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
  KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
volumes:
  - ./tls:/tls:ro
```

## 各トポロジに必要なもの {#requirements-summary}

| 提供項目 | ブリッジ | スタンドアロン |
|---|---|---|
| コントロールプレーンクライアント（`client_id` / `secret`) | はい | はい |
| `KURA_NODE_URL` | はい | はい |
| `KURA_ADVERTISED_HTTP_URL` | はい | ダッシュボード登録用。ルーティングは別です（下記参照） |
| CLIへのルーティング | 自動（登録） | 準備完了登録ハートビートから自動 |
| データ + 一時ボリューム | はい | はい |
| `KURA_ENROLL_ON_BOOT` | はい | いいえ（ `ca_unavailable`) |
| ピアTLS（`/tls` CA + リーフ) | いいえ、エンロールメントが書き込みます | マルチノードメッシュの場合のみ |
| `KURA_PEERS` (ピアリスト) | いいえ、エンロールメントがゲートウェイをシードします | 1ノードの場合は空、複数ノードの場合はピア URL |

## 必須の設定 {#required-config}

これらの変数は、トポロジーに関係なくすべてのノードを設定します（ピア TLS は以下で注記する例外です）。

| 変数 | 説明 |
|---|---|
| `KURA_TENANT_ID` | アカウントの永続的な Kura テナント。アカウント名を変更した後も元の値を保持してください。詳細は [永続テナントを選択](#permanent-tenant). |
| `KURA_NODE_URL` | ネットワーク上のこのノードのピア URL。 |
| `KURA_PEERS` | 静的ピア検出リスト。単一のスタンドアロンノードの場合は空の文字列を設定し、マルチノードメッシュの場合は到達可能なピア URL を設定します。 |
| `KURA_REGION` | 自由形式のリージョンラベル（例： `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | キャッシュポート（HTTP キャッシュ API と REAPI gRPC が 1 つのリスナーで共同ホスト）およびメッシュピアポート（`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | ディスク上のアーティファクトストレージおよびスクラッチディレクトリ。 |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | ピア TLS ファイル。エンロールメントによって書き込まれる（ブリッジ）か、ユーザーが提供する（マルチノードスタンドアロン）。単一ノードには不要です。これらを省略して `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | テレメトリのサービス名および環境ラベル。 |

ブリッジノードはさらに以下を設定します `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`、およびコントロールプレーンのクライアント認証情報。 `KURA_REGISTRATION_URL` および `KURA_ADVERTISED_HTTP_URL` を登録し、 **キャッシュ** ページに表示されるようにし、Kura が有効な CLI クライアントがそこにルーティングされるようにします（ [クライアントがノードに到達する方法](#routing)).

## ストレージとエビクション {#storage}

ノードは以下にアーティファクトを保存します `KURA_DATA_DIR` CAS ストレージ予算の範囲内で保存され、これはオプションの変数で設定できます。

| 変数 | 説明 |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | ノードの CAS ストレージ予算（バイト単位）。正の整数である必要があります。未設定の場合、予算は `KURA_DATA_DIR`. |

設定の有無にかかわらず、予算は `KURA_DATA_DIR`の 80% に上限が設定されるため、ローテーション（最も古いセグメントをエビクトする前に新しいセグメントを書き込む）でディスクがいっぱいになることはありません。予算は 512 MiB セグメント全体の倍数に丸められ、最小は 2.5 GiB です。ノードは起動時に解決された予算をログに記録します（`resolved CAS segment ring limits`).

エビクションは自動です。アーティファクトはセグメントのリングに保存され、予算に達すると最も古いセグメントがエビクトされます。古いセグメントから読み取られたアーティファクトは現在のセグメントに昇格されるため、頻繁に使用されるアーティファクトは保持され、エビクションは LRU（Least Recently Used）に近い動作をします。

以下を `KURA_DATA_DIR` 専用ボリュームに配置します。デフォルトの予算と上限はどちらも、ファイルシステムの空き容量ではなく総サイズに対する割合であるため、同じファイルシステム上の他のデータによって、予算が想定するよりも少ない領域しか確保できない場合があります。

## キャッシュリクエストの認証 {#cache-auth}

デフォルトでは、ノードはネットワーク上で到達可能なすべてのクライアントに対してHTTPキャッシュAPIを提供します。呼び出し元に有効なTuistトークンの提示を求め、組織内の認証済みメンバーのみが読み書きできるようにするには、ノードをTuistサーバーに接続します。上記のスタンドアロンセットアップではこの設定が行われます。後述する変数がどちらも設定されていないノードは、要求元を識別できないため `tuist clean --remote` を拒否し、今後のバージョンでは起動しなくなります。ネットワーク側で既にノードへのアクセスを制御しており、認証なしで利用したい場合は、`KURA_AUTH_ENABLED=false` を設定し、`KURA_AUTH_TUIST_URL` は未設定のままにしてください。これにより、ノードにアクセスできるすべてのユーザーがキャッシュをクリーンアップできるようになります。

| 変数 | 値 |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | TuistサーバーのURL |

認証は、すでに設定したコントロールプレーンクライアントを再利用して（`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`）トークンをイントロスペクションするため、追加の認証情報は不要です。セルフホスト型ノードは **イントロスペクションのみ**: を実行し、任意のテナントのトークンを発行できて共有されることのない対称Guardian JWT検証シークレットを保持することはありません。そのため、すべてのリクエストはあなたのサーバーに対して認証されます。これにアクセスできないノードは、サービスを提供するのではなく拒否し、これを変更する設定は存在しません。Tuistが管理するノードも同じ認証を実行しますが、唯一の違いは検証キーも保持しているため、ほとんどのリクエストをトークン単独で解決できる点です。

## ネットワーク {#networking}

ノードは **アウトバウンド** 接続を、有効化するインテグレーションに応じて行います。

- トークンイントロスペクション用のTuistサーバー（`KURA_AUTH_TUIST_URL`）、登録ハートビート（`KURA_REGISTRATION_URL`）、使用量（`KURA_CONTROL_PLANE_URL` または `KURA_AUTH_TUIST_URL`）、ブリッジトポロジへの登録、および
- ブリッジトポロジでは、レプリケーション用のマネージドメッシュのピアゲートウェイ。

開発者やCIはノードの `KURA_ADVERTISED_HTTP_URL` （マルチノードメッシュの場合、ノードはピアポートで相互に通信します）にアクセスできます。これらのアドレスは **ネットワーク内で到達できればよく、**. パブリックインターネットに公開する必要はありません。

## 動作 {#behavior}

- **ブリッジ。** 起動時にノードは登録を行い、マネージドメッシュのキャッシュ全体をプルして、リングのサービス提供メンバーに移行します。初期プルは一度だけ行われ、WAN経由の場合はキャッシュのサイズに応じて時間がかかることがあります。それ以降、ノードへの書き込みはマネージドメッシュに継続的に伝播します。ノードの参加後にマネージドメッシュの他の場所で書き込まれた新しいアーティファクトは、まだノードに継続的に伝播されないため（計画中の機能強化）、参加時のプルはライブミラーではなくスナップショットとして扱ってください。
- **スタンドアロン。** ノードはあなたのインフラ上で独立したメッシュとして動作します。レプリケーションがある場合でも、それは独自のノード間でのみ発生します。設定時、Tuistの役割はコントロールプレーンに限定されます。つまり、ダッシュボードでの可視化、キャッシュエンドポイントの広告、使用量の計測、およびトークンのイントロスペクションです。Tuistがノードのプロビジョニング、アップグレード、ピアリング、または内部へのアクセスを行うことは決してありません。

## 確認 {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

ブリッジノードは `state: joining` メッシュのプル中は `state: serving` と報告し、キャッチアップが完了します。また、あなたのノードは **登録済みノード** の下に、アカウントの **キャッシュ** ページに、登録ハートビートが開始されると表示されます。

リモートキャッシュを確認するには、 `tuist cache` をキャッシュされていないキャッシュ可能なターゲットに対して実行し、Kuraログでアップロードが成功したことを確認します。終了ステータスが0であるだけでは、アーティファクトが保存されたことの確認にはなりません。

## アップグレード {#upgrading}

```bash
docker compose pull
docker compose up -d
```

ノードは1つのバージョンのずれをまたいで並行実行されるように設計されているため、複数ノードでのローリングアップグレードは安全です。
