---
{
  "title": "元數據標籤",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何使用目標元數據標籤嚟整理同專注於專案嘅特定部分"
}
---
# 元數據標籤 {#metadata-tags}

隨住專案規模同複雜度增加，一次過處理成個 codebase 會變得冇效率。Tuist 提供 **元數據標籤** 嚟將目標分組為邏輯群組，並喺開發期間專注於專案嘅特定部分。

## 咩係元數據標籤？ {#what-are-metadata-tags}

元數據標籤係你可以附加到專案目標嘅字串標籤。佢哋作為標記，允許你：

- **將相關目標分組** - 標記屬於同一功能、團隊或架構層嘅目標
- **聚焦你嘅工作區** - 生成只包含具有特定標籤嘅目標嘅專案
- **優化你嘅工作流程** - 處理特定功能而唔使載入 codebase 中唔相關嘅部分
- **選擇保留為原始碼嘅目標** - 選擇喺快取時你想保留為原始碼嘅目標群組

標籤係使用目標上嘅 `metadata` 屬性嚟定義，並儲存為字串陣列。

## 定義元數據標籤 {#defining-metadata-tags}

你可以將標籤新增到專案 manifest 入面嘅任何目標：

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "Authentication",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.authentication",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:auth", "team:identity"])
        ),
        .target(
            name: "Payment",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.payment",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:payment", "team:commerce"])
        ),
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "com.example.app",
            sources: ["Sources/**"],
            dependencies: [
                .target(name: "Authentication"),
                .target(name: "Payment")
            ]
        )
    ]
)
```

## 聚焦已加標籤嘅目標 {#focusing-on-tagged-targets}

一旦你為目標加上標籤，就可以使用 `tuist generate` 指令嚟建立一個聚焦專案，只包含特定目標：

### 按標籤聚焦

使用 `tag:` 前綴嚟生成包含所有符合特定標籤嘅目標嘅專案：

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### 按名稱聚焦

你亦可以按名稱聚焦特定目標：

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### 聚焦嘅運作方式

當你聚焦目標時：

1. **包含嘅目標** - 符合你查詢嘅目標會包含喺生成嘅專案中
2. **相依性** - 聚焦目標嘅所有相依性會自動包含
3. **測試目標** - 聚焦目標嘅測試目標會包含喺內
4. **排除** - 所有其他目標會從工作區中排除

呢個意思係你會得到一個更小、更易管理嘅工作區，只包含你處理功能所需嘅內容。

## 標籤命名慣例 {#tag-naming-conventions}

雖然你可以使用任何字串作為標籤，但遵循一致嘅命名慣例有助保持標籤整齊：

```swift
// Organize by feature
metadata: .metadata(tags: ["feature:authentication", "feature:payment"])

// Organize by team ownership
metadata: .metadata(tags: ["team:identity", "team:commerce"])

// Organize by architectural layer
metadata: .metadata(tags: ["layer:ui", "layer:business", "layer:data"])

// Organize by platform
metadata: .metadata(tags: ["platform:ios", "platform:macos"])

// Combine multiple dimensions
metadata: .metadata(tags: ["feature:auth", "team:identity", "layer:ui"])
```

使用 `feature:` 等前綴, `team:` 或 `layer:` 令每個標籤嘅用途更易理解，並避免命名衝突。

## 系統標籤 {#system-tags}

Tuist 使用 `tuist:` 前綴嚟標記系統管理嘅標籤。呢啲標籤會由 Tuist 自動套用，並且可以用喺快取設定入面，嚟針對特定類型嘅生成內容。

### 可用嘅系統標籤

| 標籤 | 描述 |
| --- | --- |
| `tuist:synthesized` | 套用喺 Tuist 為靜態函式庫同靜態框架嘅資源處理而建立嘅合成 bundle target 上。呢啲 bundle 基於歷史原因而存在，用嚟提供資源存取 API。 |

### 喺快取設定中使用系統標籤

你可以喺快取設定入面使用系統標籤，嚟包含或排除合成 target：

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        cacheOptions: .options(
            profiles: .profiles(
                [
                    "development": .profile(
                        .onlyExternal,
                        and: ["tag:tuist:synthesized"]  // Also cache synthesized bundles
                    )
                ],
                default: .onlyExternal
            )
        )
    )
)
```

> [提示]
> **合成 bundle 會繼承父項標籤**
>
> 合成 bundle target 除咗會獲得 `tuist:synthesized` 標籤外，仲會繼承佢父項 target 嘅所有標籤。呢個意思係，如果你用 `feature:auth` 標記一個靜態函式庫，佢嘅合成資源 bundle 就會同時擁有 `feature:auth` 同 `tuist:synthesized` 標籤。


## 喺專案描述 helper 中使用標籤 {#using-tags-with-helpers}

你可以利用 <.localized_link href="/guides/features/projects/code-sharing">專案描述 helper</.localized_link> 嚟標準化標籤喺你專案中嘅套用方式：

```swift
// Tuist/ProjectDescriptionHelpers/Project+Templates.swift
import ProjectDescription

extension Target {
    public static func feature(
        name: String,
        team: String,
        dependencies: [TargetDependency] = []
    ) -> Target {
        .target(
            name: name,
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.\(name.lowercased())",
            sources: ["Sources/**"],
            dependencies: dependencies,
            metadata: .metadata(tags: [
                "feature:\(name.lowercased())",
                "team:\(team.lowercased())"
            ])
        )
    }
}
```

然後喺你嘅 manifest 入面使用佢：

```swift
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
    name: "Features",
    targets: [
        .feature(name: "Authentication", team: "Identity"),
        .feature(name: "Payment", team: "Commerce"),
    ]
)
```

## 使用元數據標籤嘅好處 {#benefits}

### 提升開發體驗

透過專注喺專案嘅特定部分，你可以：

- **縮減 Xcode 專案大小** - 處理較細嘅專案，開啟同瀏覽速度更快
- **加快編譯速度** - 只編譯你目前工作所需嘅內容
- **提升專注度** - 避免被無關嘅程式碼分心
- **最佳化索引** - Xcode 索引嘅程式碼更少，令自動完成功能更快

### 更佳嘅專案組織

標籤提供咗一種靈活嘅方式嚟組織你嘅程式碼庫：

- **多個維度** - 按功能、團隊、層級、平台或任何其他維度嚟標記 target
- **無需更改結構** - 新增組織結構而無需更改目錄佈局
- **跨領域關注點** - 單一 target 可以屬於多個邏輯群組

### 與快取整合

元數據標籤可以同 <.localized_link href="/guides/features/cache">Tuist 嘅快取功能</.localized_link>無縫整合:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## 最佳做法 {#best-practices}

1. **由簡單開始** - 從單一標記維度（例如功能）開始，然後按需擴展
2. **保持一致** - 喺所有 manifest 入面使用相同嘅命名慣例
3. **記錄你嘅標籤** - 喺專案文件入面，保留一份可用標籤同其意義嘅清單
4. **使用輔助工具** - 利用專案描述輔助工具標準化標籤套用方式
5. **定期檢討** - 隨住專案發展，定期檢討並更新標籤策略

## 相關功能 {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">程式碼共用</.localized_link> - 使用專案描述輔助工具標準化標籤用法
- <.localized_link href="/guides/features/cache">快取</.localized_link> - 結合標籤與快取功能，達致最佳建置效能
- <.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link> - 僅針對變更嘅 target 執行測試
