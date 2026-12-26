---
{
  "title": "最佳實務",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "了解使用 Tuist 生成專案的最佳實務。"
}
---
# 最佳實務 {#best-practices}

多年來與不同團隊和專案合作的經驗中，我們總結了一套在使用 Tuist 和 Xcode 專案時建議遵循的最佳實務。這些實務並非強制要求，但能幫助你以更易於維護和擴展的方式組織專案。

## Xcode {#xcode}

### 不建議的模式 {#discouraged-patterns}

#### 用於模擬遠端環境的設定 {#configurations-to-model-remote-environments}

許多組織使用建置設定來模擬不同的遠端環境（例如 `Debug-Production` 或 `Release-Canary`），但這種方法有一些缺點：

- **不一致性：** 如果整個依賴圖中存在設定不一致的情況，建置系統可能會為某些 target 使用錯誤的設定。
- **複雜性：** 專案最終可能會有一長串本機設定和遠端環境，難以理解和維護。

建置設定旨在封裝不同的建置設定，而專案很少需要 `Debug` 和 `Release` 以外的設定。模擬不同環境的需求可以透過以下方式實現：

- **在 Debug 建置中：** 你可以將開發時應可存取的所有設定（例如端點）包含在應用程式中，並在執行時切換。切換可以透過 scheme 啟動環境變數，或透過應用程式內的 UI 來實現。
- **在 Release 建置中：** 在 Release 的情況下，你可以只包含該 Release 建置所綁定的設定，並使用編譯器指令來排除切換設定的執行時邏輯。

> [!NOTE]
> **非標準設定**
>
> 雖然 Tuist 支援非標準設定，並且與原生 Xcode 專案相比更容易管理，但如果設定在整個依賴圖中不一致，你仍會收到警告。這有助於確保建置的可靠性並防止與設定相關的問題。


## 生成的專案

### 可建置資料夾

Tuist 4.62.0 新增了對 **可建置資料夾** （Xcode 的同步群組）的支援，這是 Xcode 16 引入的功能，用於減少合併衝突。

雖然 Tuist 的萬用字元模式（例如 `Sources/**/*.swift`）已經消除了生成專案中的合併衝突，但可建置資料夾提供了額外的好處：

- **自動同步**: 你的專案結構會與檔案系統保持同步 - 新增或移除檔案時無需重新生成
- **對 AI 友善的工作流程**: 程式碼助手和代理可以修改你的程式碼庫，而不會觸發專案重新生成
- **更簡單的設定**: 定義資料夾路徑，而不是管理明確的檔案清單

我們建議採用可建置資料夾，而不是傳統的 `Target.sources` 和 `Target.resources` 屬性，以獲得更順暢的開發體驗。

::: code-group

```swift [With buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  buildableFolders: ["App/Sources", "App/Resources"]
)
```

```swift [Without buildable folders]
let target: Target = .target(
  name: "App",
  destinations: .iOS,
  product: .app,
  bundleId: "dev.tuist.App",
  sources: ["App/Sources/**"],
  resources: ["App/Resources/**"]
)
```
<!-- -->
:::

### 相依性

#### 在 CI 上強制使用已解析的版本

在 CI 上安裝 Swift Package Manager 相依性時，我們建議使用 `--force-resolved-versions` 旗標以確保確定性建置：

```bash
tuist install --force-resolved-versions
```

此旗標確保相依性使用 `Package.resolved` 中固定的確切版本進行解析，消除因相依性解析中的不確定性所引起的問題。這在 CI 上尤為重要，因為可重複建置至關重要。

#### 在 GitHub Actions 上快取相依性安裝 {#dependency-cache-volumes}

對於生成的專案，請使用 [tuist/install](https://github.com/tuist/install) 用來安裝 `Package.resolved` 中鎖定的相依性，並在多次執行間進行快取。它會在 Tuist Runners 上自動使用<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>，並在其他 Runner 上使用 GitHub 的快取。

```yaml
name: Generate project
on:
  push:
    branches: [main]
  pull_request:

permissions:
  contents: read

jobs:
  generate:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v4
      - uses: tuist/install@v1
      - run: tuist generate --no-open
```

若專案位於子目錄中，請傳入相對於 checkout 的路徑：

```yaml
- uses: tuist/install@v1
  with:
    path: apps/ios
```

請參閱 [action 參考文件](https://github.com/tuist/install#usage) 以了解其他選項。

### AI 代理程式開發與 worktree {#agentic-coding-and-worktrees}

AI 代理程式與人類貢獻者越來越常平行作業：開發人員會保留一個 worktree 來檢視他們正在審查的功能，同時一個或多個代理程式會在相鄰的 worktree 中迭代自己的分支。一些專案設定能讓這個流程順暢許多。

#### 為代理程式驅動的編輯使用可建置資料夾 {#worktrees-buildable-folders}

當代理程式新增或移除檔案時，任何依賴 `Project.swift` 中檔案清單的項目，在專案再次建置前都需要執行 `tuist generate`。 [可建置資料夾](#buildable-folders) 將這項責任下放給 Xcode 的同步群組，因此檔案樹編輯不再觸發重新產生。

將此與 `generated-projects` <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link>搭配使用，它能教導 AI 代理 Tuist 專案的日常工作流程。

#### 不要針對每個 worktree 隔離快取 {#worktrees-shared-cache}

Tuist 遵循 <.localized_link href="/cli/directories">XDG 基礎目錄規範</.localized_link>，因此預設情況下，同一台機器上的每個工作樹會共用 `~/.cache/tuist` 和 `~/.local/state/tuist`。這正是你所期望的：在一個工作樹編譯的輔助工具、在另一個工作樹下載的外掛程式，以及在第三個工作樹提取的模組快取二進位檔，全都可以重複使用。

跨 worktree 的並行 `tuist` 呼叫可以安全地平行執行。除非你特別需要隔離，否則請避免將 `TUIST_XDG_CACHE_HOME` 指向 worktree 本機路徑；這樣做會強制每個 worktree 重新預熱 helper、外掛程式和二進位檔。

#### 為每個 worktree 保留獨立的 SwiftPM scratch {#worktrees-swiftpm-scratch}

Swift Package Manager 有自己的路徑控制。`--scratch-path` 是可變動的工作狀態，預設為 `.build`，而 `--cache-path` 是共用的快取目錄。當多個 worktree 處於啟用狀態時，不應將這兩個路徑視為相同。

Tuist 預設的 `tuist install` 行為已將 SwiftPM scratch 保留在套件目錄下，因此每個 worktree 都會有自己的 `.build`。請保持這種隔離。單一共用的 SwiftPM scratch 目錄可能會混合來自不相關分支的 checkout、建置中介檔、外掛程式、巨集和鎖定檔。

如果你透過 `tuist install -- ...` 或 `Tuist.swift` 中的 `installOptions` 傳遞 SwiftPM 引數，請在需要更快取得相依性時共用 `--cache-path`，但讓 `--scratch-path` 保持未設定，或將其指向 worktree 本機目錄：

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        installOptions: .options(
            passthroughSwiftPackageManagerArguments: [
                "--cache-path",
                "/Users/Shared/swiftpm/cache/xcode-16-macos",
            ]
        )
    )
)
```

如果快取路徑需要根據 Xcode、Swift 工具鏈或平台而有所不同，請使用 wrapper 或 CI 環境變數。請避免將共用的 `--scratch-path` 提交至儲存庫。

如果相依性狀態僅在一個 worktree 中看起來損毀，請刪除該 worktree 的 `.build` 目錄並再次執行 `tuist install`。如果共用的 SwiftPM 快取本身在多個 worktree 中看起來有問題，請在重新安裝相依性前使用 `swift package purge-cache`。

#### 善用模組快取 {#worktrees-module-cache}

<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>讓平行處理工作樹變得切實可行。因為 Tuist 會為每個目標計算確定性的<.localized_link href="/guides/features/projects/hashing">雜湊值</.localized_link>，所以指向共享大部分歷史紀錄的兩個分支的兩個工作樹，將會命中相同的二進位檔。在 CI 中每次提交至 `main` 時執行 `tuist cache`；在本機端，每個工作樹中的 `tuist generate` 會盡可能從快取中提取內容，並僅建置你的分支實際變更的部分。

如果 worktree 在你預期快取命中時退回至原始碼建置，請遵循 <.localized_link href="/guides/features/projects/hashing#debugging">雜湊除錯步驟</.localized_link>；非確定性雜湊（通常由專案中的絕對路徑引起）是最常見的原因，在比較兩個 worktree 時會非常明顯。

#### 使用 Registry 加速 Swift Package 解析 {#worktrees-registry}

每個 worktree 會獨立解析 Swift 套件。在具有大型相依性圖的專案中，這會快速累積時間。切換至 <.localized_link href="/guides/features/package-registries/swift">Tuist Registry</.localized_link> 可避免重新複製 git 歷史記錄，並將解析時間從幾分鐘縮短至幾秒。

#### 讓 AI 代理存取專案洞察 {#worktrees-mcp}

一旦建置和測試在多個工作樹中執行，AI 代理能做的最有價值的事就是推論 *哪些* 執行發生退步、哪些測試不穩定，或是套件大小如何變化。Tuist 透過 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 伺服器</.localized_link> 與 <.localized_link href="/guides/features/agentic-coding/skills">Skills</.localized_link> 套件。每個工作流程請選擇其中一種並持續使用；在同一任務中混用兩者往往會導致 AI 代理行為不一致。

## 相關內容 {#related}

閱讀 [Monzo 如何透過 Tuist 維持不斷成長的模組化專案的一致性](https://tuist.dev/customers/monzo) ，了解該團隊大規模套用生成專案的經驗。
