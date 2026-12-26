---
{
  "title": "Elixir 代码覆盖率",
  "titleTemplate": ":title · 代码覆盖率 · 功能 · 指南 · Tuist",
  "description": "使用 mix test --cover 上传 Elixir 项目的行覆盖率，并跟踪每个文件、每个应用和每次提交的覆盖率。"
}
---
# Elixir 代码覆盖率 {#elixir-code-coverage}

代码覆盖率可以告诉你测试执行了代码的哪些行。Hex 包会上传每次 `mix test --cover` 运行的行覆盖率，Tuist 会将同一次提交的多次运行合并为一个数据，分别针对整个项目、每个 OTP 应用和每个文件。仪表板的 **代码覆盖率** 页面会显示每次提交的覆盖率，以及每个分支的趋势。

> [重要]
> **前提条件**
>
> - 完成<.localized_link href="/guides/get-started/elixir-project">Elixir 共享设置</.localized_link>，该设置会通过此包路由 `mix test`
> - tuist_ex 1.8.0 或更高版本

## 设置 {#setup}

### 运行带覆盖率的测试 {#run-your-tests}

传入 `--cover`，就像在不使用 Tuist 时运行 `mix test` 一样：

```sh
mix test --cover
```

该包会将覆盖率与运行的测试结果一起上传。测试套件完成后，它还会执行 Mix 覆盖率工具的功能，并使用相同的 `test_coverage` 选项进行配置：

- **摘要** 它会打印每个模块的覆盖率和总计。`summary: false` 可将其关闭。
- **阈值** 当总计低于阈值时，它会使运行失败并返回退出状态 3，除非你设置了其他值，否则默认阈值为 90%：

```elixir
def project do
  [
    test_coverage: [summary: [threshold: 80]]
  ]
end
```

与 Mix 中一样，阈值属于摘要的一部分，因此 `summary: false` 会同时关闭两者。要在不使运行失败的情况下打印摘要，请设置 `threshold: 0`。列在 `test_coverage: [ignore_modules: [...]]` 中的模块将被排除在摘要和上传之外。

Tuist 会跟踪每次提交的覆盖率，因此需要你的项目位于 Git 仓库中：在仓库外运行只会上传测试结果，而不会上传覆盖率。

覆盖率依赖于该包上传的<.localized_link href="/guides/features/test-insights/elixir#git-history">Git 历史记录</.localized_link>，这会将提交置于其所属分支上。持续集成上的运行始终会上传它，而带有 `--cover` 的运行在任何机器上都会上传。使用 `--cover` 时，该包还会查找拉取请求的分支点：它会获取基础分支，并根据需要加深浅克隆。在持续集成中，浅检出也会被加深，但不包含文件内容，直到达到 Tuist 已有的提交，因此提交永远不会在没有其父提交的情况下被上传。设置 `TUIST_GIT_UNSHALLOW_ENABLED=false` 可防止其联系远程仓库。

### 覆盖率路径 {#coverage-paths}

默认情况下，Tuist 会测量仓库中测试运行的每个文件。当仓库还包含其他项目时（如 monorepo），请使用 `paths` 将覆盖率和<.localized_link href="/guides/features/selective-testing/elixir#monorepos">基于覆盖率的测试选择</.localized_link>限制为属于你项目的文件:

```elixir
def project do
  [
    tuist: [
      coverage: [paths: ["**", "../shared/**", "!lib/generated/**"]]
    ]
  ]
end
```

- **模式** 相对于 `mix.exs` 目录的 Glob 模式，因此 `**` 代表整个项目，`../shared/**` 可到达同级目录。`*` 和 `?` 限制在单个目录内，而 `**` 可匹配任意数量的目录。
- **排除项** 以 `!` 开头的模式会排除其匹配的文件，并且优先级高于其他模式。仅包含排除项的列表会保留所有其他文件。
- **路径依赖** 当 `paths` 至少包含一个非排除模式时，仓库内每个路径依赖的 `lib` 和 `priv` 目录会自动添加。

不在 `paths` 内的文件永远不会被存储，因此它们不会出现在任何数据、文件列表或选择读取的每个测试记录中。选择会在检查跟踪文件之前丢弃 `paths` 外更改的文件，因此 Tuist 的默认跟踪文件仅在你的路径内匹配（请参阅 <.localized_link href="/guides/features/selective-testing/elixir#monorepos">Monorepos</.localized_link>）。如果不设置 `paths`，则不会进行任何过滤。

更改 `paths` 不会使提交变得不完整，也不会强制进行完整运行。你添加的文件将从下一次测量它们的运行开始计算。

### 分片运行 {#sharded-runs}

当你<.localized_link href="/guides/features/test-sharding/elixir">对测试进行分片</.localized_link>时，请使用 `--cover` 运行每个分片:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix tuist.test --cover
```

在全新的运行器上，使用分片指南的<.localized_link href="/guides/features/test-sharding/elixir#test-phase">测试阶段</.localized_link>中的引导命令，这可以防止 Mix 在分片下载其构建之前编译每个依赖项，并在其中添加 `--cover`。

分片仅报告其自身的覆盖率，并且不检查阈值，因为它只运行套件的一部分。Tuist 会将一次运行的多个分片合并为一个数据。

每个分片都会将覆盖率计数器添加到其下载的构建中。如果只想执行一次，请将 `--cover` 也传递给构建阶段：

```sh
MIX_ENV=test mix tuist.test.build --shard-max 5 --cover
```

如果你在管道运行之间保留构建目录，并在不收集覆盖率的运行中重用它，请关闭此选项，以使该构建保持没有计数器的状态。

### 在 CI 上完成每次提交 {#complete-each-commit}

提交的覆盖率通常来自多个作业：每个分片、每个数据库版本或每个应用一个作业。Tuist 无法判断最后一个作业何时报告，因此需要你告知它。一旦提交的所有测试作业完成，请在依赖于所有这些作业的作业中运行以下命令：

```sh
MIX_ENV=test mix tuist.coverage.complete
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
    - run: MIX_ENV=test mix tuist.coverage.complete
```

默认情况下，如果依赖的作业失败或被跳过，当前作业也会被跳过。使用 `!cancelled()` 可以强制运行它：失败的测试仍会上报其覆盖率。建议优先使用它而不是 `always()`，因为后者会在所有测试运行完成前就完成已取消工作流的提交。在其他 CI 提供商中，请将作业设置为无论测试结果如何都运行。

该任务从 `GIT_COMMIT` 或检出的 `HEAD` 读取提交；传递 `--commit <sha>` 可指定另一个提交。在提交完成之前，其覆盖率显示为 **进行中** 并且不会计入其分支的趋势中。

完成测试所运行的提交。在 GitHub 的 `pull_request` 事件中，这是 `actions/checkout` 检出的合并提交，而不是拉取请求的 head 提交，因此除非你的测试作业也检出了该提交，否则不要将 `github.event.pull_request.head.sha` 传递给 `--commit`。

如果没有任何操作完成提交，Tuist 会在最后一次上传两小时后自动完成它。稍后到达的覆盖率仍会被计入。如果届时缺少了近期提交中都包含的 scheme，该提交会被 **不完整**.

## 工作原理 {#how-it-works}

### 原生行计数器 {#native-line-counters}

Mix 的覆盖率工具在每次运行开始时都会为 Erlang 的 `cover` 重新编译每个模块，在大型项目中这会变得很慢。该包转而使用运行时的原生行计数器进行统计。它仅重新编译自上次运行以来编译产生的模块，将运行时切换到这些计数器，并在测试套件结束时读取它们。Mix 的覆盖率工具被排除在外，但其摘要和阈值会被保留。

在以下情况下，该包会回退到 Mix 的覆盖率工具，并进行相同的上传：

- 伞项目的根目录。在每个应用程序内部运行测试以进行原生统计。
- 设置了自身 `test_coverage: [tool: ...]` 的项目.
- 没有 JIT 的运行时，无法进行原生统计。

### Tuist 测量的内容 {#what-tuist-measures}

- **应用程序** 每个 OTP 应用程序都是仪表板上的一个目标，具有自己的覆盖率。
- **仅统计产品代码** 测试路径下的文件属于测试代码。Tuist 会存储它们，但不会将其计入任何统计数据中。
- **按文件统计行数** 每行在每个文件中只统计一次，无论它属于多少个模块。
- **函数** 每一行都属于其上方最近开始子句的函数。编译器或宏生成的函数（如 `__info__/1` 或 `__schema__/1`）不会被列出，但它们的行仍会计入所属文件。
- **模板** 在原生统计下，编译到模块中的模板（例如 LiveView 的 `.html.heex`, `embed_templates` 或 `EEx.function_from_file`）会被视为一个独立的文件进行统计，拥有自己的行数且没有函数。Mix 的覆盖率工具不统计模板，因此摘要和阈值会将其排除在外。

因此，Tuist 的数据与 Mix 自身的覆盖率报告在几个方面有所不同：它会排除测试代码，并按文件而非按模块统计行数。原生统计还会观察应用程序启动时运行的代码，并排除编译器证明永远不会运行的行，而 Mix 的工具会将这些行报告为从未覆盖。

### 跳过的测试 {#skipped-tests}

Tuist 无法延续运行中跳过的测试的覆盖率：该包记录的是整个运行执行的内容，而不是每个测试执行的内容。因此，当运行自身的参数通过 `--only`, `--exclude`, `--failed`, `--stale`, `--name-pattern`, `--max-failures` 或指定测试文件或行来跳过测试时，该提交的覆盖率将为 **不完整**, ，除非也运行了未跳过任何内容的相同变体的运行。两次分别跳过不同测试的运行（例如 `--exclude slow` 和 `--only slow`）仍会使提交变得不完整，即使它们合在一起运行了所有测试。

某些测试是故意被排除的，不会导致提交不完整：

- **测试辅助工具的排除项** 默认情况下被 `ExUnit.start(exclude: [...])` 排除的测试是你的项目对测试套件默认运行内容的选择，因此 Tuist 不会将它们计为缺失。请在另一个任务中使用 `--include` 或 `--only` 运行它们，以将其覆盖率添加到提交中。
- **在代码中跳过的测试** 使用 `@tag :skip`.
- **被<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#quarantining">隔离</.localized_link>跳过的测试** 它们会被排除，就像被移除了一样，因此仅由它们覆盖的行将被计为未覆盖。

### 完整与不完整的提交 {#commit-status}

仪表板上的每个提交都有一个状态：

| 状态 | 含义 |
| --- | --- |
| 进行中 | 运行已上报覆盖率，但 `mix tuist.coverage.complete` 尚未针对该提交运行，且最后一次上传是在两小时之内。 |
| 已完成 | 该提交的所有运行中的测试均已运行，或被故意排除。 |
| 不完整 | 部分覆盖率无法确定，因此该数值为下限。 |
| 未测量 | 没有运行记录报告该提交的覆盖率。 |

分支趋势仅包含完整的提交。例如，在以下情况下提交被视为不完整：

- 变体的每次运行都使用其专属参数排除了部分测试。
- 变体的每次运行都缺少部分分片。
- 变体的覆盖率仅来自包含未提交更改的检出环境的 CI 运行。

变体是通过 `--scheme` 传递的标签，例如数据库版本。没有标签的运行视为一个变体。提交的数值会合并每次运行的结果，但 Tuist 会单独检查每个变体的完整性，因此每个变体都需要一次不遗漏任何内容的运行。

## 性能影响 {#performance-impact}

收集覆盖率会增加开销，因此使用 `--cover` 的运行比不使用时耗时更长。首次运行会使用行计数器重新编译模块；后续运行仅重新编译更改的部分，因此开销小得多。在大型项目中，原生计数也比 Mix 的覆盖率工具快得多。

## 局限性 {#limitations}

- **无 HTML 报告。** 原生计数不会将报告写入 `test_coverage: [output: ...]` 目录，如果设置了该目录，运行时会发出警告。仪表板的文件页面会直接显示已覆盖的行。
- **重试不会增加覆盖率。** 启用<.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">测试重试</.localized_link>时，覆盖率基于首次尝试的结果。该次尝试已运行了失败的测试，因此唯一缺失的行仅是不稳定测试在重试时覆盖但在首次尝试时未覆盖的行。
- **来自 Fork 的拉取请求无覆盖率数据。** 只有通过 Tuist 身份验证的运行才会上传覆盖率，而 CI 通常会对来自 Fork 的拉取请求隐藏密钥和身份令牌，因此这些运行不会报告覆盖率。合并后，提交会在你的分支上使用凭据运行，并按常规报告其覆盖率。

## 查询覆盖率 {#querying}

仪表板的 **代码覆盖率** 页面显示每个提交的数值、其应用和文件，以及每次运行覆盖的行数。智能体可通过<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 服务器</.localized_link>获取相同数据。.
