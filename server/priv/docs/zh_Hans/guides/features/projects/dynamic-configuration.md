---
{
  "title": "动态配置",
  "titleTemplate": ":title · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何使用环境变量动态配置项目。"
}
---
# 动态配置 {#dynamic-configuration}

在某些场景下，你可能需要在生成时动态配置项目。例如，你可能希望根据项目生成时的环境来更改应用名称、Bundle ID 或部署目标。Tuist 支持通过环境变量来实现这一点，这些变量可以从 manifest 文件中访问。

## 通过环境变量进行配置 {#configuration-through-environment-variables}

Tuist 允许通过环境变量传递配置，这些变量可以从 manifest 文件中访问。例如：

```bash
TUIST_APP_NAME=MyApp tuist generate
```

如果要传递多个环境变量，只需用空格将它们分隔开。例如：

```bash
TUIST_APP_NAME=MyApp TUIST_APP_LOCALE=pl tuist generate
```

## 从 manifest 中读取环境变量 {#reading-the-environment-variables-from-manifests}

可以使用 [`Environment`](https://projectdescription.tuist.dev/documentation/projectdescription/environment) 类型来访问变量。任何遵循 `TUIST_XXX` 命名约定并在环境中定义或在运行命令时传递给 Tuist 的变量，都可以通过 `Environment` 类型访问。访问器使用不带 `TUIST_` 前缀的驼峰命名变量名，因此 `TUIST_APP_NAME` 会被读取为 `Environment.appName`，`TUIST_ENABLE_ANALYTICS` 会被读取为 `Environment.enableAnalytics`。要检查 manifest 是否在 CI 上求值，请使用布尔值 `Environment.isCI`。以下示例读取 `TUIST_APP_NAME`:

```swift
func appName() -> String {
    if case let .string(environmentAppName) = Environment.appName {
        return environmentAppName
    } else {
        return "MyApp"
    }
}
```

访问变量会返回一个 `Environment.Value?` 类型的实例，它可以是以下任意值：

| 枚举值 | 描述 |
| --- | --- |
| `.string(String)` | 当变量表示字符串时使用。 |

你也可以使用下方定义的任一辅助方法来获取字符串或布尔类型的 `Environment` 变量，这些方法需要传入一个默认值以确保用户每次都能获得一致的结果。这避免了定义上方 appName() 函数的需要。

::: code-group

```swift [String]
Environment.appName.getString(default: "MyApp")
```

```swift [Boolean]
Environment.enableAnalytics.getBoolean(default: false)
```
<!-- -->
:::

## 向 manifest 转发额外的环境变量 {#forwarding-additional-environment-variables-to-manifests}

默认情况下，只有以 `TUIST_` 为前缀的变量，以及 `CI` 和 `DEVELOPER_DIR`，会被转发到对 `Project.swift` 进行求值的子进程, `Workspace.swift`, `Package.swift` 以及项目描述辅助工具。这保持了生成的确定性，并防止不相关的 shell 或 CI 变量使 manifest 缓存失效。

当 manifest 需要读取不受你控制的变量时（例如，已经读取了 `OPENSWIFTUI_LIBRARY_TYPE` 的第三方 `Package.swift`），请在生成选项的 `manifestEnvironment` 中通过 `Tuist.swift` 声明它们。每个条目要么是字面量名称，要么是以 `*` 结尾的名称以进行前缀匹配：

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

列出的变量会参与 manifest 缓存哈希计算，因此其值的变化会按预期使缓存失效。未列出的变量对 manifest 求值保持隐藏。
