---
{
  "title": "サポートされているプレビュータイプ",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "モバイルアプリ、macOSアプリ、およびコマンドラインプレビューのパッケージ化と互換性の要件。"
}
---
# サポートされているプレビュータイプ

プレビュータイプは、それを生成するビルドシステムとは独立して、パッケージ化する内容とその実行場所を決定します。各公開ワークフローには、独自の署名と適格性の要件があります。

## モバイルアプリ {#mobile-apps}

- **Android:** 署名済みのアプリケーションAPK。受信者には互換性のあるAndroidデバイスまたはエミュレーターが必要です。Android App Bundle（`.aab`）はプレビューインストールパッケージではありません。
- **Apple:** シミュレーター用のアプリケーションバンドル、または物理デバイス用にエクスポートされたIPA。デバイスビルドには、受信者のデバイスへのインストールを許可するプロビジョニングプロファイルが必要です。

各 <.localized_link href="/guides/features/previews/xcode">Xcode、</.localized_link>, <.localized_link href="/guides/features/previews/gradle">Gradle</.localized_link>、および <.localized_link href="/guides/features/previews/bazel">Bazel</.localized_link> のガイドでは、各ワークフローで公開できる出力について説明しています。たとえば、BazelおよびStruoの公開は、適格なAppleシミュレーターおよびmacOSアプリケーションをサポートしますが、物理デバイスビルドはサポートしません。

## デスクトップアプリ {#desktop-apps}

ビルドされたmacOSアプリケーションバンドルを共有します:

```bash
tuist share path/to/MyApp.app
```

署名と公証の要件は引き続き適用されます。デスクトップアプリケーションバンドルは、受信者がプレビューの実行に使用できるTuist macOSアプリとは異なります。

## コマンドラインツール {#command-line-tools}

macOSまたはLinuxのスタンドアロン実行ファイルを共有します:

```bash
tuist share path/to/my-tool
```

CLIにリソースバンドル、動的ライブラリ、またはヘルパー実行ファイルが必要な場合は、配布用ディレクトリを組み立て、そのディレクトリからの相対パスでエントリポイントを指定します:

```bash
tuist share path/to/distribution --executable bin/my-tool
```

配布用ディレクトリ全体がアップロードされます。ツールに必要なライブラリ、リソース、ヘルパーを含め、ビルドディレクトリ外でも実行できるようにします。スクリプトにはシバンと、受信者のシステムにインストールされたインタープリターが必要です。

実行ファイル自体にはアイコンが含まれていません。`--icon`でPNGを渡して、プレビューにアイコンを表示します。たとえば、Linuxデスクトップアプリの場合:

```bash
tuist share path/to/distribution --executable bin/my-app --icon path/to/icon.png
```

## 複数のCLIターゲット {#multiple-cli-targets}

プレビューは、1つのコミットに対する同じCLIのビルドをグループ化します。各ビルドには、1つのオペレーティングシステムと1つ以上のCPUアーキテクチャの配布物が含まれます。たとえば、1つのプレビューにmacOS arm64、macOS x86_64、およびLinux x86_64の配布物を含めることができます。ユニバーサルmacOS実行ファイルは、1つのビルドで両方のMacアーキテクチャをカバーします。

各ターゲットを個別にビルドし、同じエントリポイントのベース名とトラックを使用して、同じGitチェックアウトから配布物を順次公開します:

```bash
tuist share dist/macos-arm64 --executable bin/tuist --track pr
tuist share dist/macos-x86_64 --executable bin/tuist --track pr
tuist share dist/linux-x86_64 --executable bin/tuist --track pr
```

これらのアップロードにより、同じプレビューリンクにビルドが追加されます。アップロード間で、プロジェクト、コミット、公開アカウント、CLI名、およびトラックを同一に保ちます。Tuistは、受信者のオペレーティングシステムとCPUアーキテクチャに一致するビルドを選択します。

## クライアントとサーバーの互換性 {#client-and-server-compatibility}

デスクトップおよびコマンドラインのプレビューを実行するには、最新のTuist CLIを使用します。Tuistをセルフホストしている場合は、これらのタイプを公開する前にサーバーを更新します。モバイルプレビューは、古いクライアントでも引き続き動作します。

受信者のオペレーティングシステムとCPUアーキテクチャ向けにビルドします。Tuistはアプリのクロスコンパイルや依存関係のインストールを行いません。Linuxツールには互換性のあるシステムライブラリも必要です。

プレビューはサンドボックス内ではなく、ユーザーアカウントの権限で実行されます。信頼できる作成者やプルリクエストからのビルドのみを実行してください。

実行時の動作と引数の転送については <.localized_link href="/guides/features/previews/run/cli">CLIでプレビューを実行する</.localized_link> を、アクセス、トラック、およびREADMEバッジについては <.localized_link href="/guides/features/previews#visibility">プレビューの概要</.localized_link> を参照してください。
