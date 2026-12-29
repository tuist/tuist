---
{
  "title": "模块缓存",
  "titleTemplate": ":title · 缓存 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 模块缓存编译后的二进制文件，并在团队内共享。"
}
---

# 模块缓存 {#module-cache}

> [!IMPORTANT]
> **前提条件**
>
> - 一个 <.localized_link href="/guides/features/projects">生成的项目</.localized_link>。模块缓存读取 Tuist 在幕后维护的项目图 `Project.swift` ，以对 target 进行哈希计算并替换其二进制文件。

Tuist 模块缓存提供了一种强大的方法来优化构建时间，即将模块缓存为二进制文件（`.xcframework`）并在不同环境中共享。此功能让你能够利用先前生成的二进制文件，减少重复编译，加快开发流程。要了解缓存优化了缓慢构建的哪些部分，请参阅 [构建缓慢](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **结合使用 Xcode 缓存**
>
> 模块缓存和 <.localized_link href="/guides/features/cache/xcode-cache">Xcode 缓存</.localized_link> 相辅相成，因为它们在不同粒度级别上工作。模块缓存会在构建运行前，用预构建的 `.xcframework`二进制文件替换整个模块，而 Xcode 缓存则在构建期间重用编译输出。
>
> 编译缓存设置不属于模块缓存哈希的一部分，因此开启或关闭 Xcode 缓存会保留你已预热的二进制文件。在 Xcode 27 及更高版本中，附带的前缀映射设置会被哈希计算。请参阅 <.localized_link href="/guides/features/cache/xcode-cache#module-cache-hashes">模块缓存哈希</.localized_link>.

## 预热 {#warming}

Tuist 会高效地 <.localized_link href="/guides/features/projects/hashing">利用哈希值</.localized_link> 来检测依赖图中每个 target 的更改。利用这些数据，它会为从这些 target 派生的二进制文件构建并分配唯一标识符。在生成图时，Tuist 会无缝地将原始 target 替换为相应的二进制版本。

此操作被称为 *“预热”，* ，可生成供本地使用或通过 Tuist 与队友及 CI 环境共享的二进制文件。预热缓存的过程非常简单，只需一条命令即可启动：

```bash
tuist cache
```

该命令会重用二进制文件以加快过程。

如果某个二进制文件上传失败，该命令仍会上传其余文件，然后以非零状态退出并列出未上传的 target。运行 `tuist cache` 以重试：它会检查在本地缓存中找到的二进制文件，并上传远程缓存中没有的文件，因此你无需先清理本地缓存。传递 `--no-upload` 以仅将二进制文件存储在本地缓存中。

### 使用 xcodebuild 包装器 {#xcodebuild-wrapper}

如果你的应用构建使用包装器来选择自定义工具链，在预热缓存时，请将 `TUIST_XCODEBUILD_PATH` 设置为同一可执行文件的绝对路径：

```bash
TUIST_XCODEBUILD_PATH="$PWD/scripts/custom xcodebuild" tuist cache
```

Tuist 会直接运行该包装器。使用 `"$@"` 将所有参数转发给 `xcodebuild`。仅更改包装器本身不会使现有缓存的二进制文件失效。

### 目标平台选择 {#destination-selection}

使用 `--destination simulator` 或 `--destination device` 来为一个目标平台进行缓存、生成和测试：

```bash
tuist cache --destination simulator
tuist generate --destination simulator
tuist test --destination simulator

tuist cache --destination device
tuist generate --destination device
tuist test --destination device -- -destination 'platform=iOS,id=DEVICE_IDENTIFIER'
```

默认值为 `all`，它会保留你的 target 支持的每个目标平台，包括 Mac Catalyst。后续的 `tuist cache` 会重用缓存的切片并仅构建缺失的 SDK。常规生成会在缺失任何所需切片时保留模块的源代码。

受限生成将源 target 限制为所选目标平台，并保留原生 macOS target（包括宏）。这两种受限模式都不包括 Mac Catalyst。使用以下命令重新生成以 `--destination all` 恢复所有目标平台。

`tuist test --destination` 仅使用并下载所选目标平台的切片，因此模拟器测试运行可以使用仅针对模拟器或完全预热的二进制文件。当传递给 `xcodebuild` 之后 `--` 不匹配，并且 `--destination device` 需要设备 `-destination`。选择性测试的哈希值不依赖于目标设备，因此具有不同 `--destination` 值的运行可以共享测试结果。

逐切片缓存支持 iOS 和 macOS。如果某个切片构建的架构少于 SDK 的标准架构集，例如来自 `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`的仅 arm64 模拟器切片，它将按其架构进行缓存，并且仅被设置中排除了相同架构的构建使用。Tuist 从项目和目标的构建设置、xcconfig 文件以及 `XCODE_XCCONFIG_FILE`中读取这些设置。对于无法评估的架构设置（例如引用其他构建设置的值），将保留完整产物缓存，其他平台和不支持的产品也是如此。旧版模块缓存始终下载完整产物，并且在预热时需要 `--destination all` 预热时。

### 远程上传准入 {#remote-upload-admission}

现代模块缓存使用 REAPI。当繁忙的缓存使用 `RESOURCE_EXHAUSTED`临时拒绝上传时，Tuist 会带抖动地退避，遵守标准的 `google.rpc.RetryInfo` 最小延迟，并在有界的等待预算内进行重试。上传准入允许每次调用最多重试六次。每个 blob 上传操作在其存在性检查、批量上传和流式写入之间共享一个 60 秒的累计退避预算；并发等待都会消耗该预算，因此重复拒绝不会为每个排队的 blob 额外提供一分钟的重试时间。成功的传输不消耗此预算，且在预算耗尽时不会被取消。操作结果发布有其自己的有界预算。指数延迟从一秒开始，在按比例抖动之前增长至 30 秒。如果服务器要求的延迟超过剩余预算，Tuist 将直接失败，而不是早于指示时间进行重试。取消操作会中断退避，缓存读取保留短暂重试，以防止过载阻塞生成过程。

这些默认设置也有助于没有重试提示的旧版 Kura。更长的重试可以吸收临时争用，而非持续过载：请降低 [缓存并发限制](#cache-concurrency-limit) （针对预热任务），或者在拒绝持续存在时增加服务器容量。请参阅 [Kura 上传容量规划](https://github.com/tuist/tuist/blob/main/kura/README.md#upload-admission-and-sizing) 以获取 Pod 内存估算和准入指标。

### 配置选择 {#configuration-selection}

在不传递 `--configuration`的情况下预热缓存时，Tuist 将按以下顺序选择要使用的构建配置：

1. 该 [`defaultConfiguration`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist/generationoptions/defaultconfiguration) （如果有）。 `Project.Options.generationOptions`否则，为变体
2. 的第一个构建配置，按名称字母顺序排序。 `debug`要为特定配置预热缓存，请显式传递它：

用法

```bash
tuist cache --configuration Release
```

## 默认情况下，当 Tuist 命令需要生成项目时，它们会自动使用缓存中的二进制等效项替换依赖项（如果可用）。此外，如果你指定了要关注的目标列表，Tuist 还会将任何依赖目标替换为其缓存的二进制文件（如果可用）。对于倾向于不同方法的用户，可以使用特定标志完全退出此行为： {#usage}

::: code-group

!WARNING
```bash [Project generation]
tuist generate # Only dependencies
tuist generate Search # Dependencies + Search dependencies
tuist generate Search Settings # Dependencies, and Search and Settings dependencies
tuist generate --cache-profile none # No cache at all
```

```bash [Testing]
tuist test
```
<!-- -->
:::

> [二进制缓存是一项专为开发工作流设计的功能，例如在模拟器或设备上运行应用或运行测试。它不适用于发布构建。在归档应用时，请使用]
> 缓存配置 `--cache-profile none`.

## Tuist 支持缓存配置，用于控制在生成项目时替换目标为缓存二进制文件的激进程度。 {#cache-profiles}

内置配置：

- ：仅替换外部依赖项（系统默认）
  - `only-external`：尽可能多地替换目标（包括内部目标）
  - `all-possible`：永不替换为缓存的二进制文件
  - `none`使用

上 `--cache-profile` 在 `tuist generate`:

```bash
# Built-in profiles
tuist generate --cache-profile all-possible

# Custom profiles (defined in Tuist Config)
tuist generate --cache-profile development

# Use config default (no flag)
tuist generate

# Focus on specific targets (implies all-possible)
tuist generate MyModule AnotherTarget

# Disable binary replacement entirely
tuist generate --cache-profile none
```

> [!NOTE]
> **已弃用的标志**
>
> 该 `--no-binary-cache` 标志已弃用。请改用 `--cache-profile none` 。已弃用的标志仍可用于向后兼容。

解析有效行为时的优先级（从高到低）：

1. `--cache-profile none`
2. 目标焦点（将目标传递给 `generate`) → 配置文件 `all-possible`
3. `--cache-profile <value>`
4. 配置默认值（如果已设置）
5. 系统默认值 (`only-external`)

## 支持的产品 {#supported-products}

只有以下目标产品可被 Tuist 缓存：

- 框架（静态和动态），包括依赖于 [XCTest](https://developer.apple.com/documentation/xctest) 或 Swift Testing
- 库（静态和动态），包括依赖于 XCTest 或 Swift Testing 的测试支持库
- Bundle
- Swift 宏

测试 Bundle 仍被排除在模块缓存之外。这意味着 `unitTests` 并 `uiTests` 目标不会作为二进制文件被缓存，但测试所依赖的常规框架和库目标即使链接了 XCTest 或 Swift Testing 也可以被缓存。

已缓存的库 `.xcframework`保留了生成项目导入它们所需的元数据，包括当源目标声明公共头文件时的 Swift 模块和公共 C/Objective-C 头文件。

> [!NOTE]
> **上游依赖**
>
> 当某个目标不可缓存时，其上游目标也会变得不可缓存。例如，如果你有依赖图 `A > B`，其中 A 依赖于 B，如果 B 不可缓存，A 也将不可缓存。

## 分析 {#analytics}

打开 **模块缓存 → 模块** 在你的项目仪表板中查找频繁未命中的模块。选择你想要改善的环境，例如 **CI**, 和日期范围。概览显示缓存命中、未命中以及未命中的模块；打开一个模块会显示其历史记录以及分配给每个观察结果的原因。

该 **未命中** 下拉菜单用于选择某一原因的数量和说明。图表显示所有四种原因的分布。在模块页面上，使用历史记录的 **原因** 筛选器来检查各个实例。将鼠标悬停在原因徽章上，或使用键盘聚焦，即可查看其定义。

### 未命中原因 {#miss-reasons}

| 原因 | 含义 |
| --- | --- |
| **已更改** | 模块自身的比对输入发生了更改。这些输入包括文件哈希、构建设置、解析后的配置以及编译器标识符。源代码编辑只是可能的原因之一。 |
| **上游** | 模块自身的比对输入保持不变，但其依赖项或外部包的哈希发生了更改。模块的源文件可能未被修改。 |
| **冷** | 没有早期的模块观测记录可供比较，或者报告的输入无法解释未命中原因，且没有符合条件的证据表明其早期在远程可用。冷缓存未命中并不能证明该模块从未被缓存过。 |
| **已驱逐** | 确切的缓存键之前在同一项目的同一记录缓存端点处有过远程命中，但现在未命中。 |

对于标记为 **已驱逐**, 的未命中，其产物之前已从远程缓存下载，但此次无法重用。驱逐可能是原因，但访问或下载失败也会导致未命中。Tuist 仅在发现早期远程命中时才会分配此标签；之前的未命中和本地命中不足以触发此标签。

例如：

| 场景 | 分类 |
| --- | --- |
| 模块未命中，且没有早期观测记录或符合条件的远程命中 | 冷 |
| A 发生更改；B 依赖 A，C 依赖 B；三个键均发生更改 | A 为已更改；B 和 C 为上游 |
| 预热后编译器版本发生更改，源文件和设置保持不变 | 当两次观测均报告编译器输入时，受影响的未命中为已更改 |
| 确切的键已从远程下载，然后在其产物被驱逐后未命中 | 已驱逐，前提是早期命中可作为证据 |
| 键反复未命中，且从未成功预热 | 其状态可能保持为冷 |

原因用于描述观测结果，并非附加在键上的永久标签。例如，编译器升级后的首次未命中可能是“已更改”，而该新键的后续未命中可能是“冷”，前提是该键从未被观测到在远程可用。

### 提高缓存命中率 {#improving-cache-hit-rate}

1. **选择一致的基线。** 从 CI 和具有代表性的日期范围开始。按未命中次数对模块进行排序，然后考虑它们的命中率、依赖方和构建成本。修复一个经常未命中且成本高昂的依赖项，比提高一个小模块的命中率能节省更多时间。在进行更改后，比较相同环境和相似的工作负载。
2. **排查“已更改”未命中。** 打开相关运行记录，比较其完整键和报告的输入。确保预热和消费作业使用预期的 Xcode/编译器版本、配置和目标目标。在有意更改后重新预热。如果易变的生成文件或依赖环境的设置导致原本稳定的模块失效，请排查这些输入。将影响二进制兼容性的输入保留在哈希中。
3. **根据“上游”未命中追踪到已更改的依赖项。** 检查其历史记录以找到直接更改。预热生成的键可以恢复重用。如果一个频繁更改的实现导致许多成本高昂的依赖方失效，请考虑使用更小的模块或稳定的接口，如 [效率](#efficiency).
4. **检查“冷”未命中的预热覆盖率。** 验证预热是否选择了所需的模块，是否使用了消费作业的配置和环境，以及是否成功上传了产物。检查实际 CI 作业使用的完整键。如果预热和消费请求不同的键，请在假设缓存被驱逐之前检查哈希输入。即使模块的源代码未更改，也可能出现没有早期成功上传记录的反复未命中。
5. **利用“已驱逐”未命中的证据。** 确认消费运行的键和端点，然后检查消费运行的缓存警告和预热作业的上传结果。在适用时检查保留或驱逐情况。重新预热所需的产物并验证后续是否命中。如果仍然未命中，请将相关的运行链接和日志分享给支持团队。

要进行哈希比较，请在每个相关环境中运行此命令，并使用你打算用于预热和消费的配置：

```bash
tuist hash cache --configuration Debug --verbose
```

比较模块的完整哈希和组件块。在同一台未更改的机器上重复运行该命令通常应产生相同的结果；比较实际的预热和消费环境以排查不匹配问题。这两个命令都不需要命中缓存。请参阅 <.localized_link href="/guides/features/projects/hashing#debugging">哈希诊断</.localized_link> 以供进一步检查。

## 效率 {#efficiency}

二进制缓存所能达到的效率水平很大程度上取决于依赖图结构。为了获得最佳效果，我们建议遵循以下原则：

1. 避免依赖图嵌套过深。依赖图层级越浅越好。
2. 使用协议或接口 target 来定义依赖，而不是直接使用实现 target，并从最顶层的 target 通过依赖注入提供具体实现。
3. 将频繁修改的 target 拆分为更小、修改概率更低的 target。

以上建议属于 <.localized_link href="/guides/features/projects/tma-architecture">模块化架构</.localized_link>，我们提出这种架构来组织项目，以最大化二进制缓存以及 Xcode 各项功能的优势。

## 推荐配置 {#recommended-setup}

我们建议配置一个 CI 任务，该任务 **在 main 分支的每次提交时运行** 以预热缓存。这将确保缓存始终包含最新变更对应的二进制产物， `main` 从而使本地和 CI 分支的构建能够在此基础上进行增量构建。

> [!TIP]
> **保持缓存预热独立**
>
> 运行 `tuist cache` 在独立的 CI 步骤中运行，且后续不要有依赖生成的 workspace 的步骤。由于 `tuist cache` 会为了缓存构建目的修改 workspace，因此任何需要 workspace 的 CI 步骤都应 `tuist generate` 先运行，以获取一个全新且可用的 workspace。

> [!TIP]
> **缓存预热使用二进制产物**
>
> 该 `tuist cache` 命令还会利用二进制缓存来加速预热过程。

以下是常见工作流的一些示例：

### 开发者开始开发新功能 {#a-developer-starts-to-work-on-a-new-feature}

1. 他们从 `main`.
2. 运行 `tuist generate`.
3. Tuist 从 `main` 拉取最新的二进制产物，并据此生成项目。

### 开发者将更改推送到远程 {#a-developer-pushes-changes-upstream}

1. CI 流水线将运行 `xcodebuild build` 或 `tuist test` 来构建或测试项目。
2. 该工作流将从 `main` 拉取最新的二进制产物，并据此生成项目。
3. 然后增量构建或测试项目。

## 配置 {#configuration}

### 缓存并发限制 {#cache-concurrency-limit}

设置 `TUIST_CACHE_CONCURRENCY_LIMIT` 为正整数，以同时限制下载和上传。例如，在预热任务中减轻小型自托管缓存的负载：

```bash
TUIST_CACHE_CONCURRENCY_LIMIT=2 tuist cache
```

未设置时，REAPI 上传使用 8 个传输任务。当任何 blob 需要 ByteStream 时，下载使用 8 个任务；对于仅批处理计划，使用 32 个任务。旧版 HTTP 缓存路径默认为 100；该默认值不适用于 REAPI。无效值（包括之前记录的 `none`）将保留默认值，而不是移除限制。使用 `unset TUIST_CACHE_CONCURRENCY_LIMIT` 来恢复默认值。

限制适用于每个传输操作，而不是跨操作或 CI 任务全局生效。三个限制为 2 的并发预热任务可以同时对同一缓存进行 6 个活跃上传。消费者任务可以不设置该变量，以保留默认的下载并行度。

### 缓存预热暂存目录 {#cache-warm-scratch-directory}

默认情况下， `tuist cache` 会为构建中间产物和组装的缓存产物创建一个临时暂存目录，并在缓存预热完成后将其移除。要将这些文件保留在你管理的目录下，请设置 `TUIST_CACHE_WARM_SCRATCH_DIRECTORY`.

路径可以是绝对路径或相对于当前工作目录的相对路径。如果目录不存在，Tuist 会创建该目录。如果目录已存在，则必须是空目录。

设置此环境变量后，Tuist 会在命令完成后保留该目录及其内容。调用方负责在下一次缓存预热前清理它。未设置该变量时，Tuist 会继续使用并移除临时目录。

当需要预热外部构建目标时，Tuist 会拒绝使用调用方拥有的暂存目录。外部构建脚本控制自己的输出位置，因此 Tuist 无法保证这些输出保留在暂存目录内。

### 代码覆盖率 {#code-coverage}

来自模块缓存的目标是预构建的二进制文件，只有当该二进制文件在构建时包含覆盖率计数器时，测试运行才会测量其代码覆盖率。本节介绍缓存如何处理覆盖率；要端到端设置覆盖率，请参阅 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">代码覆盖率</.localized_link>。在 `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

使用 `enabled`时，每个命令和每个环境都会读取你项目自身目标的一个插桩缓存变体，因此在 CI 上的一次预热即可同时服务于 CI 和本地机器：

| 命令 | 你的项目目标 | 外部包 |
| --- | --- | --- |
| `tuist cache` (Debug 配置) | 预热插桩二进制文件 | 预热普通二进制文件 |
| `tuist cache` (Release 配置) | 预热普通二进制文件 | 预热普通二进制文件 |
| `tuist hash cache` | 打印插桩缓存键 | 打印普通缓存键 |
| `tuist generate` | 读取插桩二进制文件 | 读取普通二进制文件 |
| `tuist test` | 读取插桩二进制文件 | 读取普通二进制文件 |

该选项适用于 Xcode 视为 Debug 的所有配置。Release 构建永远不会被插桩。Tuist 还会在这些配置中链接 profile 运行时（`CLANG_COVERAGE_MAPPING_LINKER_ARGS`），因此不收集覆盖率的构建仍会链接插桩二进制文件，并在其自动生成的 scheme 以及你定义的未设置 `coverage` 的 scheme 的测试操作中开启覆盖率。

你定义的 scheme 会遵循该选项，除非它自己设置了覆盖率： `.options(coverage: false)` 保持关闭，而 `.options(coverage: true)` 无论选项如何设置都保持开启。测试计划自行决定覆盖率，并且 `-enableCodeCoverage` 仍会覆盖运行配置，这与 Xcode 中的行为一致。读取插桩二进制文件但不收集覆盖率的运行会正常构建和测试。当运行收集覆盖率，但你项目的目标是从缓存中作为普通二进制文件获取时，Tuist 会警告其覆盖率未被测量。

该 `TUIST_COVERAGE_ENABLED` 环境变量 (`1` 或 `0`) 优先于 `coverage: .coverage(enabled:)`。请为整个环境（如 CI 工作流）设置它，而不是为单个命令设置，以确保预热缓存和读取缓存的命令保持一致。

`prefixMapping` (请参阅 <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Xcode 缓存</.localized_link>) 有自己的覆盖项：该 `TUIST_COVERAGE_PREFIX_MAPPING` 环境变量 (`1` 或 `0`) 优先于 `coverage: .coverage(prefixMapping:)`.

将其覆盖为 off 会读取普通变体，而开启覆盖率预热的缓存不会填充该变体，因此这些目标会从源码构建。Release 预热始终预热普通二进制文件。

> [!IMPORTANT] 在所有地方保持值一致
> `enabled` 并 `prefixMapping` 更改项目目标的构建设置和缓存键，以及测试目标的选择性测试哈希。在共享缓存的每台机器上将它们设置为相同的值，并且不要从环境（例如从 `Environment.isCI`) 派生它们：CI 和本地机器之间的值不同会导致它们的键不同。环境变量也是如此：使用 `TUIST_COVERAGE_ENABLED=0` 的运行不会重用开启覆盖率时运行的二进制文件或选择性测试结果。

请注意：

- 插桩二进制文件更大：静态归档和动态库大约大 20-30%。Debug 构建的运行速度相同。
- Xcode 的覆盖率报告永远不会显示来自缓存的代码，无论是否启用此选项。Tuist 的覆盖率上传会对其进行测量。要在 Xcode 中查看目标的覆盖率，请通过 `tuist generate <target>` 使其从源码构建。

## 故障排除 {#troubleshooting}

### 未使用我的目标的二进制文件 {#it-doesnt-use-binaries-for-my-targets}

确保 <.localized_link href="/guides/features/projects/hashing#debugging">哈希是确定性的</.localized_link> 跨环境和运行。如果项目包含对环境的引用（例如通过绝对路径），可能会发生这种情况。你可以使用 `diff` 命令比较连续两次调用 `tuist generate` 或跨环境或运行生成的项目。

还要确保目标不直接或间接依赖于 <.localized_link href="/guides/features/cache/module-cache#supported-products">不可缓存的目标</.localized_link>.

### 缺少符号 {#missing-symbols}

使用源码时，Xcode 的构建系统可以通过 Derived Data 解析未显式声明的依赖项。但是，当你依赖二进制缓存时，必须显式声明依赖项；否则，在找不到符号时可能会看到编译错误。要调试此问题，我们建议使用 <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">`tuist inspect dependencies --only implicit`</.localized_link> 命令并在 CI 中设置它，以防止隐式链接退化。
