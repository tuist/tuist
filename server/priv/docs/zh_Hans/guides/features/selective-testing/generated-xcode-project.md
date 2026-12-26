---
{
  "title": "生成的 Xcode 项目",
  "titleTemplate": ":title · 选择性测试 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 选择性测试仅运行受最新更改影响的 Xcode 和生成项目测试，让持续集成在数秒内返回反馈。"
}
---
# 生成的 Xcode 项目 {#generated-xcode-project}

随着项目规模的增长，每次推送都运行所有测试将难以为继。Tuist 的选择性测试基于 Tuist 的<.localized_link href="/guides/features/projects/hashing">哈希算法</.localized_link>，仅运行自上次成功测试运行以来目标发生变化的测试。.

要在<.localized_link href="/guides/features/projects">生成的项目</.localized_link>中进行选择性测试，请使用 `tuist test` 命令。该命令会对项目进行<.localized_link href="/guides/features/projects/hashing">哈希计算</.localized_link>，方式与<.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link>相同。成功后，它会持久化这些哈希值，以确定后续运行中发生了哪些更改。在后续运行中，`tuist test` 会透明地使用这些哈希值来筛选测试，仅运行自上次成功测试运行以来发生更改的测试。

`tuist test` 直接与<.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link>集成，尽可能使用本地或远程存储中的二进制文件，从而缩短运行测试套件时的构建时间。选择性测试与模块缓存相结合，可以大幅减少在 CI 上运行测试所需的时间。

如果你的测试运行仅针对模拟器，请传递 `--destination simulator`，以便 `tuist test` 仅使用和下载缓存二进制文件的模拟器切片。请参阅<.localized_link href="/guides/features/cache/module-cache#destination-selection">目标选择</.localized_link>。对于每个 `--destination` 值，选择性测试的哈希值都是相同的。

## 分离构建和测试任务 {#separate-build-and-test-jobs}

选择性测试支持分离构建和测试任务。在构建任务中运行 `tuist test --build-only`，以便 Tuist 在构建生成的产物旁持久化一个 `selective-testing-graph.json` 文件。该图包含选择性测试所需的哈希值，因此测试任务无需重新生成项目或解析 Swift Package 依赖项即可确定需要运行的目标。

在 `--build-only` 期间，Tuist 会将该图写入两个位置:

- 当你传递 `-testProductsPath` 时，位于 `.xctestproducts` 包内.
- 位于派生数据的 `Build/Products/` 目录下的每个 `.xctestrun` 文件旁。

将任一输出与构建产物一起缓存，并在测试任务中将相同路径传递给 `--without-building`。这两种形式都有效：

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

当 Tuist 无法在输入旁边找到该图时（例如，当构建任务使用普通的 `xcodebuild build-for-testing` 而不是 `tuist test --build-only` 时），它会回退到重新生成项目，以便仍能计算受影响的目标。该回退需要在测试任务上解析 Swift Package 依赖项，因此请先运行 `tuist install` 或在任务之间缓存 `Tuist/.build`。

该图反映的是构建时的源代码树。请针对与构建任务相同的提交运行测试任务。如果两者之间的源代码发生偏移，哈希值将不再与源代码匹配，选择性测试可能会跳过实际上会在较新源代码上失败的测试。

### 我应该使用哪个标志？ {#which-flag-should-i-use}

`.xctestrun` 和 `.xctestproducts` 是两种不同的 Xcode 输出格式，它们在可移植性和流水线便利性之间进行权衡：

- **`-testProductsPath` (`.xctestproducts` - 推荐用于新流水线。** 它是一个自包含的目录：构建的 `.xctest` 二进制文件及其 `.xctestrun` 文件位于其中，路径相对于包根目录，因此无论它最终位于何处都保持有效。
- **`-xctestrun`（原始 `.xctestrun`）- 如果你已有围绕派生数据构建的流水线，请使用它。** `xcodebuild build-for-testing` 默认在 `<derivedData>/Build/Products/` 顶部写入一个 `.xctestrun`，并使其指向位于该树其他位置的测试包。在另一个任务中重用意味着保持 `Build/Products/` 中的路径不变。

如果你从头开始，请优先使用 `-testProductsPath`。如果你将 Tuist 接入已缓存派生数据的现有流水线，只要构建任务通过 `tuist test --build-only` 运行，`-xctestrun` 就能获得相同的快速路径。.

任一输入模式都与 `-workspace` 互斥。/`-project`/`-scheme`，因此当透传参数包含 `-xctestrun` 或 `-testProductsPath` 时，Tuist 会跳过这些标志，并通过 `-only-testing` 转发选定的目标。.

> [!WARNING]
> **模块级与文件级粒度**
>
> 由于无法检测测试和源代码之间的代码内依赖关系，默认选择性测试的最大粒度在目标级别。 [覆盖率策略](#coverage-based-test-selection) 可将其缩小到单个测试。因此，我们建议保持目标小而专注，以最大化选择性测试的优势。


## 基于覆盖率的测试选择 {#coverage-based-test-selection}

默认情况下，选择性测试会跳过哈希值已通过的所有测试目标。`.coverage()` 策略更进一步：在剩余的测试目标中，它还会跳过那些在早期运行中的代码覆盖率未包含你所更改的任何文件的测试。它适用于 XCTest 和 XCUITest 测试，以及 [Swift Testing](#swift-testing) 中为其设置的测试套件中的测试。在 `Tuist.swift` 中启用它。:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

本地执行 `tuist test` 会运行范围内的所有测试，与默认策略相同。若要在本地也进行选择，请传入 `local: true`:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) 会为单次运行开启或关闭本地选择性测试，无论清单如何配置。

该策略需要：

- **在 CI 运行期间上传覆盖率。** Tuist 根据每次测试运行上传的每个测试的覆盖率来选择测试。每次运行都会进行选择，包括未上传覆盖率的运行：请参阅 [记录每个测试的执行情况](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 或更高版本** [由你的测试目标链接](#linking-testcoverageattribution)。它会记录每个测试执行了哪些文件，并跳过 Tuist 未选择的测试。如果没有它，目标只能被整体跳过，与默认行为一致。
- **macOS 或模拟器** Tuist 会记录每个测试在 macOS 以及 iOS、tvOS、watchOS 和 visionOS 模拟器上的执行情况，不包括真机。tvOS、watchOS 和 visionOS 模拟器需要 Tuist CLI 4.221.0-rc.4 或更高版本。
- **定期执行完整的测试运行。** 每次完整测试运行都会成为基线，并记录每个测试的执行情况。选择性运行会与同一平台提交历史中最近的一次运行进行比较，如果没有历史记录则不应用覆盖率。使用 Tuist CLI 4.221.0-rc.1 或更高版本时，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>将决定哪些 CI 运行属于此类：默认情况下，默认分支上的每次运行都是如此。规则决定的完整运行还会运行哈希值已通过的 target，这与 `--no-selective-testing` 的行为一致。如果使用较早版本，请自行运行，如 [记录每个测试的执行情况](#recording-what-each-test-executed) 中所述。

启用该策略后，`tuist test` 会跳过哈希值已通过的目标，然后询问 Tuist 你的变更可能影响剩余目标中的哪些测试。没有受影响测试的目标不会被构建。新测试、上次失败的测试、已更改测试文件中的测试以及没有记录覆盖率的测试始终会运行。

有时不会应用覆盖率，输出会说明原因：哈希值未通过的目标中的每个测试都会运行，与默认的选择性测试一样。这发生在同一平台没有最近基线的情况下，或者当变更涉及超过 5,000 个文件时，或者当可以影响任何测试的文件发生更改时，例如 `Package.resolved`, 、`Project.swift` 或 `.xcconfig`。要运行所有测试，请传递 `--no-selective-testing`.

### CI 上的分支规则 {#branch-rules-on-ci}

在 CI 上，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>决定每次运行是选择测试还是运行所有测试，以及是否记录每个测试的执行情况，从而确保相同的 `tuist test` 在每个分支上都能正常工作。默认情况下，默认分支上的运行会执行所有测试，并在需要刷新证据时记录每个测试的执行情况，而其他所有分支则进行选择。你可以在以下位置更改规则： **项目设置 → 测试选择** 仪表板中。<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>提供了直接推送到默认分支的团队、发布分支和合并队列的示例。

这些规则需要 Tuist CLI 4.221.0-rc.1 或更高版本。使用较早版本时，CI 上的每次运行都会进行选择，因此请自行运行所有测试，如 [自行运行所有测试](#recording-what-each-test-executed) 中所述。

### 跟踪的文件 {#tracked-files}

没有测试覆盖率包含的已更改文件（例如 README）不会选择任何测试。有些文件即使没有出现在覆盖率中，仍然可能影响测试：测试读取的 fixture、运行时加载的资源或生成的文件。将它们列为跟踪的文件，即相对于 `Tuist.swift` 目录的 glob 模式，其中任何一个文件发生更改都会运行哈希值未通过的目标中的所有测试：

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

你的模式会添加到 Tuist 的默认值中：`Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, 、`Cartfile.resolved` 和 `.xcode-version`。以 `!` 开头的模式会排除其匹配的文件，包括 Tuist 的默认值。

> [!NOTE]
> **默认值在任何位置匹配，你的模式在你的项目中匹配**
>
> - **Tuist 的默认值** 在仓库的任何深度匹配，因此 `Package.resolved` 会在你的项目、其上方的任何目录以及仓库中的其他所有项目中被跟踪。唯一的例外是 `.xcode-version`，它仅在仓库根目录被跟踪。
> - **你的模式**, （包括排除项）相对于 `Tuist.swift` 的目录。如果 `Tuist.swift` 位于 `ios/` 中, ，则 `Tests/Fixtures/**` 会跟踪 `ios/Tests/Fixtures/**`，而 `!**/project.pbxproj` 仅停止跟踪 `ios/` 下的 `project.pbxproj` 文件。

运行的“选择性测试”选项卡中的“配置”选项卡列出了该运行使用的每个模式（包括 Tuist 的默认值），并标记已更改文件所匹配的模式。

> [!NOTE]
> **测试覆盖率**
>
> 读取单次运行报告的工具（包括 Xcode 的工具）会假设整个测试套件都已运行，因此选择性运行的报告会省略它跳过的测试。Tuist 的 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">代码覆盖率</.localized_link> 会从早期运行中延续被跳过的测试目标的覆盖率，而不是忽略它们，这利用的是它在每次运行中记录的 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">目标级别覆盖率</.localized_link>。

### Monorepo {#monorepos}

默认的跟踪文件在任何深度匹配，因此在包含其他项目的仓库中，更改另一个项目的 `Package.resolved` 或 `.xcconfig` 会运行你的所有测试。使用 <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">覆盖率路径</.localized_link> 指定属于你项目的文件:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist 分两步应用它们：

1. **首先应用路径。** 路径之外的已更改文件会被丢弃：它们不会选择任何测试，也永远不会运行所有测试。
2. **对剩余文件应用跟踪文件。** 跟踪文件模式（包括 Tuist 的默认值）会与剩余的已更改文件进行匹配。

`paths` 不会关闭任何默认值；它决定默认值能看到哪些文件。对于位于 `ios/` 中且配置了 `paths: ["**"]` 的项目，对 `backend/Package.resolved` 的更改会在第一步被丢弃，而对 `ios/Package.resolved` 的更改仍然会匹配默认值并运行所有测试。要停止跟踪你自己的某个文件，请将 `!` 模式添加到 [`trackedFiles`](#tracked-files).

你的项目从仓库内部构建的本地 Swift 包会自动添加到你的路径中。如果测试运行的代码在你的路径之外，当该代码更改时，该测试不会被选择，因此请列出你的测试运行的共享代码。如果没有 `paths`，整个仓库都会被计入。

### 链接 TestCoverageAttribution {#linking-testcoverageattribution}

将该包添加到 `Tuist/Package.swift` 中，并固定到其次要版本，因为 0.x 的次要版本发布可能会更改其记录的内容：

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

然后将其添加到你的测试目标中，切勿添加到应用目标中：

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist 默认将包链接为静态框架。仅包含 XCTest 的目标不会引用包中的任何内容，因此链接器会将其丢弃，连同记录和跳过功能一起。要么将 `-ObjC` 添加到测试目标的 `OTHER_LDFLAGS` 中，要么在 `Tuist/Package.swift` 中动态链接该包:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing 没有库可以加入的观察 API，因此它的测试需要在其套件上使用 TestCoverageAttribution 的 `.coverageAttribution` trait。该 trait 适用于嵌套在拥有它的套件中的子套件。没有该 trait 的套件中的测试不会记录每个测试的覆盖率，因此只要其目标运行，它们就会运行。

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **测试不得重叠。** Swift Testing 默认并行运行一个进程中的测试，而覆盖率计数器无法区分同时运行的测试，因此这些测试不会记录自己的覆盖率并且始终会运行。`.serialized` 仅对套件自身的测试进行排序，因此只有当目标只有一个套件时才足够。XCTest 不需要任何额外配置：并行测试会在各自的进程中运行每个测试克隆。
- **按测试目标关闭并行化。** Xcode 会将该设置应用于每个测试 target，因此你可以逐个 target 地关闭你希望进行选择性测试的 target，而 scheme 中的其他 target 仍会并行运行。无需单独的 scheme。在可测试 target 上设置它：`.testableTarget(target: "CheckoutTests", parallelization: .disabled)`，这也会在不克隆的情况下运行该 target 的 XCTest 测试。Tuist 生成的 scheme 会从项目的 `testingOptions` 中获取该设置，除非包含 `.parallelizable` 或 `.swiftTestingOnlyParallelizable`，否则默认关闭。向 `tuist test` 传递 `-parallel-testing-enabled YES` 或 `NO` 会覆盖该次运行中所有 target 的设置。
- **跳过功能需要 Swift 6.3（Xcode 26.4）或更高版本。** 该特性会取消 Tuist 未选择的测试并将其报告为已跳过。在较早版本中，测试仍会记录覆盖率，但 Tuist 未选择的测试无论如何都会运行。

### 始终运行的测试 {#tests-that-always-run}

覆盖率只能看到测试执行的代码。如果测试的实际输入是 fixture、资源、网络或环境，那么即使没有任何被覆盖的代码发生变化，它也可能失败。将其标记为不可跳过，这样即使 Tuist 未选择它，它也会运行：

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

它仅适用于正在运行的测试 target。如果某个 target 的哈希值已通过，或者 Tuist 没有选择它的任何测试，则该 target 会被整体跳过且根本不会启动，因此其不可跳过的测试也不会运行。

请参阅 [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) 了解所有选项。

### 检查选择结果 {#inspecting-a-selection}

测试运行的“选择性测试”选项卡显示了覆盖率选择了什么以及原因。相同的数据也可通过 CLI 获取，使用 `--json` 进行脚本编写，并通过 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 服务器</.localized_link> 提供给代理。:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

当未应用覆盖率时，测试仍被视为基于覆盖率的选择：其理由会说明覆盖率无法决定的原因，例如 `tracked_file_changed`.

### 记录每个测试的执行情况 {#recording-what-each-test-executed}

> [!WARNING]
> **这些设置会覆盖分支规则**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 和 `Tuist.swift` 中的 `scope` 优先级高于项目分支规则的决定。在使用忽略这些规则的 4.221.0-rc.1 之前版本的 Tuist CLI 时使用它们，或者故意让某个任务表现出不同的行为。

Tuist 根据每个测试执行的文件进行选择，这仅适用于上传了限定在测试范围内的覆盖率的运行。如果没有自定义范围，分支规则会进行选择。使用较早版本的 CLI 时，在设置了覆盖率策略的情况下，覆盖率默认限定在测试范围内，即使在关闭选择的运行中也是如此。将其范围限定为运行，以仅上传该运行的覆盖率：

```swift
coverage: .coverage(upload: true, scope: .run)
```

记录功能需要在测试进程中启用 TestCoverageAttribution，并且对于 Swift Testing，要求测试 [不重叠](#swift-testing)。范围限定为运行的运行则不需要这两项，因此你可以保持 Swift Testing 的并行执行。`TUIST_TEST_COVERAGE` (`1`/`0`）用于开启或关闭覆盖率上传，`TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）用于为单次运行设置范围，无视 `Tuist.swift` 中的配置，从而让你的 CI 仅在默认分支上进行记录：

| 运行执行的操作 | 命令 |
| --- | --- |
| 执行所有测试并记录每个测试的执行情况（默认分支） | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| 执行所有测试并上传覆盖率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| 进行选择、上传覆盖率并记录每个测试的执行情况 | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| 进行选择并上传覆盖率 | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| 进行选择，不上传覆盖率 | `TUIST_TEST_COVERAGE=0 tuist test` |

这些命令假设 `Tuist.swift` 中配置了 `upload: true`. `TUIST_COVERAGE_UPLOAD` 依然生效且优先级高于 `TUIST_TEST_COVERAGE`，而 `TUIST_TEST_SELECTIVE_TESTING=0` 会像 `--no-selective-testing` 一样关闭选择功能.

仅进行选择而不进行记录的运行会在输出中予以说明。它不会更新 Tuist 的选择依据：它通过的测试在下次仍会根据相同的记录来决定，而自上次记录运行以来新增的测试则始终会执行。未上传覆盖率的运行在测试失败时，也不会为后续选择留下任何痕迹。请在默认分支上保留记录运行：它们能更新记录，并发现选择性测试遗漏的问题。

## 拉取/合并请求评论 {#pullmerge-request-comments}

> [!WARNING]
> **需要集成 Git 代码托管平台**
>
> 要获取自动拉取/合并请求评论，请将你的 <.localized_link href="/guides/server/accounts-and-projects">Tuist 项目</.localized_link> 与 Git 代码托管平台集成：<.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link> 或 <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


当你的 Tuist 项目与 Git 平台（如 [GitHub](https://github.com)）连接后，并且你开始在 CI 工作流中使用 `tuist test` 时，Tuist 将直接在你的拉取/合并请求中发布评论，包括运行了哪些测试以及跳过了哪些测试：
![包含 Tuist Preview 链接的 GitHub 应用评论](/images/guides/features/selective-testing/github-app-comment.png)


## 在仪表板上调查缓存未命中 {#investigating-misses-on-the-dashboard}

当之前已缓存的测试 target 显示为未命中时， **选择性测试** 测试运行页面上的“选择性测试”选项卡可让你深入查看生成哈希值的输入。展开某一行会显示每个组件的子哈希值——源代码、依赖项、环境变量、项目和 target 设置、Info.plist、entitlements、头文件等——以便你可以准确定位两次运行之间发生变化的输入。

使用 **复制为 JSON** “选择性测试”卡片顶部的按钮，导出每个选择性测试 target 及其哈希值和子哈希值。比较两次运行之间的 JSON 是确认测试 target 哈希值发生变化时哪个输入发生更改的最快方法。
