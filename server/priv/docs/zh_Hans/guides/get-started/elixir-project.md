---
{
  "title": "Elixir 项目",
  "titleTemplate": ":title · 快速入门 · 指南 · Tuist",
  "description": "只需一次设置，即可为 Elixir 项目启用依赖缓存、构建与测试洞察、不稳定测试检测以及可选的测试分片。"
}
---
# Elixir 项目 {#elixir-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/elixir-project
```

:::

只需一次设置 Tuist，即可继续使用 `mix compile` 和 `mix test`。`tuist_ex` Hex 包会缓存受支持的依赖，并将构建和测试运行报告发送到你的仪表盘。

## 前提条件

- 使用 Mix 构建的 Elixir 项目，Elixir 版本为 1.18 或更高。
- 一个 Tuist 账号。

## 设置 Tuist {#set-up-tuist}

以用户身份连接到 `https://tuist.dev/mcp` 的 <.localized_link href="/guides/features/agentic-coding/mcp#configuration">Tuist MCP 端点</.localized_link>。调用 `list_accounts` 并选择 `can_create_projects: true` 的目标账号；如果需要新的团队账号，请调用 `create_organization` 并传入约定的 `handle`。调用 `list_projects` 以复用现有项目，或调用 `create_project` 并传入 `account_handle`, `project_handle` 和 `build_system: "mix"`，然后通过 `get_project` 进行确认。无论是创建账号/项目还是 Mix 集成，都不需要 Tuist CLI。仪表盘仍可作为替代方案。

MCP 设置需要用户身份验证和创建项目的权限；只读的工作区身份或构建/CI 令牌是不够的。<.localized_link href="/guides/get-started#account-and-project">账号设置步骤</.localized_link>解释了用户同意、无头身份验证和工作区信任。MCP 登录不会对 Mix 进行身份验证：请按照下文说明，单独提供授权的工作负载身份或作用域 `TUIST_TOKEN`。

将包添加到 `mix.exs` 的依赖中:

<!-- @snippet: ../_tuist-ex-dependency -->

获取它并配置你的项目：

```bash
mix deps.get
mix tuist.setup --project account/project
```

设置会使用你的项目 handle 更新 `mix.exs`，启用依赖缓存，并安装 compile 和 test 别名。它会保留其他设置和标准的测试准备工作，例如 Phoenix 的数据库设置。如果无法安全地集成自定义别名，它会停止而不更改文件。

提交更新后的 `mix.exs`，以便你的团队和 CI 使用相同的设置。无需复制或评估脚本代码。如果提供了授权的 `TUIST_TOKEN` 或受支持的 OpenID Connect 身份，可跳过登录；compile 和 test 会自动进行身份验证。对于未提供凭据的交互式使用，请运行 `mix tuist.login`，默认会打开浏览器。有关邮箱/密码登录和 CI 凭据，请参阅<.localized_link href="/guides/install-hex-package#authenticate">身份验证</.localized_link>。

现在运行你的常用命令：

```bash
mix compile
mix test
```

构建显示在 **构建**, 测试运行显示在 **测试**, 依赖缓存活动显示在 **Mix 缓存**. 这是这三者的共享设置。不稳定测试检测使用报告的运行；重试和 CI 分片是可选的。

### 通过 MCP 验证 {#verify}

使用 `account_handle` 和 `project_handle` 调用 `list_mix_builds`，然后使用返回的 `build_id` 调用 `get_mix_build`。对同一账号/项目调用 `list_test_runs`，并对返回的 `test_run_id` 调用 `get_test_run`。将新的 ID、时间戳、提交和 Mix 环境与此次执行进行匹配。报告可能需要一些时间才能变得可读；请在有界等待内重试读取，而不是重新提交构建。无操作的编译可能不会生成报告。

报告机制是故障开放的：成功的 `mix test` 证明测试通过了，而不是 Tuist 接受了其报告。如果缺少报告，请使用 `TUIST_DEBUG=1` 并检查所选的项目和构建凭据，注意不要打印密钥。确认故意失败的临时测试被报告为失败，然后恢复它并验证更新的成功运行。过期或被拒绝的凭据需要续订或获得适当权限，而不是回退到浏览器自动化。

构建详情区分了 `local_hits`, `remote_hits` 和 `misses`。已经是最新的输出或本地快照不能证明进行了远程传输；请遵循<.localized_link href="/guides/features/cache/elixir#see-your-cache-hits">缓存验证步骤</.localized_link>，不要清除团队的共享缓存。MCP 足以满足这些报告读取需求； [HTTP API](https://tuist.dev/api/docs) 是另一种选择。

## 依赖缓存

Tuist 会自动选择受支持的 Hex 和 Git 依赖，无需依赖列表。缓存未命中时会正常编译并保存结果；命中时则恢复结果。原生/自定义编译和本地依赖仍由 Mix 处理。

编译必须是可重现的：声明额外的编译时输入，并排除具有未建模输入或所需副作用的依赖。请参阅 <.localized_link href="/guides/features/cache/elixir">Elixir 缓存</.localized_link> 了解受支持的输入、缓存验证和自定义。

## 构建洞察

构建时间、文件之间的依赖图以及两者随时间的变化，为你提供了优化构建图并充分利用编译环境中所有可用核心所需的信息。

配置好 `compile` 别名后，Tuist 会报告每次构建：耗时、警告和错误、每个文件的编译时间以及它所依赖的文件。打开 **构建** 在下次执行 `mix compile` 后在仪表盘上查看。

## 测试洞察

Tuist 会记录每次 `mix test` 运行中每个测试的结果和持续时间，因此你可以了解测试套件随时间的变化，找出运行缓慢或变慢的测试，并理解为什么在 CI 中运行失败。你可以在以下位置找到它们 **测试** 在仪表盘上，追踪粒度可细化至模块、`describe` 代码块乃至单个测试。

## 不稳定测试

不稳定测试在代码未更改的情况下会间歇性地通过或失败。当某个测试在 CI 的同一提交中既失败又通过时，Tuist 会将其标记为不稳定测试。你还可以配置包重试失败的测试，从而在单次运行中检测出它们：

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

重试后通过的测试会被报告为不稳定测试，且运行成功。 **不稳定测试** 页面会列出这些测试。

## 测试分片

测试分片将测试套件分配到多个 CI 运行器上。Tuist 会根据之前运行中每个测试文件的耗时来均衡分片，并且只编译一次项目，然后将该构建产物共享给所有运行器。只需一条命令即可规划分片：

```bash
mix tuist.test.build --shard-max 4
```

随后，每个运行器在设置 `TUIST_SHARD_INDEX` 后运行其分配到的分片，结果会作为单次测试运行汇总到仪表盘：

```bash
TUIST_SHARD_INDEX=0 mix test
```

## 让团队共同参与

Insights 的价值会随着项目参与人数的增加而不断累积。在仪表盘的账户设置中邀请团队成员加入组织，并配置 <.localized_link href="/guides/integrations/authentication/sso">单点登录</.localized_link>（Google、Okta、Microsoft），让新成员入职只需一键操作，而无需逐一执行 `mix tuist.login`.

在 CI 中，请勿使用个人账号登录。GitHub Actions 和 CircleCI 可通过 OpenID Connect 进行身份验证，而 Bitrise 可通过<.localized_link href="/guides/server/authentication#bitrise">信任策略</.localized_link>进行身份验证；对于其他提供商，请设置具有作用域的 `TUIST_TOKEN`。请按照<.localized_link href="/guides/install-hex-package#authenticate">CI 身份验证步骤</.localized_link>操作。.
