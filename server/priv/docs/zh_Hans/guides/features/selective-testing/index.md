---
{
  "title": "选择性测试",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 选择性测试仅运行受最新更改影响的测试，让持续集成在数秒内提供反馈。"
}
---
# 选择性测试 {#selective-testing}

随着项目规模的增长，每次推送都运行所有测试变得不再可行。Tuist 选择性测试仅运行你的更改可能影响的测试，让持续集成在数秒内提供反馈。如需了解其他缩短测试时间的方法（如分片和修复缓慢测试），请参阅 [缓慢测试](https://tuist.dev/solutions/slow-tests).

Tuist 通过以下两种方式之一来决定更改可能影响的内容：

- **通过哈希。** 在生成的 Xcode 项目中，Tuist 使用我们的<.localized_link href="/guides/features/projects/hashing">哈希算法</.localized_link>对每个测试目标及其依赖项进行哈希计算，并跳过哈希已通过的测试目标。
- **通过覆盖率。** Tuist 会记录每个测试在早期运行中执行了哪些文件，并仅运行自最近一次完整运行以来被更改触及代码的测试。如果某个被更改的文件没有被任何测试执行过（例如 README），则不会选中任何测试。

<.home_cards>
  <.home_card
    title="Xcode projects"
    details="Select tests by coverage in Xcode projects Tuist doesn't generate, with tuist xcodebuild test."
    link="/guides/features/selective-testing/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Skip test targets whose hash already passed, or select tests by coverage, in Tuist generated projects with tuist test."
    link="/guides/features/selective-testing/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Run only the tests a change can affect in Elixir projects tested with mix test --cover."
    link="/guides/features/selective-testing/elixir"
/>
  <.home_card
    title="Gradle"
    details="Skip the tests a change can't affect in Gradle projects, with the coverage each test recorded."
    link="/guides/features/selective-testing/gradle"
/>
  <.home_card
    title="Rust"
    details="Skip the Cargo tests a change can't affect, with the coverage each test recorded under tuist cargo test."
    link="/guides/features/selective-testing/rust"
/>
  <.home_card
    title="Struo"
    details="Narrow Struo's graph-selected tests to the ones a change can affect, with struo test --coverage-selection."
    link="/guides/features/selective-testing/struo"
/>
</.home_cards>

## 分支规则 {#branch-rules}

基于覆盖率的测试选择需要完整运行：每次运行所有测试将成为后续运行对比的基线，并记录每个测试的执行情况。分支规则让 Tuist 在每次 CI 运行时决定，是选择性地运行测试还是运行所有测试并记录相关证据。你只需为每个项目设置一次，位置在 **项目设置 → 测试选择** 仪表板中，并且你的 CI 在每个分支上运行相同的命令。

> [!重要]
> **分支规则需要较新的客户端**
>
> 从以下版本开始，运行将遵循项目的分支规则：
>
> | 客户端 | 版本 |
> | --- | --- |
> | Tuist CLI (`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1 或更高版本 |
> | Hex 包 (`tuist_ex`) | 1.8.0 或更高版本 |
> | Gradle 插件 | 0.33.0 或更高版本 |
> | Struo | 4.1.0 或更高版本 |
>
> 在 Xcode 项目中，Swift Testing 测试套件使用 TestCoverageAttribution 0.6.0 或更高版本的 `.coverageAttribution` 特性来记录每个测试的执行情况。旧版客户端无法完全遵循这些规则：它会忽略所选的覆盖率级别，并且在生成的 Xcode 项目中，即使规则要求完整运行，也会继续跳过哈希值已验证通过的 target。此类运行的 **“选择性测试”** 标签页会显示“已设置为运行所有测试，但跳过了未更改的模块”。请更新客户端，或按照各项目类型指南中手动设置部分的说明自行配置完整运行。

### 规则如何决策 {#how-rules-decide}

每条规则通过模式匹配分支并选择一种模式。第一条匹配运行分支的规则将生效。最后一条规则， **所有其他分支**, 匹配所有分支，始终保持在最后且无法删除。

| 模式 | 运行执行的操作 |
| --- | --- |
| **运行所有测试** | 运行所有测试，并收集每个源文件的基础覆盖率。不记录每个测试的具体执行情况。 |
| **运行所有测试，并在需要时记录证据** | 运行所有测试。当证据选择需要刷新时，运行还会记录每个测试的执行情况。 |
| **选择测试** | 仅运行受变更影响的测试，并收集每个源文件的基础覆盖率。 |
| **让 Tuist 决定** | 当需要刷新证据时，运行所有测试并记录其执行情况。否则仅运行受影响的测试。 |

当运行覆盖的测试满足以下任一条件时，Tuist 会刷新证据，例如单个平台上的 Xcode scheme：

- 尚无基线。
- 自基线以来，已跟踪的文件发生了更改。
- 自基线以来，基线测量的文件中超过 10% 发生了更改。这些文件之外的文件（例如 monorepo 中其他项目的文件）不计入在内。
- 过去 24 小时内没有运行记录每个测试的执行情况。
- 某个已更改的文件被基线中超过 25% 的测试执行过，因此每次选择性运行都会再次运行这些测试。

这些阈值由 Tuist 设定，不可配置且可能会更改。覆盖率本身遵循你的项目配置：规则仅决定开启覆盖率的运行是按测试还是按源文件记录，而关闭覆盖率的运行则不进行任何记录。

模式为 glob 表达式：`**` 可跨越斜杠，而 `*` 和 `?` 仅限在分支名称的单个片段内。有两个特殊标记代表 Tuist 已知的分支：

- `{default_branch}` 是项目的默认分支。
- `{long_lived_branches}` 是项目的任一长期分支。

**长期分支** 在 Git 历史、代码覆盖率和测试选择方面的行为与默认分支相同：它们的运行结果会成为基线，其他分支可以针对它们进行选择。默认分支始终属于长期分支之一。

在 **“检查分支”** 中，查看决定其运行的规则及具体执行的操作。

### 默认设置 {#default-setup}

在不做任何更改的情况下，默认分支会运行所有测试并在需要时记录证据，其他所有分支则进行选择。这适合将拉取请求合并到一个默认分支的团队。

![分支规则：默认分支设置为运行所有测试并在需要时记录证据，其他所有分支选择测试](/images/guides/features/selective-testing/branch-rules-default.png)

### 直接推送到默认分支的团队 {#push-to-default-branch-setup}

不通过拉取请求而直接将提交推送到默认分支的团队，同样可以通过 **让 Tuist 决定**. 大多数推送会进行选择，Tuist 会运行所有测试并在证据需要刷新时进行记录。在单体仓库中，对仓库内其他项目的提交不计入 10% 的阈值，因此不会触发全量运行。

![分支规则：默认分支设置为让 Tuist 决定，其他所有分支选择测试](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### 发布分支 {#release-branches-setup}

将 `release/**` 添加为长期分支，以便发布分支保留自己的基线，然后将规则指向 `{long_lived_branches}`。一条规则即可覆盖默认分支和所有发布分支。

![分支规则：将 release/** 作为长期分支，一条规则在每个长期分支上运行所有测试并记录证据，且“检查分支”显示 release/6.2 匹配该规则](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### 合并队列 {#merge-queue-setup}

合并队列会在每个变更合入前对其进行测试，因此其运行应执行所有测试。它的分支是短期的，因此不需要记录证据或成为长期分支。对于 GitHub 的合并队列，添加一条针对 `gh-readonly-queue/**` 的规则，并设置为 **运行所有测试**:

![分支规则：包含 gh-readonly-queue/** 规则设置为运行所有测试，且“检查分支”显示合并队列分支匹配该规则](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### 运行决策 {#what-a-run-decided}

运行结果会在输出中说明规则是如何决策的，例如“运行所有测试，因为项目的分支规则针对此分支做出了该决策”。在仪表板中，测试运行的 **“选择性测试”** 选项卡会说明规则决策的内容及原因，位于运行的选择数据下方：

![测试运行的“选择性测试”选项卡显示该运行执行了所有测试并记录了每个测试的执行情况，因为自基线以来某个受跟踪的文件发生了更改，并带有一个“查看分支规则”按钮](/images/guides/features/selective-testing/run-decision.png)

**“查看分支规则”** 按钮会打开选项卡的 **“配置”** 部分，其中列出了运行请求时的规则，并标记了与其分支匹配的规则：

![测试运行的“选择性测试”选项卡中的“配置”部分，列出了分支规则，并将默认分支规则标记为已匹配](/images/guides/features/selective-testing/run-config.png)

### 覆盖规则 {#overriding-the-rules}

> [!WARNING]
> **显式设置优先于分支规则**
>
> 为运行关闭选择功能（`--no-selective-testing` 或 `TUIST_TEST_SELECTIVE_TESTING=0`）会运行所有测试，无论规则如何设置。使用 `TUIST_TEST_COVERAGE_SCOPE` 或项目配置中的 `scope` 自行设置覆盖率范围，将保留该范围。两者均不设置则让规则来决定。

每种项目类型的指南都描述了这些设置，这也是你使用低于上述版本的客户端设置全量运行的方法。
