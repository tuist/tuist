---
{
  "title": "ディレクトリ構造",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuistプロジェクトの構造と整理方法について学びます。"
}
---
# ディレクトリ構造 {#directory-structure}

Tuistプロジェクトは一般的にXcodeプロジェクトを置き換えるために使用されますが、このユースケースに限定されるものではありません。Tuistプロジェクトは、SPMパッケージ、テンプレート、プラグイン、タスクなど、他の種類のプロジェクトを生成するためにも使用されます。このドキュメントでは、Tuistプロジェクトの構造と整理方法について説明します。後のセクションでは、テンプレート、プラグイン、タスクの定義方法について説明します。

## 標準的なTuistプロジェクト {#standard-tuist-projects}

Tuistプロジェクトは **Tuistによって生成される最も一般的なプロジェクトタイプです。** これらはアプリ、フレームワーク、ライブラリなどをビルドするために使用されます。Xcodeプロジェクトとは異なり、TuistプロジェクトはSwiftで定義されるため、より柔軟で保守が容易です。Tuistプロジェクトはより宣言的であり、理解や推論が簡単になります。以下の構造は、Xcodeプロジェクトを生成する典型的なTuistプロジェクトを示しています:

```bash
Tuist.swift
Tuist/
  Package.swift
  ProjectDescriptionHelpers/
Projects/
  App/
    Project.swift
  Feature/
    Project.swift
Workspace.swift
```

- **Tuistディレクトリ:** このディレクトリには2つの目的があります。まず、 **プロジェクトのルートがどこであるかを示します。**. これにより、プロジェクトのルートからの相対パスの構築や、プロジェクト内の任意のディレクトリからTuistコマンドを実行できるようになります。次に、以下のファイルのコンテナとなります:
  - **ProjectDescriptionHelpers:** このディレクトリには、すべてのマニフェストファイルで共有されるSwiftコードが含まれています。マニフェストファイルは `import ProjectDescriptionHelpers` を使用して、このディレクトリで定義されたコードを利用できます。コードを共有することは、重複を避け、プロジェクト間の一貫性を確保するために役立ちます。
  - **Package.swift:** このファイルには、TuistがXcodeプロジェクトとターゲット（ [CocoaPods](https://cocoapods.org)）を使用して統合するためのSwift Package依存関係が含まれており、設定や最適化が可能です。詳細は <.localized_link href="/guides/features/projects/dependencies">こちら</.localized_link>.

- **ルートディレクトリ**: プロジェクトのルートディレクトリであり、 `Tuist` ディレクトリも含まれています。
  - <.localized_link href="/guides/features/projects/manifests#tuistswift"><strong>Tuist.swift:</strong></.localized_link> このファイルには、すべてのプロジェクト、ワークスペース、環境で共有されるTuistの設定が含まれています。例えば、スキーマの自動生成を無効にしたり、プロジェクトのデプロイターゲットを定義したりするために使用できます。
  - <.localized_link href="/guides/features/projects/manifests#workspaceswift"><strong>Workspace.swift:</strong></.localized_link> このマニフェストはXcodeワークスペースを表します。他のプロジェクトをグループ化するために使用され、追加のファイルやスキーマを追加することもできます。
  - <.localized_link href="/guides/features/projects/manifests#projectswift"><strong>Project.swift:</strong></.localized_link> このマニフェストはXcodeプロジェクトを表します。プロジェクトを構成するターゲットとその依存関係を定義するために使用されます。

上記のプロジェクトを操作する際、コマンドは作業ディレクトリまたは `--path` フラグで指定されたディレクトリに `Workspace.swift` または `Project.swift` ファイルがあることを想定しています。マニフェストは、プロジェクトのルートを表す `Tuist` ディレクトリを含むディレクトリ、またはそのサブディレクトリに配置する必要があります。

> [!TIP]
> Xcodeワークスペースを使用すると、プロジェクトを複数のXcodeプロジェクトに分割して、マージコンフリクトの可能性を減らすことができました。もしワークスペースをそのような目的で使用していたのであれば、Tuistでは必要ありません。Tuistは、プロジェクトとその依存関係のプロジェクトを含むワークスペースを自動生成します。


## Swift Package <Badge type="warning" text="beta" /> {#swift-package-badge-typewarning-textbeta-}

TuistはSPMパッケージプロジェクトもサポートしています。SPMパッケージで作業している場合、何も更新する必要はありません。Tuistはルートの `Package.swift` を自動的に検出し、Tuistのすべての機能が `Project.swift` マニフェストであるかのように動作します。

始めるには、SPMパッケージ内で `tuist install` と `tuist generate` を実行します。これで、プロジェクトにはXcodeの標準的なSPM統合と同じスキームとファイルがすべて含まれます。さらに、<.localized_link href="/guides/features/cache">`tuist cache`</.localized_link> を実行してSPMの依存関係とモジュールの大半を事前コンパイルできるため、後続のビルドが非常に高速になります。
