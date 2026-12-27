---
{
  "title": "Xcodeプロジェクト",
  "titleTemplate": ":title · Swift · パッケージレジストリ · 機能 · ガイド · Tuist",
  "description": "XcodeプロジェクトでTuist Registryを使用する方法を学びましょう。"
}
---
# Xcodeプロジェクト {#xcode-project}

Xcodeプロジェクトでレジストリを使用してパッケージを追加するには、デフォルトのXcode UIを使用します。Xcodeの`Package Dependencies`タブにある`+`ボタンをクリックして、レジストリ内のパッケージを検索できます。パッケージがレジストリで利用可能な場合、右上に`tuist.dev`レジストリが表示されます。

![パッケージ依存関係の追加](/images/guides/features/build/registry/registry-add-package.png)

## ソースコントロールパッケージの解決 {#resolving-source-control-packages}

ソースコントロールURLで宣言されたパッケージ（追加するパッケージの推移的依存関係など）は、デフォルトでソースコントロールから解決されます。`tuist registry setup`は、以下のユーザーデフォルトを書き込むことで、代わりにレジストリから解決するようにXcodeを設定します。

```bash
defaults write com.apple.dt.Xcode IDEPackageDependencySCMToRegistryTransformation useRegistryIdentityAndSources
```

これによりXcodeは、レジストリに同等のパッケージが存在する場合は常にソースコントロールパッケージをレジストリから解決し、存在しない場合はソースコントロールにフォールバックします。

> [!NOTE]
> これはマシンごとのXcode設定であり、プロジェクト設定ではないため、レジストリ設定ファイルをコミットしてもチームの他のメンバーと共有されません。各開発者は、自分のマシンで`tuist registry setup`を一度実行する必要があります。この設定は、そのマシン上のすべてのXcodeプロジェクトに適用されます。
