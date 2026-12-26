---
{
  "title": "CLI",
  "titleTemplate": ":title · Code · Contributors · Tuist",
  "description": "Tuist CLIに貢献する。"
}
---
# CLI {#cli}

ソース: [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) および [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## 用途 {#what-it-is-for}

CLIはTuistの中核です。プロジェクトの生成、自動化ワークフロー（test、run、graph、inspect）、および認証、キャッシュ、インサイト、プレビュー、レジストリ、選択的テストなどの機能のためのTuistサーバーへのインターフェースを処理します。

## 貢献方法 {#how-to-contribute}

### 要件 {#requirements}

- macOS 14.0+
- Xcode 26+

### ローカル環境のセットアップ {#set-up-locally}

- リポジトリをクローンします: `git clone git@github.com:tuist/tuist.git`
- Miseを [公式インストールスクリプト](https://mise.jdx.dev/getting-started.html) （Homebrewは使用せず）インストールし、 `mise install`
- Tuistの依存関係をインストールします: `tuist install`
- ワークスペースを生成します: `tuist generate`

生成されたプロジェクトは自動的に開きます。後で再度開く必要がある場合は、 `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> プロジェクトを `xed .`で開こうとすると、Tuistが生成したワークスペースではなくパッケージが開いてしまいます。 `Tuist.xcworkspace`.


### Tuistの実行 {#run-tuist}

#### Xcodeから {#from-xcode}

対象の `tuist` スキームを編集し、次のような引数を設定します: `generate --no-open`。作業ディレクトリをプロジェクトルートに設定します（または `--path`).

> [!WARNING]
> **ProjectDescriptionのコンパイル**
>
> CLIは `ProjectDescription` がビルドされている必要があります。実行に失敗した場合は、 `Tuist-Workspace` スキームを先にビルドしてください。


#### ターミナルから {#from-the-terminal}

まずワークスペースを生成します:

```bash
tuist generate --no-open
```

次に、 `tuist` 実行可能ファイルをXcodeでビルドし、DerivedDataから実行します:

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

またはSwift Package Manager経由:

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
