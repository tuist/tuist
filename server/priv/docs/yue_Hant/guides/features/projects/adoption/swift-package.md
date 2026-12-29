---
{
  "title": "喺 Swift Package 使用 Tuist",
  "titleTemplate": ":title · 採用 · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何喺 Swift Package 使用 Tuist。"
}
---
# 喺 Swift Package 使用 Tuist <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuist 支援使用 `Package.swift` 作為你專案嘅 DSL，並會將 package targets 轉換成原生 Xcode 專案同 targets。

> [!WARNING]
> 呢個功能嘅目的係為開發者提供一個簡單嘅方法，去評估喺 Swift Packages 採用 Tuist 嘅影響。因此，我哋唔打算支援所有 Swift Package Manager 功能，亦唔會將 Tuist 嘅所有獨特功能例如 <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link> 帶入 packages 世界。


> [!NOTE]
> **根目錄**
>
> Tuist 指令需要特定嘅<.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">目錄結構</.localized_link>，其根目錄由 `Tuist` 或 `.git` 目錄識別。


## 喺 Swift Package 使用 Tuist {#using-tuist-with-a-swift-package}

我哋將會使用 Tuist 配合 [TootSDK Package](https://github.com/TootSDK/TootSDK) 儲存庫，入面包含一個 Swift Package。我哋首先要做嘅係 clone 呢個儲存庫：

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

進入儲存庫目錄後，我哋需要安裝 Swift Package Manager 嘅依賴：

```bash
tuist install
```

實際上，`tuist install` 會使用 Swift Package Manager 嚟解析同拉取 package 嘅依賴。
解析完成後，你就可以生成專案：

```bash
tuist generate
```

搞掂！你而家有一個原生 Xcode 專案，可以打開並開始開發。
