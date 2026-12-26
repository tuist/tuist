---
{
  "title": "生成的 Xcode 项目",
  "titleTemplate": ":title · 快速开始 · 指南 · Tuist",
  "description": "将模块化 Xcode 项目压缩为声明式 Swift，并解锁基于图的模块缓存、选择性测试、包注册表以及构建和测试洞察。"
}
---
# 生成的 Xcode 项目 {#generated-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/generated-xcode-project
```

:::

如果你希望 Tuist 通过 Swift 清单来描述并生成 Xcode 项目，请遵循此路径。生成的项目将模块化 Xcode 项目的复杂性压缩为对图的简洁声明式描述。它也是模块缓存和选择性测试的严格前提。

以下每个部分都会先介绍当前缺失的功能，然后引导你了解填补这一空白的特性。

## 前提条件

- 安装了 Xcode 的 macOS。
- <.localized_link href="/guides/install-tuist">Tuist 命令行界面</.localized_link>.

## 创建项目

对于由代理驱动的设置，请按照 <.localized_link href="/guides/get-started#account-and-project">MCP 账户和项目创建</.localized_link> 的说明操作，并设置 `build_system: "xcode"`; `generated-xcode` 是 CLI 脚手架选项，而不是 MCP 构建系统值。在 Mac 上，请在空目录中单独搭建本地项目脚手架：

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --no-server
```

将返回的 `account/project` 设置为生成的 `Tuist.swift` 中的 `fullHandle`，保留 `project: .tuist()` 及其他选项。如需使用其他 Tuist 服务器，请在此处设置 `url`。提供已授权的 `TUIST_TOKEN` 或受支持的工作负载身份以进行原生构建认证；MCP 认证不会使 CLI 登录。继续执行 `tuist generate --no-open` 以及仓库的构建和测试命令。仍然需要 macOS 和 Tuist CLI，但在有构建凭据可用时，无需通过浏览器登录。

如需交互式设置，请执行以下操作：

查看其运行的最快方式是创建一个新项目。在空目录中运行 `tuist init` 并选择 **创建生成的项目**, 选择平台，确认名称，然后进行身份验证并选择应拥有该项目的账户。

```bash
mkdir MyApp && cd MyApp
tuist init
```

如果选择 CLI 配置而非 MCP，请先对 CLI 进行身份验证，然后使用非交互式形式：

```bash
tuist init --build-system generated-xcode --name MyApp --platform ios --account <account>
```

初始化完成后，运行 `tuist generate`。Tuist 会在清单旁边写入一个 `.xcworkspace` 并在 Xcode 中打开它。构建并运行 target。你应该能看到示例应用在模拟器中启动。

这就是“已连接 + 生成中”的状态。以下所有内容都是可选且独立的。

如果你要迁移现有应用，请先使用 [Xcode 项目迁移指南](https://tuist.dev/en/docs/guides/features/projects/adoption/migrate/xcode-project)，然后返回并继续阅读适合你问题的部分。

## 项目生成

`.xcodeproj` 将应用的形态打包为 XML：文件引用、构建阶段、target 依赖、scheme 和构建设置都存在于同一棵树中，没有用于将图作为图进行推理的原语。随着项目增长，这种形态越来越难以在脑海中把握，而且 Xcode 没有稳定的句柄供工具对其进行哈希计算并在没有变化时跳过工作。

生成的项目将图压缩为声明式 Swift。`Project.swift` 直接描述 target、依赖和资源，Tuist 在其背后维护一个稳定的图模型。正是这个模型解锁了以下部分：模块缓存对其进行哈希计算以复用二进制文件，选择性测试对其进行哈希计算以跳过输入未更改的测试。

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            sources: ["MyApp/Sources/**"],
            dependencies: []
        )
    ]
)
```

每次 `tuist generate` 都会从清单生成确定性的 workspace。将 `.xcodeproj` 和 `.xcworkspace` 添加到 `.gitignore`.

## 模块缓存

从头编译模块化 Xcode 项目是每台机器的成本。每个团队成员和每个 CI runner 都会生成自己的一份相同目标文件副本。Xcode 编译缓存缩短了内部循环，但无法消除每台机器对每个 target 的构建，也无法用预构建的二进制文件替换整个 framework。

模块缓存可以做到。它会对图中的每个可缓存依赖项（framework、library、bundle）构建一次，将生成的二进制文件与 target 输入的哈希值关联存储，并在后续生成中用其二进制文件替换 target。未更改的模块将停止编译：

```bash
tuist cache
```

首次运行会编译所有内容并将二进制文件上传到你的账户。在下次执行 `tuist generate` 时，未更改的依赖项会被其缓存的二进制文件替换，Xcode 会链接 `.xcframework` 而不是从源码编译。

## 选择性测试

`xcodebuild test` 不知道更改会影响哪些测试，因此 CI 会在每次推送时运行整个测试套件。随着套件的增长，实际需要运行的测试与运行的测试之间的差距会从几分钟扩大到几十分钟。

选择性测试仅运行受自上次成功测试运行以来更改影响的测试，它使用项目图和模块缓存所依赖的相同哈希算法：

```bash
tuist test
```

首次 `tuist test` 会运行所有测试并持久化每个 target 的哈希值。后续运行会跳过输入未更改的 target。将 `tuist test` 移入 CI 以替代 `xcodebuild test`，反馈时间将从几分钟缩短到几秒。

## 包注册表

Swift Package Manager 通过深度克隆每个包的 git 历史记录来解析依赖，因为包是通过 URL 寻址的，而不是通过注册表。在包含数十个传递依赖包的项目中，在干净的 checkout 上解析需要几分钟，并且会在每个 CI 任务中重复。

Tuist 包注册表提供与 Swift Package Index 跟踪的相同包，但作为真正的注册表，SwiftPM 只会获取你实际需要的 commit。在 `Tuist.swift` 中设置 `registryEnabled: true` 即可一次性启用它:

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

重新生成。包解析时间从几分钟缩短到几秒。

## 构建洞察

Xcode 在日志和构建报告中记录每个 target 的构建时长。两者都不会跨运行或跨机器进行聚合，因此构建时间回归通常只会表现为整体 CI 变慢。

构建洞察会自动记录生成 scheme 的每次构建时长及各阶段耗时。无需额外配置。打开仪表板的 **构建** 选项卡，查看下次 `tuist generate` + 构建周期后的结果。

## 测试洞察

Xcode 每次运行仅报告单个测试的结果，无法聚合你真正需要的跨运行信号：不稳定测试率、周环比耗时以及哪些模拟器变体会失败。

测试洞察会自动记录生成 scheme 的每个测试结果与耗时，并关联跨运行的结果。不稳定测试、慢速测试和失败项将显示在仪表板的 **测试** 选项卡。当不稳定测试不断积累时，可通过仪表板将其隔离，从而避免阻塞合并。

## 让团队共同参与

模块缓存和选择性测试在团队成员都命中相同的共享构建面时收益最大。请通过仪表板的账户设置邀请队友加入组织，并配置 <.localized_link href="/guides/integrations/authentication/sso">单点登录</.localized_link>（Google、Okta、Microsoft），让新人入职只需一键完成，而无需每人手动执行 `tuist auth login`.
