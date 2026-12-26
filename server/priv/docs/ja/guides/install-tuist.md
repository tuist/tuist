---
{
  "title": "Tuistのインストール",
  "titleTemplate": ":title · ガイド · Tuist",
  "description": "miseまたはHomebrewを使用して、macOSまたはLinuxにTuistコマンドラインインターフェースをインストールし、チームや継続的インテグレーション用にバージョンを固定します。"
}
---
# Tuistのインストール {#install-tuist}

Tuistコマンドラインインターフェースは **macOS** および **Linux** 上で動作し、Xcode、生成されたプロジェクト、Gradle、Bazel、RustのプロジェクトをTuistのキャッシュ、インサイト、ランナーインフラストラクチャに接続します。Tuistを [ソース](https://github.com/tuist/tuist)からビルドすることもできますが、有効で検証可能なインストールを保証するために、以下のインストール方法のいずれかを使用することをお勧めします。Elixirプロジェクトは代わりに`tuist_ex` Hexパッケージを使用するため、CLIは必要ありません。

## Mise {#recommended-mise}

> [!NOTE]
> Miseがインストールされていない場合は、まず [はじめにガイド](https://mise.jdx.dev/getting-started.html) に従ってください。Miseは、 [Homebrew](https://brew.sh) の推奨される代替手段であり、異なる環境間でツールの決定論的なバージョンを保証する必要があるチームや組織に適しています。


Homebrewのようにツールをグローバルに1つのバージョンだけインストールしてアクティブ化するのではなく、 **Miseはバージョンを** グローバルまたはプロジェクトスコープで固定します。`mise use`を実行して、Tuistをインストールおよびアクティブ化します。

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

すでに`mise.toml`にTuistのバージョンが固定されているプロジェクトをクローンした場合は、`mise install`を実行してインストールします。

> [!TIP]
> `tuist@latest`は最新の **安定版** リリースに解決されます。Tuistはプレリリースのカナリアビルドおよびリリース候補ビルドも公開していますが、これらはオプトインのみであり、`latest`では解決されません。信頼できる安定版ラインを固定する方法と、プレリリースをオプトインする方法については、<.localized_link href="/cli/release/channels">リリースチャネル</.localized_link>を参照してください。

<details>
<summary>Linux support</summary>

Linuxでは、TuistはMise経由でのみ利用できます。Xcodeに依存するコマンド（`tuist generate`など）はLinuxでは利用できませんが、`tuist inspect bundle`のようなプラットフォーム非依存のコマンドは期待通りに動作します。

</details>


## Homebrew（macOSのみ） {#recommended-homebrew}

Tuistは [Homebrew](https://brew.sh) および [独自のFormula](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **バイナリの真正性を検証する**
>
> 以下のコマンドを実行すると、証明書のチームIDが`U6LC622NKF`であるかを確認することで、インストールしたバイナリが当社によってビルドされたものであることを検証できます。:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTPプロキシ {#http-proxy}

ネットワークがHTTPプロキシ経由で送信トラフィックをルーティングする場合は、<.localized_link href="/guides/integrations/http-proxy">HTTPプロキシガイド</.localized_link>を参照してください。.

## 次のステップ {#next-steps}

- <.localized_link href="/guides/get-started">はじめにガイド</.localized_link>に従って、プロジェクトをTuistに接続します。
- 詳しく見る [エンジニアリングチームとコーディングエージェント向けのTuistビルドインフラストラクチャ](https://tuist.dev) を、プロダクト全体のコンテキストで確認しましょう。
