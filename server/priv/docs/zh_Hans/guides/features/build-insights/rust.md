---
{
  "title": "Rust 构建洞察",
  "titleTemplate": ":title · 构建洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 中查找编译缓慢的 crate，比较构建性能，并检查 Rust 编译器警告和错误。"
}
---
# Rust 构建洞察 {#rust-build-insights}

构建洞察帮助你找出拖慢 Cargo 构建的因素，并在影响整个团队前发现性能回退。你可以比较本地构建与 CI 构建，查看构建时间的变化，并检查每次构建中编译的 crate。

> [!IMPORTANT]
> **前提条件**
>
> - 请按照 <.localized_link href="/guides/get-started/rust-project">Rust 项目设置</.localized_link> 连接你的项目并完成身份验证。

## 上报构建 {#report-your-builds}

通过 Tuist 运行你常用的 Cargo 命令：

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo +nightly build --features tracing
```

如果你使用 mise， <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">配置 Cargo 包装器</.localized_link> 以继续使用普通的 `cargo` 命令。你的参数、工具链选择、输出和退出代码保持不变。

## 找出拖慢构建的因素 {#explore-your-builds}

从仪表板的 **“构建”→“构建运行”** 中打开一个构建。使用日期、环境和 Rust 版本过滤器来比较相似的构建。构建及其缓存计数器也可通过 `tuist build cargo list` 和 `tuist build cargo show`, `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`， `list_cargo_builds` 和 `get_cargo_build` <.localized_link href="/guides/features/agentic-coding/mcp">MCP 工具</.localized_link>.

在 **“概览”**, 页面，使用 **“编译器作业”** 查找编译缓慢的 crate。按 **“耗时”** 或 **“开始时间”** （自 Cargo 命令开始以来的时间）排序，或按 crate 名称或根源文件搜索。

每一行代表一个 `rustc` crate 的调用，其中可能包含多个源文件。 **“Crate 根”** 标识其根源文件；耗时针对整个编译器作业，而非仅该文件。一个 crate 可能因不同的目标或配置出现多次。编译器消息被分组在 **“警告”** 和 **“错误”**.

### 跨构建跟踪 crate {#crate-history}

当你的项目可用时， **构建 → Crates** 展示观察到的 crate 及其编译历史。打开一个 crate，比较其在不同构建中记录的耗时和结果，然后追溯一次编译到其 Cargo 构建。相同的清单可通过以下方式获取： `/cargo/crates` 在项目 API 和共享的 MCP 构建实体工具中，使用 `kind: cargo_crates`.

Crate 按其精确记录的根路径、名称和类型分组。更改检出路径可能会拆分历史记录；不区分 profile、feature 和 target triple。这是观察到的编译器作业的清单，而不是工作区中的每个 crate。已缓存或最新的 crate 不会生成编译样本。

### 构建报告归因 {#report-attribution}

经过身份验证的报告可识别个人凭证背后的个人。共享凭证无需识别个人。可选择将 `TUIST_ACTOR_ID` 设置为报告机器上的一个稳定的不透明标识符；默认关闭，显示为未经验证的声明，绝不用于授权。较旧的服务器可能会忽略该声明。请勿在其中放入机密信息。

## 查看耗时 {#timing-boundaries}

构建耗时是整个 Cargo 命令所花费的时间。编译器作业可以并行运行，因此它们的耗时总和不会等于构建耗时。

Cargo 仅编译需要重新构建的 crate。已经最新的 crate 不会出现在编译器列表中。借助 Tuist 的编译缓存，恢复的作业会显示在缓存测量中，而不是作为编译器执行。

Tuist 不会单独测量构建脚本，也不会显示构建时间线。大型构建会显示前 500 个编译器作业，如果记录了更多作业，则会显示提示。

## 查看缓存测量 {#cache-measurements}

`tuist cargo` 包含在 Tuist CLI 中实现的实验性编译缓存。请按照 <.localized_link href="/guides/features/cache/rust">Rust 缓存指南</.localized_link> 进行设置、通过 Kura 进行远程读写、了解支持的编译以及故障排除。

打开 **Cargo 缓存** 在项目侧边栏中，跟踪跨构建的缓存命中率以及记录的传输、延迟和吞吐量测量值。按日期或环境过滤，在每日趋势和单次构建命中率之间切换，或打开最近的构建以检查其缓存活动。没有缓存测量的构建保持不可用状态，而不是计为零。

打开构建的 **缓存** 选项卡，查看任务命中、任务未命中、命中率以及下载和上传的字节数。当构建报告缓存数据时，会出现此选项卡。

- **可缓存任务** 显示哪些编译器和构建脚本任务复用了缓存输出。搜索或过滤任务，检查缓存读写延迟，并展开一行以查看其输出。
- **CAS 输出** 显示制品的下载和上传，包括其大小、耗时和吞吐量。图表统计已完成的传输；已存在的制品和失败的尝试保留在表格中。

**命中** 表示复用了缓存输出。 **未命中** 表示任务进行了编译。命中不区分本地和远程；CAS 输出显示记录的制品操作。

如果详细记录缺失或不完整，页面会显示提示。摘要仍涵盖整个构建。估计避免的编译器工作量为 **而非节省的构建耗时**.

<!-- @snippet: ../cache/_rust-experimental -->

增量编译正常进行构建。

### 运行测试的构建 {#builds-that-run-tests}

`tuist cargo test` 报告整个命令的耗时，包括其测试。它还通过 <.localized_link href="/guides/features/test-insights/rust">Rust 测试洞察</.localized_link>。各个测试结果出现在 **测试**; 下，命令耗时出现在构建洞察中。

## 其他编译器工具 {#other-compiler-tools}

Tuist 保留通过以下方式配置的现有编译器包装器： `RUSTC_WRAPPER`, `CARGO_BUILD_RUSTC_WRAPPER` 或 Cargo 配置，并保持 `RUSTC_WORKSPACE_WRAPPER` 原样。预先存在的全局包装器会禁用 Tuist 的缓存和编译器观察器：Tuist 无法确定该包装器是否实际运行了 rustc。自定义工作区包装器同样会导致报告中的编译器作业数量减少。

Tuist 通过 rustup 查找 Cargo。如果你使用自定义安装，请设置 `TUIST_CARGO_EXECUTABLE` 为其可执行文件路径。通过直接的工具链路径调用 Cargo 会绕过 mise 的包装器。Cargo 别名无法替换诸如 `build`.

如果你使用 Cargo 的 nightly `-C` 选项，请先切换到工作区目录：Tuist 会转发 `-C` 命令，但不会收集其构建耗时。

## 故障排除 {#troubleshooting}

如果构建未显示在仪表板中，请启用调试输出以查看未发送报告的原因：

```sh
TUIST_DEBUG=1 tuist cargo build --workspace
```

报告功能不会改变构建结果。
