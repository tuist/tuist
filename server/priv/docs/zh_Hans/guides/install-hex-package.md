---
{
  "title": "安装 Hex 包",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "了解如何在你的 Elixir 项目中安装和配置 Tuist 的 Hex 包。"
}
---
# 安装 Hex 包 {#install-the-hex-package}

Tuist 提供 [Hex](https://hex.pm/packages/tuist_ex)  包 `tuist_ex`，它与你的 Elixir 项目集成，以启用<.localized_link href="/guides/features/build-insights/elixir">构建洞察</.localized_link>和<.localized_link href="/guides/features/test-insights/elixir">测试洞察</.localized_link>等功能。本指南将指导你完成安装和配置。

该包需要 Elixir 1.18 或更高版本。它不需要 Tuist 命令行界面。

## 1. 创建项目 {#create-the-project}

通过 MCP 创建或复用项目：`list_accounts` 选择已授权的账户，`create_organization` 在需要时创建团队账户，`create_project` 配合 `account_handle`, `project_handle` 和 `build_system: "mix"` 创建项目。在创建前检查 `list_projects`，并使用 `get_project` 确认结果。按照<.localized_link href="/guides/get-started#account-and-project">账户和项目设置</.localized_link>进行 MCP 身份验证和权限配置。无需 Tuist CLI。也可以使用控制台。句柄 `account/project` 将你的 Mix 项目连接到该项目。

## 2. 添加包 {#add-the-package}

将 `tuist_ex` 添加到 `mix.exs` 的依赖项中:

<!-- @snippet: ./_tuist-ex-dependency -->

然后获取它：

```bash
mix deps.get
```

`runtime: false` 可防止 Tuist 进入你的运行应用程序。继续阅读<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Elixir 入门</.localized_link>以共同配置缓存、构建洞察和测试洞察。以下部分涵盖身份验证和配置详细信息。

## 3. 为团队和持续集成进行身份验证 {#authenticate}

每位团队成员运行以下命令以在其机器上获取 Tuist 功能的访问权限：

```bash
mix tuist.login
```

如果已提供授权的 `TUIST_TOKEN` 或受支持的 OpenID Connect 身份，则无需登录命令：编译和测试会自动进行身份验证。Tuist MCP 连接不会向本地 Mix 任务提供凭据。

它会打印一个简短的登录代码，打开一个浏览器让你输入，并等待你授权。要在没有浏览器的情况下登录，请传递你的凭据：

```bash
mix tuist.login --email person@example.com --password secret
```

使用自托管或本地 Tuist 服务器时，请在 `mix.exs` 中设置其基本 URL，或使用 `--url` 传递:

```bash
mix tuist.login --url http://localhost:8080
```

保持主机名拼写一致。例如，为 `localhost` 存储的登录信息与为 `127.0.0.1` 存储的登录信息是分开的.

在 GitHub Actions 和 CircleCI 上，以及在配置了<.localized_link href="/guides/server/authentication#bitrise">信任策略</.localized_link>和 `TUIST_OIDC_ACCOUNT` 的 Bitrise 上，持续集成无需登录步骤。任务首次发送报告时，会将提供商的 OpenID Connect 令牌交换为 Tuist 令牌。在 GitHub Actions 和 CircleCI 上，<.localized_link href="/guides/integrations/gitforge/github">连接你的 GitHub 仓库</.localized_link>到 Tuist 项目，并在 GitHub Actions 中为作业授予 `id-token: write` 权限：

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix test
```

对于任何其他 OpenID Connect 身份提供商（例如 Fly.io Machines），请在 **工作负载身份** 部分的 **设置 → 身份验证** 页面中配置工作负载身份信任策略，该策略授予 CI 访问该账户拥有的所有当前和未来项目的权限。将 `TUIST_OIDC_ACCOUNT` 设置为拥有该项目的 Tuist 账户，并通过 `TUIST_OIDC_TOKEN` 提供带有策略受众的新签发的身份令牌。当没有账户令牌或有效的存储登录信息时，集成会自动交换它；`mix tuist.login` 在 CI 之外也接受它。自动交换仅对同一服务器、账户和提供的身份令牌重用未过期的会话。更改该身份会触发新的交换，而空白的提供身份会失败而不是重用早期会话。Tuist 会话在没有刷新令牌的情况下持续一小时，因此对于运行时间较长的工作负载，请在会话过期前签发新的身份令牌并再次运行 `mix tuist.login`。按照<.localized_link href="/guides/server/authentication#workload-identity-trust-policies">工作负载身份设置</.localized_link>和<.localized_link href="/guides/server/authentication#flyio-machines">Fly.io 示例</.localized_link>操作.

来自 fork 的拉取请求不会获取 OpenID Connect 令牌，因此它们的运行不会被报告，并且仍然像往常一样通过或失败。在其他提供商处，将 `TUIST_TOKEN` 环境变量设置为账户令牌。按照<.localized_link href="/guides/server/authentication#continuous-integration">持续集成身份验证指南</.localized_link>创建一个。

## 4. 继续使用 `mix test` 和 `mix compile` {#aliases}

<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">共享设置</.localized_link>会为你安装编译和测试别名。`mix test test/my_app_test.exs:12 --trace` 报告运行结果，具有相同的输出和退出代码，编译集成涵盖由 `mix test` 或 `mix phx.server` 触发的构建。找不到任何可执行内容的编译不会被报告。

当你按任务本身的名称调用它们时，这些任务也能工作。Mix 在 `dev` 环境中以这种方式启动任务，因此该任务必须在第二个进程中为测试环境重新开始。将任务添加到首选环境以跳过此步骤：

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## 配置参考 {#configuration-reference}

在 `mix.exs` 的项目选项中，`tuist` 下提供以下选项:

| 选项 | 类型 | 默认值 | 描述 |
| --- | --- | --- | --- |
| `project` | `String` | 无（必需） | `account/project` 格式的项目标识符。 |
| `url` | `String` | `"https://tuist.dev"` | Tuist 服务器的基础 URL。 |
| `cache` | `boolean` 或关键字列表 | 已禁用 | 设置可启用依赖缓存。排除项和额外输入请参阅 <.localized_link href="/guides/features/cache/elixir">Elixir 缓存</.localized_link>。 |
| `test_retries` | `integer` | `0` | 失败测试的重试次数；请参阅 <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">测试重试</.localized_link>. |
| `tags` | `String` 列表 | `[]` | 附加到每次构建的标签；请参阅 <.localized_link href="/guides/features/build-insights/elixir#custom-metadata">自定义元数据</.localized_link>. |
| `values` | map | `%{}` | 附加到每次构建的键值数据。 |

环境变量优先于 `mix.exs`:

| 变量 | 描述 |
| --- | --- |
| `TUIST_PROJECT` | `account/project` 格式的项目标识符。 |
| `TUIST_URL` | Tuist 服务器的基础 URL。 |
| `TUIST_TOKEN` | 用于身份验证的令牌，替代已存储的登录信息。 |
| `TUIST_OIDC_TOKEN` | 全新签发的 OpenID Connect 身份令牌，用于交换 Tuist 令牌。对于 GitHub Actions，其受众必须为 `tuist`；对于其他提供商，则必须与账户的工作负载身份匹配。由 `mix tuist.login` 使用，或在没有账户令牌或有效已存储登录信息时作为回退方案。 |
| `TUIST_OIDC_ACCOUNT` | 拥有该项目的 Tuist 账户句柄。通过账户工作负载身份交换令牌时必需。它用于在现有工作负载身份中进行选择，其本身不授予访问权限。 |
| `TUIST_TEST_RETRIES` | 失败测试的重试次数。 |
| `TUIST_TAGS` | 以逗号分隔的标签，附加到构建中。 |
| `TUIST_VALUES` | 以逗号分隔的 `key=value` 键值对，附加到构建中。 |
| `TUIST_DEBUG` | 设置为 `1` 以打印报告无法发送的原因。 |

报告功能永远不会改变 `mix test` 或 `mix compile` 的退出代码。如果无法发送报告，除非设置了 `TUIST_DEBUG=1`，否则任务不会输出任何信息。

## 后续步骤 {#next-steps}

安装并配置软件包后，你可以使用：

- <.localized_link href="/guides/features/cache/elixir">依赖缓存</.localized_link> 可在本地和 CI 构建中重用已编译的依赖。
- <.localized_link href="/guides/features/build-insights/elixir">构建洞察</.localized_link> 用于跟踪编译时间、警告以及阻碍构建的因素。
- <.localized_link href="/guides/features/test-insights/elixir">测试洞察</.localized_link> 用于跟踪每个测试用例的测试性能。
- <.localized_link href="/guides/features/test-insights/flaky-tests/elixir">不稳定测试</.localized_link> 用于检测并跟踪间歇性失败的测试。
- <.localized_link href="/guides/features/test-sharding/elixir">测试分片</.localized_link> 用于将测试拆分到多个持续集成运行器上。
