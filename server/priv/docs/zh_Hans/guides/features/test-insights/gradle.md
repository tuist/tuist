---
{
  "title": "Gradle 测试洞察",
  "titleTemplate": ":title · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 仪表板中跟踪 Gradle 测试分析数据，以监控测试性能。"
}
---
# Gradle 测试洞察 {#gradle-test-insights}

> [!IMPORTANT]
> **前提条件**
>
> - 已应用 `dev.tuist` Gradle 插件，如 <.localized_link href="/guides/get-started/gradle-project">Gradle 项目入门</.localized_link> 中所述。.

Tuist 的 Gradle 插件会在每次测试任务执行后自动上传测试结果，让你可以直接在 Tuist 仪表板中了解测试性能和不稳定测试的情况。

应用插件后，测试洞察数据会自动收集，无需额外配置。

你可以在 Tuist 仪表板中访问测试洞察数据，并查看它们随时间的变化：

![包含测试洞察的仪表板](/images/guides/features/build-insights/tests-dashboard.png)

## 跟踪内容 {#what-is-tracked}

该插件会收集所有 Gradle `Test` 任务的结果，包括：
- 各个测试用例的通过/失败状态和耗时
- 测试套件和类结构
- 跨运行检测不稳定测试

开启 <.localized_link href="/guides/features/test-code-coverage/gradle">代码覆盖率</.localized_link>，以同时上传测试覆盖的代码。

## 配置上传行为 {#configure-upload-behavior}

默认情况下：
- 本地构建时，测试结果在后台上传。
- CI 运行时，测试结果在前台上传，以避免在生命周期较短的代理上丢失遥测数据。

你可以在 `settings.gradle.kts` 的 `tuist` 块中使用 `uploadInBackground` 来覆盖此行为。:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

### Git 历史 {#git-history}

在 CI 环境中，该插件在报告测试运行时还会上传代码签出的提交历史：提交 SHA、父提交、提交日期，以及该运行和对应拉取请求的基础分支。不会上传文件内容、提交信息或作者。这能让 Tuist 了解哪些提交已合并到默认分支，例如合并队列测试的提交。插件会读取代码签出中已有的历史；如果签出中缺少基础分支，则会向远程仓库请求最新提交（`git ls-remote`）。除代码覆盖率外，它不会获取历史记录。启用代码覆盖率时，会增加浅克隆的深度（不包含文件内容），以找到拉取请求的分支起点并获取 Tuist 已有的提交，确保每个提交上传时都包含其父提交。

| 变量 | 作用 |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | 不读取或上传任何 Git 历史。 |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | 仅读取本地签出，不联系远程仓库。 |
| `TUIST_GIT_BRANCH=<branch>` | 指定运行的分支，优先级高于 CI 提供者和签出中的分支。在 Tuist 无法识别的 CI 系统上设置此变量，这些系统会签出提交而非分支，否则其运行将没有分支信息。 |
