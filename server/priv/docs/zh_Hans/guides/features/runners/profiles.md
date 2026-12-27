---
{
  "title": "配置文件",
  "titleTemplate": ":title · 运行器 · 功能 · 指南 · Tuist",
  "description": "运行器配置文件是命名的机器规格，你可以从 runs-on 引用它，以便为 Tuist 运行器选择平台、大小、Ubuntu 版本或 Xcode 版本。"
}
---
# 配置文件 {#profiles}

一个 **配置文件** 是账户范围内的命名机器规格。你可以从工作流的 `runs-on` 中引用它，Tuist 会将作业路由到匹配的运行器。配置文件将基础设施选择（平台、大小、Ubuntu 版本或 Xcode 版本）集中在一处，而不是分散在每个工作流文件中，并为你提供一个稳定的标签供 CI 指向。

```yaml
jobs:
  build:
    runs-on: tuist-macos
```

标签是带有 `tuist-` 前缀的配置文件名称。名为 `macos` 的配置文件对应 `runs-on: tuist-macos`；名为 `linux-large` 的配置文件对应 `runs-on: tuist-linux-large`。匹配时不区分大小写。

## 默认配置文件 {#default-profiles}

每个启用运行器的账户都会从两个配置文件开始，因此你无需进行任何配置即可使用集群：

{{runner_default_profiles_table}}

两者都指向其平台的默认<.localized_link href="/guides/features/runners/profiles#machine-shapes">规格</.localized_link>。它们受 **保护**, ，因此无法被删除，且你的工作流所依赖的标签始终能正确解析。你仍然可以更改它们的规格或 Xcode 版本，也可以为其他大小或 Xcode 版本创建额外的配置文件。

## 机器规格 {#machine-shapes}

运行器可用于 macOS（Apple 芯片，在 Mac 集群上虚拟化）和 Linux。每个配置文件固定一种机器规格，即下面目录中的 `(vCPUs, memory)` 组合。

### Linux {#linux}

{{runner_linux_shapes_table}}

Linux 配置文件还会选择 **Ubuntu 版本**, ，就像 macOS 配置文件选择 Xcode 版本一样：

- **Ubuntu 24.04** (（`ubuntu-24.04`），新配置文件的默认值。
- **Ubuntu 22.04** (（`ubuntu-22.04`），适用于仍需要它的旧工作流。GitHub 已弃用其 22.04 托管映像，并将于 2027 年 4 月 17 日移除它；请计划在此之前迁移。

配置文件会保留在你选择的版本上，直到你更改它，因此较新的默认值永远不会自动将你的作业转移到其他操作系统。在 24.04 上构建的二进制文件需要其较新的 glibc (2.39)，可能无法在较旧的系统上运行，并且其系统 Python 拒绝在虚拟环境之外执行 `pip install` (PEP 668)。运行器会设置 `ImageOS` (（`ubuntu24` 或 `ubuntu22`），就像 GitHub 托管的运行器一样，以便设置操作为正确的版本选择构建。

每个 Linux 配置都通过 `/dev/kvm` 支持<.localized_link href="/guides/features/runners/android-emulators">硬件加速的 Android 模拟器</.localized_link>。无需单独的 KVM 配置。

### macOS {#macos}

{{runner_macos_shapes_table}}

8 vCPU / 24 GB 的 macOS 规格运行在 9 vCPU / 24 GB 的虚拟机上，即 18 核 M5 Pro 的一半。运行器配置、运行器名称、并发限制和计费均沿用 8 vCPU / 24 GB 的称呼，且费用不变。

较大的 macOS 规格在集群中运行的机器较少，因此请求该规格的作业可能比在较小规格上运行的相同作业等待更长时间才能启动。当作业受 CPU 限制时，请选择较大的规格，其他情况请保留默认规格。如果不确定，请在两种规格上运行作业并比较仪表板中的持续时间。

macOS 配置文件还会固定 **Xcode 版本**. 。该版本会选择预装了该 Xcode 的运行器映像，因此作业启动时工具链已就绪。请参阅<.localized_link href="/guides/features/runners/images">映像</.localized_link>了解每个映像包含的其他所有内容。目前支持的版本：

{{runner_macos_xcode_versions}}

> [!NOTE]
> 随着我们添加硬件和 Xcode 版本，目录会不断更新。仪表板中的 **新建配置文件** 表单和 `tuist runner profile catalog` 始终显示你的账户当前可用的规格、Xcode 版本和 Ubuntu 版本，因此请将它们视为真实来源。

macOS 运行器的名称显示其运行的 macOS 版本、配置文件的 Xcode 版本及其规格，例如 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-1a2b3c4d5e6f`。该名称出现在作业的 **设置作业** 步骤中（在 GitHub 上）以及 Tuist 仪表板的作业详细信息中。

## 创建配置文件 {#creating-a-profile}

1. 打开 **Runners → Profiles** 账户仪表板中的部分。
2. 选择 **新建配置文件**.
3. 为其命名，选择平台和规格。对于 Linux，还需选择 Ubuntu 版本；对于 macOS，则选择 Xcode 版本。
4. 保存，然后在工作流中使用 `runs-on: tuist-<name>` 引用它.

你也可以通过命令行管理配置文件。创建、修改和删除配置文件需要账户管理员权限（与在仪表板中操作相同），或者使用具有 `account:runners:write` 权限的账户令牌：

```bash
tuist runner profile catalog
tuist runner profile create linux-large --platform linux --vcpus 8 --memory-gb 32
tuist runner profile update linux-large --vcpus 16 --memory-gb 32
tuist runner profile delete linux-large --yes
```

智能体也可以通过 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 服务器</.localized_link> 执行相同操作.

例如，在 8 vCPU / 32 GB 规格上创建一个名为 `linux-large` 的配置文件：

```yaml
jobs:
  integration-tests:
    runs-on: tuist-linux-large
```

或者创建一个名为 `xcode-26-4` 的 macOS 配置文件，并将其锁定为 Xcode `26.4.1`，这样作业就可以在较旧的工具链上运行，而你默认的 `macos` 配置文件则跟踪最新版本：

```yaml
jobs:
  build-legacy:
    runs-on: tuist-xcode-26-4
```
