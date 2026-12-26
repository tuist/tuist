---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · リファレンス · Tuist",
  "description": "tuist.toml 設定ファイルフォーマットのリファレンス。"
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` はビルドシステムに依存しない設定ファイルであり、`Tuist.swift` の進化形です。`Tuist.swift` とは異なり、Swift を必要としないため、あらゆるプラットフォームやビルドシステムで利用できます。Linux ベースの CI ランナーなど Swift が利用できない環境や、完全な `Tuist.swift` マニフェストなしにサーバー関連の設定のみを行いたい場合に最適です。

Tuist は、現在の作業ディレクトリからディレクトリ階層を上位に向かってたどり、最初に一致した `tuist.toml` を探します。つまり、プロジェクトのルートに配置しておけば、どのサブディレクトリからでも Tuist コマンドを実行できます。

## サポートされているキー {#supported-keys}

| キー | 型 | 必須 | デフォルト | 説明 |
| --- | --- | --- | --- | --- |
| `project` | `String` | はい | — | プロジェクトの完全なハンドル（例: `"tuist/tuist"`). |
| `url` | `String` | いいえ | `https://tuist.dev` | Tuist サーバーの URL。 |

### ネットワーク {#network}

`[network]` テーブルは、Tuist がアウトバウンド HTTP 接続を行う方法を設定します。

| キー | 型 | 必須 | デフォルト | 説明 |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | いいえ | `true` | `true` の場合、Tuist は `HTTPS_PROXY` で定義されたプロキシを使用します/`HTTP_PROXY` が存在する場合はそちらを使用します。<.localized_link href="/guides/integrations/http-proxy">HTTP プロキシガイド</.localized_link>を参照してください。. |
| `ca_certificate` | `String` | いいえ | — | システムルートストアに加えて信頼する PEM または DER CA 証明書バンドルへのパス。たとえば、プライベート CA を使用するセルフホストサーバーの場合など。`TUIST_CA_CERTIFICATE` 環境変数が優先されます。<.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">カスタム CA 証明書の信頼</.localized_link>を参照してください。. |

### サンドボックス {#sandbox}

`[sandbox.macos]` テーブルは、エージェントがリポジトリ用に作成する<.localized_link href="/guides/features/sandboxes#ready-macs">準備済みの Mac</.localized_link>を準備します。Tuist は GitHub または GitLab のリポジトリのデフォルトブランチのルートにある `tuist.toml` からこれを読み取るため、マージされると有効になります。

| キー | 型 | 必須 | デフォルト | 説明 |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | いいえ | — | リポジトリのルートからの相対パスで指定される実行ファイル。ビルダー Mac が、リポジトリの Mac がブートするスナップショットを保存する前に、デフォルトブランチのクローン内で実行します。 |
| `boot` | `String` | いいえ | — | リポジトリのルートからの相対パスで指定される実行ファイル。コールドブート後の最初のコマンドの前に、リポジトリの各 Mac がそのユーザーとして実行します。 |
| `xcode` | `String` | いいえ | — | リポジトリの Mac とプリビルドが、バージョンを指定しない場合に使用する正確な<.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>のバージョン（`"27.2"` など）。指定がない場合、デフォルトの Xcode が使用されます。 |
| `os` | `String` | いいえ | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOSリリース</.localized_link>（`"macos-26"`など）は、リポジトリのMacとprebuildがバージョンを明示しない場合に使用されます。指定がない場合は、XcodeイメージがベースとしているmacOSで実行されます。 |

Tuistがサポートしていない`xcode`と`os`の組み合わせは、リポジトリのMacやprebuild作成時に<.localized_link href="/guides/features/sandboxes#repository-toolchain">拒否されます</.localized_link>。新しいprebuildの実行頻度はここでは設定しません。prebuildはすべて課金対象となるため、<.localized_link href="/guides/features/sandboxes#prebuild-schedule">プロジェクト設定でスケジュール</.localized_link>を指定します。.

## 例 {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## 設定の優先順位 {#configuration-precedence}

同じ設定が複数の場所で定義されている場合、Tuistは以下の優先順位（高い順）で解決します。

1. **CLIフラグ**
2. **環境変数**
3. **Tuist.swift**
4. **tuist.toml**
5. **デフォルト**

