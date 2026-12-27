---
{
  "title": "編集",
  "titleTemplate": ":title · プロジェクト · 機能 · ガイド · Tuist",
  "description": "Xcodeのオートコンプリートとビルド検証を使用して、Tuistプロジェクトのマニフェストを編集します。"
}
---
# 編集 {#editing}

従来のXcodeプロジェクトやSwift Packageとは異なり、
XcodeのUIを通じて変更を行うのではなく、
Tuistで管理されるプロジェクトは、 **マニフェストファイル**.
Swift Packageと`Package.swift`ファイルに精通している場合、
そのアプローチは非常に似ています。

これらのファイルは任意のテキストエディタで編集できますが、
Tuistが提供するワークフローを使用することをお勧めします。
`tuist edit`.
このワークフローは、すべてのマニフェストファイルを含むXcodeプロジェクトを作成し、それらを編集およびコンパイルできるようにします。
Xcodeを使用することで、
すべてのメリットを得られます。 **コード補完、シンタックスハイライト、エラーチェック**.

## プロジェクトの編集 {#edit-the-project}

プロジェクトを編集するには、Tuistプロジェクトのディレクトリまたはサブディレクトリで次のコマンドを実行します。

```bash
tuist edit
```

このコマンドは、グローバルディレクトリにXcodeプロジェクトを作成し、Xcodeで開きます。
このプロジェクトには`Manifests`ディレクトリが含まれており、これをビルドしてすべてのマニフェストが有効であることを確認できます。

> [!NOTE]
> **Globで解決されるマニフェスト**
>
> `tuist edit`は、プロジェクトのルートディレクトリ（`Tuist.swift`ファイルを含むディレクトリ）からglob `**/{Manifest}.swift`を使用して、含めるマニフェストを解決します。プロジェクトのルートに有効な`Tuist.swift`があることを確認してください。


### マニフェストファイルの無視 {#ignoring-manifest-files}

プロジェクトに、実際のTuistマニフェストではないサブディレクトリ内のマニフェストファイルと同じ名前（例：`Project.swift`）を持つSwiftファイルが含まれている場合、プロジェクトのルートに`.tuistignore`ファイルを作成して、それらを編集プロジェクトから除外できます。

`.tuistignore`ファイルは、globパターンを使用して無視するファイルを指定します。

```gitignore
# Ignore all Project.swift files in the Sources directory
Sources/**/Project.swift

# Ignore specific subdirectories
Tests/Fixtures/**/Workspace.swift
```

これは、Tuistのマニフェストファイルと同じ命名規則を使用しているテストフィクスチャやサンプルコードがある場合に特に便利です。

## 編集と生成のワークフロー {#edit-and-generate-workflow}

お気づきのように、生成されたXcodeプロジェクトから編集を行うことはできません。
これは、生成されたプロジェクトがTuistに依存しないようにするための設計上の意図です。
これにより、将来的にTuistから移行する際の労力を最小限に抑えることができます。

プロジェクトの反復開発時には、ターミナルセッションから`tuist edit`を実行してプロジェクトを編集するためのXcodeプロジェクトを取得し、別のターミナルセッションを使用して`tuist generate`を実行することをお勧めします。.
