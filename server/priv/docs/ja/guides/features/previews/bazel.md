---
{
  "title": "Bazelプレビュー",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "BazelからAndroidアプリ、Appleアプリ、およびコマンドラインツールをプレビューとして公開します。"
}
---
# Bazelプレビュー

既存のBazelターゲットからAndroid APK、AppleシミュレータおよびmacOSアプリ、コマンドラインツールを公開します。共有したい各出力にプレビューターゲットを追加します。通常のビルドは変更されません。

## セットアップ

追加 [Tuistリポジトリから`rules_tuist`を](https://github.com/tuist/tuist/tree/main/bazel) `MODULE.bazel`に追加し、使用するコミットをピン留めします:

```starlark
bazel_dep(name = "rules_tuist")

git_override(
    module_name = "rules_tuist",
    remote = "https://github.com/tuist/tuist.git",
    commit = "FULL_COMMIT_SHA",
    strip_prefix = "bazel",
)
```

既存のアプリケーションターゲット、ネイティブSDK、および署名設定をそのまま維持します。公開ツールはBazelが提供します。

Bazelから直接サインインします:

```bash
bazel run @rules_tuist//:login
```

Tuist CLIおよびGradleプラグインと認証情報が共有されます。既存のサインイン状態も利用可能です。CI環境では、`TUIST_TOKEN`を使用するか、Tuistの<.localized_link href="/guides/integrations/continuous-integration">OIDC認証</.localized_link>を用いてログインターゲットを実行してください。BUILDファイルやルール属性に認証情報を絶対に記述しないでください。セルフホスト型インスタンスにサインインするには、`-- --url https://tuist.example.com`を渡してください。

`BUILD.bazel`に必要なアダプタのみを読み込みます:

```starlark
load("@rules_tuist//:android.bzl", "android_preview")

android_preview(name = "preview_android", app = ":android_app")
```

Appleアプリケーションの場合:

```starlark
load("@rules_tuist//:apple.bzl", "apple_preview")

apple_preview(name = "preview_ios", app = ":ios_app")
apple_preview(name = "preview_macos", app = ":macos_app")
```

`cc_binary`などの実行可能ターゲットの場合:

```starlark
load("@rules_tuist//:executable.bzl", "executable_preview")

executable_preview(name = "preview_cli", binary = ":my_tool")
```

実行可能プレビューには、ターゲットで宣言された実行時ファイルが含まれます。ツールに必要なライブラリとリソースをBazelターゲット内で宣言し、ビルドディレクトリ外でも機能するパスを使用します。

## ビルドと公開

```bash
bazel run //:preview_android -- \
  --publish --project acme/app --track review
bazel run //:preview_ios --platforms=//platforms:ios_simulator -- \
  --publish --project acme/app --track review
bazel run //:preview_macos -- --publish --project acme/app --track review
bazel run //:preview_cli -- --publish --project acme/app --track review
```

アプリケーションおよびシミュレータのプラットフォームラベルを独自のものに置き換えます。セルフホストのTuistオリジンには`--url`を、Gitコミットを関連付けるには`--revision`を渡します。

成功したビルドを共有するには、`--publish --project account/project`を渡します。`--publish`を付けない場合、または`--no-publish`を指定した場合は、何もアップロードされず、サインインも不要です。通常の`bazel build`は、キャッシュヒット時を含め、公開を行いません。`tuist bazel setup`はキャッシュとインサイトを有効にしますが、公開は有効にしません。

## サポートされる出力

- **Android:** デバッグビルドを含む、署名済みアプリケーションAPK。Android SDKのbuild-toolsおよびcommand-line toolsをインストールし、`ANDROID_HOME`または`ANDROID_SDK_ROOT`を設定します。テストAPKおよびAndroid App Bundleはサポートされていません。
- **Apple:** macOS上でビルドおよび検証された、ad-hoc署名済みのシミュレータおよびmacOSアプリケーション。物理デバイスビルド、フレームワーク、拡張機能、およびテストはサポートされていません。実験的なツリーアーカイブではなく、アーカイブ出力を使用します。
- **コマンドラインツール:** ユニバーサルmacOSバイナリを含む、arm64またはx86_64用のmacOSまたはLinux実行ファイル。スクリプトには、受信側のシステムにshebangとインタプリタが必要です。ターゲット内で実行時依存関係を宣言します。Tuistは不足しているライブラリや言語ランタイムをインストールしません。

## キャッシュの再利用、失敗、および保持

同じ公開を繰り返すと、Bazelがビルドをキャッシュから復元した場合でも、既存のプレビューが再利用され、再アップロードは行われません。出力、トラック、またはリビジョンを変更すると、新しい公開が作成されます。アップロードに失敗するとコマンドも失敗します。再試行する前に、公開が完了したかどうかを確認するために再実行できます。

コマンドはプロジェクトのプレビューにリンクしており、処理に少し時間がかかる場合があります。プレビューはプロジェクトのデフォルトの可視設定を使用します。

ホストされたTuistでは、アーティファクトの公開は30日後に期限切れになります。セルフホストインスタンスでは`TUIST_APP_PREVIEW_RETENTION_DAYS`を使用します。未設定のままにすると、このファミリーの期限切れが無効になります。期限切れになった公開レコードは、同じインテントを再生成しても復活させることはできません。

詳細は <.localized_link href="/guides/features/previews#run-a-preview">プレビューの実行</.localized_link> を参照してください。公開済みビルドの実行、アクセス、トラック、およびREADMEバッジについて説明しています。

## Appleプレビュー

AppleシミュレータおよびmacOSプレビューについては、 <.localized_link href="/guides/features/previews/run/macos">Tuist macOSコンパニオンアプリの手順</.localized_link>を参照してください。これらはBazelのアプリケーション対象や署名要件を変更するものではありません。

## 関連するワークフロー {#publish-from-once}

既存のStruo統合には、別の <.localized_link href="/guides/features/previews/struo">アーティファクト公開ガイド</.localized_link>". どちらのワークフローも、公開処理をキャッシュされたグラフの実行から分離して維持します。"
