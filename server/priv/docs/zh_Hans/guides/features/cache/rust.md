---
{
  "title": "Rust 的 Cargo 构建缓存",
  "titleTemplate": ":title · 缓存 · 功能 · 指南 · Tuist",
  "description": "实验性 Cargo 编译缓存，支持同机复用，已在 Apple 芯片 Mac 上验证。不支持跨机复用。"
}
---
# Rust 的 Cargo 构建缓存 {#rust-cache}

Tuist 的实验性 Cargo 编译缓存可在同一台机器上复用支持的产物，即使在 `cargo clean`切换分支或在其他路径检出之后。该功能已在 Apple 芯片 Mac 上验证；不支持跨机复用。缓存内置于 Tuist CLI 中，无需安装单独的缓存可执行文件或 Cargo 插件。复用可以避免编译，但输入检查和缓存操作会带来额外开销，因此请针对你的工作负载测量总构建时间。

<!-- @snippet: ./_rust-experimental -->

## 启用缓存 {#enable-caching}

按照 <.localized_link href="/guides/get-started/rust-project">Rust 项目设置</.localized_link> 指南连接项目并完成身份验证。然后通过 Tuist 运行构建：

```sh
tuist cargo build --release
```

符合条件的编译会自动进行缓存。无需额外的缓存配置或启用标志。Tuist 会使用现有的项目和服务器配置，自动发现你账户的缓存端点并获取缓存凭据。

如果你使用 mise， <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">配置 Cargo 包装器</.localized_link> 以继续输入常规的 `cargo` 命令。

## 工作原理 {#how-it-works}

在 Cargo 启动之前，Tuist 会恢复你的 registry 和 git 依赖的产物，这些产物是早期构建使用相同的工具链、配置和 profile 生成的，因此 Cargo 会认为它们是最新的。Cargo 仍然负责决定需要重新构建的内容。然后，对于 Cargo 仍然运行的每个符合条件的编译，Tuist 会：

1. 检查本地缓存中是否有匹配的产物。
2. 如果本地未命中，则通过远程执行 API (REAPI) 查询 Kura，下载任何缺失的内容，并在恢复前验证产物。
3. 如果缓存未命中，则运行编译器。编译成功后，它会在本地存储产物，并在获得授权时通过 REAPI 将它们上传到 Kura。远程缓存条目仅在其引用的所有内容都可用后才会发布。

在 CI 中，crate 在 target 目录中的首次编译会在没有增量编译的情况下运行，这与 Cargo 1.99 及更高版本的默认行为一致：没有早期的会话可以复用，CI 不会编辑其编译的内容，并且构建会话会使该编译变慢并使其缓存条目变大。Tuist 会记住 target 目录中的 crate，因此保留其 target 目录的作业会在下次进行增量编译。本地构建会按照 Cargo 的要求进行增量编译，因此全新构建后的首次编辑依然很快。无论哪种方式，缓存条目都是共享的。

同一台机器上的构建共享本地缓存，包括在其他 worktree 或 target 目录中的构建。当另一个构建已经在编译相同的 crate 或运行相同的构建脚本时，Tuist 会等待它并恢复其产物，而不是重复执行相同的工作。如果该构建耗时超过 10 分钟，Tuist 会停止等待并自行编译该 crate。

本地和 CI 构建使用相同的远程缓存协议。读写访问权限来自 Tuist 服务器颁发的缓存凭据以及你账户的 <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">缓存上传策略</.localized_link>。账户可以允许开发者下载，同时将上传限制为 CI 和账户令牌。缓存写入者是受信任的代码生成者：缓存的编译器产物是可执行代码，因此只向你信任的机器和令牌授予写入权限。

如果远程设置失败，本地缓存仍然可用。不可用、缺失或损坏的缓存条目会回退到编译。上传失败不会导致构建失败，也不会丢弃其本地缓存条目。

## 可缓存的内容 {#what-can-be-cached}

缓存支持：

- 库 crate，包括 workspace 和 path crate、带有依赖的 crate 以及带有生成源码的 crate。Tuist 以编译器读取的源码作为键。
- `cargo check` 和 `cargo clippy`，它们仅将库编译为元数据。它们的条目与构建的条目是分开的，因此 check 永远不会向 `cargo build`提供库。如果依赖项 `cargo clippy` 使用普通编译器进行编译，例如 workspace 之外的 path crate，则会复用 `cargo check`.
- 在 Apple 芯片 Mac 以及带有 glibc 的 x86_64 和 arm64 Linux 上，源码检查无法提前作为键的编译，例如使用过程宏、内联汇编或原生库的 crate、过程宏本身以及链接的可执行文件。Tuist 会记录每个编译读取的文件、环境变量和只读命令，例如 `git describe`，并以它们作为键。在 Linux 上，链接读取的系统链接器、C 库和启动文件也是其键的一部分。
- 在相同的平台上，构建脚本运行，包括它们执行的 C 编译（在 macOS 上使用默认的 Apple 编译器，在 Linux 上使用任何动态链接的编译器）。只有当其读取的文件、环境和命令未更改时，才会恢复运行。
- 警告和其他诊断信息，缓存的 crate 会再次显示这些信息，包括 Clippy 的 lint。

以下内容仍会正常构建：

- 在没有 glibc 的 Linux 发行版（如 Alpine）上的构建脚本和记录的编译。
- 连接到网络、启动 Tuist 无法观察的程序（在 Linux 上为静态链接程序）或在其输出目录之外进行写入的构建脚本。
- 自定义 target，以及不受支持的编译器参数或源码输入。
- 过程宏和构建脚本的 Clippy 编译，以及启用 `cargo` lint 组，它通过读取工作区的每个清单及其锁文件 `cargo metadata`.
- 产生意外编译器输出的编译。
- 使用动态加载器设置运行的编译，例如 `LD_PRELOAD`，或使用 `LD_LIBRARY_PATH` Rust 工具链和目标目录之外的目录，例如从你的 shell 或 `build.build-dir` 目标目录之外的目录。

预先存在的全局编译器包装器会禁用 Tuist 的编译缓存和编译器观察器。除 Clippy 之外的自定义工作区包装器也会绕过缓存。请参阅 <.localized_link href="/guides/features/build-insights/rust#other-compiler-tools">编译器工具兼容性</.localized_link>.

缓存键包括包内容、编译器和工具链、参数以及构建环境。Clippy 条目还取决于 Clippy 版本、 `CLIPPY_ARGS`, `CLIPPY_CONF_DIR`, `CLIPPY_DISABLE_DOCS_LINKS`，包的 `Cargo.toml`，以及 `clippy.toml` 或 `.clippy.toml` Clippy 加载的内容。代码检出、目标目录、Cargo 主目录和工具链位置会被替换为占位符，因此在其他路径的检出会重用相同的条目。如果 crate 的输出嵌入了其自身路径，例如通过 `env!("CARGO_MANIFEST_DIR")`，则仅在该路径下重用。凭据、Tuist 报告设置和已识别的 CI 运行元数据不会使条目失效。在编译期间读取这些排除变量的 crate 不会被缓存。

## 验证重用 {#verify-reuse}

Cargo 已经会避免重新构建最新的输出。为了测试 Tuist 的缓存而不是 Cargo 现有的输出，请先构建一次，删除 Cargo 的输出，然后重复相同的构建：

```sh
tuist cargo build --release
cargo clean
tuist cargo build --release
```

符合条件的库可以在第二次构建时恢复；不受支持的 crate 仍会编译。删除 Cargo 的输出不会删除 Tuist 单独的本地缓存。这检查的是重用，而不一定是远程下载：本地缓存命中不需要从 Kura 传输。输入验证和缓存操作会增加开销，因此避免编译并不能保证小型 crate 的构建更快。

要检查缓存命中是否正确，例如在 CI 中作为金丝雀测试，请将任一变量设置为 `sampled` （每 64 个 crate 中检查 1 个，每次构建检查相同的 crate）或 `always`:

- `TUIST_CARGO_VERIFY` 会检查缓存命中所依据的输入是否仍是编译器或构建脚本读取的输入。
- `TUIST_CARGO_VERIFY_RECOMPILE` 会重新编译命中的 crate 并将其输出与缓存的输出进行比较。

被检查的 crate 会进行编译而不是恢复，就像它未被缓存一样，因此其输出始终是最新的，且验证不会改变构建结果。验证永远不会存储或替换被检查 crate 的缓存条目。如果其最新输出与缓存的输出不同，依赖它的 crate 会缓存未命中，并像在未缓存的构建中一样被缓存。增量编译不可重现，因此对于这些 `TUIST_CARGO_VERIFY_RECOMPILE` ，仅比较元数据和依赖信息。使用 `TUIST_DEBUG=1`时，每次检查都会打印一条 `Tuist Cargo cache: verified` 行，发现差异的检查会被计为构建缓存测量中的偏差。

## 检查缓存活动 {#inspect-cache-activity}

打开 **Cargo 缓存** 在你的项目仪表板中检查命中率、记录的传输量、延迟、吞吐量和最近的构建。打开构建的 **缓存** 选项卡，查看各个任务的决策和 CAS 输出。

缺失的测量值不会被计为零，缓存命中也不一定意味着进行了远程下载。请参阅 <.localized_link href="/guides/features/build-insights/rust#cache-measurements">Rust 缓存测量</.localized_link> 了解详情。

## 故障排除 {#troubleshooting}

启用调试输出以检查缓存传输和报告失败：

```sh
TUIST_DEBUG=1 tuist cargo build --release
```

调试输出还会解释为什么未存储某次编译或构建脚本运行。如果没有看到缓存命中，请检查是否有其他编译器包装器优先执行，并确保编译器、标志和环境与填充缓存的构建相匹配。对于远程上传，还需检查身份验证和账户的缓存上传策略。
