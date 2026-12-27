---
{
  "title": "目錄結構",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解 Tuist 專案嘅結構同點樣組織佢哋。"
}
---
# 目錄結構 {#directory-structure}

雖然 Tuist 專案通常用嚟取代 Xcode 專案，但並唔限於呢個用途。Tuist 專案亦都用嚟產生其他類型嘅專案，例如 SPM 套件、範本、外掛程式同任務。呢份文件會介紹 Tuist 專案嘅結構同點樣組織佢哋。喺後面嘅章節，我哋會講解點樣定義範本、外掛程式同任務。

## 標準 Tuist 專案 {#standard-tuist-projects}

Tuist 專案係 **由 Tuist 產生最常見嘅專案類型。** 佢哋用嚟建構應用程式、框架同函式庫等。同 Xcode 專案唔同，Tuist 專案係用 Swift 定義，令佢哋更靈活同易於維護。Tuist 專案亦都更具宣告性，令佢哋更易於理解同推論。以下結構展示咗一個會產生 Xcode 專案嘅典型 Tuist 專案：

```bash
Tuist.swift
Tuist/
  Package.swift
  ProjectDescriptionHelpers/
Projects/
  App/
    Project.swift
  Feature/
    Project.swift
Workspace.swift
```

- **Tuist 目錄：** 呢個目錄有兩個用途。第一，佢標示出 **專案根目錄嘅位置**. 呢個設定允許建構相對於專案根目錄嘅路徑，亦可以喺專案內任何目錄執行 Tuist 指令。第二，佢係以下檔案嘅容器：
  - **ProjectDescriptionHelpers：** 呢個目錄包含所有 manifest 檔案共用嘅 Swift 程式碼。Manifest 檔案可以 `import ProjectDescriptionHelpers` 嚟使用呢個目錄入面定義嘅程式碼。共用程式碼有助避免重複，並確保專案之間嘅一致性。
  - **Package.swift：** 呢個檔案包含 Swift Package 相依性，讓 Tuist 可以使用 Xcode 專案同 target（例如 [CocoaPods](https://cocoapods.org)）嚟整合，呢啲都可以設定同優化。了解多啲 <.localized_link href="/guides/features/projects/dependencies">呢度</.localized_link>.

- **根目錄**: 你專案嘅根目錄，同時包含 `Tuist` 目錄。
  - <.localized_link href="/guides/features/projects/manifests#tuistswift"><strong>Tuist.swift：</strong></.localized_link> 呢個檔案包含 Tuist 嘅設定，所有專案、workspace 同環境都會共用。例如，可以用嚟停用自動產生 scheme，或者定義專案嘅部署目標。
  - <.localized_link href="/guides/features/projects/manifests#workspaceswift"><strong>Workspace.swift：</strong></.localized_link> 呢個 manifest 代表一個 Xcode workspace。佢用嚟將其他專案分組，亦可以加入額外嘅檔案同 scheme。
  - <.localized_link href="/guides/features/projects/manifests#projectswift"><strong>Project.swift：</strong></.localized_link> 呢個 manifest 代表一個 Xcode 專案。佢用嚟定義屬於專案嘅 target 同佢哋嘅相依性。

同上述專案互動時，指令會期望喺工作目錄或透過 `--path` 旗標指示嘅目錄入面搵到 `Workspace.swift` 或 `Project.swift` 檔案。Manifest 應該喺包含 `Tuist` 目錄（代表專案根目錄）嘅目錄或其子目錄入面。

> [!TIP]
> Xcode workspace 允許將專案拆分做多個 Xcode 專案，以減少合併衝突嘅機會。如果你之前用 workspace 係為咗呢個目的，喺 Tuist 入面就唔需要佢哋。Tuist 會自動產生一個包含專案同其相依性專案嘅 workspace。


## Swift Package <Badge type="warning" text="beta" /> {#swift-package-badge-typewarning-textbeta-}

Tuist 亦支援 SPM 套件專案。如果你正喺開發 SPM 套件，應該唔需要更新任何嘢。Tuist 會自動偵測你嘅根目錄 `Package.swift`，而且 Tuist 嘅所有功能都會運作得好似佢係 `Project.swift` manifest 咁。

要開始使用，請喺你嘅 SPM package 入面執行 `tuist install` 同 `tuist generate`。你嘅 project 而家應該具備所有喺原生 Xcode SPM 整合入面睇到嘅相同 schemes 同 files。不過，你而家仲可以執行 <.localized_link href="/guides/features/cache">`tuist cache`</.localized_link>，預先編譯大部分 SPM dependencies 同 modules，令後續嘅 builds 極速完成。
