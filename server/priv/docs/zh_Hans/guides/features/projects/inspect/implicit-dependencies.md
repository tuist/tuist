---
{
  "title": "隐式导入",
  "titleTemplate": ":title · 检查 · 项目 · 功能 · 指南 · Tuist",
  "description": "了解如何使用 Tuist 查找隐式导入。"
}
---
# 隐式导入 {#implicit-imports}

为了降低使用原生 Xcode 项目维护 Xcode 项目图的复杂性，Apple 在设计构建系统时允许隐式定义依赖。这意味着，例如一个 App 可以依赖某个 framework，即使没有显式声明该依赖。在规模较小时这没有问题，但随着项目图复杂度的增加，隐式依赖可能会导致增量构建不可靠，或者影响预览和代码补全等编辑器功能。

问题在于，你无法阻止隐式依赖的产生。任何开发者都可以在 Swift 代码中添加 `import` 语句，从而创建隐式依赖。这时 Tuist 就派上用场了。Tuist 提供了一条命令，通过静态分析项目中的代码来检查隐式依赖。以下命令将输出项目的隐式依赖：

```bash
tuist inspect dependencies --only implicit
```

如果该命令检测到任何隐式导入，它将以非零退出码退出。

> [!TIP]
> **在 CI 中验证**
>
> 我们强烈建议每次向上游推送新代码时，都将此命令作为<.localized_link href="/guides/integrations/continuous-integration">持续集成</.localized_link>命令的一部分运行。


> [!WARNING]
> **无法检测所有隐式情况**
>
> 由于 Tuist 依赖静态代码分析来检测隐式依赖，因此可能无法捕获所有情况。例如，Tuist 无法理解代码中通过编译器指令进行的条件导入。

