---
{
  "title": "使用基於 XcodeProj 的套件整合所生成的專案",
  "titleTemplate": ":title · Swift · Package Registries · 功能 · 指南 · Tuist",
  "description": "在生成的專案中使用 Tuist Registry 與基於 XcodeProj 的套件整合。"
}
---
# 使用基於 XcodeProj 的套件整合所生成的專案 {#generated-project-with-xcodeproj-based-integration}

使用 <.localized_link href="/guides/features/projects/dependencies#tuists-xcodeprojbased-integration">基於 XcodeProj 的整合</.localized_link> 時，若 Registry 中有可用的相依性，你可以使用 `--replace-scm-with-registry` 參數從 Registry 解析相依性。請將其加入 `Tuist.swift` 檔案中的 `installOptions`：
```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    project: .tuist(
        installOptions: .options(passthroughSwiftPackageManagerArguments: ["--replace-scm-with-registry"])
    )
)
```

如果你想確保每次解析相依性時都使用 Registry，則需要更新 `Tuist/Package.swift` 檔案中的 `dependencies`，改用 Registry 識別碼而非 URL。

<!-- @snippet: ./_registry-identifier -->
