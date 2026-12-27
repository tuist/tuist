---
{
  "title": "生成的 Xcode 项目",
  "titleTemplate": ":title · 代码覆盖率 · 功能 · 指南 · Tuist",
  "description": "按文件和按提交衡量 Tuist 生成的 Xcode 项目的代码覆盖率，包括二进制缓存和选择性测试跳过的代码。"
}
---
# 生成的 Xcode 项目 {#generated-xcode-project-code-coverage}

代码覆盖率可以告诉你测试执行了哪些代码行。Tuist 会上传每次 `tuist test` 运行的行覆盖率，并将同一提交的所有运行结果合并为一个数据，涵盖整个项目、每个 target 和每个文件。仪表板的 **代码覆盖率** 页面会显示每次提交的覆盖率以及每个分支的趋势。

<!-- @snippet: ./_xcode-requirements -->

当 Tuist 跳过部分工作时，该数据依然准确。从<.localized_link href="/guides/features/cache/module-cache">二进制缓存</.localized_link>中获取的 target 在构建时会包含覆盖率计数器，因此其代码的衡量方式与从源码构建的代码相同。当<.localized_link href="/guides/features/selective-testing/generated-xcode-project">选择性测试</.localized_link>跳过某个测试 target 时，该 target 会通过 [目标级覆盖率](#target-level-coverage) 保留其在之前运行中的覆盖率，该数据由 Tuist 在每次运行时记录。

## 设置 {#setup}

### 开启覆盖率 {#turn-coverage-on}

在 `Tuist.swift` 的生成选项中开启覆盖率，并开启默认关闭的覆盖率上传功能：

```swift
import ProjectDescription

let tuist = Tuist(
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

开启生成选项后：

- Tuist 生成的每个 scheme 的 test action 都会收集覆盖率，你定义的每个未设置 `coverage` 的 scheme 的 test action 也是如此。设置了 `.options(coverage: false)` 或 `.options(coverage: true)` 的 scheme 会保持其原有值。测试计划自行决定覆盖率：对于 Tuist 生成的测试计划，请将 `coverage: true` 传递给 `.testPlans(_:coverage:)`.
- 你项目自身的 target 会在 Debug 配置下从二进制缓存中读取并预热到缓存中，且包含覆盖率计数器。请参阅 [工作原理](#instrumented-binaries).

`TUIST_COVERAGE_ENABLED` 和 `TUIST_COVERAGE_UPLOAD` 环境变量（`1` 或 `0`）优先于 `enabled` 和 `upload`。请为整个环境（如 CI 工作流）设置它们，而不是为单个命令设置，以确保预热缓存和读取缓存的命令保持一致。

> [!重要] 在所有地方保持值一致
> 生成选项会更改你项目中 target 的缓存键及其测试 target 的选择性测试哈希值。请在每台共享缓存的机器上使用相同的值，不要从环境（例如 `Environment.isCI`）中派生该值。关闭覆盖率的运行不会复用开启覆盖率的运行所产生的二进制文件或选择性测试结果。

### 排除 scheme {#leave-schemes-out}

某些测试套件不应计入你的覆盖率。例如，从另一个进程驱动你的应用或 CLI 的验收测试或端到端测试，会执行覆盖率工具无法看到的代码，收集覆盖率只会让它们变慢。请在其 scheme 的 test action 中关闭覆盖率：

```swift
.scheme(
    name: "AcceptanceTests",
    testAction: .targets(
        ["AcceptanceTests"],
        options: .options(coverage: false)
    )
)
```

无论 `Tuist.swift` 选项或 `TUIST_COVERAGE_ENABLED` 如何设置，该 scheme 都会保持覆盖率关闭状态，其运行结果不计入提交的覆盖率。覆盖率是按 scheme 收集的，因此要排除某个测试 target，请将其移至独立的 scheme 中。

### 运行测试 {#run-your-tests}

像往常一样使用 `tuist test` 运行测试：

```sh
tuist test
```

Tuist 会上传运行收集的覆盖率及其测试结果。这包括<.localized_link href="/guides/features/test-sharding/generated-xcode-project">分片运行</.localized_link>以及使用 `--without-building` 测试在另一个作业中构建的产品的运行。若要将某次运行的覆盖率排除在 Tuist 之外，例如在运行来自 fork 的 pull request 的作业中，请设置 `TUIST_COVERAGE_UPLOAD=0`.

### 在 CI 上完成每次提交 {#complete-each-commit}

一次提交的覆盖率通常来自多个作业：每个 scheme、每个分片或每个平台一个作业。Tuist 无法判断最后一个作业何时报告，因此需要你告诉它。当一次提交的所有测试作业完成后，在依赖于所有这些作业的作业中运行以下命令：

```sh
tuist coverage complete
```

例如，在 GitHub Actions 中：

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

默认情况下，如果依赖的作业失败或被跳过，当前作业也会被跳过。使用 `!cancelled()` 可以强制运行它：失败的测试仍会上报其覆盖率。建议优先使用它而不是 `always()`，因为后者会在取消的工作流的所有测试运行完成前就完成 commit。在其他 CI 提供商中，请将作业设置为无论测试结果如何都运行。

该命令会从 checkout 的 `HEAD`（即测试运行的提交）读取提交信息；传递 `--commit <sha>` 可指定另一个提交。在提交完成之前，其覆盖率显示为 **进行中** ，且不计入其分支的趋势。

完成测试所运行的 commit。在 GitHub 的 `pull_request` 事件中，这是 `actions/checkout` 检出的合并 commit，而不是 pull request 的 head，因此除非你的测试作业也检出了该 commit，否则不要将 `github.event.pull_request.head.sha` 传递给 `--commit`。

如果没有任何操作完成一个 commit，Tuist 会在最后一次上传两小时后自动完成它。稍后到达的覆盖率数据仍然有效。如果到那时缺少了你最近的 commit 都包含的 scheme，该 commit 会被 **不完整**.

### 覆盖率路径 {#coverage-paths}

在包含其他项目的仓库中，使用 `.coverage(upload: true, paths: ["**", "../Shared/**"])`（相对于 `Tuist.swift` 目录的 glob 模式）将覆盖率和基于覆盖率的测试选择限制在属于你项目的文件中。当至少有一个模式不是排除模式时，你的项目在仓库内部构建的本地 Swift 包会自动添加。<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">Xcode 指南</.localized_link>中详细描述了这些模式。

### 在默认分支上运行整个测试套件 {#full-runs}

> [!重要] 设置完整运行
> 选择性测试只有在存在早期运行以传递被跳过的 target 时，才能保持提交的覆盖率完整。请在默认分支上安排一次所有测试的运行，不使用选择性测试：
>
> ```sh
> tuist test --no-selective-testing
> ```
>
> 理想情况下每次合并后运行一次。对于更改较少的仓库，每天或每周运行一次可能就够了。记录的覆盖率在 31 天后过期，因此运行频率应高于此。

传递的覆盖率依赖于完整运行。完整运行会在每个 target 记录的覆盖率过期前刷新它们，并为 Tuist 提供选择性运行未构建的文件的最新状态。两次完整运行之间仓库的更改越多，选择性运行就越容易发现自上次运行以来发生更改的文件，其提交的覆盖率就越 **不完整**.

## Target 级覆盖率 {#target-level-coverage}

单次运行的覆盖率反映的是整个运行期间执行的代码，而不是每个测试目标执行的代码。当选择性测试跳过某个目标时，Tuist 需要知道该目标在早期运行中执行了哪些代码，以便将其覆盖率延续下去。

因此，每次运行时，Tuist 还会记录每个测试 target 执行了哪些文件和代码行。它从 Xcode 为每个测试进程生成的覆盖率数据中读取这些信息，因此无需进行任何链接或配置。它会在 macOS 和模拟器上记录，但不会在真机上记录。tvOS、watchOS 和 visionOS 模拟器需要 Tuist 4.221.0-rc.4 或更高版本。UI 测试不会记录其驱动的 App 的任何信息，因为 App 的代码运行在独立的进程中。

## 工作原理 {#how-it-works}

### 插桩二进制文件 {#instrumented-binaries}

来自二进制缓存的目标是预构建的二进制文件，只有在使用覆盖率计数器构建时，测试运行才能测量其代码。开启覆盖率后，二进制缓存会保留项目自身目标的插桩变体，每个命令都会读取并预热该变体：

- **调试配置** 使用插桩变体：`tuist cache` 负责预热，`tuist generate` 和 `tuist test` 负责读取。
- **发布配置** 始终使用普通变体，因此你交付的软件永远不会包含覆盖率计数器。
- **外部包** 始终使用普通变体。Tuist 仅测量你仓库中的代码。

在与测试作业相同的环境中开启覆盖率并预热缓存，以便 `tuist test` 能找到插桩二进制文件。当某次运行收集覆盖率但从缓存中获取的是普通二进制文件时，Tuist 会发出警告，且不会测量这些目标的代码。<.localized_link href="/guides/features/cache/module-cache#code-coverage">模块缓存</.localized_link>文档详细说明了这些变体。

### 跨机器路径 {#paths-across-machines}

插桩二进制文件会记录相对于其构建时所在代码检出目录的源代码路径，因此在 CI 上预热的二进制文件可以在任何开发者的机器上正确测量文件。

<.localized_link href="/guides/features/cache/xcode-cache">Xcode 缓存</.localized_link>通过前缀映射以相同的方式工作。Tuist 默认在收集覆盖率的构建中关闭此功能，因为 Xcode 自身的覆盖率报告无法解析映射后的路径。在 Xcode 27 及更高版本中，开启 `enableCaching` 后，设置 `prefixMapping: true` 可保持开启状态，从而使覆盖率构建也能跨代码检出共享编译结果：

```swift
.options(coverage: .coverage(enabled: true, prefixMapping: true))
```

Tuist 的上传会解析映射后的路径，但 Xcode 的覆盖率报告和 `xccov` 可能会遗漏这些文件。请参阅<.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">使用前缀映射的覆盖率</.localized_link>.

### 跳过的测试 {#skipped-tests}

当早期成功的运行已使用相同哈希测试过某个测试目标时，选择性测试会跳过该目标。该哈希涵盖目标的源代码、测试及其所有依赖项，因此相同的哈希意味着对相同代码运行相同的测试。Tuist 会复用 [目标级覆盖率](#target-level-coverage) 该早期运行为此目标记录的覆盖率。如果未记录任何内容（例如当时未开启覆盖率，或该运行已超过 31 天），则没有可延续的数据，该提交将被标记为 **不完整**.

选择性运行也不会构建每个文件。对于未编译的文件，只要这些文件自上次完整运行以来未发生更改，Tuist 就会从最近的早期完整运行中提取代码行数据。这就是为什么 [完整运行](#full-runs) 在默认分支上至关重要。

你使用 `--skip-test-targets` 或 `-skip-testing` 手动跳过的测试不会被延续：如果某次运行的提交遗漏了这些测试，则该提交 **不完整**, ，除非该提交下的另一次运行执行了它们。被隔离跳过的测试根本不属于覆盖率范围：Tuist 既不会延续它们，也不会因此将提交标记为 **不完整** 。

### 完整与不完整的提交 {#commit-status}

仪表板上的每个提交都有一个状态：

| 状态 | 含义 |
| --- | --- |
| 进行中 | 运行已上报覆盖率，但 `tuist coverage complete` 尚未针对该 commit 运行，且最后一次上传是在两小时以内。 |
| 完整 | 该提交的所有 scheme 测试均已运行或被延续。 |
| 不完整 | 部分覆盖率无法确定，因此该数值为下限。 |
| 未测量 | 没有运行记录报告该提交的覆盖率。 |

分支的趋势仅包含完整的提交。提交在以下情况下被视为不完整：

- 选择性测试跳过了无法顺延的 target：之前的运行未记录其覆盖率，选择性运行未构建的某个文件自上次完整运行后发生了更改，或者该提交更改了影响所有 target 的文件，例如 `Package.resolved`, `Project.swift` 或 `.xcconfig`.
- 某次运行使用 `--skip-test-targets` 或 `-skip-testing` 跳过了测试，且该提交没有其他运行执行这些测试。
- 某次运行直接从二进制缓存中获取了 target 的纯二进制文件。
- scheme 的每次运行都使用了 `-only-testing` 来缩小测试范围.
- scheme 的覆盖率仅来自包含未提交更改的检出代码上的 CI 运行。

## 性能影响 {#performance-impact}

收集覆盖率会增加开销，主要是在测试完成后，Xcode 编写覆盖率报告以及 Tuist 导出覆盖率时。构建和运行测试的时间与未启用时差不多。插桩构建还会占用更多磁盘空间，包括 DerivedData 和 Debug 二进制缓存。Release 构建和归档不受影响。

## 限制 {#limitations}

### 收集覆盖率的 scheme 的 Release 构建 {#release-builds}

当 scheme 的测试操作收集覆盖率时，Xcode 还会对 `xcodebuild build` 为该 scheme 从源码编译的 target 进行插桩，适用于包括 Release 在内的任何配置。`xcodebuild archive` 会忽略该设置，因此归档永远不会被插桩。请分发归档，或使用 `.options(coverage: false)` 从 scheme 构建 Release 产物.

### 其他覆盖率工具 {#other-coverage-tools}

`-enableCodeCoverage YES` 仅决定运行是否收集覆盖率，与在 Xcode 中的行为一致。它不会让 Tuist 从缓存中读取插桩后的二进制文件，因此请改用 `Tuist.swift` 选项或 `TUIST_COVERAGE_ENABLED`。

若要将数据提供给其他覆盖率工具，可让 `tuist test` 将每次运行的覆盖率写入为 LCOV 格式。这与 Tuist 上传的覆盖率相同，包含相对于仓库的路径以及来自二进制缓存的代码：

```sh
tuist test --coverage-output-path coverage
```

每次运行会写入 `coverage/<result bundle name>.lcov`。使用 `lcov -a` 合并分片运行的文件。该选项需要开启覆盖率上传。

Xcode 自身的覆盖率报告及读取该报告的工具仅包含 Xcode 在该次运行中构建的 target，绝不包含来自二进制缓存的代码。Tuist 的上传会同时测量两者。如果你想在 Xcode 的报告中看到某个 target 的覆盖率，请生成项目时将该 target 设为从源码构建：`tuist generate MyTarget` 会保留 `MyTarget` 为源码，并从缓存中获取其余部分。

## 查询覆盖率 {#querying}

`tuist coverage` 命令读取仪表板显示的内容。如果不指定 `--commit`，它们会读取 `--branch` 或默认分支的最新完整提交：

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

它们均支持 `--json` 参数以用于脚本编写。智能体还可以通过<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 服务器</.localized_link>获取相同的数据.
