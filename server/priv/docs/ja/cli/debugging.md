---
{
  "title": "デバッグ",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "ログとネットワーク記録を使ってTuistの問題をデバッグする方法を解説します。"
}
---
# デバッグ {#debugging}

Tuistは、コマンドが期待通りに動作しない場合の問題を診断するためのいくつかのツールを提供しています。

> [!WARNING]
> セッションデータには、ファイルパス、プロジェクト名、リクエスト/レスポンスボディなどの機密情報が含まれる場合があります。機密ヘッダー（Authorizationなど）は隠蔽されますが、他の人とセッションデータを共有する際は注意してください。


## セッションデータ {#session-data}

コマンドの実行結果が意図したものでない場合、セッションデータを検査して問題を診断できます。CLIはログを [OSLog](https://developer.apple.com/documentation/os/oslog) とファイルシステムに転送します。

実行のたびに、CLIは次のパスにセッションディレクトリを作成します: `$XDG_STATE_HOME/tuist/sessions/{uuid}/` ここで、 `$XDG_STATE_HOME` の値は `~/.local/state` となります（環境変数が設定されていない場合）。また、 `$TUIST_XDG_STATE_HOME` を使用してTuist固有のステートディレクトリを設定することもでき、こちらは `$XDG_STATE_HOME`.

各セッションディレクトリには以下のものが含まれます:
- **`logs.txt`** - CLIセッションのテキストログ
- **`network.har`** - [HTTP Archive (HAR)](https://w3c.github.io/web-performance/specs/HAR/Overview.html) セッション中に発生したすべてのネットワークリクエストとレスポンスを含むファイル

### HARファイルの可視化 {#visualizing-har-files}

HARファイルは、セッション中に行われたすべてのHTTPリクエストとレスポンスを記録するため、サーバー通信の問題をデバッグするのに役立ちます。HARファイルは、いくつかのツールで開くことができます:

- **[Proxyman](https://proxyman.io/)**: HTTPトラフィックを閲覧・分析するネイティブmacOSアプリです。ファイル > 読み込みからHARファイルをインポートします。
- **ブラウザの開発者ツール**: Chrome、Firefox、SafariはいずれもネットワークタブでのHARファイルのインポートをサポートしています。
- **[HAR Viewer](http://www.softwareishard.com/har/viewer/)**: WebベースのHARファイルビューア。

> [!TIP]
> Tuistのディレクトリ構成とカスタムディレクトリの設定方法の詳細については、 <.localized_link href="/cli/directories">ディレクトリのドキュメント</.localized_link>.


> [!TIP]
> **生のxcodebuild出力**
>
> 実行するコマンドは、 `xcodebuild` xcbeautifyを使用して出力をフォーマットします。 `--verbose` を渡すと、フォーマットされていない出力を確認できます。詳細は <.localized_link href="/guides/integrations/continuous-integration#xcodebuild-output-formatting">xcodebuildの出力フォーマット</.localized_link>.

デフォルトでは、実行が予期せず終了した際に、CLIはセッションパスを出力します。出力されない場合は、前述のパス（つまり、最新のセッションディレクトリ）でセッションデータを確認できます。

5日以上経過したセッションディレクトリは自動的にクリーンアップされます。Tuistはデフォルトで、現在実行中のTuistプロセスが所有するセッションを保持しつつ、非アクティブなセッションディレクトリを最大50個まで保持します。同じステートディレクトリで多数のTuistコマンドを実行するCI環境では、 `TUIST_SESSION_MAX_SESSIONS`を使用して上限を引き上げることができます。たとえば、 `TUIST_SESSION_MAX_SESSIONS=200`. 無効な値、0、および負の値は無視され、Tuistはデフォルトの50に戻ります。

### 継続的インテグレーション {#diagnose-issues-using-logs-ci}

環境が使い捨てとなるCIでは、CIパイプラインを構成してTuistのセッションデータをエクスポートすることをお勧めします。
成果物のエクスポートはCIサービスに共通する機能であり、設定は使用するサービスによって異なります。
GitHub Actionsでは、 `actions/upload-artifact` アクションを使用して、セッションデータをアーティファクトとしてアップロードできます。

```yaml
name: Node CI

on: [push]

env:
  TUIST_XDG_STATE_HOME: /tmp

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4
      # ... other steps
      - run: tuist generate
      # ... do something with the project
      - name: Export Tuist session data
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-sessions
          path: /tmp/tuist/sessions/
```

### Xcodeキャッシュのデバッグ {#cache-daemon-debugging}

Xcodeのキャッシュの問題をデバッグするには、 `TUIST_CAS_LOG` をファイルパスに設定します。これは `tuist setup cache` の実行時とビルド時の両方に適用されます。Tuistはキャッシュの統計とエラーをそのファイルに追記します。

```bash
export TUIST_CAS_LOG=$HOME/.local/state/tuist/cas.log
tuist setup cache
xcodebuild build -scheme YourScheme
```

CI環境では、Tuistはこのログを `~/.local/state/tuist/cas.log` に設定なしで書き出します。

Xcodeキャッシュはポスト量子鍵交換（X25519MLKEM768）を使用してTuistキャッシュに接続するため、最初のTLSメッセージは約1.5 KBになります。ネットワーク上のファイアウォールやプロキシがそのメッセージをドロップし、キャッシュに接続できない場合は、それをオフにして `tuist setup cache` を再度実行してください。

```bash
export TUIST_CAS_CLASSICAL_KEY_EXCHANGE=1
tuist setup cache
```

変数をunsetして、 `tuist setup cache` を再度実行すると、再び有効化されます。

## ネットワークタイムアウトとリトライの調整 {#tuning-network-timeouts}

Tuistのすべての [Hypertext Transfer Protocol (HTTP)](https://developer.mozilla.org/en-US/docs/Web/HTTP) トラフィック（サーバー呼び出し、レジストリ、プレビュー、キャッシュアーティファクトの転送を含む）は、共有の `URLSession` を経由します。これには適切なデフォルト値が設定されています。遅いまたは混雑したネットワークパス（たとえば、企業プロキシ経由でオブジェクトストレージにアクセスするセルフホスト環境）では、個別のリクエストがリソース不足に陥り、完了前にリソースタイムアウトに達する可能性があります。特にキャッシュのダウンロードでは、タイムアウトに達するとTuistはモジュールをソースからビルドするフォールバックに移行します。これは、キャッシュされたバイナリをもう少し長く待つよりもはるかにコストがかかります。環境変数を使用して基盤となる設定を調整でき、未設定または無効な値が設定されている場合はデフォルト値が適用されます。

```bash
# Maximum time (in seconds) a single resource transfer can take before it's cancelled
# (default: 90, or 600 for whole-file transfers such as test-product shard artifacts)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE=600

# Maximum time (in seconds) to wait for new data on an existing request (default: 120)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST=300

# Maximum number of simultaneous connections per host (default: 20)
export TUIST_HTTP_MAXIMUM_CONNECTIONS_PER_HOST=40

# Maximum retries after the initial attempt (default: 3, maximum: 10)
export TUIST_HTTP_MAXIMUM_RETRY_COUNT=1

# Initial exponential backoff delay in milliseconds (default: 100, maximum: 30000)
export TUIST_HTTP_RETRY_BASE_DELAY_IN_MILLISECONDS=250
```

リソースタイムアウトは転送全体に対する実時間での上限であり、停滞を検知するガードではないため、転送する最大のアーティファクトに対して十分に大きな値である必要があります。したがって、シャードがダウンロードするテストプロダクトなどのファイル全体を転送する場合のデフォルトは90秒ではなく10分であり、停滞した転送はそれでも `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST` 後に新しいデータがないと失敗します。これらの転送は `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` のみを読み取りますが、これは上限を引き上げるためだけであり、10分未満に下げることはありません。 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` を引き上げると、タイムアウトする代わりに、回復可能だが遅いダウンロードを完了させることができます。キャッシュのダウンロードの場合、これはソースからのビルドへのフォールバックではなくキャッシュヒットを得ることを意味するため、意図的に引き上げてください。遅いキャッシュダウンロードを維持するのと同じ値が、ソースからのビルドへのフォールバックを遅らせることにもなります。 `TUIST_HTTP_MAXIMUM_RETRY_COUNT` を下げると、複数の試行にわたって最悪ケースの待機時間が乗算されるのを、より長いタイムアウトで防ぐことができます。リトライの遅延は失敗するたびに倍増し、ランダムジッターの基本遅延を最大1つ含み、30秒を超えることはありません。

## カスタムCA証明書の信頼 {#trusting-a-custom-ca-certificate}

デフォルトでは、Tuistはオペレーティングシステムのルートストアに対してTLS証明書を検証します。プライベート証明書認証局を使用するセルフホストのTuistまたはKuraサーバーを実行する場合、TuistはそのCAも信頼する必要があります。システムキーチェーンにルートをインストールし（SSLに対して信頼済みとしてマークする）のが標準的なアプローチですが、GUIセッションや信頼ビットを設定するためのモバイルデバイス管理（MDM）が存在しないヘッドレスCIホストでは、これが実用的でないことがよくあります。

そのような場合、TuistにCA証明書バンドルを直接指定できます。バンドルはPEM（1つ以上の連結された `-----BEGIN CERTIFICATE-----` ブロック）または単一のDERファイルにすることができます。システムのルートストアも並行して信頼されるため、公開証明書は通常通り検証され続け、証明書の評価がバイパスされることはありません。

```bash
# Path to a PEM/DER CA bundle to trust on top of the system root store (default: unset)
export TUIST_CA_CERTIFICATE=/etc/ssl/certs/self-hosted-ca.pem
```

で宣言することもできます。 <.localized_link href="/references/tuist-toml">設定ファイル</.localized_link>:

```toml
[network]
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"
```

対象の `TUIST_CA_CERTIFICATE` 環境変数は設定ファイルより優先されるため、コミットされたマニフェストを変更せずにCIのシークレットとして提供するのに便利です。
