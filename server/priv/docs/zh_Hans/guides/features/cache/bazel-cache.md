---
{
  "title": "Bazel 缓存",
  "titleTemplate": ":title · 缓存 · 功能 · 指南 · Tuist",
  "description": "通过 Tuist 在团队和 CI 中共享 Bazel 远程缓存条目。"
}
---
# Bazel 缓存 {#bazel-cache}

Tuist 提供了一个 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 缓存，Bazel 将其作为远程缓存进行连接。当操作的输出已存在于缓存中时，Bazel 会跳过该操作并从 Tuist 缓存中拉取结果，从而节省团队和 CI 环境中的编译时间。有关 GitHub Actions 设置，请参阅 [GitHub Actions 上的 Bazel](https://tuist.dev/solutions/bazel-github-actions)。有关远程缓存的工作原理以及自托管缓存与托管缓存的对比，请参阅 [Bazel 远程缓存](https://tuist.dev/solutions/bazel-remote-cache).

## 设置 {#setup}

在 Bazel 工作区根目录下，运行：

```bash
tuist bazel setup
```

这会写入一个 `.bazelrc.tuist` 文件，紧邻你的 `.bazelrc`，连接到最近的 Tuist 缓存区域，并通过每个工作区的凭据助手进行身份验证。它还会在你的 `try-import` 仓库的 `.bazelrc`:

```text
try-import %workspace%/.bazelrc.tuist
```

传递 `--no-add-bazelrc-import` 如果你想自行管理导入。

将 `.bazelrc.tuist` 添加到你的 `.gitignore` 并在每台机器上运行设置，而不是提交它。生成的文件指向当前用户 Tuist 配置目录下的绝对凭据助手路径，以及最接近生成该文件的机器的缓存区域，因此这两个值都不会传递给队友或持续集成运行器。请提交 `try-import` 行所在的 `.bazelrc`，这在每台机器上都是相同的。

设置会保留现有的 `.bazelrc` ，当找不到 Bazel 工作区标记、该文件是符号链接，或者已经配置了远程缓存或 Build Event Service 时，不会对其进行修改。这样，再次运行它也是幂等的。

运行一个常规的 Bazel 命令来验证集成：

```bash
bazel build //...
```

随后，缓存活动会显示在项目的 **Bazel 缓存** 页面的 Tuist 仪表板中，显示缓存传输、下载和上传、读写延迟、吞吐量以及操作缓存命中率。项目的 **概览** 页面包含相同操作缓存命中率的摘要以及构建时长。

要查看某个命令如何使用缓存，请从 **调用**. 调用页面将操作缓存查找与内容对象请求分开，因此你可以区分冷操作缓存和缓慢的制品下载。

## 远程执行 {#remote-execution}

Tuist 还支持在其 Linux 执行器上运行 Bazel 操作，使缓存未命中的任务在远程执行，而非本地机器或 CI 运行器。所有账户均可使用此功能；在设置时传入 `--remote-execution`：

```bash
tuist bazel setup --remote-execution
```

然后，设置会将 Bazel 指向 Tuist 的执行器，位于 `.bazelrc.tuist`”，与远程缓存配合使用。它每次运行时都会查找当前的执行器和镜像，因此请重新运行 setup 而不是复制生成的值。操作使用的是执行器的 Linux 工具链，而不是你本地机器上安装的工具，因此请在工作区中声明操作所需的工具链。

Setup 还会将 `--jobs` 设置为你的账户可同时运行的远程操作数量的两倍，这样每个操作都有下一个操作在等待。否则，Bazel 会并行运行与机器核心数一样多的操作，而 2 核的 CI runner 只能同时保持两个远程操作在运行。

要使用不同的值，请传递 `--jobs` 到命令行，或在 `.bazelrc` 中的 `try-import` 行之后。Bazel 使用它读取到的最后一个值，因此该行 `--jobs` 之前的值会被生成的值覆盖。

### 工具链 {#remote-execution-toolchains}

远程操作在配备 Ubuntu 24.04、GCC 和 Clang（位于 `/usr/bin`）、CMake 和 Python 3 的 Linux x86_64 执行器上运行。它们没有 JDK 和 Rust 工具链。操作可以访问公共 HTTPS。当操作运行的每个工具要么在执行器上的相同路径中存在，要么来自 Bazel 本身时，远程构建才能正常工作。Bazel 下载的工具链（密封工具链）是可靠的选择：它们不依赖于执行器或你的机器上安装了什么，因此构建在笔记本电脑、CI 和 Tuist 的执行器上都会产生相同的输出，并且它们的缓存条目在这三者之间共享。

最常见的故障是检测到运行 Bazel 的机器上的工具链。随后，Bazel 会发送指向诸如 `/Library/Java/...` 等路径的命令, `/opt/homebrew/...` 或 `~/.cargo/bin/rustc`，导致操作在远程失败并提示 "No such file or directory"。 **日志** 和 **命令** 失败操作的卡片会显示该路径。

#### 从 Linux 运行 Bazel，或声明执行平台 {#remote-execution-platform}

Bazel 会为执行平台选择工具链，默认情况下即运行 Bazel 的机器。如果使用的是 Linux x86_64 机器（例如 Tuist Linux runner），则已与执行器匹配。如果使用的是 macOS 或 arm64 机器，请声明并注册一个 Linux x86_64 平台：

```starlark
# BUILD.bazel at the workspace root
platform(
    name = "tuist_linux_x86_64",
    constraint_values = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
)
```

```bash
# .bazelrc
build --extra_execution_platforms=//:tuist_linux_x86_64
```

请勿在此平台上设置 `exec_properties`。设置会通过 `--remote_default_exec_properties` 传递执行器的属性（包括其镜像），而 Bazel 仅将这些属性用于未设置任何属性的平台。

#### C 和 C++ {#remote-execution-cc}

Bazel 自动配置的 C++ 工具链会使用在运行 Bazel 的机器上找到的编译器。在 `/usr/bin` 中装有 GCC 的 Linux x86_64 机器上，这同样适用于远程，但本地和远程使用不同版本的编译器会产生不同的输出，从而导致缓存命中率下降。使用密封的 LLVM 工具链可以同时解决这两个问题：

```starlark
# MODULE.bazel
bazel_dep(name = "toolchains_llvm", version = "1.14.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(llvm_version = "19.1.7")
use_repo(llvm, "llvm_toolchain")

register_toolchains("@llvm_toolchain//:all")
```

#### Rust {#remote-execution-rust}

执行器没有 `rustc`. `rules_rust` 会为其注册的每个执行平台下载 Rust 工具链，因此请固定版本并注册其工具链：

```starlark
# MODULE.bazel
bazel_dep(name = "rules_rust", version = "0.76.1")

rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(
    edition = "2021",
    versions = ["1.90.0"],
)
use_repo(rust, "rust_toolchains")

register_toolchains("@rust_toolchains//:all")
```

大型 crate 的 Rust 编译可能需要超出默认执行器内存的资源。如果操作因内存不足错误而失败，请为该目标分配更大的执行器；请参阅 [执行器规格](#executor-sizes).

#### Java 和 Kotlin {#remote-execution-java}

执行器没有 JDK。默认情况下，Bazel 使用安装在运行 Bazel 的机器上的 JDK（`local_jdk`）来编译和运行 Java，但这在远程环境中不存在。请改用 Bazel 下载的 JDK 之一：

```bash
# .bazelrc
build --java_language_version=21
build --java_runtime_version=remotejdk_21
build --tool_java_language_version=21
build --tool_java_runtime_version=remotejdk_21
```

#### 在为所有人启用前检查构建 {#remote-execution-check}

使用远程执行运行一次完整构建，然后再运行一次相同的构建。第一次构建会显示每个操作是否都能在远程运行；失败操作的页面会显示相关命令和缺失的路径。第二次构建应几乎全部为缓存命中。如果第二次构建出现大量未命中，则意味着操作的输入或环境在两次构建之间发生了变化，例如在运行 Bazel 的机器上找到的工具或通过 `--action_env` 传递的环境变量.

### 限制与计费 {#limits-and-billing}

账户的限制规定了其远程操作同时可占用的 vCPU 和内存上限：

| 方案 | vCPU | 内存 |
| --- | --- | --- |
| Air | 8 | 16 GB |
| Pro 和 Enterprise | 初始 16 个，最高可增长至 64 个 | 初始 32 GB，最高可增长至 128 GB |

在 Pro 和 Enterprise 方案中，当操作等待资源超过几秒钟时，限制会自动提升，每小时最多一次，这样不断壮大的团队无需手动申请。如果你的构建在 64 个 vCPU 时持续排队， [请联系我们](mailto:contact@tuist.dev) ，告知你的账户标识以及构建同时运行的操作数量。

远程执行时间的计费方式与 Linux 运行器时间相同，按执行器规格计费，并共享相同的每月免费分钟数。Air 账户的免费额度用完后，其远程操作将失败，直到下个月或升级账户；在此期间，运行 setup 时不传入 `--remote-execution` 即可在本地构建。

### 执行器规格 {#executor-sizes}

操作默认使用 4 GB 内存和 2 个 vCPU。设置 `tuist-memory-gb` 执行属性以请求更小或更大的虚拟机：

| `tuist-memory-gb` | 内存 | vCPU | 工作区磁盘 |
| --- | --- | --- | --- |
| `2` | 2 GB | 1 | 30 GB |
| `4` （默认） | 4 GB | 2 | 30 GB |
| `8` | 8 GB | 4 | 30 GB |
| `16` | 16 GB | 8 | 30 GB |

例如，添加此 **到** 该 `try-import` 行所在的 `.bazelrc` 以默认请求 8 GB：

```text
build --remote_default_exec_properties=tuist-memory-gb=8
```

对于单个 target，请使用 `exec_properties = {"tuist-memory-gb": "8"}` 在其 Bazel 规则中。仅支持 `2`, `4`, `8` 和 `16` 。 `2` 在相同限制下同时运行的操作数量翻倍，但大型编译器和链接器步骤可能会在其中耗尽内存；将这些 target 改回 `4` 或更大的规格。较大的操作会按比例消耗更多账户分配的 vCPU 和内存限制，从而减少可同时运行的数量。规格必须同时满足这两个限制。生成的 `--jobs` 使用默认规格；在请求更大规格时，可根据需要覆盖它。

执行器目前使用 Tuist 的 Linux amd64 镜像。任意容器镜像、其他执行操作系统与架构、持久化 action worker 以及自带执行器均无法通过 setup 配置。请重新运行 setup 以获取当前镜像和端点。当执行器的构建环境发生变化时，远程 action 会失败并提示你重新运行 `tuist bazel setup --remote-execution`；而在每个 job 中都会执行 setup 的 CI 会自动获取新镜像。

### 运行中的操作与用量 {#running-actions-and-usage}

项目的 **远程执行** 页面展示了当前正在运行和已经运行完成的内容：

- **调用** 优先列出正在运行的 Bazel 调用，每五秒刷新一次，显示每个调用的运行时长以及正在运行和排队的远程操作数量。当 Kura 获取到目标模式后，调用即会显示，并一直保留到其完成报告到达。打开某个调用会显示其 **执行**: 首先是在虚拟机中执行或等待虚拟机的远程操作，然后是最近完成的 50 个操作及其结果（通过、已缓存、失败或错误），每个操作都标有助记符、目标、机器规格和当前耗时。刚完成的操作会显示为 **正在完成** 状态，最长持续一分钟，直到其记录到达。点击每一行都会打开该操作的页面；在操作运行期间，页面会显示其状态、机器和摘要，并在完成后加载完整记录。执行网关在预先准备的虚拟机上运行的操作在运行期间不会列出；它们会出现在已完成的操作中。在搜索或过滤列表时，不会显示正在运行的调用。
- **分析** 始于 **执行** 和 **总执行时间** 所选时间段的数据，包含与上一时间段相比的变化以及随时间变化的图表。总执行时间是每个操作的执行器在其虚拟机中运行的时长，包括获取输入和上传输出，但不包括排队或准备虚拟机的时间。这就是 **用量** 页面计费的时间。从缓存提供的结果不计入执行。

相同的数据也可通过 `GET /api/projects/{account_handle}/{project_handle}/remote-execution/activity` 和 `GET /api/projects/{account_handle}/{project_handle}/remote-execution/usage` （可选 `from` 和 `to`，默认过去 30 天，最多跨越 366 天），以及 `get_remote_execution_activity` 和 `get_remote_execution_usage` MCP 工具获取。

### 远程操作耗时 {#remote-action-timings}

其余的 **分析** 以及 **调用** 表格的其余部分涵盖了记录了远程阶段的操作：平均及 p50/p90/p99 排队和执行时间，包含与上一时间段相比的变化、趋势图表，以及指向每个调用阶段耗时的链接。可按日期过滤（最多 90 天）。调用表格显示每个调用的平均、p50 和 p90 执行时间。可通过命令、目标或调用 ID 进行搜索，按状态、命令、目标或远程操作数量进行过滤，并按除“调用”之外的任何列进行排序。搜索和表格过滤仅适用于调用表格，不适用于分析。

打开调用的 **远程执行** 标签页查看其 **执行**, ，其远程操作按耗时（从长到短）或开始时间排序：每个远程操作占一行，显示其相对于性能分析的开始时间、耗时，以及一个分为排队、输入获取、执行和输出上传时间的条形图，比例按页面上最长的操作缩放。将鼠标悬停在条形图上可查看每个阶段的耗时。该表格使用上传的 Bazel 分析文件，并仅将服务器阶段与同一分析线程中明确的操作关联。

缺失耗时表示 **未记录**, ，而非零。较旧的分析文件、缺失的操作间隔以及 Bazel 省略的短暂阶段可能会导致表格为空，即使发生了远程工作也是如此。记录的重试会在每个操作内累加。服务器元数据可以描述缓存结果，因此这些耗时既不是全新执行的证明，也不是可计费用量。客户端输入上传和本地执行输出的上传不包含在输出上传时间内。

相同的数据也可通过构建步骤 REST 端点获取，使用 `remote_execution=true` 以及 `list_bazel_build_steps` / `get_bazel_build_step` MCP 工具。计时数据与 profile 步骤一同保留 90 天。

### 检查远程操作 {#inspect-a-remote-action}

当 Tuist 的执行器记录一个操作时，其在调用的 **远程执行** 选项卡会链接到该操作的页面。 **概览** 显示状态和退出代码、队列、输入获取、执行和输出上传时间、该操作是已调度还是在为调用租用的 worker 上运行、worker、内存、超时和操作摘要。失败的操作还会显示一个 **错误** 卡片：按文件分组的在其标准错误中识别出的编译器错误（支持 Clang、GCC、Swift、javac、Go 和 rustc 格式），若未识别出任何错误，则显示其退出代码和标准错误的末尾内容。 **日志** 在带有行号的单个日志中显示标准输出，随后是标准错误，并高亮显示错误行。与 CI 作业日志一样，它会默认滚动到底部，并且 **加载更早的行** 用于向前翻页。每条记录保留每个流的前 16 KiB；执行器还会将更长的流完整存储为运行产物，因此日志和 **错误** 卡片涵盖了所有输出。超过 16 MiB 的流仅保留其前 16 KiB 和最后 16 MiB。日志中的标记会指示字节缺失的位置及原因：例如从超长流中跳过，或未存储（如副本已过期）。 **命令** 卡片位于 **概览** 显示命令行，通过 **复制** 按钮可复制该命令行，以及工作目录和输出路径，还有折叠区域中的环境和平台属性。

名称包含 `TOKEN`, `SECRET`, `PASSWORD` 或 `KEY`的环境变量，以及以此方式命名的标志的值，将显示为 `****`。记录为尽力而为：没有链接的行表示没有记录能明确匹配其输出，并非表示该操作在本地运行。记录保留 90 天。REST 端点 `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations/{invocation_id}/remote-actions` 和 `.../remote-actions/{operation_id}` 以及 `list_bazel_remote_actions` / `get_bazel_remote_action` MCP 工具返回相同的记录； `.../remote-actions/{operation_id}/logs/{stdout|stderr}` 和 `get_bazel_remote_action_log` 按字节范围读取日志。存储的日志副本属于运行产物，并随套餐的运行产物保留窗口过期。

## 构建洞察 {#build-insights}

默认情况下， `tuist bazel setup` 还会配置 Bazel 的 Build Event Service，使已完成的命令显示在 **调用** 仪表板中。请参阅 <.localized_link href="/guides/features/build-insights/bazel">Bazel 构建洞察</.localized_link> 了解仪表板显示的内容及如何附加自定义元数据。

如果你只需要远程缓存而不想发送构建事件流，可通过以下方式退出：

```bash
tuist bazel setup --no-build-insights
```

## 持续集成 {#continuous-integration}

使用以下方法之一对 CI 进行身份验证 <.localized_link href="/guides/server/authentication#continuous-integration">身份验证指南</.localized_link>，然后运行 `tuist bazel setup` 作为检出步骤的一部分运行一次，以便 `.bazelrc.tuist` 反映运行器的正确区域。请参阅 <.localized_link href="/guides/integrations/continuous-integration">持续集成指南</.localized_link> 以获取特定于提供商的示例。

## 数据保留 {#data-retention}

Tuist 将远程缓存观测数据保留 90 天。请参阅 <.localized_link href="/guides/server/data-retention">数据保留</.localized_link> 以了解完整政策。
