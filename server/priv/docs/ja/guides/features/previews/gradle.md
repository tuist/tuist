---
{
  "title": "Gradleプレビュー",
  "titleTemplate": ":title · プレビュー · Tuist",
  "description": "Tuist Previewsを使用して、GradleプロジェクトからAndroidアプリとネイティブコマンドラインツールをビルドし、共有します。"
}
---
# Gradleプレビュー

Gradleから直接Androidアプリとネイティブコマンドラインツールをビルドして共有します。まずは <.localized_link href="/guides/get-started/gradle-project">Gradleプロジェクトガイド</.localized_link> でプロジェクトを接続し、認証を行ってください。

## Androidアプリ

```bash
./gradlew :app:tuistShareDebug
```

`dev.tuist`設定プラグインは、Android Gradle Plugin（8.8.2以降）の各アプリケーションバリアントに対して`tuistShare<Variant>`タスクを登録します。`app`と`Debug`は、実際のアプリケーションモジュールとバリアントに置き換えてください。例えば、プロダクトフレーバーの場合は`:app:tuistShareDemoDebug`となります。このタスクは、APKを公開する前に、Gradleの宣言済みアーティファクト依存関係を介してビルドします。ビルド出力が最新である場合やビルドキャッシュから復元された場合も同様に機能します。

サポートされるのは、署名済みの単一のユニバーサルアプリケーションAPKのみです。Androidのデバッグバリアントは通常デバッグ署名キーを使用しますが、リリースバリアントには独自の署名設定が必要です。タスクは認証またはアップロードの前にAPKの署名を検証します。未署名、無効、インストルメンテーション、および分割APKは拒否されます。ライブラリモジュール、テストAPK、およびAndroid App Bundle（`.aab`）は公開対象ではありません。

## ネイティブコマンドラインツール

Gradleの`cpp-application`または`swift-application`プラグインを使用するプロジェクトでは、各ネイティブバイナリに対して共有タスクが取得されます。

```bash
./gradlew :app:tuistShareMainDebug
```

このタスクは、ランチャーやランタイムライブラリを含むインストール済みディストリビューションをビルドおよびパッケージ化します。リリースバイナリには`tuistShareMainRelease`を使用します。複数のマシンをターゲットとするプロジェクトでは、各バイナリごとにタスクが用意されています。`./gradlew :app:tasks --all`を実行して、それらの名前を確認してください。

arm64またはx86_64向けのネイティブmacOSおよびLinux実行ファイルがサポートされています。Gradleプラグインで必要なツールチェーンを使用して、ターゲットプラットフォーム上でビルドしてください。JVMアプリケーションとそれによって生成されるランチャースクリプトは、このインテグレーションではサポートされていません。

## 公開の動作

共有タスクは、Tuist CLIを呼び出さずに、プラグインの既存のTuist認証情報を使用して公開します。通常の`assemble`、, `build`、およびテストタスクがプレビューを公開することはありません。

共有後、 **プレビュー** をプロジェクトで開いてリンクをコピーします。同じビルドとトラックの共有を繰り返すと、ビルドキャッシュヒット後を含め、その公開が再利用されます。失敗したまたは未確認のアップロードは共有タスクを失敗させます。これらは成功したプレビューとして報告されません。

## CIとトラック

設定 <.localized_link href="/guides/integrations/continuous-integration">CI認証</.localized_link> を、プラグインの他の認証付き機能に使用するものと同じ認証情報で行い、明示的に公開をリクエストします。

```bash
./gradlew :app:tuistShareDebug --track nightly
```

ネイティブ共有タスクにも同様に`--track nightly`を追加します。タスクは設定されたTuistプロジェクト、サーバーURL、およびプロキシ設定を使用します。プレビューの公開には常に認証が必要です。Gitリビジョンのメタデータ、リリースノート、および自動プルリクエストコメントは、これらのタスクでは添付されません。

ホストされたTuistでは、アーティファクトの公開は30日後に期限切れになります。セルフホストインスタンスでは`TUIST_APP_PREVIEW_RETENTION_DAYS`が使用されます。未設定のままにすると、このファミリーの期限切れが無効になります。期限切れになった公開は、同じインテントを繰り返しても復活させることはできません。

## 既存のAPKを共有する

このワークフロー外でビルドされたAPKの場合、またはレガシーなアップロードフローでリリースノートを含める場合は、CLIを引き続き使用できます。

```bash
tuist share app/build/outputs/apk/debug/app-debug.apk \
  --track nightly --release-notes "Improve checkout"
```

詳細は <.localized_link href="/guides/features/previews#run-a-preview">プレビューを実行する</.localized_link> で、公開済みビルドの実行、アクセス、トラック、およびREADMEバッジについて確認できます。

<!-- @snippet: ./_tuist-share -->
