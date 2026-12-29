---
{
  "title": "Xcode 代码覆盖率",
  "titleTemplate": ":title · 代码覆盖率 · 功能 · 指南 · Tuist",
  "description": "将 Xcode 项目的代码覆盖率上传至 Tuist，并按文件和提交跟踪覆盖率。"
}
---
# Xcode 代码覆盖率 {#xcode-code-coverage}

代码覆盖率可以告诉你测试执行了哪些代码行。Tuist 会上传每次测试运行的行覆盖率，并将同一提交的多次运行合并为一个数值，分别展示项目、每个 target 和每个文件的覆盖率。仪表板的 **代码覆盖率** 页面会显示每次提交的覆盖率，以及每个分支的趋势。

<!-- @snippet: ./_xcode-requirements -->

> [提示]
> 如果你使用 Tuist 生成项目，请改为参考<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">生成项目指南</.localized_link>：它会测量来自二进制缓存的代码，并延续选择性测试跳过的测试目标的覆盖率。

## 设置 {#setup}

### 收集覆盖率 {#collect-coverage}

在 `Tuist.swift` 中开启覆盖率上传。默认情况下该功能处于关闭状态：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

环境变量 `TUIST_COVERAGE_UPLOAD`（`1` 或 `0`）的优先级高于该选项，例如可用于在运行来自 fork 的拉取请求的任务中关闭上传。

然后开启 **代码覆盖率** 在 scheme 的 test action 中 (**编辑 Scheme › 测试 › 选项**), 或在运行时传递 `-enableCodeCoverage YES`，并通过 `tuist xcodebuild test` 运行测试:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuist 会将运行收集的覆盖率及其测试结果一起上传。

### 在 CI 上完成每次提交 {#complete-each-commit}

一次提交的覆盖率通常来自多个任务：每个 scheme、分片或平台各一个。Tuist 无法判断最后一个任务何时完成上报，因此需要你手动告知。当某次提交的所有测试任务完成后，在一个依赖于这些任务的任务中运行以下命令：

```sh
tuist coverage complete
```

以 GitHub Actions 为例：

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

默认情况下，如果其依赖的作业失败或被跳过，当前作业也会被跳过。`!cancelled()` 仍会强制执行：失败的测试依然会上报覆盖率。建议优先使用它而非 `always()`，因为后者会在所有测试运行完毕前就完成被取消工作流的提交。在其他 CI 平台上，请将该作业设置为无论测试作业结果如何都继续运行。

该命令会从检出目录的 `HEAD` 读取提交，即你的测试所运行的提交；传递 `--commit <sha>` 可指定其他提交。在提交完成之前，其覆盖率显示为 **进行中** 且不计入该分支的趋势。<.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">生成项目指南</.localized_link>中详细描述了每种状态。

完成测试所运行的提交。在 GitHub 的 `pull_request` 事件中，这是 `actions/checkout` 检出的合并提交，而不是拉取请求的 head 提交，因此除非你的测试作业也检出了该提交，否则不要将 `github.event.pull_request.head.sha` 传递给 `--commit`。

如果没有任何操作完成提交，Tuist 会在其最后一次上传两小时后自动完成该提交。稍后到达的覆盖率数据仍会被计入。如果到那时，你近期提交中均包含的某个 scheme 缺失，则该提交会被 **不完整**.

### 覆盖率路径 {#coverage-paths}

默认情况下，Tuist 会测量仓库中测试运行的每个文件。当仓库还包含其他项目（如 monorepo）时，请使用 `paths` 将覆盖率和<.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">基于覆盖率的测试选择</.localized_link>限制在属于你项目的文件中:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **模式。** 相对于 `Tuist.swift` 所在目录的 glob 模式，因此 `**` 代表整个项目，`../Shared/**` 可到达同级目录。`*` 和 `?` 限制在单个目录内，而 `**` 可匹配任意数量的目录。
- **排除项。** 以 `!` 开头的模式会排除匹配的文件，且优先级高于其他模式。仅包含排除项的列表会保留其他所有文件。
- **本地 Swift 包。** 在 Tuist 生成的项目中，当 `paths` 至少包含一个非排除项模式时，系统会自动添加项目从仓库内部构建的本地 Swift 包的目录：`Tuist/Package.swift` 中的 `.package(path:)` 依赖项以及项目的 `.local(path:)` 包。

`paths` 之外的文件永远不会被存储，因此它们不会出现在任何数值、文件列表或选择性测试读取的每个测试记录中。选择性测试在检查跟踪文件之前会丢弃 `paths` 之外的已更改文件，因此 Tuist 默认的跟踪文件仅在路径内匹配（请参阅 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">Monorepos</.localized_link>）。如果不设置 `paths`，则不会进行任何过滤。

更改 `paths` 不会使提交变得不完整，也不会强制进行完整运行。你添加的文件将从下一次测量它们的运行开始计入。

## 跳过的测试 {#skipped-tests}

当运行使用 `-skip-testing` 跳过测试时，其测量范围小于该提交测试的覆盖范围，且 Tuist 无法从早期运行中延续这些测试。该提交的覆盖率为 **不完整**, 除非该提交的另一次运行执行了它们。为保持提交完整，请在每次提交的至少一次运行中执行所有测试。

隔离跳过的测试根本不属于覆盖率的一部分，因此它们永远不会使提交变为 **不完整**.

## 性能影响 {#performance-impact}

收集覆盖率会增加额外开销，主要是在测试完成后，Xcode 编写覆盖率报告以及 Tuist 导出覆盖率时。构建和运行测试的耗时与未开启时大致相同。

## 查询覆盖率 {#querying}

`tuist coverage` 命令读取仪表盘显示的数据。未指定 `--commit` 时，它们会读取 `--branch` 或默认分支的最新完整提交：

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

测试运行自身的覆盖率可通过 `tuist test show <test-run-id>` 查看.

它们均支持 `--json` 参数，便于编写脚本。
