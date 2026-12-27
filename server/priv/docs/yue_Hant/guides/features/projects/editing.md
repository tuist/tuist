---
{
  "title": "編輯",
  "titleTemplate": ":title · 項目 · 功能 · 指南 · Tuist",
  "description": "利用 Xcode 自動完成同構建驗證，編輯 Tuist 項目 manifest 檔案。"
}
---
# 編輯 {#editing}

唔同傳統嘅 Xcode 項目或 Swift Packages，
透過 Xcode UI 進行修改，
Tuist 管理嘅項目係用 Swift 代碼定義，並包含喺 **manifest 檔案**.
如果你熟悉 Swift Packages 同 `Package.swift` 檔案，
做法非常相似。

你可以用任何文字編輯器修改呢啲檔案，
但我哋建議使用 Tuist 提供嘅工作流程，
`tuist edit`.
呢個工作流程會建立一個包含所有 manifest 檔案嘅 Xcode 項目，並允許你編輯同編譯佢哋。
藉助 Xcode，
你可以享有所有 **代碼自動完成、語法高亮同錯誤檢查嘅好處**.

## 編輯項目 {#edit-the-project}

要編輯你嘅項目，可以喺 Tuist 項目目錄或子目錄入面執行以下指令：

```bash
tuist edit
```

呢個指令會喺全域目錄建立一個 Xcode 項目，並喺 Xcode 入面開啟佢。
個項目包含一個 `Manifests` 目錄，你可以構建佢嚟確保所有 manifest 都係有效嘅。

> [!NOTE]
> **Glob 解析嘅 manifest**
>
> `tuist edit` 會使用項目根目錄（即包含 `Tuist.swift` 檔案嘅目錄）嘅 glob `**/{Manifest}.swift` 嚟解析要包含嘅 manifest。請確保項目根目錄有有效嘅 `Tuist.swift`。


### 忽略 manifest 檔案 {#ignoring-manifest-files}

如果你嘅項目喺子目錄入面包含同 manifest 檔案同名（例如 `Project.swift`）但唔係真正 Tuist manifest 嘅 Swift 檔案，你可以喺項目根目錄建立 `.tuistignore` 檔案，將佢哋從編輯項目中排除。

`.tuistignore` 檔案使用 glob 模式嚟指定邊啲檔案應該被忽略：

```gitignore
# Ignore all Project.swift files in the Sources directory
Sources/**/Project.swift

# Ignore specific subdirectories
Tests/Fixtures/**/Workspace.swift
```

當你嘅測試 fixtures 或範例代碼啱啱好用到同 Tuist manifest 檔案一樣嘅命名慣例時，呢個功能特別有用。

## 編輯同生成工作流程 {#edit-and-generate-workflow}

你可能會留意到，編輯工作唔可以喺生成嘅 Xcode 項目入面進行。
呢個係設計使然，為咗防止生成嘅項目依賴 Tuist，
確保你將來可以輕鬆地從 Tuist 遷移。

喺迭代項目時，我哋建議喺終端機 session 執行 `tuist edit` 嚟獲取用於編輯項目嘅 Xcode 項目，並用另一個終端機 session 執行 `tuist generate`.
