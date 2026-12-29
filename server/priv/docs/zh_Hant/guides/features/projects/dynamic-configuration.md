---
{
  "title": "動態設定",
  "titleTemplate": ":title · 專案 · 功能 · 指南 · Tuist",
  "description": "學習如何使用環境變數動態設定專案。"
}
---
# 動態設定 {#dynamic-configuration}

在某些情境下，你可能需要在生成專案時進行動態設定。例如，你可能希望根據專案生成的環境，變更應用程式名稱、Bundle ID 或部署目標。Tuist 透過環境變數支援此功能，這些變數可從 manifest 檔案中存取。

## 透過環境變數進行設定 {#configuration-through-environment-variables}

Tuist 允許透過環境變數傳遞設定，這些變數可從 manifest 檔案中存取。例如：

```bash
TUIST_APP_NAME=MyApp tuist generate
```

若要傳遞多個環境變數，只需用空格分隔即可。例如：

```bash
TUIST_APP_NAME=MyApp TUIST_APP_LOCALE=pl tuist generate
```

## 從 manifest 讀取環境變數 {#reading-the-environment-variables-from-manifests}

變數可透過  [`Environment`](https://projectdescription.tuist.dev/documentation/projectdescription/environment)  型別。任何遵循 `TUIST_XXX` 慣例並在環境中定義或在執行命令時傳遞給 Tuist 的變數，都可以使用 `Environment` 型別來存取。存取器使用不帶 `TUIST_` 前綴的駝峰命名變數名稱，因此 `TUIST_APP_NAME` 會讀取為 `Environment.appName`，而 `TUIST_ENABLE_ANALYTICS` 則讀取為 `Environment.enableAnalytics`。若要檢查 manifest 是否在 CI 上進行評估，請使用 `Environment.isCI` 布林值。以下範例讀取 `TUIST_APP_NAME`:

```swift
func appName() -> String {
    if case let .string(environmentAppName) = Environment.appName {
        return environmentAppName
    } else {
        return "MyApp"
    }
}
```

存取變數會回傳 `Environment.Value?` 型別的實例，其可為以下任何值：

| 案例 | 說明 |
| --- | --- |
| `.string(String)` | 當變數代表字串時使用。 |

你也可以使用下方定義的任一輔助方法來取得字串或布林值的 `Environment` 變數，這些方法需要傳入預設值，以確保使用者每次都能獲得一致的結果。這樣就能避免需要定義上方提到的 appName() 函式。

::: code-group

```swift [String]
Environment.appName.getString(default: "MyApp")
```

```swift [Boolean]
Environment.enableAnalytics.getBoolean(default: false)
```
<!-- -->
:::

## 將額外的環境變數轉發至 manifest {#forwarding-additional-environment-variables-to-manifests}

預設情況下，僅有以 `TUIST_` 為前綴的變數，加上 `CI` 和 `DEVELOPER_DIR`，會被轉發至評估 `Project.swift` 的子行程, `Workspace.swift`, 、`Package.swift` 以及專案描述輔助程式。這能確保生成過程具備確定性，並防止不相關的 shell 或 CI 變數使 manifest 快取失效。

當 manifest 需要讀取不受你控制的變數時（例如，已經讀取 `OPENSWIFTUI_LIBRARY_TYPE` 的第三方 `Package.swift`），請在 `Tuist.swift` 中透過生成選項的 `manifestEnvironment` 來宣告它們。每個項目可以是字面名稱，或是以 `*` 結尾的名稱以進行前綴比對：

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

列出的變數會參與 manifest 快取的雜湊計算，因此其值的變更會如預期般使快取失效。未列出的變數在 manifest 評估期間則保持隱藏。
