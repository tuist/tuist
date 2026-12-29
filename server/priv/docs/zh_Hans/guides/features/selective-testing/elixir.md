---
{
  "title": "Elixir",
  "titleTemplate": ":title · 选择性测试 · 功能 · 指南 · Tuist",
  "description": "在 Elixir 项目中，利用早期 mix test --cover 运行中每个测试执行的代码，跳过你的更改无法影响的测试。"
}
---
# Elixir 的选择性测试 {#selective-testing-for-elixir}

Hex 包可以跳过你的更改无法影响的测试。在运行 `mix test` 之前，它会询问 Tuist 自最近一次完整运行以来，你的更改能触及哪些测试（基于每个测试在早期运行中执行的代码），然后只运行这些测试。

## 前提条件 {#requirements}

- 通过该包路由 `mix test` 的<.localized_link href="/guides/get-started/elixir-project">共享 Elixir 设置</.localized_link>
- 在 CI 运行中通过 `--cover` 或 `coverage: [enabled: true]` 生成<.localized_link href="/guides/features/test-code-coverage/elixir">代码覆盖率</.localized_link>：运行所有测试的运行还会记录每个测试执行了哪些代码，这也是每次运行进行选择的依据
- 位于 Git 仓库中的项目
- **足够频繁的完整测试运行。** 运行所有测试会成为基线，选择性运行会与其提交历史中最近的一次运行进行对比。使用 1.8.0 或更高版本的 Hex 包时，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定哪些 CI 运行属于此类：默认情况下，是默认分支上的每次运行。如果使用较早版本，请按照 [手动运行所有测试](#running-every-test-yourself) 中所述。

## 设置 {#setup}

在 `mix.exs` 的 `tuist` 选项中设置覆盖率策略并开启覆盖率:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true]
    ]
  ]
end
```

然后运行测试：

```sh
mix test
```

本地运行 `mix test` 会执行所有测试，与不使用 Tuist 时一样。若要在本地也启用选择性测试，请设置 `local: true`。:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, local: true],
      coverage: [enabled: true]
    ]
  ]
end
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` 会在单次运行中开启本地选择性测试，而 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` 则会将其关闭，无论项目配置如何。跳过测试的运行会在输出中显示跳过的数量。

### CI 上的分支规则 {#branch-rules-on-ci}

在 CI 上，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>决定每次运行是选择测试还是运行所有测试，以及是否记录每个测试的执行情况，因此相同的 `mix test` 可在每个分支上运行。默认情况下，默认分支上的运行会运行所有测试并在需要刷新证据时记录每个测试的执行情况，其他所有分支则进行选择。在 **项目设置 → 测试选择** 仪表板中更改规则。<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>提供了直接推送到默认分支的团队、发布分支和合并队列的示例。

这些规则需要 1.8.0 或更高版本的 Hex 包。如果使用较早版本，CI 上的每次运行都会进行选择，因此请按照 [手动运行所有测试](#running-every-test-yourself) 中所述。

### 跟踪的文件 {#tracked-files}

有些文件会影响测试但不会显示在覆盖率中，例如测试读取的 fixture。对跟踪文件的更改会运行所有测试。Tuist 默认在仓库的任何深度跟踪这些文件：

- `mix.exs` 和 `mix.lock`
- `config/**` 和 `test_helper.exs`
- `priv/repo/migrations/**`，因为迁移会更改每个数据库测试所针对的模式
- `.tool-versions`, `mise.toml` 和 `.mise.toml`

在 `tracked_files` 中添加你自己的文件，作为相对于 `mix.exs` 的 glob 模式。以 `!` 开头的模式会排除文件，包括 Tuist 默认跟踪的文件：

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, tracked_files: ["test/fixtures/**", "!config/dev.exs"]],
      coverage: [enabled: true]
    ]
  ]
end
```

> [!NOTE]
> **默认模式在任何位置匹配，你的模式在你的项目中匹配**
>
> - **Tuist 的默认设置** 在仓库的任何深度匹配：`**/mix.lock` 会匹配你的项目、其上方任何目录以及仓库中其他所有项目的 `mix.lock`。
> - **你的模式**, （包括排除项）相对于你的 `mix.exs` 所在目录。在位于 `server/` 的项目中, `test/fixtures/**` 跟踪 `server/test/fixtures/**`，而 `!**/mise.toml` 仅停止跟踪 `server/` 下的 `mise.toml` 文件。
>
> 因此，排除项无法阻止其他项目的文件匹配默认设置。请使用 [覆盖率路径](#monorepos) 来实现此目的。

### 单体仓库 {#monorepos}

默认跟踪的文件在任何深度匹配，因此在包含其他项目的仓库中，其他项目的 `mix.lock` 或 `mise.toml` 发生更改会运行你的所有测试。请使用<.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">覆盖率路径</.localized_link>指定属于你项目的文件:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, paths: ["**", "../shared/**"]]
    ]
  ]
end
```

Tuist 分两步应用它们：

1. **首先是路径。** 你的路径之外的已更改文件会被丢弃：它们不选择任何测试，也永远不会运行所有测试。
2. **然后是剩余内容的跟踪文件。** 跟踪文件模式（包括 Tuist 的默认设置）会与剩余的已更改文件进行匹配。

`paths` 不会关闭任何默认行为；它决定默认配置能看到哪些文件。对于 `server/` 中配置了 `paths: ["**"]` 的项目，对 `atlas/mise.toml` 的更改会在第一步被丢弃，而对 `server/mise.toml` 的更改仍会匹配默认的 `**/mise.toml` 并运行所有测试。要停止跟踪你自己的某个文件，请添加 `!` 模式到 [`tracked_files`](#tracked-files).

仓库内路径依赖的 `lib` 和 `priv` 目录会自动添加到你的 paths 中。如果测试运行的代码不在你的 paths 内，当该代码更改时，该测试不会被选中，因此请列出你的测试所运行的共享代码。如果没有 `paths`，整个仓库都会被计入。

### 手动运行所有测试 {#running-every-test-yourself}

> [!WARNING]
> **这些设置会覆盖分支规则**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` 和 `coverage` 中的 `scope` 会优先于项目分支规则的决定。在使用忽略规则的 1.8.0 之前版本的 Hex 包时，可以使用它们，或者有意让某个作业表现不同。

对于需要执行所有测试的运行，例如默认分支的 CI 任务，可以通过设置 `TUIST_TEST_SELECTIVE_TESTING=0` 来关闭选择性测试。.

#### 记录每个测试的执行内容 {#recording-what-each-test-executed}

Tuist 根据每个测试执行的代码进行选择，这只有在将覆盖率范围限定为测试时才会记录。如果没有自定义范围，分支规则会选择它。使用较早版本的 Hex 包时，设置覆盖率策略后，覆盖率默认限定为测试范围，即使在关闭选择的运行中也是如此。将其范围限定为运行，以仅报告该运行的覆盖率：

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, scope: :run]
    ]
  ]
end
```

记录时会逐个运行测试模块，因此除非进行分片，否则记录的运行耗时更长；将范围限定为运行可保持测试套件的并发性。`TUIST_TEST_COVERAGE` (`1`/`0`) 用于开启或关闭覆盖率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) 为单次运行设置范围，无论配置如何，这样你的 CI 就只能在默认分支上进行记录：

| 运行操作 | 命令 |
| --- | --- |
| 运行所有测试并记录每个测试的执行内容（默认分支） | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 运行所有测试并报告覆盖率 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 进行选择、报告覆盖率并记录每个测试的执行内容 | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| 进行选择并报告覆盖率 | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| 进行选择，不含覆盖率 | `TUIST_TEST_COVERAGE=0 mix test` |

这些命令假定你的配置中已开启覆盖率（`coverage: [enabled: true]`，或传递 `--cover`）；显式传递 `--cover` 始终会收集覆盖率。

仅进行选择而不进行记录的运行会在其输出中说明这一点。它不会刷新 Tuist 的选择依据：它通过的测试在下次仍会根据相同的记录来决定，而自上次记录运行以来新增的测试则始终会运行。没有覆盖率的运行在测试失败时也不会为后续选择留下任何痕迹。请在默认分支上保留记录运行：它们会刷新记录并捕获选择性测试遗漏的内容。

## 工作原理 {#how-it-works}

每次 `mix test` 运行前都会询问 Tuist 你的更改可能影响哪些测试，并打印其决定：

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- 没有选中任何测试的测试模块会被排除在运行之外。在其他模块中，Tuist 未选中的测试会通过过滤器排除。
- 新测试、上次失败的测试、已更改测试文件中的测试以及没有记录覆盖率的测试始终会运行。
- 结合<.localized_link href="/guides/features/test-sharding/elixir">测试分片</.localized_link>, `mix tuist.test.build` 只选择一次并仅规划选中的测试，每个分片只运行这些测试。
- 隔离的测试会像以前一样继续被跳过。
- Umbrella 根目录不会被选中：请在每个应用内部执行选择。

有时覆盖率不会被应用，输出会说明原因：所有测试都会运行。这发生在没有近期基线，或者你的某个 [已跟踪文件](#tracked-files) 发生更改，或者当 Tuist 没有检出提交的文件或用于比较的基线文件时（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

如果更改的文件没有被任何测试的覆盖率包含，也没有任何模式跟踪它，则不会选择任何测试。选择过程永远不会导致运行失败：如果无法连接到 Tuist，所有测试都会运行，并附带警告。

测试运行的 **选择性测试** 选项卡显示了每个测试的决定及原因、更改的文件，并在其 **配置** 选项卡中显示该运行使用的每个已跟踪文件模式。

> [!NOTE]
> **局限性**
>
> 覆盖率只能看到测试执行的代码：如果测试的真实输入是 fixture、数据库、网络或环境，即使没有任何被覆盖的代码发生更改，测试也可能失败，这就是为什么在默认分支上进行完整运行很重要。

> [!TIP]
> **测试覆盖率**
>
> 选择性运行会排除它跳过的测试。Tuist 的<.localized_link href="/guides/features/test-code-coverage/elixir">代码覆盖率</.localized_link>会从之前的运行中继承这些测试的覆盖率，因此该提交的覆盖率数据保持完整。
