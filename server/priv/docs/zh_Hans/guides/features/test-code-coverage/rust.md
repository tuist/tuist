---
{
  "title": "Rust 代码覆盖率",
  "titleTemplate": ":title · 代码覆盖率 · 功能 · 指南 · Tuist",
  "description": "上传 Rust 项目 Cargo 测试的行覆盖率，并按文件、包和提交进行跟踪。"
}
---
# Rust 代码覆盖率 {#rust-code-coverage}

代码覆盖率可以告诉你测试执行了代码的哪些行。Tuist 使用 LLVM 基于源码的覆盖率功能测量每次 `cargo test` 运行的行覆盖率，并将同一提交的多次运行合并为一个数据，涵盖整个项目、每个包和每个文件。仪表板的 **代码覆盖率** 页面会显示每次提交的覆盖率以及每个分支的趋势。

> [!IMPORTANT]
> **前提条件**
>
> - 按照 <.localized_link href="/guides/get-started/rust-project">Rust 项目设置</.localized_link> 指南操作
> - Tuist 4.221.0-rc.1 或更高版本
> - Rust 工具链中的 LLVM 工具（`llvm-tools`）。Tuist 会在 rustup 管理的工具链上安装它们。
> - 你的项目需位于 Git 仓库中

## 设置 {#setup}

### 启用覆盖率 {#turn-coverage-on}

将其添加到工作区根目录的 `Cargo.toml` 中:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
```

如果你改用 `tuist.toml` 配置 Tuist，请在其中添加 `[test_insights.coverage]` 并设置 `upload = true`。

然后像往常一样运行测试：

```sh
tuist cargo test --workspace
```

Tuist 会使用 `-C instrument-coverage` 构建仓库中的 crate，运行测试，并将覆盖率数据与测试结果一起上传。测试的输出和退出代码不会改变。若要为单次运行覆盖此设置，请设置 `TUIST_COVERAGE_UPLOAD=1` 或 `TUIST_COVERAGE_UPLOAD=0`.

覆盖率依赖于 Tuist 在每次收集该数据的运行时上传的 Git 历史记录，这会将提交关联到其所属分支。在 Git 仓库之外运行会上传测试结果，但不会上传覆盖率。如果从提交的检出状态而非分支运行，则没有分支信息，也不会将提交关联到任何分支；在 Tuist 无法识别的 CI 系统上，请使用 `TUIST_GIT_BRANCH` 指定分支名称，如<.localized_link href="/guides/features/test-insights/rust#continuous-integration">持续集成</.localized_link>中所述。

### 覆盖率路径 {#coverage-paths}

默认情况下，Tuist 会测量仓库中测试运行的每个文件。当仓库包含其他项目（如 monorepo）时，请使用 `paths` 将覆盖率和<.localized_link href="/guides/features/selective-testing/rust#monorepos">基于覆盖率的测试选择</.localized_link>限制为属于你项目的文件:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**", "!crates/generated/**"]
```

在 `tuist.toml` 中，将 `paths` 添加到 `[test_insights.coverage]`.

- **模式。** 相对于工作区根目录（即根 `Cargo.toml` 所在目录）的 Glob 模式，与<.localized_link href="/guides/features/selective-testing/rust#tracked-files">跟踪文件</.localized_link>的方式相同。因此，`**` 代表整个工作区，`../shared/**` 可访问同级目录。`*` 和 `?` 仅在单个目录内匹配，而 `**` 可匹配任意数量的目录。
- **排除项。** 以 `!` 开头的模式会排除匹配的文件，并且优先级高于其他模式。仅包含排除项的列表会保留其他所有文件。
- **路径依赖。** 当 `paths` 包含至少一个非排除项模式时，工作区 crate 的每个位于仓库内且非工作区成员的 `path` 依赖的 `src` 目录会自动添加。工作区成员不会被添加：它们就是你模式所描述的项目。

`paths` 之外的文件永远不会被上传或存储，因此它们不会出现在任何统计数据、文件列表或选择性测试读取的逐测试记录中。选择性测试在检查跟踪文件之前会丢弃 `paths` 之外的已更改文件，因此 Tuist 的默认跟踪文件仅在你的路径内匹配（参见 <.localized_link href="/guides/features/selective-testing/rust#monorepos">Monorepos</.localized_link>）。如果不设置 `paths`，则不会进行任何过滤。

更改 `paths` 不会导致提交不完整，也不会强制进行全量运行。你添加的文件将从下次测量它们的运行开始计入。

### 分片运行 {#sharded-runs}

当你<.localized_link href="/guides/features/test-sharding/rust">对测试进行分片</.localized_link>时，每个启用覆盖率的分片都会报告其自身目标的覆盖率，Tuist 会将一次运行的所有分片合并为一个数据。分片有意只运行套件的一部分，因此不会导致提交的覆盖率不完整。

### 在 CI 上完成每次提交 {#complete-each-commit}

提交的覆盖率通常来自多个作业：每个分片或每个功能集一个。Tuist 无法判断最后一个作业何时报告完成，因此需要你手动告知。当提交的所有测试作业完成后，在依赖于这些作业的作业中运行以下命令：

```sh
tuist coverage complete
```

例如，在 GitHub Actions 中：

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

默认情况下，如果依赖的作业失败或被跳过，当前作业也会被跳过。`!cancelled()` 仍会强制执行：即使测试失败也会报告其覆盖率。建议优先使用它而非 `always()`，后者会在工作流被取消且所有测试运行完毕前就完成提交。在其他 CI 平台上，请将作业设置为无论测试结果如何都继续运行。

该命令从检出的 `HEAD`（即测试运行的提交）读取提交信息；传递 `--commit <sha>` 可指定其他提交。在提交完成之前，其覆盖率显示为 **进行中** 并且不会计入其分支的趋势中。

完成测试所运行的提交。在 GitHub 的 `pull_request` 事件中，这是 `actions/checkout` 检出的合并提交，而不是拉取请求的 head 提交，因此除非你的测试作业也检出了该提交，否则不要将 `github.event.pull_request.head.sha` 传递给 `--commit`。

如果没有任何操作完成提交，Tuist 会在最后一次上传两小时后自动完成它。稍后到达的覆盖率数据仍然有效。如果到那时，你最近的提交中都包含的某个 scheme 缺失了，该提交会被 **不完整**.

## 工作原理 {#how-it-works}

### Tuist 测量的内容 {#what-tuist-measures}

- **包。** 每个 Cargo 包都是仪表板上的一个目标，具有其独立的覆盖率。
- **仅限产品代码。** 集成测试、基准测试和示例（`tests/`, 、`benches/` 和 `examples/` 目录以及此类目标）属于测试代码。Tuist 会存储它们，但不会将其计入任何统计指标。`#[cfg(test)]` 模块中的单元测试是其源文件的一部分，因此其代码行数会随源文件一起计算，这与 `cargo llvm-cov` 的行为一致.
- **函数。** 每一行都属于其上方最近的函数。泛型函数无论实例化了多少种类型，都只计算一次。
- **文档测试** 照常运行，但不进行测量。

当将覆盖率范围限定为测试时（在 `[test_insights.coverage]` 下设置 `scope = "test"`，或设置 `TUIST_TEST_COVERAGE_SCOPE=test`），Tuist 还会记录每个测试执行了哪些代码，以用于<.localized_link href="/guides/features/selective-testing/rust">基于覆盖率的测试选择</.localized_link>。为了区分各个测试，此类运行会为测试二进制文件中的每个测试启动一个独立的进程，这与 `cargo test -- --exact <name>` 的行为类似；同时，测试在其从当前包启动的程序（`CARGO_BIN_EXE_<name>`）中执行的代码也会被计入该测试。测试仍然并行运行，最多每个 CPU 运行一个，或由 `--test-threads` 限制。.

### 跳过的测试 {#skipped-tests}

被<.localized_link href="/guides/features/selective-testing/rust">基于覆盖率的测试选择</.localized_link>跳过的测试会延续之前的结果：Tuist 会根据决定跳过它们的那次早期运行的覆盖情况来补充它们所覆盖的内容，从而确保该提交的统计数据保持完整。

当运行自身的参数排除了某些测试时，例如测试名称过滤器、`--skip`, `--ignored`, `-p`, `--exclude`, 、`--lib` 或 `--test`，该提交的覆盖率为 **不完整**, ，除非该提交的另一次运行没有排除任何测试。如果 `cargo test` 在所有测试二进制文件运行完毕前因失败而停止，也会产生同样的效果。添加 `--no-fail-fast` 可继续运行剩余的二进制文件。

有些测试会被故意排除，且不会导致提交的覆盖率变为不完整：

- **被<.localized_link href="/guides/features/test-insights/flaky-tests/rust">隔离</.localized_link>跳过的测试。** 它们会被视为已移除，因此仅由它们覆盖的代码行将被计为未覆盖。
- **其他分片的目标**, ，当你分片运行测试时。
- **被忽略的测试** (`#[ignore]`），默认不运行。

### 未提交的更改 {#uncommitted-changes}

如果从某个检出中运行，且其跟踪的文件存在未提交的更改，那么测量的代码就不属于该提交，因此其覆盖率不计入该提交。运行时会发出警告并列出已更改的文件。只要 Git 未跟踪，CI 任务在源码旁边写入的文件（如构建产物或覆盖率报告）就不算作更改。当只有此类运行测量了某个提交时，其覆盖率为 **不完整**, ，并且 `tuist coverage complete` 会说明原因。

### 完整与不完整的提交 {#commit-status}

仪表板上的每个提交都有一个状态：

| 状态 | 含义 |
| --- | --- |
| 进行中 | 运行已上报覆盖率，但 `tuist coverage complete` 尚未针对该提交运行，且最后一次上传是在两小时以内。 |
| 完整 | 该提交运行中的每个测试都已运行，或被故意排除。 |
| 不完整 | 部分覆盖率无法确定，因此该数值为下限。 |
| 未测量 | 没有运行为该提交报告覆盖率。 |

分支的趋势仅包含完整的提交。

## 性能影响 {#performance-impact}

插桩代码的运行速度会稍慢，且为每个测试启动独立进程也会增加少量开销。Tuist 仅对仓库中的 crate 进行插桩：依赖项的构建与常规构建完全一致，并继续从缓存中获取。Tuist 会在 target 目录中保留你自己 crate 的两种变体，因此在开启和关闭覆盖率的运行之间切换时，除非代码发生更改，否则不会重新构建它们。

## 局限性 {#limitations}

- **自定义 `rustc-wrapper` 与特定目标的 `rustflags`.** 当项目设置了自己的 `rustc-wrapper` 时，Tuist 会改为将 `-C instrument-coverage` 添加到 Cargo 的 `build.rustflags` 中。Cargo 配置文件中的 `target.<triple>.rustflags` 条目会覆盖它们，因此你需要自行在该处添加该标志。若某次运行的测试未生成覆盖率数据，系统会如实提示。
- **已配置的目标运行器。** Tuist 通过自己的运行器启动测试二进制文件。Cargo 配置文件中的 `target.<triple>.runner` 会取代它：运行的覆盖率仍会上传，但 Tuist 无法分辨哪个测试二进制文件执行了哪些测试。通过 `CARGO_TARGET_<TRIPLE>_RUNNER` 环境变量设置的运行器会保留每个测试二进制文件的覆盖率，但不保留每个测试的覆盖率，因此此类运行不会为选择性测试记录任何数据。
- **Fork 的拉取请求无覆盖率数据。** 只有通过 Tuist 身份验证的运行才会上传覆盖率，而 CI 通常会扣留来自 Fork 的拉取请求的密钥和身份令牌。

## 查询覆盖率 {#querying}

仪表板的 **代码覆盖率** 页面显示每次提交的覆盖率数据、包含的包和文件，以及每个文件包含的函数。智能体还可以通过 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 服务器</.localized_link> 获取相同的数据。.
