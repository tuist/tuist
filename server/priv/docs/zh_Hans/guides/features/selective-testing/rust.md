---
{
  "title": "Rust",
  "titleTemplate": ":title · 选择性测试 · 功能 · 指南 · Tuist",
  "description": "利用早期运行的每个测试的代码覆盖率，跳过你的更改无法影响的 Cargo 测试。"
}
---
# Rust 的选择性测试 {#selective-testing-for-rust}

`tuist cargo test` 可以跳过你的更改无法影响的测试。它会根据每个测试在早期运行中记录的代码覆盖率，向 Tuist 询问自最近一次完整运行以来你的更改能影响到哪些测试，并只运行这些测试。

## 前提条件 {#requirements}

- 已配置 <.localized_link href="/guides/get-started/rust-project">Rust 项目设置</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/rust">代码覆盖率</.localized_link>为你的 CI 运行开启：运行所有测试的运行也会记录每个测试的覆盖率，这也是每次运行进行选择的依据
- 使用 Rust 的标准测试工具（libtest）进行测试，并采用其默认的捕获输出
- 你的项目位于 Git 仓库中
- **足够频繁的完整测试运行。** 全量测试运行会成为基线，选择性运行会与其提交历史中最近的一次进行对比。使用 Tuist CLI 4.221.0-rc.1 或更高版本时，你项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定哪些 CI 运行属于此类：默认情况下，是默认分支上的每次运行。如果使用较早版本，则需要自行设置，具体方法如 [手动运行全量测试](#running-every-test-yourself) 中所述。

## 设置 {#setup}

在工作区根目录的 `Cargo.toml` 中设置覆盖率策略，位于 coverage 旁边：

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

如果你改为在 `tuist.toml` 中配置 Tuist，请在其中添加 `[selective_testing]` 并设置 `strategy = "coverage"`。

然后像往常一样运行测试：

```sh
tuist cargo test --workspace
```

本地运行会执行所有测试，与不使用 Tuist 时一样。若要在本地也进行选择，请添加 `local = true`:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) 可为单次运行开启或关闭本地选择，无视配置中的设置。

### CI 上的分支规则 {#branch-rules-on-ci}

在 CI 上，你项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定每次运行是进行选择还是运行所有测试，以及是否记录每个测试的执行情况，因此相同的 `tuist cargo test` 可在每个分支上运行。默认情况下，默认分支上的运行会执行所有测试，并在需要刷新证据时记录每个测试的执行情况，而其他所有分支则进行选择。可在以下位置更改规则： **项目设置 → 测试选择** 在仪表板上。<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>提供了直接推送到默认分支的团队、发布分支和合并队列的示例。

这些规则需要 Tuist CLI 4.221.0-rc.1 或更高版本。如果使用较早版本，CI 上的每次运行都会进行选择，因此需要自行运行所有测试，具体方法如 [手动运行全量测试](#running-every-test-yourself) 中所述。

### 跟踪的文件 {#tracked-files}

有些文件会影响测试但不会显示在覆盖率中，例如测试读取的 fixture 和资源。将它们列在 `tracked_files` 中，作为相对于工作区根目录的 glob 模式：对其中任何一个的更改都会运行每个测试。以 `!` 开头的模式会排除文件，包括 Tuist 默认跟踪的文件。

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **默认模式在任何位置匹配，你的模式在工作区中匹配**
>
> - **Tuist 的默认设置** 在仓库的任何深度匹配：`Cargo.toml`, `Cargo.lock`、构建脚本（`build.rs`）、Cargo 配置文件（`.cargo/config`, `.cargo/config.toml`) 和工具链版本锁定 (`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock` 匹配你的工作区、其上方任何目录以及仓库中每个其他项目的 lockfile。
> - **你的模式**, （包括排除项）相对于你的工作区根目录。当工作区位于 `cli/` 时, `tests/fixtures/**` 跟踪 `cli/tests/fixtures/**`，而 `!**/*.md` 仅停止跟踪 `cli/` 下的 Markdown 文件。
>
> 因此，排除项无法阻止另一个项目的文件匹配默认设置。请使用 [覆盖率路径](#monorepos) 来实现此目的。

### Monorepos {#monorepos}

默认跟踪的文件在任何深度匹配，因此在包含其他项目的仓库中，对另一个项目的 `Cargo.lock` 或 `mise.toml` 的更改会运行你的所有测试。请使用 <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">覆盖率路径</.localized_link> 指定属于你项目的文件:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

与 `tracked_files` 类似，这些模式相对于你的工作区根目录。Tuist 分两步应用它们：

1. **首先是路径。** 丢弃路径之外更改的文件：它们不选择任何测试，也永远不会运行所有测试。
2. **然后是剩余部分的跟踪文件。** 跟踪文件模式（包括 Tuist 的默认设置）会与剩余更改的文件进行匹配。

`paths` 不会关闭任何默认行为；它决定默认行为能看到哪些文件。对于位于 `cli/` 且配置了 `paths = ["**"]` 的工作区，对 `server/mise.toml` 的更改会在第一步被忽略，而对 `cli/Cargo.lock` 的更改仍会匹配默认的 `**/Cargo.lock` 并运行所有测试。要停止跟踪你自己的某个文件，请向其中添加一个 `!` 模式以 [`tracked_files`](#tracked-files).

仓库内工作区 `path` 依赖的 `src` 目录会自动添加到你的 paths 中。如果测试运行的代码不在你的 paths 内，当该代码发生更改时，该测试不会被选中，因此请列出你的测试所运行的共享代码。如果没有 `paths`，整个仓库都会被计入。

### 手动运行全量测试 {#running-every-test-yourself}

> [!WARNING]
> **这些设置会覆盖分支规则**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` 以及覆盖率配置中的 `scope` 会优先于项目分支规则的决定。在使用早于 4.221.0-rc.1 的 Tuist CLI（会忽略这些规则）时，或者有意让某个任务表现不同时，可以使用它们。

对于应执行所有测试的运行（例如默认分支的 CI 任务），请使用 `--no-selective-testing`（或 `TUIST_TEST_SELECTIVE_TESTING=0`).

#### 记录每个测试的执行内容 {#recording-what-each-test-executed}

Tuist 根据每个测试执行的代码进行选择，这仅由范围限定为测试的覆盖率运行记录。如果没有自定义范围，分支规则会进行选择。使用较早的 CLI 时，在设置覆盖率策略后，覆盖率默认范围限定为测试，即使在关闭选择的运行中也是如此。将其范围限定为运行，以仅报告该运行的覆盖率：

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

任一作用域都会在独立进程中运行每个测试；运行作用域仅停止记录每个测试的执行内容。`TUIST_TEST_COVERAGE` (`1`/`0`) 用于开启或关闭覆盖率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) 为单次运行设置范围，无视配置中的设置，因此你的 CI 可以仅在默认分支上进行记录：

| 运行执行的操作 | 命令 |
| --- | --- |
| 运行所有测试并记录每个测试的执行内容（默认分支） | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| 运行所有测试并报告覆盖率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| 进行选择、报告覆盖率并记录每个测试的执行内容 | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| 进行选择并报告覆盖率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| 进行选择，无覆盖率 | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

这些命令假设你的配置中已开启覆盖率（`upload = true`); `TUIST_TEST_COVERAGE=1` 会在未开启时为运行开启覆盖率。

仅进行选择而不记录的运行会在输出中说明这一点。它不会刷新 Tuist 的选择依据：通过的测试在下次仍根据相同的记录来决定，而自上次记录运行以来新增的测试则始终会运行。没有覆盖率的运行在测试失败时也不会为后续选择留下任何痕迹。请在默认分支上保留记录运行：它们会刷新记录并捕获选择所遗漏的内容。

## 工作原理 {#how-it-works}

`tuist cargo test` 通过其自带的测试运行器来运行你的测试二进制文件。在开启覆盖率的情况下，或者当选择性测试跳过了某个二进制文件的部分测试时，它会在独立进程中运行该二进制文件的每个测试，因此记录的覆盖率仅属于该单个测试。在运行之前，它会向 Tuist 询问你的更改可能影响哪些测试，并打印其决定结果：

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Tuist 未选中的测试会被报告为已过滤，就像 Cargo 报告被名称过滤器排除的测试一样。无论跳过的测试列表有多长，它们都不会出现在 Cargo 的命令行中。
- 新测试、上次失败的测试、已更改测试文件中的测试以及没有记录覆盖率的测试始终会运行。
- 文档测试始终运行：它们不记录覆盖率，因此 Tuist 无法判断它们依赖于什么。
- 你的测试名称过滤器、`--skip`, `--ignored` 和 `--include-ignored` 会首先应用，与 Cargo 中的行为一致。退出代码、输出顺序和快速失败的行为与 `cargo test` 相同.
- 选择机制会与相同目标三元组的运行记录进行比较。带有 `TUIST_SCHEME` 标签的运行会与具有相同标签的运行进行比较。
- 使用<.localized_link href="/guides/features/test-sharding/rust">测试分片</.localized_link>时，规划命令（`tuist cargo test --no-run --shard-*`）只选择一次，并且仅规划包含选中内容的测试目标，每个分片都会跳过其余部分。
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">隔离的测试</.localized_link>会继续保持静音或跳过状态。

有时不会应用覆盖率：所有测试都会运行，并在运行结束时给出警告说明原因。这发生在没有近期基线的情况下，或者当能够影响任何测试的文件发生更改时，例如 `Cargo.toml`, `Cargo.lock`、构建脚本或你的某个 [已跟踪文件](#tracked-files)，或者当 Tuist 没有已签出提交的文件或用于比较的基线时（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

签出中的未提交更改也被视为更改，当它们导致所有测试都运行时，警告中最多会列出其中五个。如果某个已更改的文件未被任何测试的覆盖率包含，且没有任何模式对其进行跟踪，则不会选择任何测试。选择性测试永远不会导致运行失败：如果无法连接到 Tuist，所有测试都会运行，并附带警告。

测试运行的 **选择性测试** 选项卡会显示每个测试的决策及其原因，以及已更改的文件。

> [!NOTE]
> **限制**
>
> - 选择机制仅适用于 Tuist 可以读取其测试输出的命令：安静模式（`-q`）、详细模式（`-v`）、替代格式（`--format json`, `--message-format`）、未捕获输出（`--nocapture`, `--show-output`）以及测试工具中除过滤器、`--skip` 之外的选项, `--exact`, `--ignored`, `--include-ignored`, `--test-threads` 和 `--color` 会运行所有测试。具有自定义测试工具（`harness = false`）的目标始终完整运行。
> - 你在 Cargo 配置文件（`target.<triple>.runner`）中或通过 `CARGO_TARGET_<TRIPLE>_RUNNER` 设置的自定义目标运行器会取代 Tuist 的运行器，此时会运行所有测试。
> - 当开启覆盖率或选择性测试跳过了其所属二进制文件的部分测试时，每个测试都会在独立进程中运行，就像对每个测试使用 `--exact` 一样。如果某个测试依赖于同一二进制文件的其他测试在其进程中留下的状态（例如静态计数器），其行为就如同单独运行一样。
> - 覆盖率仅能看到测试执行的代码，包括它从你的包中启动的程序，例如 `CARGO_BIN_EXE_<name>`。如果测试的实际输入是固件、资源、网络或环境，即使没有任何被覆盖的代码发生更改，它也可能失败，这就是为什么在默认分支上进行完整运行很重要。

> [!TIP]
> **测试覆盖率**
>
> 选择性运行的覆盖率报告会省略它跳过的测试。Tuist 的<.localized_link href="/guides/features/test-code-coverage/rust">代码覆盖率</.localized_link>会从早期的运行中继承这些测试的覆盖率，因此该提交的覆盖率数据保持完整。
