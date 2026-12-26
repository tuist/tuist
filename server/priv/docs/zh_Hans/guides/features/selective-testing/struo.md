---
{
  "title": "Struo",
  "titleTemplate": ":title · 选择性测试 · 功能 · 指南 · Tuist",
  "description": "利用早期运行的单次测试代码覆盖率，跳过你的更改无法影响的 Struo 测试。"
}
---
# Struo 的选择性测试 {#selective-testing-for-struo}

Struo 已经可以根据其构建图来选择测试：一次更改会运行依赖于它的测试目标。结合 Tuist，`struo test --coverage-selection` 可以进一步缩小范围。它会根据每次测试记录的代码覆盖率，询问 Tuist 自最近一次完整运行以来，你的更改能触及每个所选目标中的哪些测试，并仅运行这些测试。

## 前提条件 {#requirements}

- Struo 4.4.0 或更高版本
- 为需要缩小范围的测试目标开启<.localized_link href="/guides/features/test-code-coverage/struo">代码覆盖率</.localized_link>（`coverage_per_test = True`)
- 运行器每次接受一个确切测试的测试目标，所有支持单次测试覆盖率的目标类型均支持此功能
- 工作区位于包含 `origin` 远程的 Git 仓库中，且 Struo 在工作区根目录的全新检出状态下运行。工作区可以是仓库的子目录，例如单体仓库中的某个产品。
- **足够频繁的完整测试运行。** 完整运行所有测试会生成一个基线，选择性运行会将其与提交历史中最近的基线进行对比，并执行所有在依赖图中被选中且缺少基线的测试。项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>决定了哪些 CI 运行会生成基线：默认情况下，默认分支上的每次运行都会生成基线。

## 设置 {#setup}

在每个分支上运行相同的命令：

```sh
struo test --all --coverage-selection
```

项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定每次运行是缩减目标范围还是完整运行所有目标，同时决定是否记录每个测试的执行情况以将其作为基线。

> [警告]
> **`--coverage-report` 会覆盖分支规则**
>
> 带有 `--coverage-report` 标志的运行始终会执行所有测试并记录基线，不受项目分支规则的限制。你可以利用它来刻意改变某个任务的执行行为。

使用 `--all` 时，更改是指自基准以来的所有内容：Struo 从构建图中选择目标，然后询问 Tuist 关于每个目标的测试。使用 `--changed-path` 时，你传入的路径必须是整个更改，因为 Struo 会根据其自身的 diff 进行检查：

```sh
struo test --changed-path crates/core/src/palette.rs --coverage-selection
```

没有 `coverage_per_test` 的目标不会被缩小范围：当构建图选择它时，它会像往常一样完整运行。

### 可移植计划 {#portable-plans}

若要在某台机器上决策并在其他地方运行，请改为导出计划。可移植计划仅移除整个目标，因为其作用域必须涵盖每个目标的完整发现过程：

```sh
struo query test-plan --changed-path lib/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json
```

将计划文件保留在受跟踪输入之外或 gitignore 的目录中。添加 `--shards <count>` 以计划仅针对有剩余运行内容的目标进行<.localized_link href="/guides/features/test-sharding/struo">托管分片运行</.localized_link>。

## 工作原理 {#how-it-works}

在做出决策前，Struo 会上传 Tuist 尚未拥有的提交、已检出分支的头部以及提交的文件，作为 Tuist 已知提交的 Git 原始 diff。然后，Tuist 会在提交历史中找到最近的基准，自行对比这两个提交并为每个目标做出决策。由于 diff 发生在 Tuist 端，只要 Tuist 见过该历史，浅克隆即可生效。Struo 会将其决策结果打印到标准错误输出：

```text
Struo: coverage-based test selection: 5 of 231 tests selected, 226 skipped
```

- **精确批次。** Struo 每个批次运行目标中剩余的一个确切测试，并丢弃所有测试都被跳过的目标。其构建图选择仍然决定哪些目标是候选目标。
- **始终运行的测试。** 新增测试、上次失败的测试以及未记录覆盖率的测试（例如启动了 Struo 无法追踪的进程的测试）始终会执行。发生更改的测试文件会触发执行过它的测试套件，而非整个目标。Rust 测试的套件即为其模块路径，例如 `tuist cargo test` 中的情况。: `theme::tests::palette` 是套件 `theme::tests` 中的测试 `palette`.
- **作用域。** 每个目标都是根据相同作用域的运行来决策的：其收集器、工具链和测试配置。对其中任何一项的更改都会从头开始，但编辑源代码或添加测试则不会。
- **报告。** 每个决策后的目标都会作为其自身的测试运行进行报告，并链接到其决策，因此运行的 **选择性测试** 选项卡会显示每个测试的决策及其原因，而项目的 **测试选择** 页面会显示随时间变化的跳过率。被整体跳过的目标会被报告为没有测试的运行。

有时覆盖率不会被应用：目标通过构建图选择的测试会全部运行，Struo 会说明原因。这发生在没有最近基准、跟踪的文件发生更改，或者 Tuist 没有已检出提交或基准的文件来进行比较时（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Struo: coverage-based test selection not applied to cargo_core_unit_tests: tracked_file_changed (Cargo.lock)
```

选择过程永远不会导致你的运行失败：如果无法连接到 Tuist 或检出包含未提交的更改，所有通过构建图选择的测试都会运行，并附带警告。

### 跟踪的文件 {#tracked-files}

有些文件会影响测试，但不会显示在覆盖率中。对其中一个文件的更改会运行其涉及目标的所有测试：

- **工作区级**: Struo 为加载依赖图而读取的文件，例如 `struo.star`、其加载的 Starlark 文件以及各目标类型读取的清单文件（对于 Cargo 工作区，即 `Cargo.toml` 和 `Cargo.lock`），以及目标类型所声明的工作区文件，如 `rust-toolchain.toml` 和 `.cargo/config.toml`.
- **按目标**: 目标在 `coverage_sources` 之外的输入，例如清单、数据文件以及不包含函数的 Rust 文件，覆盖率不会记录这些文件的内容。目标的测试文件不会被追踪：每个测试的覆盖率会指明它所运行的测试文件。

为避免某个文件导致所有测试都被触发运行，可将其移出目标的输入或移入 `coverage_sources`，也可在 `struo.star` 中通过 `test_selection` 将其排除。同一调用还可用于添加自定义文件：

```python
# Changing these runs every test, on top of the files Struo tracks.
# A leading "!" excludes files, Struo's included.
test_selection(tracked_files = ["crates/core/migrations/**", "!docs/**"])
```

模式相对于工作区根目录，并使用 `*`, `**`, `?` 和 `[...]`。当工作区位于仓库根目录之下时，Struo 会为其添加工作区目录前缀，以便 Tuist 将其与仓库路径进行匹配。

### 覆盖率路径 {#coverage-paths}

在包含多个产品的仓库中，`struo.star` 里的 `coverage(paths = ...)` 会将选择范围限制为仅与该工作区相关的文件。对这些范围之外的文件进行修改不会选中任何测试，也不会匹配任何被跟踪的文件，因此修改其他产品的 `mise.toml` 不会触发你的测试运行：

```python
coverage(paths = ["crates/**", "Cargo.toml", "Cargo.lock", "!crates/*/tests/fixtures/**"])
```

以 `!` 开头的模式表示排除，且排除规则优先。如果没有 `paths`，仓库中的每个文件都会被计入。相同的模式也会限制与你的<.localized_link href="/guides/features/test-code-coverage/struo">代码覆盖率</.localized_link>一起存储的文件.

Tuist 在每次运行中为每个列表最多接受 1,000 个模式。对于被追踪的文件，该计数包括 Struo 添加的目标输入。当列表达到 1,000 个时，Struo 会打印警告，优先保留你配置的模式，并丢弃其余部分；运行的 **配置** 选项卡会显示相同的警告。对被丢弃模式所匹配的文件进行更改，将不再导致每次测试都运行。

> [!NOTE]
> **局限性**
>
> - 选择是近似的。覆盖率只能看到测试执行的代码：如果测试的真实输入是测试夹具、资源、网络或环境，那么即使没有任何被覆盖的代码发生改变，测试也可能失败，这就是为什么在默认分支上进行完整运行至关重要。
> - Rust 测试文件只有通过测试实际执行的代码才能为测试提供证据。如果测试文件仅包含常量或 `mod` 声明，则无法提供任何证据，因此修改该文件不会选中任何内容；若需跟踪此类文件，请使用 `test_selection(tracked_files = ...)`。
> - 每个测试都在自己的进程中运行，就像为每个测试使用了精确的过滤器一样。依赖于另一个测试在其进程中留下的状态的测试，其行为就好像它是单独运行的一样。
> - 选择性运行永远不会成为基线，也不会报告自己的覆盖率。Tuist 的<.localized_link href="/guides/features/test-code-coverage/struo">代码覆盖率</.localized_link>会从基线中继承被跳过测试的覆盖率，因此该提交的覆盖率数据保持完整。
> - **预计节省时间** 在“选择性测试”页面中累加被跳过测试的耗时。Rust 测试会报告其耗时，除非其目标设置了 `report_time = False`；未报告耗时的测试不会计入总时长。
