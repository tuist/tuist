---
{
  "title": "CLI",
  "titleTemplate": ":title · 程式碼 · 貢獻者 · Tuist",
  "description": "貢獻 Tuist CLI。"
}
---
# CLI {#cli}

來源： [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) 及 [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## 用途 {#what-it-is-for}

CLI 係 Tuist 嘅核心。佢負責專案生成、自動化工作流（test、run、graph 同 inspect），並提供連接 Tuist 伺服器嘅介面，支援認證、快取、Insights、Previews、Registry 同選擇性測試等功能。

## 如何貢獻 {#how-to-contribute}

### 系統需求 {#requirements}

- macOS 14.0+
- Xcode 26+

### 本機設定 {#set-up-locally}

- 複製儲存庫： `git clone git@github.com:tuist/tuist.git`
- 透過 [官方安裝腳本](https://mise.jdx.dev/getting-started.html) （非 Homebrew）並執行 `mise install`
- 安裝 Tuist 相依性： `tuist install`
- 產生工作區： `tuist generate`

產生嘅專案會自動開啟。如果之後需要重新開啟，請執行 `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> 如果你嘗試使用 `xed .`，佢會開啟套件，而唔係 Tuist 產生嘅工作區。請使用 `Tuist.xcworkspace`.


### 執行 Tuist {#run-tuist}

#### 從 Xcode {#from-xcode}

編輯 `tuist` scheme 並設定參數如 `generate --no-open`。將工作目錄設定為專案根目錄（或使用 `--path`).

> [!WARNING]
> **ProjectDescription 編譯**
>
> CLI 依賴 `ProjectDescription` 編譯。如果無法執行，請先編譯 `Tuist-Workspace` scheme。


#### 從終端機 {#from-the-terminal}

首先產生 workspace：

```bash
tuist generate --no-open
```

然後編譯 `tuist` 可執行檔，並用 Xcode 編譯，然後從 DerivedData 執行：

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

或者透過 Swift Package Manager：

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
