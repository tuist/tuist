---
{
  "title": "Xcode 构建洞察",
  "titleTemplate": ":title · 构建洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 仪表盘中跟踪 Xcode 构建分析数据，监控本地和 CI 构建性能。"
}
---
# Xcode 构建洞察 {#xcode-build-insights}

在大型项目中工作不应需要反复重新构建相同的代码。Tuist 构建洞察让你能够跟踪构建分析数据，从而在本地和 CI 构建时间成为瓶颈之前发现趋势。

构建洞察由 `tuist inspect build` 命令驱动，通常添加到 scheme 的后置操作中。

要开始跟踪本地构建时间，你可以利用 `tuist inspect build` 命令，将其添加到 scheme 的后置操作中：

![用于检查构建的后置操作](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> 将“Provide build settings from”字段设置为可执行文件或主构建目标，以捕获构建配置。

> [!NOTE]
> 构建失败时不会执行 scheme 的后置操作。
>
> 在这种情况下，你可以通过将 `runPostActionsOnFailure` 设置为 `YES` ，作用于 `<BuildAction>` scheme 的 `.xcscheme` 文件中的元素：
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

对于 [Mise](https://mise.jdx.dev/)，请在 `tuist` 后置操作环境中激活：

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Mise 路径解析**
>
> 你的环境 `PATH` 不会被 scheme 后置操作继承，因此请使用 Mise 的绝对路径。这取决于你安装 Mise 的方式。构建设置应从目标继承，以便 `mise` 可以从 `$SRCROOT`.

对于 [Homebrew](https://brew.sh/)，请将 Homebrew 路径添加到后置操作环境中：

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

登录后，本地构建将被跟踪并可在 Tuist 仪表盘中查看：

> [!TIP]
> 要快速访问仪表盘，请从 CLI 运行 `tuist project show --web` 。

![包含构建洞察的仪表盘](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
