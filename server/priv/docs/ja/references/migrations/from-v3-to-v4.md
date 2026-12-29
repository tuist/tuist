---
{
  "title": "v3からv4へ",
  "titleTemplate": ":title · マイグレーション · リファレンス · Tuist",
  "description": "このページでは、Tuist CLIをバージョン3からバージョン4へマイグレーションする方法について説明します。"
}
---
# Tuist v3からv4へ {#from-tuist-v3-to-v4}

リリースに伴い、 [Tuist 4](https://github.com/tuist/tuist/releases/tag/4.0.0)、プロジェクトに対して長期的な使いやすさと保守性の向上を目指し、いくつかの破壊的変更を導入しました。本ドキュメントでは、Tuist 3からTuist 4へアップグレードする際に必要な変更について説明します。

## `tuistenv`によるバージョン管理の廃止 {#dropped-version-management-through-tuistenv}

Tuist 4以前では、インストールスクリプトは`tuistenv`というツールをインストールし、インストール時に`tuist`にリネームしていました。このツールは、環境間での決定論を保証するために、Tuistのバージョンのインストールと有効化を担当していました。Tuistの機能範囲を縮小する目的で、`tuistenv`を廃止し、より柔軟でさまざまなツールで利用できる同じ役割を果たす [Mise](https://mise.jdx.dev/)への採用を決めました。`tuistenv`を使用していた場合は、`curl -Ls https://uninstall.tuist.io | bash`を実行して現在のバージョンのTuistをアンインストールし、その後、任意のインストール方法を使用して再インストールする必要があります。Miseは環境間で決定論的にバージョンをインストールおよび有効化できるため、その使用を強くお勧めします。

::: code-group

```bash [Uninstall tuistenv]
curl -Ls https://uninstall.tuist.io | bash
```
<!-- -->
:::

> [!WARNING]
> **CI環境およびXcodeプロジェクトでのMise**
>
> Miseがもたらす決定論を全面的に導入する場合は、 [CI環境](https://mise.jdx.dev/continuous-integration.html) および [Xcodeプロジェクト](https://mise.jdx.dev/ide-integration.html#xcode).


> [!NOTE]
> **Homebrewのサポート**
>
> macOSで人気のあるパッケージマネージャーであるHomebrewを使用して、Tuistをインストールすることも可能です。Homebrewを使用したTuistのインストール手順については、<.localized_link href="/guides/install-tuist#recommended-homebrew">インストールガイド</.localized_link>を参照してください。.


## `ProjectDescription`モデルからの`init`コンストラクタの廃止 {#dropped-init-constructors-from-projectdescription-models}

APIの可読性と表現力を向上させる目的で、すべての`ProjectDescription`モデルから`init`コンストラクタを削除しました。現在、各モデルはモデルのインスタンスを作成するために使用できる静的コンストラクタを提供しています。`init`コンストラクタを使用していた場合は、代わりに静的コンストラクタを使用するようにプロジェクトを更新する必要があります。

> [!TIP]
> **命名規則**
>
> 私たちが従っている命名規則は、モデルの名前を静的コンストラクタの名前として使用することです。たとえば、`Target`モデルの静的コンストラクタは`Target.target`です。.


## `--no-cache`から`--no-binary-cache`への変更 {#renamed-nocache-to-nobinarycache}

`--no-cache`フラグは曖昧だったため、バイナリキャッシュを参照していることを明確にするために、`--no-binary-cache`に名前を変更しました。`--no-cache`フラグを使用していた場合は、代わりに`--no-binary-cache`フラグを使用するようにプロジェクトを更新する必要があります。

## `tuist fetch`から`tuist install`への変更 {#renamed-tuist-fetch-to-tuist-install}

業界の慣習に合わせるため、`tuist fetch`コマンドの名前を`tuist install`に変更しました。`tuist fetch`コマンドを使用していた場合は、代わりに`tuist install`コマンドを使用するようにプロジェクトを更新する必要があります。

## [依存関係のDSLとしての`Package.swift`の採用](https://github.com/tuist/tuist/pull/5862) {#adopt-packageswift-as-the-dsl-for-dependencieshttpsgithubcomtuisttuistpull5862}

Tuist 4以前では、`Dependencies.swift`ファイルで依存関係を定義できました。この独自形式により、 [Dependabot](https://github.com/dependabot) や [Renovatebot](https://github.com/renovatebot/renovate) などのツールによる依存関係の自動更新サポートが機能しなくなっていました。さらに、ユーザーにとって不要な間接参照をもたらしていました。そのため、Tuistで依存関係を定義する唯一の方法として`Package.swift`を採用することを決定しました。`Dependencies.swift`ファイルを使用していた場合は、`Tuist/Dependencies.swift`の内容をルートディレクトリの`Package.swift`に移動し、`#if TUIST`ディレクティブを使用して統合を設定する必要があります。Swift Packageの依存関係の統合方法について詳しくは<.localized_link href="/guides/features/projects/dependencies#swift-packages">こちら</.localized_link>を参照してください。

## `tuist cache warm`から`tuist cache`への変更 {#renamed-tuist-cache-warm-to-tuist-cache}

簡潔にするため、`tuist cache warm`コマンドの名前を`tuist cache`に変更しました。`tuist cache warm`コマンドを使用していた場合は、代わりに`tuist cache`コマンドを使用するようにプロジェクトを更新する必要があります。


## `tuist cache print-hashes`から`tuist cache --print-hashes`への変更 {#renamed-tuist-cache-printhashes-to-tuist-cache-printhashes}

`tuist cache`コマンドのフラグであることを明確にするため、`tuist cache print-hashes`コマンドの名前を`tuist cache --print-hashes`に変更しました。`tuist cache print-hashes`コマンドを使用していた場合は、代わりに`tuist cache --print-hashes`フラグを使用するようにプロジェクトを更新する必要があります。

## キャッシュプロファイルの廃止 {#removed-caching-profiles}

Tuist 4以前では、キャッシュの設定を含む`Tuist/Config.swift`にキャッシュプロファイルを定義できました。プロジェクトの生成に使用したものとは異なるプロファイルで生成プロセスに使用した場合に混乱を招く可能性があるため、この機能を削除することにしました。さらに、デバッグプロファイルを使用してアプリのリリースバージョンをビルドしてしまう可能性があり、予期せぬ結果を招く恐れがありました。代わりに、プロジェクトの生成時に使用する構成を指定できる`--configuration`オプションを導入しました。キャッシュプロファイルを使用していた場合は、代わりに`--configuration`オプションを使用するようにプロジェクトを更新する必要があります。

## 引数での制御に移行するため、`--skip-cache` を削除 {#removed-skipcache-in-favor-of-arguments}

`generate` コマンドから `--skip-cache` フラグを削除し、引数でバイナリキャッシュをスキップするターゲットを制御できるようにしました。`--skip-cache` フラグを使用していた場合は、プロジェクトを更新して引数を使用するように変更してください。

::: code-group

```bash [Before]
tuist generate --skip-cache Foo
```

```bash [After]
tuist generate Foo
```
<!-- -->
:::

## [サイン機能の廃止](https://github.com/tuist/tuist/pull/5716) {#dropped-signing-capabilitieshttpsgithubcomtuisttuistpull5716}

サインはすでに次のようなコミュニティツールで解決されています： [Fastlane](https://fastlane.tools/) や Xcode 自体がすでに優れた機能を提供しています。サイン機能は Tuist の本来の目的から外れており、プロジェクトのコア機能に注力すべきだと判断しました。リポジトリ内の証明書とプロファイルを暗号化し、生成時に適切な場所にインストールする Tuist のサイン機能を使用していた場合は、プロジェクト生成前に実行する独自のスクリプトでそのロジックを再現することをお勧めします。具体的には以下の通りです。
  - ファイルシステムまたは環境変数に保存されたキーを使って証明書とプロファイルを復号化し、証明書をキーチェーンに、プロビジョニングプロファイルを `~/Library/MobileDevice/Provisioning\ Profiles` ディレクトリにインストールするスクリプト.
  - 既存のプロファイルと証明書を取得して暗号化するスクリプト。

> [!TIP]
> **サインの要件**
>
> サインには、適切な証明書がキーチェーンに存在し、プロビジョニングプロファイルが `~/Library/MobileDevice/Provisioning\ Profiles` ディレクトリに存在している必要があります。`security` コマンドラインツールを使用して証明書をキーチェーンにインストールし、`cp` コマンドを使用してプロビジョニングプロファイルを適切なディレクトリにコピーできます。


## `Dependencies.swift` を介した Carthage 統合の廃止 {#dropped-carthage-integration-via-dependenciesswift}

Tuist 4 より前は、Carthage の依存関係を `Dependencies.swift` ファイルで定義し、`tuist fetch` を実行して取得できました。しかし、Swift Package Manager が依存関係管理の主流となる未来を考えると、これも Tuist の本来の目的から外れていると判断しました。Carthage の依存関係を使用していた場合は、`Carthage` を直接使用して事前コンパイル済みのフレームワークと XCFramework を Carthage の標準ディレクトリに取得し、`TargetDependency.xcframework` と `TargetDependency.framework` を使用してターゲットからそれらのバイナリを参照する必要があります。

> [!NOTE]
> **Carthage は引き続きサポートされています**
>
> Carthage のサポートが廃止されたと誤解されているかもしれませんが、実際には廃止されていません。Tuist と Carthage の出力間の連携は、システムに保存されたフレームワークと XCFramework を対象としています。変更されたのは、依存関係の取得を担当する主体だけです。以前は Tuist が Carthage を介して取得していましたが、現在は Carthage が直接取得します。


## `TargetDependency.packagePlugin` API の廃止 {#dropped-the-targetdependencypackageplugin-api}

Tuist 4 より前は、`TargetDependency.packagePlugin` を使用してパッケージプラグインの依存関係を定義できました。Swift Package Manager で新しいパッケージタイプが導入されるのに伴い、より柔軟で将来の変化に対応できる API へと改善を行うことにしました。`TargetDependency.packagePlugin` を使用していた場合は、代わりに `TargetDependency.package` を使用し、引数として使用するパッケージのタイプを渡す必要があります。

## [非推奨 API の廃止](https://github.com/tuist/tuist/pull/5560) {#dropped-deprecated-apishttpsgithubcomtuisttuistpull5560}

Tuist 3 で非推奨とマークされていた API を削除しました。非推奨 API を使用していた場合は、プロジェクトを更新して新しい API を使用する必要があります。
