---
{
  "title": "Xcode 测试洞察",
  "titleTemplate": ":title · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 测试洞察追踪 Xcode 测试分析数据，识别缓慢和不稳定的测试。"
}
---
# Xcode 测试洞察 {#xcode-test-insights}

Tuist 测试洞察为你提供 Xcode 测试分析数据，帮助你通过识别缓慢的测试或快速了解失败的 CI 运行来监控测试套件的健康状况。随着测试套件的增长，发现测试逐渐变慢或间歇性失败等趋势会变得越来越困难。Tuist 测试洞察为你提供所需的可见性，以维护一个快速且可靠的测试套件。

借助测试洞察，你可以解答以下问题：
- 我的测试变慢了吗？哪些测试变慢了？
- 哪些测试不稳定且需要关注？
- 为什么我的 CI 运行失败了？

## 设置 {#setup}

要开始追踪测试，你可以利用 `tuist inspect test` 命令，将其添加到 scheme 的测试后置操作中：

![用于检查测试的后置操作](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

如果你使用的是 [Mise](https://mise.jdx.dev/)，你的脚本需要在后置操作环境中激活 `tuist`：
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Mise 与项目路径**
>
> 你的环境中的 `PATH` 环境变量不会被 scheme 后置操作继承，因此你必须使用 Mise 的绝对路径，
> 这取决于你安装 Mise 的方式。此外，不要忘记从项目中的 target 继承构建设置，以便你可以
> 从 $SRCROOT 指向的目录运行 Mise。

只要你登录了 Tuist 账户，你的测试运行就会被追踪。你可以在 Tuist 仪表盘中访问测试洞察，并查看它们随时间的变化情况：

![包含测试洞察的仪表盘](/images/guides/features/build-insights/tests-dashboard.png)

除了整体趋势，你还可以深入查看每个单独的测试，例如在 CI 上调试失败或缓慢的测试时：

![测试详情](/images/guides/features/build-insights/test-detail.png)

## 生成的项目 {#generated-projects}

> [!NOTE]
> 自动生成的 scheme 会自动包含 `tuist inspect test` 后置操作。
>
> 如果你不想在自动生成的 scheme 中追踪测试洞察，请使用 [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) 生成选项来禁用它们。

如果你使用的是带有自定义 scheme 的生成项目，可以为测试洞察设置后置操作：

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

如果你没有使用 Mise，你的脚本可以简化为：

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## 持续集成 {#continuous-integration}

要在 CI 上追踪测试洞察，你需要确保你的 CI 已<.localized_link href="/guides/server/authentication#continuous-integration">通过身份验证</.localized_link>.

此外，你还需要执行以下操作之一：
- 在调用 `xcodebuild` 操作时使用 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 命令。
- 将 `-resultBundlePath` 添加到你的 `xcodebuild` 调用中。

当 `xcodebuild` 在没有 `-resultBundlePath` 的情况下测试你的项目时，不会生成所需的 result bundle 文件。`tuist inspect test` 后置操作需要这些文件来分析你的测试。

### Git 历史记录 {#git-history}

在 CI 上，Tuist 还会上传 checkout 的提交历史记录：commit SHA、它们的父提交、提交日期，以及运行所在的分支和其 pull request 的基础分支。不会上传任何文件内容、提交信息或作者。这能让 Tuist 知道哪些提交进入了你的默认分支，例如合并队列测试过的提交。Tuist 会读取 checkout 已有的历史记录，如果 checkout 没有基础分支，则会向远程请求其最新提交（`git ls-remote`）。在代码覆盖率之外，它不会获取历史记录。在包含代码覆盖率的情况下，浅层 checkout 会被加深（不包含文件内容），以找到 pull request 的分支点并获取 Tuist 已有的提交，从而确保永远不会在没有父提交的情况下上传某个提交。

| 变量 | 效果 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 不读取或上传任何 Git 历史记录。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 仅读取检出内容，不与远程仓库通信。 |
| `TUIST_GIT_BRANCH=<branch>` | 指定当前运行的分支，优先级高于 CI 提供商和检出配置中的设置。对于 Tuist 无法识别且仅检出 commit 而非 branch 的 CI 系统，请设置此项，否则这些运行将缺失分支信息。 |
