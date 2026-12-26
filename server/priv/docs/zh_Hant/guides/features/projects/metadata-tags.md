---
{
  "title": "中繼資料標籤",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何使用目標中繼資料標籤來組織並專注於專案的特定部分"
}
---
# 中繼資料標籤 {#metadata-tags}

隨著專案規模和複雜度的增加，同時處理整個程式碼庫可能會變得很沒效率。Tuist 提供 **中繼資料標籤** 作為一種將目標組織成邏輯群組，並在開發期間專注於專案特定部分的方法。

## 什麼是中繼資料標籤？ {#what-are-metadata-tags}

中繼資料標籤是可以附加到專案中目標的字串標籤。它們作為標記，讓你能夠：

- **將相關目標分組** - 為屬於相同功能、團隊或架構層級的目標加上標籤
- **聚焦工作區** - 產生僅包含具有特定標籤目標的專案
- **最佳化工作流程** - 處理特定功能，而無需載入程式碼庫中不相關的部分
- **選擇要保留為來源的目標** - 選擇在快取時要保留為來源的目標群組

標籤是透過目標上的 `metadata` 屬性來定義，並儲存為字串陣列。

## 定義中繼資料標籤 {#defining-metadata-tags}

你可以將標籤新增至專案資訊清單中的任何目標：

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

## 聚焦已加標籤的目標 {#focusing-on-tagged-targets}

為目標加上標籤後，你可以使用 `tuist generate` 指令來建立一個聚焦的專案，該專案僅包含特定目標：

### 依標籤聚焦

使用 `tag:` 前綴來產生包含所有符合特定標籤目標的專案：

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### 依名稱聚焦

你也可以依名稱聚焦特定目標：

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### 聚焦的運作方式

當你聚焦於目標時：

1. **包含的目標** - 符合你查詢的目標會包含在產生的專案中
2. **相依性** - 聚焦目標的所有相依性會自動包含在內
3. **測試目標** - 包含聚焦目標的測試目標
4. **排除** - 所有其他目標都會從工作區中排除

這代表你會獲得一個更小、更易於管理的工作區，其中僅包含開發功能所需的內容。

## 標籤命名慣例 {#tag-naming-conventions}

雖然你可以使用任何字串作為標籤，但遵循一致的命名慣例有助於保持標籤井然有序：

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

使用如 `feature:` 的前綴, `team:` 或 `layer:`，可以更容易了解每個標籤的用途並避免命名衝突。

## 系統標籤 {#system-tags}

Tuist 使用 `tuist:` 前綴來表示系統管理的標籤。這些標籤由 Tuist 自動套用，並可用於快取設定檔中，以針對特定類型的生成內容。

### 可用的系統標籤

| 標籤 | 說明 |
| --- | --- |
| `tuist:synthesized` | 套用於 Tuist 為靜態函式庫和靜態框架中的資源處理所建立的合成 bundle 目標。這些 bundle 出於歷史原因而存在，用於提供資源存取 API。 |

### 在快取設定檔中使用系統標籤

你可以在快取設定檔中使用系統標籤來包含或排除合成目標：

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

> [!TIP]
> **合成 bundle 會繼承父項標籤**
>
> 合成 bundle 目標除了接收 `tuist:synthesized` 標籤外，還會繼承其父項目標的所有標籤。這表示如果你將靜態函式庫標記為 `feature:auth`，其合成的資源 bundle 將同時擁有 `feature:auth` 和 `tuist:synthesized` 標籤。


## 在專案描述 helper 中使用標籤 {#using-tags-with-helpers}

你可以利用<.localized_link href="/guides/features/projects/code-sharing">專案描述 helper</.localized_link>來標準化標籤在專案中的套用方式：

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

然後在你的 manifest 中使用它：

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

## 使用中繼資料標籤的好處 {#benefits}

### 改善開發體驗

透過專注於專案的特定部分，你可以：

- **縮減 Xcode 專案大小** - 使用較小的專案，開啟和瀏覽速度更快
- **加快建置速度** - 僅建置目前工作所需的內容
- **提升專注度** - 避免無關程式碼的干擾
- **最佳化索引** - Xcode 索引的程式碼減少，使自動完成功能更快

### 更佳的專案組織

標籤提供了一種靈活的方式來組織你的程式碼庫：

- **多個維度** - 依功能、團隊、層級、平台或任何其他維度標記目標
- **無需變更結構** - 新增組織結構而不變更目錄配置
- **跨領域關注點** - 單一目標可以屬於多個邏輯群組

### 與快取整合

中繼資料標籤可與 <.localized_link href="/guides/features/cache">Tuist 的快取功能</.localized_link>無縫整合:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## 最佳實務 {#best-practices}

1. **從簡單開始** - 從單一的標記維度（例如功能）開始，並視需要擴充
2. **保持一致性** - 在所有 manifest 中使用相同的命名慣例
3. **記錄你的標籤** - 在專案文件中保留可用標籤及其意義的清單
4. **使用輔助工具** - 利用專案描述輔助工具標準化標籤套用
5. **定期檢閱** - 隨著專案發展，檢視並更新標籤策略

## 相關功能 {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">程式碼共享</.localized_link> - 使用專案描述輔助工具標準化標籤用法
- <.localized_link href="/guides/features/cache">快取</.localized_link> - 結合標籤與快取功能以達到最佳建置效能
- <.localized_link href="/guides/features/selective-testing">選擇性測試</.localized_link> - 僅針對變更的目標執行測試
