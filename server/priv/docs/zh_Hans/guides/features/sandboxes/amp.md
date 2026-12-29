---
{
  "title": "Amp",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 沙盒（Linux 或 macOS）上运行 Amp 工作区的 orb，或使用 Tuist Mac 插件为任何 Amp 线程提供 Mac 以进行 Xcode 构建。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) 将每个线程的工具运行在 [orb](https://ampcode.com/docs/orbs)中，这是一台已检出该线程代码仓库的机器。Tuist 可以成为您 Amp 工作区的 [自托管 orb 提供商](https://ampcode.com/docs/orbs/self-hosted)：选择它的每个线程都会在自己的 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>（Linux 或 macOS）中运行。您无需自行运行或托管任何内容。

若要使线程保留在当前的 orb 上，并仅在 Mac 上构建、测试和运行 Apple 平台代码，请使用 [Tuist Mac 插件](#remote-mac) 来替代。

## 连接 Amp {#connect}

您需要同时是 Amp 工作区和 Tuist 账户的管理员。

1. 在 Amp 中，打开工作区的 **设置 → Orbs**, ，点击 **添加 Orb 提供商**, 并命名，例如 `tuist`。成员通过此名称选择提供商。复制 `aop_live_…` 令牌；Amp 仅显示一次。
2. 在提供商的 **编辑** 对话框中，添加您想要提供的 **Orb 类型** 并选择默认值。Linux 类型匹配的内存与 [Amp 自身的 orb](https://ampcode.com/docs/orbs/sizes-and-costs)相同。每个 orb 每 GiB 内存保证获得四分之一 vCPU，并在机器有空闲核心时突发至 16 个 vCPU（请参阅<.localized_link href="/guides/features/sandboxes#guaranteed-cpu">保证 CPU</.localized_link>):

   | 类型 | 规格 |
   | --- | --- |
   | `linux` | Linux，8 GiB 内存，2 个保证 vCPU |
   | `linux-tiny` | Linux，2 GiB 内存，0.5 个保证 vCPU |
   | `linux-small` | Linux，4 GiB 内存，1 个保证 vCPU |
   | `linux-medium` | 与 `linux` 相同 |
   | `linux-large` | Linux，16 GiB 内存，4 个保证 vCPU |
   | `linux-xxlarge` | Linux，32 GiB 内存，8 个保证 vCPU |
   | `linux-3xlarge` | Linux，44 GiB 内存，11 个保证 vCPU |
   | `macos` | macOS 及默认 Xcode，8 vCPU，8 GiB 内存 |
   | `macos-xcode-<version>` | macOS 及该 [Xcode](#xcode)，8 vCPU，8 GiB 内存 |

   Linux 类型的工作区为 10 GB，macOS 类型为 30 GB。

3. 在 Tuist 中，打开 **沙盒** 在账户仪表板中，点击 **连接** 在 Amp 卡片上，并粘贴令牌。

卡片显示 **已连接** ，即 Tuist 正在为该提供商提供服务。一个 Tuist 账户只能为一个提供商提供服务。任何能在 Amp 中使用该提供商的人，其运行的 orb 都会在该连接的 Tuist 账户上执行并计费。要停止，请点击 **断开连接** 在卡片上，或在 Amp 中关闭该提供商。

## 启动线程 {#start-a-thread}

在 Amp 的新线程编辑器中，点击 **Orb**, ，在 **自托管**, 下选择 Tuist 提供商，并选择一种类型，例如对于需求低于 `linux` 的仓库选择 `linux-small`，或对于需求更高的仓库选择 `linux-large`。从 Amp CLI：

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos
```

线程会终身保持其 orb 类型。如果没有指定类型，它将使用提供商的默认类型。要为每个新线程使用同一种类型，请在 **默认 Orb** 的 Amp **设置 → Orbs**.

### 选择 Xcode {#xcode}

`macos` 运行默认的 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>。若要运行其他版本，请添加一个以其命名的 orb 类型，并将点替换为短横线：`macos-xcode-26-1-1` 运行 Xcode 26.1.1，`macos-xcode-27-0` 运行 Xcode 27.0。为仓库固定的每个 Xcode 版本添加一个类型，并像其他类型一样在每个线程中选择它：

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos-xcode-26-1-1
```

如果 Tuist 不再提供某个 Xcode 版本的类型，当新 orb 启动时将会失败。但 Tuist 已经在其上启动的 orb 在 Tuist 停止提供该 Xcode 版本后仍会继续恢复运行。

Amp 会克隆仓库，运行你的 `.agents/setup` 脚本并设置 Git 凭据，这与每个 orb 的操作相同。每个 orb 还可以读取你账户的 Tuist <.localized_link href="/guides/features/cache">缓存</.localized_link>.

## 暂停与保留 {#retention}

当线程空闲时，Amp 会暂停其 orb。下一条消息会恢复它，且文件完好无损。

- **Linux：** 运行中的进程在暂停后得以保留。暂停时间过长的 orb 会被移至归档存储，并在收到下一条消息时恢复，通常会连同其内存和运行中的进程一并恢复。恢复过程会先下载已存储的内存，因此可能需要数十秒。Linux orb 会保留其文件，直到 Amp 删除该线程的 orb。
- **macOS：** 暂停或处于错误状态 7 天的 orb 会被删除。该线程的下一条消息会启动一个新的 orb，Amp 会再次运行 `.agents/setup`。机器上的第一个 macOS orb 会安装 Amp CLI，因此启动可能需要长达两分钟。

如果 orb 保持空闲且未被 Amp 暂停（例如暂停指令未到达），它会在十分钟后被暂停，此时几乎不消耗 CPU。

## 从任意 Amp 线程使用 Mac Sidecar {#remote-mac}

Tuist Mac 插件为 Amp 线程提供一个包含 Xcode、iOS 模拟器和 Homebrew 的 macOS 沙盒，同时线程继续在其所在位置运行，例如在 Amp 自己的 Linux orb 上。向 Amp 请求任务，它会在需要时启动一台 Mac：

> 在设置屏幕添加深色模式切换，在 iOS 模拟器中运行应用，并向我展示截图。

Amp 在其运行环境中编辑代码。在 Mac 上执行每条命令前，插件会运行 `tuist sandbox sync`，复制 Git 未忽略的文件（无论是否已提交），之后仅复制发生更改的文件。Mac 上生成的构建产物和其他被忽略的文件会保留在原地，因此构建保持增量。该插件添加了这些工具，以及一个 `remote-mac` 技能，用于指示 Amp 何时以及如何使用它们：

| 工具 | 功能 |
| --- | --- |
| `tuist_mac_start` | 创建或复用当前线程的 Mac，并进行同步 |
| `tuist_mac_shell` | 同步后在 Mac 上运行命令 |
| `tuist_mac_screenshot` | 在线程中显示模拟器或屏幕 |
| `tuist_mac_download` | 将文件复制回来，例如构建好的 `.app` |
| `tuist_mac_stop` | 删除当前线程的 Mac |

Mac 预装了 Tuist CLI，当项目通过 mise 固定了版本时，会运行项目指定的版本；`tuist_mac_shell` 会将 mise 的 shims 置于 `PATH` 最前面。使用 Tuist 4.218.0 或更高版本时，Mac 上的每条命令都会<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">单独登录到你账户的缓存</.localized_link>；使用 4.215.0 到 4.217.x 版本时，Amp 会先运行 `tuist auth login`。

每个线程使用一台 Mac。Amp 会将仓库固定的 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> 版本传给 `tuist_mac_start`，该版本可通过 `.xcode-version` 等文件指定，也可以直接请求指定（如 "use Xcode 26.1.1"）；若未指定，Mac 将运行仓库 <.localized_link href="/guides/features/sandboxes#repository-toolchain">在 `tuist.toml` 中固定的</.localized_link> Xcode 和 macOS 版本，否则使用默认版本。Mac 会保留其 Xcode 环境，因此切换版本意味着需要停止当前 Mac 并启动另一台。当 Mac 处于空闲状态时，Tuist 会将其暂停，后续命令会将其恢复。任务完成后，Amp 会将其删除；被遗留的 Mac 在暂停 30 天后也会被删除。与其他任何沙盒一样，Mac 也会计入你的 Tuist 账户用量。

### 设置 {#remote-mac-setup}

1. **安装插件。** 它只有一个文件， [`tuist-mac.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-mac.ts)。要让 Amp 工作区中的所有人都能使用，工作区管理员可在线程中让 Amp 执行以下操作：

   > 将 https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-mac.ts 添加到我们的工作区插件中。

   Amp 会将其提交到工作区的 [插件仓库](https://ampcode.com/docs/customize/global-plugins-and-skills) 并在推送前进行确认。如果要求“添加到我的个人插件”，则仅为你自己安装；或者将文件另存为仓库中的 `.amp/plugins/tuist-mac.ts`，以便仅在该仓库中使用。该插件是一个副本：要更新它，可让 Amp 用同一 URL 的最新版本替换它。
2. **安装 Tuist CLI** 在 Amp 运行的地方。在 orbs 上，将其添加到仓库的 [`.agents/setup`](https://ampcode.com/docs/orbs/customizing) 脚本中，例如 `mise use -g tuist@latest`，或 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. **让 CLI 使用你账户的沙盒。** 在 orbs 上，按照<.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link>中的说明将你的 Amp 工作区连接到 Tuist 账户。随后 orbs 会自动登录并获得沙盒访问权限。在其他环境中，例如 Linux 机器上的 Amp CLI，请以账户成员身份运行 `tuist auth login`，或将 `TUIST_MAC_TOKEN` 设置为具有 `account:sandboxes:write` 权限的<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>，并加上 `ci` 以便 Mac 使用缓存。插件会将 `TUIST_MAC_TOKEN` 传递给 CLI 以代替 `TUIST_TOKEN`，因此如果你的 orbs 已有 `TUIST_TOKEN` 但不具备该权限，也请设置此变量。
4. **指定要使用的账户**, 如果仓库没有包含 `project = "<account>/<project>"` 的 `tuist.toml`。在 Linux 上，CLI 无法从 `Tuist.swift` 读取账户信息。请在 Amp 项目的环境变量中将 `TUIST_MAC_ACCOUNT` 设置为你的账户句柄。如果没有设置，Amp 会将 `Tuist.swift` 中 `fullHandle` 的账户传递给 `tuist_mac_start`.

CLI 仅通过 `tuist.dev` 访问 Mac，因此限制网络访问的环境只需允许该域名。要使用不在 `PATH` 中的 CLI，请将 `TUIST_MAC_CLI` 设置为其路径。

不支持 Amp 插件的代理（如 Claude Code 或 Cursor）可通过 Tuist MCP 服务器和 CLI 实现相同功能，详见<.localized_link href="/guides/features/sandboxes#coding-agents">编码代理的 Mac Sidecar</.localized_link>.

### 使用 Tuist Mac 替代 Amp 的 macOS Satellites {#remote-mac-satellites}

Amp 也有自己的云端 Mac， [macOS Satellites](https://ampcode.com/docs/orbs/mac)，目前面向加入等待名单的工作区开放测试。当线程可以同时启动两者时，Amp 的内置指令会将 macOS 任务发送到其 satellites，因此很少选择该插件。要让线程使用 Tuist Mac，请执行以下操作之一：

- **为自己关闭 macOS Satellites。** 每个成员可在 **Mac Satellites** 的 Amp [设置 → 实验性功能](https://ampcode.com/settings/experimental-features).
- **为工作区关闭。** 当工作区的 orbs [在 Tuist 上运行](#connect)时，工作区管理员可以设置 **Orb 运行位置** 到 **仅限自托管** 在 Amp 的工作区设置中，位于 **Orbs**. 这样 Agent 将无法启动 Amp 托管的 Satellite，成员也无法使用 Amp 内置的 Orb，因此请仅在所有线程都运行在你自己的 Orb 提供商上时才执行此操作。
- **请求使用 Tuist Mac。** 在提示词中添加“对于 macOS 任务，请使用 `tuist_mac_*` 工具，而非 macOS Satellite”，或将其添加到 Amp 工作区设置中的工作区 Agent 指导中，以确保所有线程都遵循此规则。
