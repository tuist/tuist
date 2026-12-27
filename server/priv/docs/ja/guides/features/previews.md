---
{
  "title": "Previews",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuist Previewsを使ってモバイルアプリ、デスクトップアプリ、コマンドラインツールを共有し、チームメンバーがローカルで再ビルドせずにビルドを試せるようにします。"
}
---
# Previews {#previews}

Tuist Previewsを使えば、チームメンバーはモバイルアプリ、デスクトップアプリ、コマンドラインツールをローカルで再ビルドすることなく試せます。ビルドをTuistプロジェクトに公開し、そのプレビューリンクを共有しましょう。

## プレビュー可能なもの {#what-you-can-preview}

- **モバイルアプリ:** Android APKおよびAppleアプリケーションバンドルまたはIPA。サポートされるデバイス、シミュレーター、および署名の要件は公開ワークフローによって異なります。
- **デスクトップアプリ:** macOSアプリケーションバンドル。
- **コマンドラインツール:** macOSまたはLinuxの実行ファイル。単体、または依存関係とバンドルされたもの。

詳細は <.localized_link href="/guides/features/previews/types">サポートされるタイプ</.localized_link> のパッケージングおよび互換性要件を参照してください。アーティファクトのタイプによってプレビューを実行できる環境が決まります。どのビルドシステムで生成されるかは問われません。

## プレビューの公開 {#publish-a-preview}

セットアップおよび公開コマンドに使用するビルドシステムを選択してください:

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

サポート済みのビルドがすでにある場合は、 <.localized_link href="/cli/share">`tuist share`</.localized_link> を使用してビルドシステム統合なしで公開できます。パッケージングおよび署名の要件は引き続き適用されます。

## プレビューの実行 {#run-a-preview}

受信者は、プレビューを生成したビルドシステムを必要としません。互換性のあるビルドへのアクセス方法を選択してください:

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## 公開範囲 {#visibility}

Previewsはプロジェクトのデフォルトの公開範囲を使用します。プライベートなPreviewsには認証とプロジェクトへのアクセスが必要です。<.localized_link href="/guides/features/remote-builds">リモートビルド</.localized_link>で作成されたPreviewsは、パブリックプロジェクトであっても常にプライベートになります。ビルドを誰とでも共有できる場合にのみ、プロジェクト設定でPreviewsをパブリックに設定してください。パブリックな公開範囲であっても、プラットフォームの署名やデバイスへのインストール要件が免除されるわけではありません。

## トラック {#tracks}

トラックは、プレビューを名前付きのグループに整理します。たとえば、内部テスター用の`beta`や、自動ビルド用の`nightly`などです。ワークフローの公開コマンドでトラックを指定します。トラックは最初に使用された際に遅延作成されます。これらを使用して、目的別にプレビューをグループ化し、Tuistダッシュボードでプレビューをフィルタリングできます。

## READMEバッジ {#readme-badge}

リポジトリの`README`に、最新のプレビューを指すバッジを追加します:

[![Tuist Preview](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

アカウントとプロジェクトのハンドルを自分のものに置き換えます:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

プロジェクトに異なるバンドル識別子を持つ複数のアプリが含まれている場合は、`bundle-id`クエリパラメータを追加してアプリを選択します:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
