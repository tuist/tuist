---
{
  "title": "快照",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "捕获 Xcode 和 Gradle 项目中的视觉回归：Tuist 存储你的快照图像，将每个拉取请求与其基线进行比较，并允许你从控制台或拉取请求中批准或拒绝更改。"
}
---
# 快照 {#snapshots}

> [!IMPORTANT]
> **仅限邀请**
>
> 快照功能目前仅限邀请使用。 [联系我们](mailto:contact@tuist.dev) 或在 [Discord 社区](https://discord.gg/VDX5Tq8x99) 中申请开通账号权限。

快照测试将 UI 渲染为图像，并将其与参考图像进行比较，以捕获视觉回归。无需将这些参考图像提交到代码仓库，你可以将每次测试运行渲染的图像上传到 Tuist。Tuist 会将其与 **基线**, 进行比较，在控制台中显示更改内容，并在有人批准更改之前使运行失败。

- Git 中不再包含参考图像，因此代码检出保持轻量，且无需解决 PNG 文件的冲突。
- 审查者可以在代码旁边查看更改：并排对比、差异对比，或使用滑动或半透明叠加效果。
- 可在控制台或拉取请求中批准或拒绝更改，分支合并后，批准的内容将成为新的基线。

## 工作原理 {#how-it-works}

1. 你的测试会渲染图像，例如每个 SwiftUI 或 Compose 预览的图像。
2. Tuist CLI 或 Gradle 插件会将它们作为当前提交的 **快照构建** 上传。
3. Tuist 会选择基线：即你的默认分支在你分支起始提交时的构建。
4. 每张图像都会与其基线进行比较，并标记为已更改、已添加、已移除或未更改。
5. 构建将获得一个判定结果：

| 判定 | 运行 | 条件 |
| --- | --- | --- |
| 基线 | 通过 | 该构建来自默认分支，因此后续构建会将其作为基准进行比较。该页面会显示此次提交相较于上次提交的变更。 |
| 已通过 | 通过 | 没有图像被更改或移除。新图像无需审查。 |
| 需要审查 | 失败 | 图像被更改或移除，且尚未有人审查。 |
| 已批准 | 通过 | 有人已批准更改。 |
| 已拒绝 | 失败 | 有人拒绝了更改。 |

构建会在同一个 **集合**, （如 `ios-iphone` 或 `android-phone`）中进行比较。请为每种设备配置使用一个集合，这样不同尺寸渲染的图像就不会相互比较。

## 设置 {#set-up}

为你的项目选择集成方式：

<.home_cards>
  <.home_card
    title="Xcode"
    details="Snapshot every SwiftUI preview of an Xcode project with tuist xcodebuild test."
    link="/guides/features/snapshots/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Snapshot every SwiftUI preview of a Tuist generated project with tuist test."
    link="/guides/features/snapshots/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Snapshot every Compose preview, or upload what Paparazzi and Roborazzi record, with the Tuist Gradle plugin."
    link="/guides/features/snapshots/gradle"
/>
</.home_cards>

> [!TIP]
> **在 Tuist Runners 上速度最快**
>
> 在 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 上，快照镜像保存在 Runner 自身的存储中，因此上传和基准下载无需等待默认存储。首次建立包含 5,000 张镜像的基准耗时约 13 秒，而非 46 秒。

## 在控制台中审查更改 {#dashboard}

每个快照构建在 **测试 → 快照** 下的项目控制台中都有专属页面。该页面显示构建的判定结果、分支、提交、拉取请求和基线，并按状态和分组列出图像。使用 **批准更改** 或 **拒绝更改** 来审查构建。你可以稍后更改审查结果。

![需要审查的快照构建，更改后的图像与其基线并排显示](/images/guides/features/snapshots/review.png)

在以下模式间切换： **并排**, **，**, 差异 **（高亮显示更改的像素）、**, 擦除 **（在基线和新图像之间滑动），以及**, 洋葱皮

![（将两者淡入淡出）。每张图像都可以全屏查看。](/images/guides/features/snapshots/wipe.png)

## 擦除模式，在基线和新图像之间滑动 {#pull-request}

安装 <.localized_link href="/guides/integrations/gitforge/github">GitHub 应用</.localized_link> 后，拉取请求的每次快照构建都会生成一个名为 `tuist/snapshots (<set>)` 的检查。当变更需要评审，或评审者已拒绝变更时，该检查会失败；若其为必需检查，则会阻止合并：

![拉取请求的合并框显示快照检查失败，因为变更被拒绝](/images/guides/features/snapshots/github-pr-checks.png)

拉取请求的合并框，由于更改被拒绝，快照检查失败

![该检查会统计该集合中更改、添加和删除的图像数量，并链接到控制台中的构建。你可以在检查页面直接批准或拒绝更改，无需离开 GitHub。检查会更新审查者的姓名，被拒绝的构建稍后仍可被批准。](/images/guides/features/snapshots/github-check-run.png)

GitHub 上的快照检查，更改被拒绝后显示批准按钮
