---
{
  "title": "XcodeProjベースのパッケージ統合による生成済みプロジェクト",
  "titleTemplate": ":title · Swift · Package Registries · 機能 · ガイド · Tuist",
  "description": "生成済みプロジェクトで、XcodeProjベースのパッケージ統合を使用してTuist Registryを利用します。"
}
---
# XcodeProjベースのパッケージ統合による生成済みプロジェクト {#generated-project-with-xcodeproj-based-integration}

<.localized_link href="/guides/features/projects/dependencies#tuists-xcodeprojbased-integration">XcodeProjベースの統合</.localized_link>を使用する際、依存関係がレジストリで利用可能であれば、`--replace-scm-with-registry`フラグを使用してレジストリから依存関係を解決できます。`Tuist.swift`ファイルの`installOptions`に追加してください。
```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    project: .tuist(
        installOptions: .options(passthroughSwiftPackageManagerArguments: ["--replace-scm-with-registry"])
    )
)
```

依存関係を解決するたびにレジストリが使用されることを確実にする場合は、`Tuist/Package.swift`ファイルの`dependencies`を更新し、URLの代わりにレジストリ識別子を使用する必要があります。

<!-- @snippet: ./_registry-identifier -->
