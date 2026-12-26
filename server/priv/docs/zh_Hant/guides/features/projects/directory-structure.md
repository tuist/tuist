---
{
  "title": "目錄結構",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解 Tuist 專案的結構以及如何組織它們。"
}
---
# 目錄結構 {#directory-structure}

雖然 Tuist 專案通常用於取代 Xcode 專案，但它們並不限於此用途。Tuist 專案也用於產生其他類型的專案，例如 SPM 套件、範本、外掛程式和任務。本文件介紹了 Tuist 專案的結構以及如何組織它們。在後續章節中，我們將介紹如何定義範本、外掛程式和任務。

## 標準 Tuist 專案 {#standard-tuist-projects}

Tuist 專案是 **由 Tuist 產生的最常見專案類型。** 它們用於建置應用程式、框架和函式庫等。與 Xcode 專案不同，Tuist 專案使用 Swift 定義，這使它們更具彈性且更易於維護。Tuist 專案也更具宣告性，這使它們更易於理解和推理。以下結構顯示了一個產生 Xcode 專案的典型 Tuist 專案：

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

- **Tuist 目錄：** 此目錄有兩個用途。首先，它標示了 **專案根目錄的位置**. 這允許建構相對於專案根目錄的路徑，並允許從專案內的任何目錄執行 Tuist 命令。其次，它是以下檔案的容器：
  - **ProjectDescriptionHelpers：** 此目錄包含在所有 manifest 檔案之間共享的 Swift 程式碼。Manifest 檔案可以 `import ProjectDescriptionHelpers` 來使用此目錄中定義的程式碼。共享程式碼有助於避免重複並確保專案間的一致性。
  - **Package.swift：** 此檔案包含 Swift Package 相依性，Tuist 使用 Xcode 專案和 target 來整合它們（例如 [CocoaPods](https://cocoapods.org)）使其可配置和最佳化。了解更多 <.localized_link href="/guides/features/projects/dependencies">這裡</.localized_link>.

- **根目錄**: 專案的根目錄，其中也包含 `Tuist` 目錄。
  - <.localized_link href="/guides/features/projects/manifests#tuistswift"><strong>Tuist.swift：</strong></.localized_link> 此檔案包含 Tuist 的設定，這些設定在所有專案、工作區和環境之間共享。例如，它可用於停用 scheme 的自動產生，或定義專案的部署目標。
  - <.localized_link href="/guides/features/projects/manifests#workspaceswift"><strong>Workspace.swift：</strong></.localized_link> 此 manifest 代表一個 Xcode 工作區。它用於將其他專案分組，還可以新增額外的檔案和 scheme。
  - <.localized_link href="/guides/features/projects/manifests#projectswift"><strong>Project.swift：</strong></.localized_link> 此 manifest 代表一個 Xcode 專案。它用於定義專案中包含的 target 及其相依性。

在與上述專案互動時，命令期望在工作目錄或透過 `--path` 標誌指示的目錄中找到 `Workspace.swift` 或 `Project.swift` 檔案。manifest 應位於包含 `Tuist` 目錄的目錄或其子目錄中，該目錄代表專案的根目錄。

> [!TIP]
> Xcode 工作區允許將專案拆分為多個 Xcode 專案，以減少合併衝突的可能性。如果你使用工作區是為了這個目的，那麼在 Tuist 中你不需要它們。Tuist 會自動產生一個包含專案及其相依性專案的工作區。


## Swift Package <Badge type="warning" text="beta" /> {#swift-package-badge-typewarning-textbeta-}

Tuist 也支援 SPM 套件專案。如果你正在開發 SPM 套件，則不需要更新任何內容。Tuist 會自動偵測根目錄的 `Package.swift`，並且 Tuist 的所有功能都會像它是 `Project.swift` manifest 一樣運作。

開始使用前，請在 SPM 套件中執行 `tuist install` 和 `tuist generate`。你的專案現在應該具備與原生 Xcode SPM 整合中完全相同的 scheme 和檔案。不過，現在你還可以執行 <.localized_link href="/guides/features/cache">`tuist cache`</.localized_link>，預先編譯大部分的 SPM 相依性與模組，讓後續建置變得極為快速。
