---
{
  "title": "使用 XcodeProj 套件整合嘅生成專案",
  "titleTemplate": ":title · Swift · Package Registries · 功能 · 指南 · Tuist",
  "description": "喺生成專案中使用 Tuist Registry 同以 XcodeProj 為基礎嘅套件整合。"
}
---
# 使用 XcodeProj 套件整合嘅生成專案 {#generated-project-with-xcodeproj-based-integration}

使用 <.localized_link href="/guides/features/projects/dependencies#tuists-xcodeprojbased-integration">XcodeProj 整合</.localized_link> 時，如果 Registry 有提供，你可以使用 `--replace-scm-with-registry` 旗標從 Registry 解析依賴。請將佢加入 `Tuist.swift` 檔案嘅 `installOptions` 中：
```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    project: .tuist(
        installOptions: .options(passthroughSwiftPackageManagerArguments: ["--replace-scm-with-registry"])
    )
)
```

如果你想確保每次解析依賴時都使用 Registry，就需要更新 `Tuist/Package.swift` 檔案入面嘅 `dependencies`，改用 Registry 識別碼而唔係 URL。

<!-- @snippet: ./_registry-identifier -->
