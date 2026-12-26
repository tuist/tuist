---
{
  "title": "macOSアプリでPreviewsを実行する",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "TuistのmacOSメニューバーアプリを使って、デバイスやシミュレーターで互換性のあるAppleのプレビューを実行できます。"
}
---
# macOSアプリでPreviewsを実行する

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

AppleのPreviewsにおいて、TuistのmacOSメニューバーアプリは、ビルドがXcode、Bazel、Struoのいずれから生成されたものであっても、CLIの代替手段となります。公開ワークフローの署名および対象要件は引き続き適用されます。

## インストール {#install}

[アプリをダウンロード](https://tuist.dev/download) または、`brew install --cask tuist/tuist/tuist`でインストール.

## ビルドを実行 {#run-a-build}

メニューバーアプリで互換性のあるデバイスまたはシミュレーターを選択し、 **実行** をPreviewsページでクリックします。

macOSアプリはまず、アプリごとに最新の互換性のあるプレビューをリクエストします。プラットフォームフィルターを適用する前に個別のアプリを選択する古いサーバーでは、利用可能なビルドが非表示になる可能性のあるカットオフを適用せず、ページネーションされた履歴にフォールバックします。

アクセスと整理については、 <.localized_link href="/guides/features/previews#visibility">可視性とトラック</.localized_link>.
