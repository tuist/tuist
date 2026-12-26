---
{
  "title": "在 Swift Package 中使用 Tuist",
  "titleTemplate": ":title · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "學習如何在 Swift Package 中使用 Tuist。"
}
---
# 在 Swift Package 中使用 Tuist <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuist 支援使用 `Package.swift` 作為專案的 DSL，並將你的套件目標轉換為原生 Xcode 專案與目標。

> [!WARNING]
> 此功能旨在為開發者提供一種簡便的方法，以評估在 Swift Package 中採用 Tuist 的影響。因此，我們不打算支援所有 Swift Package Manager 功能，也不會將 Tuist 的每個獨特功能（例如 <.localized_link href="/guides/features/projects/code-sharing">專案描述輔助工具</.localized_link> ）引入套件領域。


> [!NOTE]
> **根目錄**
>
> Tuist 指令需要特定的<.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">目錄結構</.localized_link>，其根目錄由 `Tuist` 或 `.git` 目錄識別。


## 在 Swift Package 中使用 Tuist {#using-tuist-with-a-swift-package}

我們將使用 Tuist 搭配 [TootSDK Package](https://github.com/TootSDK/TootSDK) 儲存庫，其中包含一個 Swift Package。我們需要做的第一件事是複製該儲存庫：

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

進入儲存庫目錄後，我們需要安裝 Swift Package Manager 相依性：

```bash
tuist install
```

在底層，`tuist install` 使用 Swift Package Manager 來解析並拉取套件的相依性。
解析完成後，你就可以產生專案：

```bash
tuist generate
```

完成了！你現在有一個原生 Xcode 專案，可以開啟並開始開發。
