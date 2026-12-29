---
{
  "title": "Swift PackageでTuistを使用する",
  "titleTemplate": ":title · 導入 · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Swift PackageでTuistを使用する方法について学びます。"
}
---
# Swift PackageでTuistを使用する <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuistは、`Package.swift`をプロジェクトのDSLとして使用することをサポートしており、パッケージのターゲットをネイティブのXcodeプロジェクトおよびターゲットに変換します。

> [!WARNING]
> この機能の目的は、開発者がSwift PackageにTuistを導入した際の影響を簡単に評価できるようにすることです。そのため、Swift Package Managerの全機能をサポートしたり、 <.localized_link href="/guides/features/projects/code-sharing">プロジェクト記述ヘルパー</.localized_link> などのTuist独自の機能をパッケージの世界に持ち込む予定はありません。


> [!NOTE]
> **ルートディレクトリ**
>
> Tuistコマンドは特定の<.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">ディレクトリ構造</.localized_link>を想定しており、そのルートは `Tuist` または `.git` ディレクトリによって識別されます。


## Swift PackageでTuistを使用する {#using-tuist-with-a-swift-package}

Tuistを [TootSDK Package](https://github.com/TootSDK/TootSDK) リポジトリで使用する予定です。このリポジトリにはSwift Packageが含まれています。最初に行う必要があるのは、リポジトリをクローンすることです。

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

リポジトリのディレクトリに移動したら、Swift Package Managerの依存関係をインストールする必要があります。

```bash
tuist install
```

内部では、`tuist install`はSwift Package Managerを使用してパッケージの依存関係を解決し、取得します。
解決が完了したら、プロジェクトを生成できます。

```bash
tuist generate
```

これで、開いて作業を開始できるネイティブのXcodeプロジェクトが完成しました。
