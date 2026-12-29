---
{
  "title": "基于 XcodeProj 的包集成生成的项目",
  "titleTemplate": ":title · Swift · Package Registries · 功能 · 指南 · Tuist",
  "description": "在生成的项目中使用 Tuist Registry 进行基于 XcodeProj 的包集成。"
}
---
# 基于 XcodeProj 的包集成生成的项目 {#generated-project-with-xcodeproj-based-integration}

使用<.localized_link href="/guides/features/projects/dependencies#tuists-xcodeprojbased-integration">基于 XcodeProj 的集成</.localized_link>时，若 Registry 中存在可用依赖，你可以使用 `--replace-scm-with-registry` 标志从 Registry 解析依赖。请将其添加到 `Tuist.swift` 文件的 `installOptions` 中：
```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    project: .tuist(
        installOptions: .options(passthroughSwiftPackageManagerArguments: ["--replace-scm-with-registry"])
    )
)
```

如果你希望确保每次解析依赖时都使用注册表，需要更新 `Tuist/Package.swift` 文件中的 `dependencies`，使用注册表标识符代替 URL。

<!-- @snippet: ./_registry-identifier -->
