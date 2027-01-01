---
{
  "title": "运行器",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "Tuist 运行器是为 GitHub Actions、Buildkite、GitLab CI 和 Bitrise 提供的托管 macOS 和 Linux 运行器，其缓存与计算资源同置，并与你的本地机器共享。"
}
---
# 运行器 {#runners}

Tuist 运行器是为你的 GitHub Actions、Buildkite、GitLab CI 和 Bitrise 流水线提供的托管 macOS 和 Linux 运行器。无需在 CI 提供商的托管机器上运行作业，只需将作业指向 Tuist <.localized_link href="/guides/features/runners/profiles">配置</.localized_link>，它即可在 Tuist 的集群上运行，紧邻你的团队已经使用的同一<.localized_link href="/guides/features/cache">缓存</.localized_link>，无需安装运行器代理，也无需维护基础设施。要在更改机器前了解是什么导致了你的 CI 账单费用，请参阅 [CI 成本](https://tuist.dev/solutions/ci-costs).

采用它们通常只需对作业进行单行更改：

::: code-group

```diff [GitHub Actions]
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

```diff [Buildkite]
 steps:
   - label: "Test"
     command: tuist test
     agents:
-      queue: macos
+      queue: tuist-macos
```
<!-- -->
:::

## Linux 上的 Android 模拟器 {#android-emulators}

所有配置下的 Linux 运行器均通过 `/dev/kvm` 提供硬件加速虚拟化，因此 x86_64 Android 模拟器（包括 Gradle 托管设备）无需额外配置即可运行。如需安装模拟器并在几秒钟内从快照启动，请参阅 <.localized_link href="/guides/features/runners/android-emulators">Android 模拟器</.localized_link>。.

## 并发限制 {#concurrency-limits}

每个账户在 macOS 和 Linux 上都有独立的 vCPU 和内存并发限制。在 Tuist 接受作业之前，它会检查该作业的<.localized_link href="/guides/features/runners/profiles#machine-shapes">机器规格</.localized_link>是否与该平台上当前运行的所有作业匹配。只有当其 vCPU 和内存都在剩余容量范围内时，作业才会启动；否则它将保持排队状态，直到容量可用。一个平台上的工作永远不会消耗另一个平台的容量。

Air 账户的并发限制是固定的：2 个标准 macOS 任务（16 vCPU / 48 GB），Linux 为 16 vCPU / 64 GB。Pro 和 Enterprise 账户的初始并发限制为 6 个标准 macOS 任务（48 vCPU / 144 GB），Linux 为 64 vCPU / 128 GB。Tuist 会根据日常使用习惯以及无法与当前运行器同时执行的近期排队任务，自动增加并发余量。当并发限制较低时（不超过 12 个标准 macOS 任务，或 Linux 不超过 128 vCPU / 512 GB），限制可每小时调整一次，调整后的额度足以容纳过去一小时内账户运行或排队的最大工作量，并额外预留 25% 的余量。当限制超过该阈值后，每天最多调整一次，每次增幅不超过 50%，且设有安全上限，以防止突发流量导致并发无限制增长。自动调整只会提高并发限制，现有的授权额度和合同约定的最低容量均会予以保留。更高的账户并发限制并不保证机器能够立即就绪。

“ **并发** ”部分在 Runners 仪表板中显示每小时接受的 vCPU 和内存使用峰值，并为每小时开始时已知的限制绘制阶梯线。红色柱状图表示达到了该历史阈值；它们本身并不能证明作业曾处于等待状态。一小时内的增长可能会使其峰值超过该时间段的起始线。当前限制显示在每个图表旁边。在开始跟踪历史记录之前的时期没有显示限制线，而不是使用假设的历史值。

如果工作流在安全上限处持续排队， [请联系我们](mailto:contact@tuist.dev) ，并提供你的账户句柄、平台和预期的并行工作负载，以便我们评估所需的容量。

## 交互式访问 {#interactive-access}

在作业被认领或运行期间，你可以在其运行器上打开 shell 或查看其屏幕，例如检查失败的构建或卡住的模拟器。这两者都需要能够附加到运行器的角色； **“查看者** ”角色无法执行此操作。

Tuist 自身启动的作业权限控制更为严格，类似于 GitLab 中的受保护分支。<.localized_link href="/guides/features/workflows">Workflows</.localized_link> 运行或远程构建产生的作业仅对触发者开放；若由令牌或自动化代理触发，则不对其他任何人开放。由推送至默认分支触发的运行作业，或使用了密钥的作业，仅对有权修改账户密钥的人员开放。有权修改密钥的人员可以查看任何此类作业。

| | 仪表板 | CLI | 平台 |
| --- | --- | --- | --- |
| Shell | **终端** 作业页面上的选项卡 | `tuist runner ssh <job>` | macOS 和 Linux |
| 屏幕 | **VNC** 作业页面上的选项卡 | `tuist runner vnc <job>` | macOS |

这两个命令都接受 Tuist 运行器作业 URL、GitHub Actions 作业 URL 或 GitHub Actions 工作流作业 ID：

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc` 通过 Tuist 服务器在 `127.0.0.1` 上提供作业的屏幕，并持续运行，直到你使用 Ctrl-C 停止它。它会为你的 VNC 查看器打印一个一次性密码，并在 macOS 上在“屏幕共享”中打开该屏幕。使用 `--no-open` 连接其他查看器（如 Linux 上的 TigerVNC 或 Remmina），并使用 `--port` 选择本地端口，而不是使用空闲端口。

任务结束后访问权限即终止。若需保留机器用于调试，请在要检查的步骤之后添加一个等待步骤，例如 `sleep 1800`。

## 网络访问 {#network-access}

任务可以建立到公共互联网的出站连接。私有地址范围（`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`）会被阻止，且运行器不接受任何入站连接。

| 平台 | 出站端口 |
| --- | --- |
| Linux | TCP 22 (SSH)、80 (HTTP) 和 443 (HTTPS)，以及 DNS |
| macOS | 所有端口 |

SSH 涵盖 `git@` 依赖、SSH 子模块、部署密钥以及 `ssh` 或 `scp` 部署。如果 Linux 工作流需要其他出站端口， [请联系我们](mailto:contact@tuist.dev).

<.home_cards>
  <.home_card
    title="GitHub Actions"
    details="Connect GitHub, point runs-on at a Tuist profile, and run your first job on the fleet."
    link="/guides/features/runners/ci-providers/github-actions"
/>
  <.home_card
    title="Buildkite"
    details="Connect your cluster, name a queue after a Tuist profile, and target it from a step."
    link="/guides/features/runners/ci-providers/buildkite"
/>
  <.home_card
    title="GitLab CI"
    details="Connect GitLab once and choose each job’s machine with pipeline tags."
    link="/guides/features/runners/ci-providers/gitlab-ci"
/>
  <.home_card
    title="Bitrise"
    details="Connect your workspace and run builds of your self-hosted runner pools on Tuist profiles."
    link="/guides/features/runners/ci-providers/bitrise"
/>
  <.home_card
    title="API"
    details="Run jobs from your own git forge or orchestrator with one request and follow them with webhooks."
    link="/guides/features/runners/ci-providers/api"
/>
  <.home_card
    title="Profiles"
    details="Choose a platform, size, and Xcode version with named machine profiles you reference from your jobs."
    link="/guides/features/runners/profiles"
/>
  <.home_card
    title="Images"
    details="See what's preinstalled on macOS and Linux runners: Xcode, simulators, the Metal toolchain, Docker, the Android SDK and more."
    link="/guides/features/runners/images"
/>
  <.home_card
    title="Cache volumes"
    details="Keep the Xcode, module and Gradle caches and any other directory between jobs, with a private writable copy for each run."
    link="/guides/features/runners/cache-volumes"
/>
</.home_cards>

## Struo 图操作 {#struo-graph-actions}

<a id="once-graph-actions"></a>

当账户启用远程执行且服务器广播兼容的 worker 能力时，Struo 可以在 Tuist 的 Linux worker 上执行符合条件的图命令操作。这是操作级别的执行，与上述 CI 提供商的任务相互独立。有关设置、镜像要求和兼容性检查，请参阅 <.localized_link href="/guides/features/runners/struo">Struo 远程执行</.localized_link>。

## 为什么选择 Tuist Runners {#why-tuist-runners}

大多数 CI 运行器提供商通过提供更强大的机器和持久化缓存来加速任务，通常是将共享卷挂载回 CI 运行环境中。这有一定帮助，但卷本质上只是磁盘：它只保留之前 CI 运行碰巧留下的内容。它不会通过复制将最新的构建产物就近保存在构建运行处，也无法覆盖代码被构建的其他位置。

构建不再局限于单一位置。相同的代码会在开发者笔记本、CI 环境中编译，并越来越多地由编码智能体和其他自动化环境执行。Tuist Runners 的不同之处在于，无论你使用何种构建系统，它们都共享所有那些环境已经在读写的同一个 <.localized_link href="/guides/features/cache">缓存</.localized_link>。队友在笔记本上预热的产物、智能体生成的产物，或是早期构建留下的产物，在运行器上都会命中缓存，反之亦然。没有单独的 CI 缓存需要预热，加速效果也不局限于 CI。

除此之外，缓存与运行器部署在同一专用网络的同一位置，因此缓存的读写操作保持在内部并靠近计算节点，而无需跨越公共互联网。

综上所述：

- **跨环境共享。** 运行器与你的开发者机器、CI 和编码智能体读写同一个缓存，因此在任何地方完成的工作都能在所有地方预热缓存。
- **与计算节点同址部署。** 缓存流量保留在运行器旁边的内部网络上，而不会通过公共入口传输。
- **快照使用运行器的存储空间。** <.localized_link href="/guides/features/snapshots">快照</.localized_link>镜像会上传至运行器自身的存储空间，并从中下载。
- **统一系统，而非拼凑而成。** 缓存、<.localized_link href="/guides/features/selective-testing">选择性测试</.localized_link>, <.localized_link href="/guides/features/test-sharding">测试分片</.localized_link>和 <.localized_link href="/guides/features/build-insights">构建洞察</.localized_link>均针对同一项目和账户运行，因此运行器不是构建数据的独立孤岛。
