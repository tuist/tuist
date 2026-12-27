---
{
  "title": "最佳實踐",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解使用 Tuist 生成專案的最佳實踐。"
}
---
# 最佳實踐 {#best-practices}

多年來同唔同團隊同專案合作，我哋總結咗一啲使用 Tuist 同 Xcode 專案時建議跟隨嘅最佳實踐。呢啲實踐並非強制，但可以幫你更好地組織專案，令佢更容易維護同擴展。

## Xcode {#xcode}

### 唔建議嘅模式 {#discouraged-patterns}

#### 用嚟模擬遠端環境嘅設定 {#configurations-to-model-remote-environments}

好多機構都會用 build configurations 嚟模擬唔同嘅遠端環境（例如 `Debug-Production` 或 `Release-Canary`），但呢種做法有幾個缺點：

- **不一致：** 如果整個依賴圖入面存在設定不一致，build system 可能會為某啲 targets 用錯設定。
- **複雜性：** 專案可能會有一大堆本地設定同遠端環境，難以理解同維護。

Build configurations 嘅設計初衷係承載唔同嘅 build settings，而專案通常只需要 `Debug` 同 `Release`。模擬唔同環境嘅需求可以透過其他方式實現：

- **喺 Debug builds 入面：** 你可以將所有開發時需要用到嘅設定（例如 endpoints）包含喺 app 入面，然後喺 runtime 切換。切換可以透過 scheme launch environment variables，或者 app 入面嘅 UI 嚟進行。
- **喺 Release builds 入面：** 喺 release 情況下，你可以只包含 release build 綁定嘅設定，並利用 compiler directives 移除切換設定嘅 runtime 邏輯。

> [!NOTE]
> **非標準設定**
>
> 雖然 Tuist 支援非標準設定，而且比原生 Xcode 專案更易管理，但如果設定喺整個依賴圖入面不一致，你仍會收到警告。呢個機制有助確保 build 嘅可靠性，並防止同設定相關嘅問題。


## 生成嘅專案

### 可建置資料夾

Tuist 4.62.0 新增支援 **buildable folders** （Xcode 嘅 synchronized groups），呢個功能喺 Xcode 16 引入，用嚟減少 merge conflicts。

雖然 Tuist 嘅 wildcard patterns（例如 `Sources/**/*.swift`）已經可以消除生成專案中嘅 merge conflicts，但 buildable folders 仲提供咗額外嘅好處：

- **自動同步**: 你嘅專案結構會同檔案系統保持同步——新增或刪除檔案時唔需要重新生成
- **AI 友善嘅工作流**: Coding assistants 同 agents 可以修改你嘅 codebase，而唔會觸發專案重新生成
- **更簡單嘅設定**: 定義資料夾路徑，而唔係管理明確嘅檔案清單

我哋建議採用 buildable folders 嚟取代傳統嘅 `Target.sources` 同 `Target.resources` 屬性，以獲得更流暢嘅開發體驗。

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

### 依賴

#### 喺 CI 強制使用已解析版本

喺 CI 安裝 Swift Package Manager 依賴時，我哋建議使用 `--force-resolved-versions` flag 嚟確保 deterministic builds：

```bash
tuist install --force-resolved-versions
```

呢個 flag 確保依賴會使用 `Package.resolved` 入面鎖定嘅準確版本嚟解析，消除依賴解析中因非確定性引起嘅問題。呢點喺 CI 上尤為重要，因為 reproducible builds 係關鍵。

#### 喺 GitHub Actions 快取依賴安裝 {#dependency-cache-volumes}

對於生成嘅專案，請使用 [tuist/install](https://github.com/tuist/install) 用於安裝 `Package.resolved` 中鎖定嘅依賴，並喺各次執行之間快取佢哋。系統會自動喺 Tuist Runners 使用<.localized_link href="/guides/features/runners/cache-volumes">快取儲存區</.localized_link>，並喺其他 runner 使用 GitHub 嘅快取。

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

對於子目錄中嘅專案，請傳入相對於 checkout 嘅路徑：

```yaml
- uses: tuist/install@v1
  with:
    path: apps/ios
```

請參閱 [action 參考](https://github.com/tuist/install#usage) 以了解其他選項。

### AI 代理編程同 worktree {#agentic-coding-and-worktrees}

編程代理同人類貢獻者愈嚟愈多時並行工作：開發者會保持一個 worktree 開啟嚟審查功能，同時一個或多個代理會喺相鄰嘅 worktree 中迭代佢哋自己嘅分支。幾個專案設定可以令呢個流程順暢好多。

#### 為代理驅動嘅編輯使用可建置資料夾 {#worktrees-buildable-folders}

當代理新增或移除檔案時，任何依賴 `Project.swift` 中檔案清單嘅項目，都需要喺專案再次建置前執行 `tuist generate`。 [可建置資料夾](#buildable-folders) 將呢個責任下放俾 Xcode 嘅同步群組，令檔案樹編輯唔再觸發重新產生。

將呢個同 `generated-projects` <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link>配搭使用，教 AI 代理 Tuist 專案嘅日常工作流程。

#### 唔好為每個 worktree 隔離快取 {#worktrees-shared-cache}

Tuist 遵循 <.localized_link href="/cli/directories">XDG Base Directory Specification</.localized_link>，所以預設情況下，同一部機器上嘅每個 worktree 都會共用 `~/.cache/tuist` 同 `~/.local/state/tuist`。呢個正正係你想要嘅效果：喺一個 worktree 編譯嘅 helper、喺另一個下載嘅 plugin，同埋第三個拉取嘅 module-cache 二進制檔案，全部都可以重用。

跨 worktree 並行執行 `tuist` 指令係安全嘅。除非你特別需要隔離，否則避免將 `TUIST_XDG_CACHE_HOME` 指向 worktree 本機路徑；咁樣做會迫使每個 worktree 重新預熱 helper、plugin 同二進制檔。

#### 為每個 worktree 保留 SwiftPM scratch {#worktrees-swiftpm-scratch}

Swift Package Manager 有自己嘅路徑控制。`--scratch-path` 係可變嘅工作狀態，預設為 `.build`，而 `--cache-path` 係共用快取目錄。當有幾個 worktree 同時運作時，唔應該將呢兩個路徑視為相同。

Tuist 預設嘅 `tuist install` 行為已經將 SwiftPM scratch 保留喺套件目錄下，所以每個 worktree 都有自己嘅 `.build`。保持呢種隔離。單一共用嘅 SwiftPM scratch 目錄可能會混合唔相關分支嘅 checkout、建置中介檔案、plugin、macro 同 lock file。

如果你透過 `tuist install -- ...` 或 `Tuist.swift` 中嘅 `installOptions` 傳遞 SwiftPM 參數，喺想要更快抓取依賴時共用 `--cache-path`，但保持 `--scratch-path` 未設定或將其指向 worktree 本機目錄：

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

如果快取路徑需要隨 Xcode、Swift toolchain 或平台而改變，請使用 wrapper 或 CI 環境變數。避免將共用嘅 `--scratch-path` 提交到儲存庫。

如果依賴狀態只喺一個 worktree 中顯示損壞，請刪除該 worktree 嘅 `.build` 目錄並再次執行 `tuist install`。如果共用嘅 SwiftPM 快取本身喺多個 worktree 中顯得可疑，請喺重新安裝依賴前使用 `swift package purge-cache`。

#### 善用模組快取 {#worktrees-module-cache}

<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link>令平行 worktree 變得切實可行。因為 Tuist 會為每個 target 計算確定性嘅 <.localized_link href="/guides/features/projects/hashing">雜湊值</.localized_link>，所以指向共享大部分歷史嘅兩個分支嘅 worktree 就會命中相同嘅二進制檔案。喺 CI 每次 commit 到 `main` 時執行 `tuist cache`；喺本機，每個 worktree 入面執行 `tuist generate` 會盡可能從快取中提取內容，並只編譯你個分支實際改動咗嘅部分。

如果 worktree 喺你預期快取命中時退回到原始碼建置，請按照 <.localized_link href="/guides/features/projects/hashing#debugging">雜湊除錯步驟</.localized_link>；非確定性雜湊（通常由專案中嘅絕對路徑引起）係最常見嘅原因，並且喺比較兩個 worktree 時會好明顯。

#### 使用 Registry 加快 Swift Package 解析 {#worktrees-registry}

每個 worktree 獨立解析 Swift 套件。喺具有龐大依賴圖嘅專案中，呢個時間會迅速累積。切換到 <.localized_link href="/guides/features/package-registries/swift">Tuist Registry</.localized_link> 可以避免重新複製 git 歷史記錄，並將解析時間從幾分鐘縮短到幾秒。

#### 讓 AI agent 存取專案洞察 {#worktrees-mcp}

當編譯同測試喺多個 worktree 中運行時，AI agent 最有用嘅做法就係分析 *邊啲* 執行出現倒退、邊啲測試不穩定，或者 bundle 大小有咩變化。Tuist 透過 <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 同 <.localized_link href="/guides/features/agentic-coding/skills">Skills</.localized_link> 套件。每個工作流揀一個並堅持使用；同一個任務混合使用兩者往往會導致 AI agent 行為不一致。

## 相關內容 {#related}

閱讀 [Monzo 如何透過 Tuist 保持不斷增長嘅模組化專案一致性](https://tuist.dev/customers/monzo) ，了解團隊大規模採用生成專案嘅經驗。
