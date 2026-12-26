---
{
  "title": "Swiftパッケージ",
  "titleTemplate": ":title · Swift · パッケージレジストリ · 機能 · ガイド · Tuist",
  "description": "SwiftパッケージでTuist Registryを使用する方法について説明します。"
}
---
# Swiftパッケージ {#swift-package}

Swiftパッケージを開発している場合、依存関係がレジストリで利用可能であれば、`--replace-scm-with-registry` フラグを使用してレジストリから依存関係を解決できます。

```bash
swift package --replace-scm-with-registry resolve
```

依存関係の解決時に常にレジストリを使用するようにするには、`Package.swift` ファイル内の `dependencies` を更新して、URLの代わりにレジストリ識別子を使用する必要があります。

<!-- @snippet: ./_registry-identifier -->
