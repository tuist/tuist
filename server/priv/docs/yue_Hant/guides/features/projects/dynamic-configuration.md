---
{
  "title": "動態設定",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "了解如何使用環境變數動態設定你的專案。"
}
---
# 動態設定 {#dynamic-configuration}

喺某啲情況下，你可能需要喺生成專案時進行動態設定。例如，你可能想根據生成專案嘅環境，更改應用程式名稱、Bundle Identifier 或部署目標。Tuist 透過環境變數支援呢個功能，你可以喺 manifest 檔案入面讀取呢啲變數。

## 透過環境變數進行設定 {#configuration-through-environment-variables}

Tuist 允許透過環境變數傳遞設定，呢啲變數可以喺 manifest 檔案入面讀取。例如：

```bash
TUIST_APP_NAME=MyApp tuist generate
```

如果你想傳遞多個環境變數，只需要用空格分隔佢哋。例如：

```bash
TUIST_APP_NAME=MyApp TUIST_APP_LOCALE=pl tuist generate
```

## 從 manifest 讀取環境變數 {#reading-the-environment-variables-from-manifests}

變數可以透過  [`Environment`](https://projectdescription.tuist.dev/documentation/projectdescription/environment)  類型讀取。任何遵循 `TUIST_XXX` 慣例嘅變數，無論係喺環境入面定義定係喺執行指令時傳遞畀 Tuist，都可以透過 `Environment` 類型讀取。存取器會使用駝峰命名嘅變數名稱，並移除 `TUIST_` 前綴，所以 `TUIST_APP_NAME` 會讀取為 `Environment.appName`，而 `TUIST_ENABLE_ANALYTICS` 則讀取為 `Environment.enableAnalytics`。要檢查 manifest 係咪喺 CI 上評估，可以使用 `Environment.isCI` 布林值。以下例子讀取 `TUIST_APP_NAME`:

```swift
func appName() -> String {
    if case let .string(environmentAppName) = Environment.appName {
        return environmentAppName
    } else {
        return "MyApp"
    }
}
```

讀取變數會返回 `Environment.Value?` 類型嘅實例，佢可以係以下任何值：

| 情況 | 描述 |
| --- | --- |
| `.string(String)` | 當變數代表字串時使用。 |

你亦可以使用以下定義嘅其中一個輔助方法，嚟提取字串或布林值 `Environment` 變數，呢啲方法需要傳入預設值，以確保用戶每次都能獲得一致嘅結果。咁樣就唔使再定義上面提到嘅 appName() 函數。

::: code-group

```swift [String]
Environment.appName.getString(default: "MyApp")
```

```swift [Boolean]
Environment.enableAnalytics.getBoolean(default: false)
```
<!-- -->
:::

## 將額外環境變數轉發至 manifest {#forwarding-additional-environment-variables-to-manifests}

預設情況下，只有以 `TUIST_` 為前綴嘅變數，加上 `CI` 同 `DEVELOPER_DIR`，先會被轉發至評估 `Project.swift` 嘅子程序, `Workspace.swift`, `Package.swift` 同專案描述輔助函數嘅子程序。呢樣可以保持生成嘅確定性，並防止無關嘅 shell 或 CI 變數令 manifest 快取失效。

當 manifest 需要讀取你無法控制嘅變數時（例如，已經讀取咗 `OPENSWIFTUI_LIBRARY_TYPE` 嘅第三方 `Package.swift`），你可以喺生成選項嘅 `manifestEnvironment` 入面，透過 `Tuist.swift` 宣告呢啲變數。每個項目都可以係字面名稱，或者係以 `*` 結尾嘅名稱以進行前綴配對：

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            manifestEnvironment: [
                "OPENSWIFTUI_*",
                "MY_VAR",
            ]
        )
    )
)
```

列出嘅變數會參與 manifest 快取嘅雜湊計算，因此佢哋嘅值發生變化時，會如預期咁令快取失效。冇列出嘅變數喺 manifest 評估時會保持隱藏。
