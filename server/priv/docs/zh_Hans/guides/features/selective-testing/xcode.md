---
{
  "title": "Xcode",
  "titleTemplate": ":title · 选择性测试 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 未生成的 Xcode 项目中，借助 tuist xcodebuild test 记录的每个测试的覆盖率，跳过更改无法影响的测试。"
}
---
# Xcode 的选择性测试 {#selective-testing-for-xcode}

在 Tuist 未生成的 Xcode 项目中，`tuist xcodebuild test` 会记录每次测试在早期运行中执行了哪些文件，并在后续运行中跳过你的更改未触及代码的测试。它适用于 XCTest 和 XCUITest 测试。

> [!TIP]
> 如果你使用 Tuist 生成项目，请改为参考<.localized_link href="/guides/features/selective-testing/generated-xcode-project">生成项目指南</.localized_link>：它还会在构建任何内容之前，跳过哈希值已通过的所有测试目标。

## 前提条件 {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">代码覆盖率</.localized_link>会在 CI 运行中上传。执行所有测试的运行会记录每个测试执行了哪些文件。
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 或更高版本** 由你的测试目标链接。在 Xcode 中，添加该包并将 `TestCoverageAttribution` 添加到每个测试目标的 *Link Binary With Libraries* 阶段。切勿将其链接到 App 目标。缺少它的环境目标会始终运行。
- **macOS 或模拟器** Tuist 记录每个测试在 macOS 及 iOS、tvOS、watchOS 和 visionOS 模拟器上的执行情况，而非真机。tvOS、watchOS 和 visionOS 模拟器需要 Tuist CLI 4.221.0-rc.4 或更高版本。
- **足够频繁地运行完整测试。** 每次执行所有测试的运行都会成为基线，选择性运行会将其与同一 scheme 和平台上提交历史中最近的一次运行进行比较。使用 Tuist CLI 4.221.0-rc.1 或更高版本时，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定哪些 CI 运行属于此类：默认情况下，是默认分支上的每次运行。如果使用较早版本，请按照下文使用 `--no-selective-testing` 自行运行。

## 设置 {#setup}

在 `Tuist.swift` 中设置覆盖率策略，位于覆盖率上传配置旁边：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

然后通过 `tuist xcodebuild` 运行测试并指定 scheme，在每个分支上使用相同的命令：

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

本地运行会执行所有测试，除非你传入 `.coverage(local: true)` 或设置 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`.

Tuist 会在 scheme 测试计划（`-testPlan`，否则为默认计划）的测试目标中进行选择，如果没有测试计划，则在其测试操作中进行选择，并通过 `-only-testing` 和 `-skip-testing` 进一步缩小范围。没有选中测试的测试目标会通过 `-skip-testing` 跳过，因此 xcodebuild 仍会构建它们；单个测试会在测试过程中由 TestCoverageAttribution 跳过。输出会说明选中了多少测试，或者为何运行所有测试。当所有测试都被跳过时，xcodebuild 不会运行，Tuist 会报告一次空的、通过的运行。

### CI 上的分支规则 {#branch-rules-on-ci}

在 CI 上，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定每次运行是选择测试还是执行所有测试，以及是否记录每个测试的执行情况，因此相同的 `tuist xcodebuild test` 命令可在每个分支上运行。默认情况下，默认分支上的运行会执行所有测试并在需要刷新证据时记录每个测试的执行情况，而其他所有分支则进行选择。你可以在以下位置更改规则： **项目设置 → 测试选择** 仪表板上的位置。<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>提供了直接推送到默认分支的团队、发布分支和合并队列的示例。

这些规则需要 Tuist CLI 4.221.0-rc.1 或更高版本。如果使用较早版本，CI 上的每次运行都会进行选择，因此你需要按照以下方式自行运行所有测试： [自行运行所有测试](#running-every-test-yourself) 中所述。

### 跟踪的文件 {#tracked-files}

如果某个更改的文件未被任何测试的覆盖率包含（例如 README），则不会选择任何测试。但有些文件仍可能影响测试而不会出现在其覆盖率中：测试读取的 fixture、运行时加载的资源或生成的文件。请将它们列为跟踪的文件，即相对于 `Tuist.swift` 所在目录的 glob 模式，其中任何一个文件发生更改都会运行所有测试：

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

你的模式会添加到 Tuist 的默认模式中：`Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` 和 `.xcode-version`。以 `!` 开头的模式会排除其匹配的文件，包括 Tuist 的默认文件。

> [!NOTE]
> **`project.pbxproj` 是一个跟踪文件**
>
> 对它的更改会触发运行所有测试，因为构建设置存储在其中。在包含文件引用的项目中，只要添加、移除或重命名文件，它就会更改。而使用同步文件夹的项目（Xcode 16 及更高版本创建的布局）则很少更改它。

> [!NOTE]
> **默认模式在任何位置匹配，你的模式在你的项目中匹配**
>
> - **Tuist 的默认模式** 会在仓库的任何深度进行匹配，因此 `Package.resolved` 会在你的项目、其上方的任何目录以及仓库中的其他所有项目中被跟踪。唯一的例外是 `.xcode-version`，它仅在仓库根目录下被跟踪。
> - **你的模式**, （包括排除模式）相对于 `Tuist.swift` 所在目录。如果 `Tuist.swift` 位于 `ios/` 中，, `Tests/Fixtures/**` 会跟踪 `ios/Tests/Fixtures/**`，而 `!**/project.pbxproj` 则仅停止跟踪 `ios/` 下的 `project.pbxproj` 文件。

运行的“选择性测试”选项卡中的“配置”选项卡会列出该运行使用的每个模式（包括 Tuist 的默认模式），并标记更改的文件所匹配的模式。

### 单体仓库 {#monorepos}

默认跟踪的文件会在任何深度进行匹配，因此在包含其他项目的仓库中，更改另一个项目的 `Package.resolved` 或 `.xcconfig` 会运行你的所有测试。请使用<.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">覆盖率路径</.localized_link>指定属于你项目的文件。:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist 分两步应用它们：

1. **首先是路径。** 路径之外的更改文件会被丢弃：它们不会选择任何测试，也永远不会运行所有测试。
2. **接着匹配剩余文件中的跟踪文件。** 跟踪文件模式（包括 Tuist 的默认模式）会与剩余的更改文件进行匹配。

`paths` 不会关闭任何默认设置；它决定默认设置能看到哪些文件。对于 `ios/` 中配置了 `paths: ["**"]` 的项目，对 `backend/Package.resolved` 的更改会在第一步中被丢弃，而对 `ios/Package.resolved` 的更改仍会匹配默认设置并运行所有测试。要停止跟踪你自己的某个文件，请添加 `!` 模式到 [`trackedFiles`](#tracked-files).

你的项目从仓库内部引用的本地 Swift 包会自动添加到你的路径中。如果测试运行的代码在你的路径之外，当该代码更改时不会选择该测试，因此请列出你的测试运行的共享代码。如果没有 `paths`，整个仓库都会被计入。

### 自行运行所有测试 {#running-every-test-yourself}

如果使用早于 4.221.0-rc.1 的 Tuist CLI，CI 上的每次运行都会进行选择，因此你需要在应生成基线的位置（例如默认分支）自行运行所有测试：

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **这些设置会覆盖分支规则**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 和 `Tuist.swift` 中的 `scope` 会优先于项目分支规则的决定。在使用早于 4.221.0-rc.1 的 Tuist CLI（它会忽略这些规则）时使用它们，或者故意让某个作业表现出不同的行为。

`TUIST_TEST_COVERAGE` 和 `TUIST_TEST_COVERAGE_SCOPE` 的工作方式与<.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">生成的项目指南</.localized_link>中所述相同。.

## 分离构建和测试作业 {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` 会在构建前做出决定，并将选择结果与测试产物一起存储，因此对相同产物运行 `tuist xcodebuild test-without-building` 会应用该选择：

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

使用<.localized_link href="/guides/features/test-sharding">测试分片</.localized_link>时，每个分片会跳过其对应的选择部分。
