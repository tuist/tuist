---
{
  "title": "遷移 XcodeGen 專案",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何將你的專案從 XcodeGen 遷移至 Tuist。"
}
---
# 遷移 XcodeGen 專案 {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 是一個使用 YAML 作為 [設定格式](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) 來定義 Xcode 專案的專案生成工具。許多組織 **採用它來嘗試擺脫處理 Xcode 專案時經常出現的 Git 衝突。** 然而，頻繁的 Git 衝突只是組織面臨的眾多問題之一。Xcode 讓開發者面對許多複雜性和隱含設定，使得在擴展規模時難以維護和優化專案。XcodeGen 在這方面天生不足，因為它只是一個生成 Xcode 專案的工具，而不是專案管理器。如果你需要一個不僅能生成 Xcode 專案，還能提供更多幫助的工具，可以考慮使用 Tuist。你不需要遷移就能使用 Tuist： [XcodeGen 與 Tuist](https://tuist.dev/compare/xcodegen) 說明了哪些功能（例如 Xcode 快取和建置洞察）可以與 XcodeGen 專案搭配使用，以及何時值得進行遷移。

> [!TIP]
> **使用 Swift 而非 YAML**
>
> 許多組織也偏好使用 Tuist 作為專案生成工具，因為它使用 Swift 作為設定格式。Swift 是開發者熟悉的程式語言，並能讓他們方便地使用 Xcode 的自動完成、型別檢查和驗證功能。


以下是一些注意事項和指南，協助你將專案從 XcodeGen 遷移至 Tuist。

## 專案生成 {#project-generation}

Tuist 和 XcodeGen 都提供 `generate` 指令，可將你的專案宣告轉換為 Xcode 專案和 workspace。

::: code-group

```bash [XcodeGen]
xcodegen generate
```

```bash [Tuist]
tuist generate
```
<!-- -->
:::

兩者的差異在於編輯體驗。使用 Tuist 時，你可以執行 `tuist edit` 指令，它會即時生成一個 Xcode 專案供你開啟並開始處理。當你需要對專案進行快速修改時，這特別有用。

## `project.yaml` {#projectyaml}

XcodeGen 的 `project.yaml` 描述檔會變成 `Project.swift`。此外，你可以使用 `Workspace.swift` 來自訂專案在 workspace 中的分組方式。你也可以建立一個 `Project.swift` 專案，其中的 targets 會參考其他專案的 targets。在這些情況下，Tuist 會生成一個包含所有專案的 Xcode Workspace。

::: code-group

```bash [XcodeGen directory structure]
/
  project.yaml
```

```bash [Tuist directory structure]
/
  Tuist.swift
  Project.swift
  Workspace.swift
```
<!-- -->
:::

> [!TIP]
> **Xcode 的語言**
>
> XcodeGen 和 Tuist 都採用 Xcode 的語言和概念。不過，Tuist 基於 Swift 的設定能讓你方便地使用 Xcode 的自動完成、型別檢查和驗證功能。


## 規格範本 {#spec-templates}

YAML 作為專案設定語言的缺點之一，是它本身不支援跨 YAML 檔的可重用性。在描述專案時這是一個常見需求，XcodeGen 必須用他們自己的專屬解決方案來解決，名為 *「範本」*. 在 Tuist 中，可重用性直接內建於語言本身（Swift），並透過名為 <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link>的 Swift 模組來實現，讓你能在所有 manifest 檔中重複使用程式碼。

::: code-group
```swift [Tuist/ProjectDescriptionHelpers/Target+Features.swift]
import ProjectDescription

extension Target {
  /**
    This function is a factory of targets that together represent a feature.
  */
  static func featureTargets(name: String) -> [Target] {
    // ...
  }
}
```
```swift [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(name: "MyProject",
                      targets: Target.featureTargets(name: "MyFeature"))
```
:::
