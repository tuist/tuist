---
{
  "title": "ベストプラクティス",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Tuistで生成されたプロジェクトを扱う際のベストプラクティスについて学びましょう。"
}
---
# ベストプラクティス {#best-practices}

長年にわたり様々なチームやプロジェクトと取り組んできた中で、TuistとXcodeプロジェクトを扱う際に推奨される一連のベストプラクティスを特定しました。これらのプラクティスは必須ではありませんが、プロジェクトの保守とスケーリングを容易にする構造に役立ちます。

## Xcode {#xcode}

### 推奨されないパターン {#discouraged-patterns}

#### リモート環境をモデル化するための構成 {#configurations-to-model-remote-environments}

多くの組織では、異なるリモート環境（例: `Debug-Production` や `Release-Canary`）をモデル化するためにビルド構成を使用しますが、このアプローチにはいくつかの欠点があります:

- **不整合:** グラフ全体に構成の不整合がある場合、ビルドシステムが一部のターゲットに誤った構成を使用してしまう可能性があります。
- **複雑さ:** プロジェクトには、推論や維持が困難なローカル構成とリモート環境の長いリストが含まれてしまう可能性があります。

ビルド構成は異なるビルド設定を体現するために設計されており、プロジェクトが `Debug` と `Release` 以外を必要とすることはほとんどありません。異なる環境をモデル化する必要性は、別の方法で実現できます:

- **Debugビルドの場合:** 開発中にアクセスできるすべての構成（例: エンドポイント）をアプリに含め、実行時に切り替えることができます。切り替えは、スキームの起動環境変数を使用するか、アプリ内のUIで行います。
- **Releaseビルドの場合:** リリースの場合、リリースビルドにバインドされている構成のみを含め、コンパイラディレクティブを使用して構成を切り替える実行時ロジックを含めないようにできます。

> [!NOTE]
> **非標準の構成**
>
> Tuistは非標準の構成をサポートしており、通常のXcodeプロジェクトと比較して管理を容易にしますが、依存関係グラフ全体で構成が一貫していない場合、警告が表示されます。これにより、ビルドの信頼性が確保され、構成に関連する問題が防止されます。


## 生成されたプロジェクト

### ビルド可能なフォルダ

Tuist 4.62.0 で、 **ビルド可能なフォルダ** （Xcodeの同期グループ）のサポートが追加されました。これは、Xcode 16で導入された、マージコンフリクトを削減するための機能です。

Tuistのワイルドカードパターン（例: `Sources/**/*.swift`）はすでに生成されたプロジェクトのマージコンフリクトを排除しますが、ビルド可能なフォルダにはさらに次の利点があります:

- **自動同期**: プロジェクト構造はファイルシステムと同期された状態が保たれるため、ファイルの追加や削除時に再生成する必要はありません
- **AIに優しいワークフロー**: コーディングアシスタントやエージェントは、プロジェクトの再生成をトリガーすることなくコードベースを変更できます
- **よりシンプルな構成**: 明示的なファイルリストを管理する代わりに、フォルダパスを定義します

より効率的な開発体験のために、従来の `Target.sources` および `Target.resources` 属性の代わりにビルド可能なフォルダの採用を推奨します。

::: code-group

```swift [With buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  buildableFolders: ["App/Sources", "App/Resources"]
)
```

```swift [Without buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  sources: ["App/Sources/**"],
  resources: ["App/Resources/**"]
)
```
<!-- -->
:::

### 依存関係

#### CIで解決済みのバージョンを強制する

CIでSwift Package Managerの依存関係をインストールする際は、決定論的なビルドを確保するために `--force-resolved-versions` フラグを使用することを推奨します:

```bash
tuist install --force-resolved-versions
```

このフラグは、`Package.resolved` にピン留めされた正確なバージョンを使用して依存関係が解決されることを保証し、依存関係の解決における非決定性によって引き起こされる問題を排除します。これは、再現可能なビルドが重要であるCIにおいて特に重要です。

#### GitHub Actionsでの依存関係インストールのキャッシュ {#dependency-cache-volumes}

生成されたプロジェクトの場合、 [tuist/install](https://github.com/tuist/install) `Package.resolved` にピン留めされた依存関係をインストールし、実行間でキャッシュします。Tuist Runners では <.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link> を、その他のランナーでは GitHub のキャッシュを自動的に利用します。

```yaml
name: Generate project
on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  generate:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v4
      - uses: tuist/install@v1
      - run: tuist generate --no-open
```

サブディレクトリにあるプロジェクトの場合は、チェックアウトからの相対パスを指定します。

```yaml
- uses: tuist/install@v1
  with:
    path: apps/ios
```

詳細については [アクションリファレンス](https://github.com/tuist/install#usage) を参照してください。

### エージェントコーディングとワークツリー {#agentic-coding-and-worktrees}

コーディングエージェントと人間のコントリビューターが並行して作業するケースが増えています。開発者はレビュー中の機能のワークツリーを開いたままにし、その間に1つ以上のエージェントが隣接するワークツリーでそれぞれのブランチの作業を反復します。いくつかのプロジェクト設定により、これを大幅に円滑にできます。

#### エージェントによる編集にはビルド可能なフォルダを使用する {#worktrees-buildable-folders}

エージェントがファイルを追加または削除した場合、`Project.swift` のファイルリストに依存するものは、プロジェクトを再度ビルドする前に `tuist generate` が必要です。 [ビルド可能なフォルダ](#buildable-folders) を使用すると、その責務を Xcode の同期グループに委譲できるため、ファイルツリーの編集が再生成のトリガーにならなくなります。

これを `generated-projects` <.localized_link href="/guides/features/agentic-coding/skills">スキル</.localized_link> と組み合わせることで、エージェントに Tuist プロジェクトの日常的なワークフローを教え込むことができます。

#### ワークツリーごとにキャッシュを分離しない {#worktrees-shared-cache}

Tuist は <.localized_link href="/cli/directories">XDG Base Directory Specification</.localized_link> に準拠しているため、デフォルトでは同じマシン上のすべてのワークツリーが `~/.cache/tuist` と `~/.local/state/tuist` を共有します。これが望ましい動作です。あるワークツリーでコンパイルされたヘルパー、別のワークツリーでダウンロードされたプラグイン、そして3つ目のワークツリーで取得されたモジュールキャッシュのバイナリは、すべて再利用可能です。

ワークツリー間での `tuist` の同時実行は、並行して実行しても安全です。特に分離が必要な場合を除き、`TUIST_XDG_CACHE_HOME` をワークツリーローカルのパスに向けないでください。そうすると、すべてのワークツリーでヘルパー、プラグイン、バイナリの再ウォームが強制されます。

#### ワークツリーごとに SwiftPM のスクラッチを保持する {#worktrees-swiftpm-scratch}

Swift Package Manager には独自のパス制御があります。`--scratch-path` は変更可能な作業状態で、デフォルトは `.build` です。一方、`--cache-path` は共有キャッシュディレクトリです。複数のワークツリーがアクティブな場合、これら2つのパスを同じように扱うべきではありません。

Tuist のデフォルトの `tuist install` の動作により、SwiftPM のスクラッチはすでにパッケージディレクトリの下に保持されるため、各ワークツリーは独自の `.build` を持ちます。その分離を維持してください。単一の共有 SwiftPM スクラッチディレクトリでは、無関係なブランチからのチェックアウト、ビルド中間体、プラグイン、マクロ、ロックファイルが混在する可能性があります。

`tuist install -- ...` または `Tuist.swift` の `installOptions` を通じて SwiftPM 引数を渡す場合、依存関係のフェッチを高速化したい場合は `--cache-path` を共有しますが、`--scratch-path` は未設定のままにするか、ワークツリーローカルのディレクトリを指定します。

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        installOptions: .options(
            passthroughSwiftPackageManagerArguments: [
                "--cache-path",
                "/Users/Shared/swiftpm/cache/xcode-16-macos",
            ]
        )
    )
)
```

Xcode、Swift ツールチェーン、またはプラットフォームによってキャッシュパスを変更する必要がある場合は、ラッパーまたは CI 環境変数を使用します。共有の `--scratch-path` をリポジトリにコミットしないようにしてください。

1つのワークツリーだけで依存関係の状態が破損しているように見える場合は、そのワークツリーの `.build` ディレクトリを削除して `tuist install` を再度実行します。共有の SwiftPM キャッシュ自体がワークツリー間で疑わしいように見える場合は、依存関係を再インストールする前に `swift package purge-cache` を使用します。

#### モジュールキャッシュを活用する {#worktrees-module-cache}

<.localized_link href="/guides/features/cache/module-cache">モジュールキャッシュ</.localized_link> があるからこそ、並列ワークツリーの実現が可能になります。Tuist は各ターゲットに対して決定論的な<.localized_link href="/guides/features/projects/hashing">ハッシュ</.localized_link>を計算するため、歴史の大部分を共有するブランチを指す2つのワークツリーは同じバイナリにヒットします。CI から `main` へのコミットごとに `tuist cache` を実行してください。ローカルでは、各ワークツリーでの `tuist generate` がキャッシュから取得できるものをすべて取得し、ブランチで実際に変更された部分のみをビルドします。

ワークツリーがキャッシュヒットを期待していたのにソースビルドにフォールバックした場合は、 <.localized_link href="/guides/features/projects/hashing#debugging">ハッシュのデバッグ手順</.localized_link>に従ってください。非決定論的なハッシュ（通常はプロジェクト内の絶対パスが原因）が最も一般的な原因であり、2つのワークツリーを比較すると顕著に現れます。

#### レジストリで Swift Package の解決を高速化する {#worktrees-registry}

各ワークツリーは Swift パッケージを独立して解決します。依存関係グラフが大きいプロジェクトでは、これがすぐに積み重なります。 <.localized_link href="/guides/features/package-registries/swift">Tuist Registry</.localized_link> に切り替えることで、git 履歴の再クローンを回避し、解決時間を数分から数秒に短縮します。

#### エージェントにプロジェクトインサイトへのアクセス権を付与する {#worktrees-mcp}

多くのワークツリーでビルドとテストが実行されるようになると、エージェントが最も有用に行えることは、次のことについて推論することです。 *どの* 実行でリグレッションが発生したか、どのテストが不安定か、あるいはバンドルサイズがどのように変化したかです。Tuistはこのデータを、次のものを通じて公開しています。 <.localized_link href="/guides/features/agentic-coding/mcp">MCPサーバー</.localized_link> と、 <.localized_link href="/guides/features/agentic-coding/skills">Skills</.localized_link> パッケージです。ワークフローごとに1つ選び、それを一貫して使用してください。同じタスクに両方を混在させると、エージェントの動作が不安定になる傾向があります。

## 関連記事 {#related}

次の記事を読んで、 [MonzoがTuistを使って成長するモジュラープロジェクトの一貫性をどのように保っているか](https://tuist.dev/customers/monzo) という記事で、生成プロジェクトを大規模に適用したチームの経験を確認してください。
