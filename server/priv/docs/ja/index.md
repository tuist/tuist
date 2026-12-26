---
{
  "title": "Tuistとは？",
  "description": "Tuistは、エンジニアリングチームとそのコーディングエージェントのためのビルドプラットフォームです。Xcode、Gradle、Bazel、Elixir、Rustでのビルドおよびテストワークフローをサポートします。Struoのサポートはカナリア版です。機能はツールチェーンによって異なり、Rustのコンパイルキャッシュは実験的です。"
}
---

# チームとコーディングエージェントのためのビルドプラットフォーム

**Tuistは、エンジニアリングチームとそのコーディングエージェントのためのビルドプラットフォームです。** Xcode、Gradle、Bazel、Elixir、Rustでのビルドおよびテストワークフローをサポートします。Struoのサポートはカナリア版です。既存のビルドシステムを置き換えるのではなく、それらと連携して動作します。利用可能な機能はツールチェーンによって異なります。Rustプロジェクトでは、ドキュメントテスト、不安定なテストの検出、実験的なコンパイルキャッシュを含む、Cargoのビルドおよびテストのインサイトが提供されます。Struoは、共有キャッシュ、ビルドおよびテストのインサイト、シャーディング、対応アプリケーションプレビューのためにネイティブに接続できます。

ご利用のビルドシステムに応じた<.localized_link href="/guides/get-started">はじめかたのパス</.localized_link>のいずれかに従ってください。StruoはTuist CLIを介さず直接接続できます。その他のパスでは、インストールが必要なTuistのツールについて説明しています。

<br/>

<.home_cards>
  <.home_card
    title="Cache"
    details="Share build outputs across your team and CI. Works with Xcode's compilation cache, Tuist's module cache, Gradle's build cache, Bazel's remote cache, Elixir's dependency cache, Rust's experimental compilation cache, and Struo's shared action cache."
    supported_for="apple,gradle,bazel,elixir,rust,struo"
    link="/guides/features/cache"
/>
  <.home_card
    title="Build & test insights"
    details="Track build and test duration, failures, flakiness, and regressions across Xcode, Gradle, Bazel, Elixir, Rust, and Struo projects."
    supported_for="apple,gradle,bazel,elixir,rust,struo"
    link="/guides/features/build-insights"
/>
  <.home_card
    title="Selective testing"
    details="Skip unchanged test targets in generated Xcode projects, with an early-access coverage strategy for individual XCTest/XCUITest selection."
    link="/guides/features/selective-testing"
/>
  <.home_card
    title="Runners"
    details="Run CI on managed macOS and Linux runners, close to the same cache your developer machines use."
    link="/guides/features/runners"
/>
  <.home_card
    title="Previews"
    details="Share supported mobile apps, macOS apps, and macOS/Linux command-line tools through a URL. Build, signing, and recipient compatibility requirements apply."
    link="/guides/features/previews"
/>
  <.home_card
    title="Generated projects"
    details="Describe Xcode projects in Swift and generate them consistently. Reduce project-file conflicts and unlock the module cache."
    link="/guides/features/projects"
/>
  <.home_card
    title="Package Registry"
    details="Retrieve supported Swift packages through the registry protocol instead of cloning their Git repositories."
    link="/guides/features/package-registries/swift"
/>
  <.home_card
    title="Bundle size"
    details="Track supported Apple and Android bundle sizes over time and investigate size regressions."
    link="/guides/features/bundle-insights"
/>
</.home_cards>

## 大規模なリリースを続けるチームから信頼されています

読む [導入事例](https://tuist.dev/customers) チームが導入したワークフローと、そこから得られた成果について
