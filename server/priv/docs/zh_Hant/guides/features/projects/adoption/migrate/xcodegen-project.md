---
{
  "title": "遷移 XcodeGen 專案",
  "titleTemplate": ":title · 遷移 · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何將你的專案從 XcodeGen 遷移至 Tuist。"
}
---
# 遷移 XcodeGen 專案 {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) 是一個專案生成工具，它使用 YAML 作為 [設定格式](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) 來定義 Xcode 專案。許多組織 **採用它，試圖擺脫在使用 Xcode 專案時頻繁出現的 Git 衝突。** 然而，頻繁的 Git 衝突只是組織面臨的眾多問題之一。Xcode 向開發者暴露了許多複雜性和隱含設定，使得在規模化維護和最佳化專案時變得困難。XcodeGen 在這方面先天不足，因為它只是一個生成 Xcode 專案的工具，而不是專案管理器。如果你需要一個不僅能生成 Xcode 專案，還能提供更多幫助的工具，可以考慮使用 Tuist。你不必遷移即可使用 Tuist： [XcodeGen 與 Tuist](https://tuist.dev/compare/xcodegen) 說明了哪些功能（例如 Xcode 快取和建置洞察）可與 XcodeGen 專案搭配使用，以及在何時進行遷移是值得的。

> [!TIP]
> **使用 Swift 取代 YAML**
>
> 許多組織也偏好使用 Tuist 作為專案生成工具，因為它使用 Swift 作為設定格式。Swift 是開發者熟悉的程式語言，能為他們提供使用 Xcode 自動補齊、型別檢查和驗證功能的便利。


以下是一些注意事項和指南，可協助你將專案從 XcodeGen 遷移至 Tuist。

## 專案生成 {#project-generation}

Tuist 和 XcodeGen 都提供 `generate` 指令，可將你的專案宣告轉換為 Xcode 專案和工作區。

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

XcodeGen 的 `project.yaml` 描述檔會變成 `Project.swift`。此外，你可以使用 `Workspace.swift` 來自訂專案在工作區中的分組方式。你也可以擁有一個包含目標的專案 `Project.swift`，這些目標會參考其他專案中的目標。在這些情況下，Tuist 會生成一個包含所有專案的 Xcode 工作區。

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
> XcodeGen 和 Tuist 都採用 Xcode 的語言和概念。然而，Tuist 基於 Swift 的設定能為你提供使用 Xcode 自動補齊、型別檢查和驗證功能的便利。


## 規格範本 {#spec-templates}

YAML 作為專案設定語言的缺點之一，是它不支援開箱即用的跨 YAML 檔重複使用。這在描述專案時是一個常見需求，XcodeGen 必須透過其名為 *"範本"*. 在 Tuist 中，重複使用性直接內建於語言本身（Swift）中，並透過名為 <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link>，允許在所有資訊清單檔中重複使用程式碼。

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
