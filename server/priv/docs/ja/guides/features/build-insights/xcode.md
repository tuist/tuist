---
{
  "title": "Xcodeビルドインサイト",
  "titleTemplate": ":title · ビルドインサイト · 機能 · ガイド · Tuist",
  "description": "TuistダッシュボードでXcodeビルドの分析データを追跡し、ローカルおよびCIビルドのパフォーマンスを監視します。"
}
---
# Xcodeビルドインサイト {#xcode-build-insights}

大規模なプロジェクトでは、同じコードを繰り返しビルドする必要はありません。Tuist Build Insightsでビルド分析を追跡することで、ローカルやCIのビルド時間がボトルネックになる前に傾向を把握できます。

ビルドインサイトは、 `tuist inspect build` コマンドによって生成され、通常はスキーマのポストアクションに追加されます。

ローカルのビルド時間の追跡を開始するには、 `tuist inspect build` コマンドをスキーマのポストアクションに追加します。

![ビルドを検査するためのポストアクション](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> ビルド設定をキャプチャするには、"Provide build settings from" フィールドを実行ファイルまたはメインのビルドターゲットに設定します。

> [!NOTE]
> ポストスキーマアクションは、ビルドが失敗した場合には実行されません。
>
> その場合、 `runPostActionsOnFailure` を `YES` に設定することで、スキーマの `<BuildAction>` ファイルの `.xcscheme` 要素で実行できます。
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

用 [Mise](https://mise.jdx.dev/)の場合、 `tuist` をポストアクション環境で有効化します。

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Miseのパス解決**
>
> 環境の `PATH` はスキーマのポストアクションに継承されないため、Miseの絶対パスを使用します。これはMiseのインストール方法によって異なります。ビルド設定はターゲットから継承される必要があるため、 `mise` が `$SRCROOT`.

用 [Homebrew](https://brew.sh/)の場合、Homebrewのパスをポストアクション環境に追加します。

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

ログインすると、ローカルビルドが追跡され、Tuistダッシュボードから確認できるようになります。

> [!TIP]
> ダッシュボードに素早くアクセスするには、 `tuist project show --web` をCLIから実行します。

![ビルドインサイトを表示するダッシュボード](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
