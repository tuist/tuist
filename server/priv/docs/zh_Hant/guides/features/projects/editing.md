---
{
  "title": "編輯",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "透過 Xcode 自動完成與建置驗證來編輯 Tuist 專案清單檔。"
}
---
# 編輯 {#editing}

與傳統的 Xcode 專案或 Swift Package 不同，
變更需透過 Xcode 的介面進行，
Tuist 管理的專案則是以 Swift 程式碼定義於 **清單檔**.
如果你熟悉 Swift Package 與 `Package.swift` 檔案，
其做法非常類似。

你可以使用任何文字編輯器來編輯這些檔案，
但我們建議使用 Tuist 提供的工作流程，
`tuist edit`.
此工作流程會建立一個包含所有清單檔的 Xcode 專案，讓你得以編輯並編譯它們。
透過使用 Xcode，
你可以享有 **程式碼自動完成、語法標示及錯誤檢查等所有優勢**.

## 編輯專案 {#edit-the-project}

若要編輯專案，你可以在 Tuist 專案目錄或子目錄中執行以下指令：

```bash
tuist edit
```

此指令會在全域目錄中建立 Xcode 專案，並在 Xcode 中開啟它。
該專案包含一個 `Manifests` 目錄，你可以對其進行建置，以確保所有清單檔皆有效。

> [!NOTE]
> **透過 Glob 解析的清單檔**
>
> `tuist edit` 會使用專案根目錄（包含 `Tuist.swift` 檔案的目錄）中的 glob `**/{Manifest}.swift` 來解析要包含的清單檔。請確保專案根目錄存在有效的 `Tuist.swift`。


### 忽略清單檔 {#ignoring-manifest-files}

如果你的專案子目錄中包含與清單檔同名（例如 `Project.swift`）的 Swift 檔案，且這些檔案並非實際的 Tuist 清單檔，你可以在專案根目錄建立 `.tuistignore` 檔案，將它們從編輯專案中排除。

`.tuistignore` 檔案使用 glob 模式來指定應忽略哪些檔案：

```gitignore
# Ignore all Project.swift files in the Sources directory
Sources/**/Project.swift

# Ignore specific subdirectories
Tests/Fixtures/**/Workspace.swift
```

這在擁有測試固定資料或範例程式碼，且剛好使用與 Tuist 清單檔相同命名慣例時特別有用。

## 編輯與產生工作流程 {#edit-and-generate-workflow}

你可能會注意到，編輯無法在產生的 Xcode 專案中進行。
這是刻意設計，目的是防止產生的專案依賴 Tuist，
確保你未來能輕鬆地從 Tuist 遷移。

在反覆調整專案時，我們建議從終端機工作階段執行 `tuist edit` 以取得用於編輯專案的 Xcode 專案，並使用另一個終端機工作階段來執行 `tuist generate`.
