---
{
  "title": "Xcode 项目",
  "titleTemplate": ":title · 快速入门 · 指南 · Tuist",
  "description": "将现有 Xcode 项目接入 Tuist，以使用 Xcode 编译缓存、构建与测试洞察、包大小追踪以及预览链接，而无需采用项目生成。"
}
---
# Xcode 项目 {#existing-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/existing-xcode-project
```

:::

如果你想保持 `.xcodeproj` 或 `.xcworkspace` 原样，并引入 Tuist 的功能而不采用项目生成，请遵循此路径。下面的每个章节都会先介绍目前缺失的内容，然后逐步引导你了解填补该空白的功能。

## 前提条件

- macOS 配备 **Xcode 26 或更高版本** （编译缓存和现代洞察功能依赖于此）。
- <.localized_link href="/guides/install-tuist">Tuist 命令行界面</.localized_link>.

## 连接项目

对于代理驱动的设置，请按照 <.localized_link href="/guides/get-started#account-and-project">MCP 账户和项目创建</.localized_link> 进行操作，并设置 `build_system: "xcode"`。将返回的 `account/project` 设置为仓库 `Tuist.swift` 中的 `fullHandle`，保留其现有选项，并对现有 Xcode 项目使用 `project: .xcode()`。如果使用不同的 Tuist 服务器，请在此处设置 `url`。提供已授权的 `TUIST_TOKEN` 或受支持的工作负载身份以进行原生构建身份验证；MCP 身份验证不会登录 CLI。此路径需要 macOS 和 Tuist CLI，但在有构建凭据可用时不需要浏览器登录。

或者，对于交互式设置：

在仓库根目录运行 `tuist init`。选择 **集成 `<YourApp>`** 当 Tuist 检测到你的工作区时，在浏览器中进行身份验证并选择应拥有该项目的账户。Tuist 会在根目录写入一个 `Tuist.swift` 文件以固定项目句柄，确保你的团队成员和 CI 共享相同的连接。提交该文件。

如果选择 CLI 配置而不是 MCP，请先对 CLI 进行身份验证，然后使用非交互式形式：

```bash
tuist init --build-system xcode --name <project-handle> --account <account>
```

以下所有内容均为可选且相互独立。

## Xcode 编译缓存

Xcode 26 附带了按文件编译缓存，但其存储位于机器的 `DerivedData` 中。清理构建会在本地填充它；团队成员和 CI 运行器会从头开始重新构建，因为它们无法访问该存储。

`tuist setup cache` 将 Xcode 的编译缓存指向共享的 Tuist 缓存网络。随后，任何开发者机器或 CI 运行中的缓存命中都会让构建相同版本的其他所有机器受益。

```bash
tuist setup cache
```

该命令会打印 Xcode 使用共享缓存所需的构建设置。它不会修改你的项目，因此请将这些设置添加到项目的构建设置或 `.xcconfig` 文件中，如 <.localized_link href="/guides/features/cache/xcode-cache#configure-xcode-build-settings">配置 Xcode 构建设置</.localized_link> 中所述。.

在 Xcode 中构建，然后在第二台机器或 CI 运行器上构建相同的版本。第二次构建只需极短的时间即可完成，Xcode 的构建报告会显示编译缓存命中情况。

## 构建洞察

Xcode 在日志和构建报告中记录每个目标的构建时长。两者都不会跨运行或跨机器进行聚合。在某个 PR 中引入的构建时间回归通常只会表现为整体 CI 变慢，而没有明显的信号表明是哪个目标导致的或何时发生的。

构建洞察记录每次构建的时长和阶段耗时，以便在仪表板上查看趋势。它只是你 scheme 中的一行 post-action：

1. 在 Xcode 中： **Product → Scheme → Edit Scheme…**
2. 展开 **Build → Post-actions**, 点击 **+**, 选择 **New Run Script Action**.
3. 在 **Provide build settings from**, 选择你的 app target。
4. 粘贴与你安装 Tuist 方式相匹配的行：
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
   ```
   ```bash [Homebrew]
   tuist inspect build
   ```
   <!-- -->
   :::

   Xcode 的 scheme 脚本不会继承你 shell 的 `PATH`，因此无法自行找到 mise 的 shim。上面的 Mise 行通过绝对路径调用 mise，并要求它从 `$SRCROOT` 加载配置，以便使用项目中固定的版本。
5. 构建一次。该构建会出现在仪表板的 **构建** 选项卡。

## 测试洞察

Xcode 的测试日志每次运行只列出单个测试的结果。它无法聚合你真正需要的跨运行信号：测试失败的频率、上周变慢了多少、是否只在特定模拟器上失败。一个在十次 CI 运行中从可靠逐渐变为不稳定的测试，看起来和一次偶然的失败运行没有区别。

测试洞察会记录每个测试的结果和耗时，并关联跨运行的结果。运行缓慢的测试、失败和不稳定测试会显示在仪表板的 **测试** 选项卡。

1. **Product → Scheme → Edit Scheme…**
2. **Test → Post-actions → +** → **New Run Script Action**.
3. **Provide build settings from** 你的 App target。
4. 粘贴：
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
   ```
   ```bash [Homebrew]
   tuist inspect test
   ```
   <!-- -->
   :::
5. 运行一次测试操作。结果显示在仪表板的 **测试** 选项卡。

## Bundle 洞察

每添加一个资源或链接一个符号，IPA 的安装和下载大小都会发生变化。Xcode 会在以下位置按需报告这些大小： **Product → Show Archive**, 而不是作为一系列变化。添加大型资源的 PR 在合并队列中与任何其他 PR 没有区别。

Bundle 洞察会记录每个已分析构建的安装和下载大小，并在超出每个分支的阈值时使 PR 检查失败。在构建步骤之后立即将此添加到你的 CI 中：

```bash
tuist inspect bundle App.ipa
```

打开 **Bundle 洞察** 在仪表板上查看趋势并配置阈值。

## Previews

TestFlight 在每次分享时都会增加构建和审核的往返流程。直接发送签名的 `.ipa` 需要在配置文件中包含接收者的 UDID。对于只想尝试当前分支的设计师或 QA 来说，这两种方式都不够方便。

Previews 将构建转化为一个可分享的链接，只需一条命令即可在模拟器或设备上运行：

```bash
tuist xcodebuild build -scheme App -workspace App.xcworkspace -configuration Debug -sdk iphonesimulator
tuist share App
```

发送链接。接收者可以使用 `tuist run <url>` 或 Tuist macOS 应用运行它。

## 让团队共同参与

缓存和洞察的效果会随着连接到项目的人数增加而复合增长。从仪表板的账户设置中邀请团队成员加入组织，并设置<.localized_link href="/guides/integrations/authentication/sso">单点登录</.localized_link>（Google、Okta、Microsoft），让入职流程只需点击一下，而不是每个人都执行 `tuist auth login`.

## 后续步骤

如果你不再满足于这条路径，最大的一步是使用 Tuist 生成的项目。这是一个实质性的改变（在 Swift 清单中描述 target，而不是使用 `.xcodeproj`），但它能解锁模块缓存和选择性测试。<.localized_link href="/guides/get-started/generated-xcode-project">生成的 Xcode 项目</.localized_link>指南中对此进行了端到端的详细介绍。
