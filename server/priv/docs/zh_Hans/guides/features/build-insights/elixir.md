---
{
  "title": "Elixir 构建洞察",
  "titleTemplate": ":title · 构建洞察 · 功能 · 指南 · Tuist",
  "description": "追踪你的 Elixir 项目使用 Mix 编译所需的时间、产生的警告以及拖慢构建速度的文件。"
}
---
# Elixir 构建洞察 {#elixir-build-insights}

Tuist 的 Hex 包可以将构建分析数据发送至 Tuist。构建耗时、文件之间的依赖图以及它们随时间的演变，为你提供优化构建图所需的信息，从而充分利用编译环境中所有可用的 CPU 核心。

> [!IMPORTANT]
> **前提条件**
>
> - 已完成 <.localized_link href="/guides/get-started/elixir-project">Elixir 入门</.localized_link>

## 上报构建数据 {#report-your-builds}

共享配置会安装编译集成。请继续使用你常用的命令：

```bash
mix compile
```

该集成涵盖 `mix compile` 以及由其他任务触发的所有编译，例如 `mix test` 或 `mix phx.server`。如果编译时发现无事可做，则不会上报，因此仪表板仅列出实际执行了工作的构建。

## 上报操作者声明 {#report-actor-claim}

Mix 构建和测试报告请求包含可选的 `x-tuist-actor-id` 标头，但仅在你显式配置标签时才会发送。请将 `TUIST_ACTOR_ID` 设置为组织范围的标签，或添加 `actor_id: "developer-label"` 到项目的 `tuist` 配置中。解析优先级为：环境变量，然后是运行时 `:actor_id` 选项，最后是项目配置。默认不发送任何标签，且该包不会检测操作系统用户名。固定的项目标签适用于使用该配置的所有人。空或无效的覆盖会直接忽略该声明而不会回退；这不会移除基于凭据的已验证身份。如果自定义代理拒绝不熟悉的标头，请使用 `TUIST_ACTOR_ID=""`.

标识符必须是 1 到 128 字节的非空格可打印 ASCII 字符。无效的覆盖会被直接忽略而不会回退。已验证的个人凭据优先；其他客户端报告的标识符将显示为 **未验证**, ，从不授权访问，也从不自动链接到用户。任何能查看项目报告的人都能看到这些标识符，包括项目公开时的公开查看者，并且它们会包含在数据导出中，因此请勿包含机密信息。旧服务器会忽略可选标头，新服务器则接受不带该标头的旧客户端。没有标识符的新共享令牌报告会显示 **未知**, ，而不是发布组织；历史报告保留其先前的归属。默认情况下，构建和测试报告需要身份验证。自托管安装可以显式启用无凭据报告，如下所述。

## 私有网络上的无凭据报告 {#network-trusted-publishing}

管理员配置 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 并在实例上重启后（如 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自托管指南</.localized_link>中所述），请配置你的目标。当缺少凭据时，SDK 会自动发现实例是否允许无凭据报告。实例设置涵盖所有受支持的项目，且仪表板中没有切换开关：

```elixir
tuist: [
  url: "https://tuist.internal.example",
  project: "account/project"
]
```

`mix tuist.compile` 错误 `mix tuist.test` 在确实没有凭据且发现确认服务器允许的情况下，无需登录即可发布结构化报告。不需要客户端标志或项目加入。提供的凭据（包括提供的 CI OIDC 身份）会被使用或拒绝，绝不会为了降级到未签名报告而被忽略。仅包含空白的 `TUIST_TOKEN` 会报错。空的 `TUIST_TOKEN` 可以回退到有效的存储凭据或提供的 OIDC，过期的存储凭据也可以回退到提供的 OIDC；这两条路径都保持身份验证，且绝不会启用未签名报告。不可用的凭据会被保留，并在没有成功的身份验证回退时失败。在升级无凭据客户端之前，请将每个服务器副本升级到支持发现的版本；不支持发现的旧服务器、禁用的实例和发现失败的情况仍然需要身份验证。

未签名的运行仅作为遥测数据，不能作为受信任的不稳定测试、隔离、覆盖率或选择性执行的证据。分片规划、构建归档以及覆盖率/制品端点仍然需要凭据。请设置 `TUIST_ACTOR_ID=""` 以独立忽略配置的操作者声明；已验证的凭据身份不受影响。

## 追踪内容 {#what-is-tracked}

对于每次构建，该包会收集：
- 构建时长、是否成功，以及运行时的 Elixir、Erlang/OTP 和 Mix 环境
- 所有警告和错误，及其所在的文件和行号
- 每个文件的编译耗时及其定义的模块
- 每个文件依赖的其他文件，以及是在编译时还是仅在运行时需要它们
- 构建在编译文件之外执行的操作，例如类型检查、写入磁盘以及其他 Mix 编译器
- 构建期间机器的处理器、内存、网络和磁盘使用情况
- 分支和提交信息，在持续集成中还包括提供商和运行记录

## 找出拖慢构建的原因 {#find-what-slows-a-build-down}

从以下位置打开构建 **构建 → 构建运行** 在仪表板中。构建、其诊断计数以及依赖缓存摘要也可通过以下方式获取 `tuist build mix list` 错误 `tuist build mix show`, `GET /api/projects/{account_handle}/{project_handle}/mix/builds`，以及 `list_mix_builds` 错误 `get_mix_build` <.localized_link href="/guides/features/agentic-coding/mcp">“</.localized_link>.

警告 **”选项卡列出了构建所编译的文件。你可以按模块分组、搜索，并按以下条件排序：** 编译耗时
- **以找出自身编译缓慢的文件。**, 编译时被依赖项
- **在此文件编译完成前无法编译的文件数量。一个编译缓慢且拥有众多被依赖项的文件会拖慢整个构建的进度，修改它会导致所有这些文件重新编译。**, 编译时依赖
- **此文件需要等待编译的文件数量。**, Phoenix 应用的 Mix 构建概览

![“](/images/guides/features/elixir/build.png)

警告 **”选项卡以时间轴展示同一次构建的过程：哪些文件并行编译、构建在何处进行类型检查和写入磁盘，以及机器在每个时刻的运行状态。如果某段时间内只显示单一条形图，则表示该构建未能充分利用可用的核心。** Phoenix 应用完整 Mix 构建的时间线

![“](/images/guides/features/elixir/build-timeline.png)

警告 **”和** 错误 **”选项卡列出了构建的诊断信息。** 自定义元数据

## 为 Mix 构建附加标签和键值数据，以便区分来自不同团队、硬件或工作流的运行。两者均会显示在每个构建的详情页中。 {#custom-metadata}

使用环境变量设置元数据：

你也可以在以下位置配置元数据：

```sh
export TUIST_TAGS="nightly,release"
export TUIST_VALUES="ticket=TUIST-123,runner=linux-arm64"
```

来自这两个位置的标签会合并。如果在两处配置了相同的键，环境变量中的值将优先生效。 `mix.exs`:

```elixir
tuist: [
  project: "account/project",
  tags: ["nightly", "release"],
  values: %{"ticket" => "TUIST-123", "runner" => "linux-arm64"}
]
```

标签只能包含字母、数字、连字符和下划线。每个构建最多可包含 50 个标签，每个标签最多 50 个字符。每个构建最多可包含 20 个键值条目，每个键最多 50 个字符，每个值最多 500 个字符。这些与 Xcode 构建元数据使用的服务端限制相同。包在发送报告前会跳过无效标签以及超大或空的元数据条目，因此无效配置不会阻止构建洞察报告的其余部分被存储。对于不符合标签约束的值，请使用键值元数据。

自定义元数据附加到构建上，而不是测试运行上。

自定义元数据对仪表板中的项目成员可见。请勿将其用于凭据、访问令牌或其他敏感数据。Tuist 会将 Mix 构建数据（包括此元数据）保留 90 天。请参阅

在仪表板中。构建、其诊断计数以及依赖缓存摘要也可通过以下方式获取： <.localized_link href="/guides/server/data-retention">数据保留策略</.localized_link> 了解详情。

## 故障排除 {#troubleshooting}

上报绝不会改变构建结果：如果报告无法发送，构建将照常完成且不会打印任何内容。要查看报告未发送的原因，请设置 `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix compile --force
```
