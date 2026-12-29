---
{
  "title": "Xcode 缓存",
  "titleTemplate": ":title · 缓存 · 功能 · 指南 · Tuist",
  "description": "通过 Tuist 的 Xcode 缓存集成，加速本地和 CI 上的 Xcode 构建。"
}
---
# Xcode 缓存 {#xcode-cache}

Tuist 支持 Xcode 编译缓存，团队可利用构建系统的缓存功能共享编译产物。

Xcode 缓存于 Xcode 26 中引入。你可能也会看到它被称为 Xcode 构建缓存；它通过输入作为键来重用编译产物，而 Tuist 的远程缓存使这些产物可以在机器间共享。要了解它与 DerivedData 和 Clang 模块缓存的关系，请参阅 <.localized_link href="/references/concepts/build-cache#xcode">什么是 Xcode 缓存？</.localized_link>。如需了解缓存消除了慢构建的哪部分耗时，以及项目中应优先修复的问题，请参阅 [构建缓慢](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **与模块缓存结合使用**
>
> Xcode 缓存和 <.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link> 在不同粒度级别上工作并相辅相成。模块缓存用预构建的 `.xcframework`在构建运行前替换整个模块，而 Xcode 缓存则在构建期间重用编译输出。

> [!TIP]
> **在开发者机器上，保留 `CompilationCache.noindex` 清理时的**
>
> 默认情况下，编译缓存存储位于 `DerivedData`内，因此删除 `DerivedData` 会将其与构建产物一起丢弃。在开发者机器上，建议仅删除构建产物：这样重新构建时会从磁盘上的存储中重放，而无需获取任何内容。

## 设置 {#setup}

如果你还没有 Tuist 账号和项目，可以通过运行以下命令创建一个：

```bash
tuist init
```

拥有 `Tuist.swift` 文件并引用你的 `fullHandle`后，可以通过运行以下命令为项目设置缓存：

```bash
tuist setup cache
```

此命令会创建一个 [LaunchAgent](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) ，在启动时运行本地缓存服务，Swift [构建系统](https://github.com/swiftlang/swift-build) 用于共享编译产物。请先在开发者机器上运行，并将其作为每个 CI 任务设置的一部分。

要在 CI 上设置缓存，请确保你已 <.localized_link href="/guides/server/authentication#continuous-integration">通过身份验证</.localized_link>.

### 更新缓存组件 {#updating-the-cache-components}

缓存代理使用稳定的启动器，而不是固定到最后运行设置的 Tuist 安装路径。安装后， `tuist setup cache` 且启用缓存的 `tuist generate` 会将可用目标升级到较新的 Tuist 版本。因此，锁定旧版 Tuist 的项目不会降级共享代理。生成操作仅更新现有启动器目标：不会安装服务、进行身份验证、替换插件或重启代理。自定义插件、代理、套接字或注册表覆盖会跳过自动升级。

运行中的代理只有在至少 30 秒内没有缓存请求、没有正在处理的请求或后台任务，且其发布队列已清空时，才会切换到新目标。随后代理退出，launchd 启动选定的 CLI，并保留服务的参数和凭据环境。只有实际切换目标的代理才会从其包中原子地刷新磁盘上的插件；旧代理仍在清空队列时，设置操作不会安装新版插件。如果已安装的插件缺失，显式空闲设置会重启选定的代理以重试刷新。始终只有一个代理拥有注册表和队列。目标不可用或上传未清空会推迟切换，而不会中断活动请求。凭据刷新甚至在切换前就会跟随选定的 CLI，因此删除旧版 CLI 安装不会导致等待清空的上传任务挂起。

在稳定启动器出现之前创建的现有安装需要进行一次显式迁移。请在没有构建任务运行时执行以下操作：

```bash
tuist setup cache
```

迁移后，更新 Tuist 并运行你常用的 `tuist generate` 即可升级代理和已安装的插件；无需为每个 CLI 版本重新运行设置。若需选择不同的 Xcode（包括在同一路径下更新的 Xcode），仍需显式设置。配置更改时，设置操作会替换共享服务，因此请先等待机器上的所有构建完成。代理同时支持新旧插件协议，因此已在 Xcode 中加载的兼容插件在代理升级后仍可继续工作。完全退出并重新打开 Xcode 以加载最新插件，但兼容的已加载插件无需立即重启。若新版本更改了生成的构建设置，请重新生成项目。

请保持选定的 Tuist 安装可用：启动器会将其用于启动、配置和凭据刷新。启动器升级后，可移除旧版安装。如果选定的可执行文件被删除或不再可执行， `tuist setup cache` 可以使用现有的安装（即使是旧版本）来修复目标，无需先清除缓存。稳定的可执行文件别名在包管理器升级期间得以保留；符号链接仅在比较安装身份时进行解析。启动时，代理会记录实际启动的版本，包括就地更新或主动回滚，同时保留所使用的最高版本，以防止不相关的旧代码检出覆盖可用的安装。

没有发布版本的源码构建 CLI 以及显式 `TUIST_CAS_PLUGIN_PATH` 或 `TUIST_CAS_PROXY_PATH` 此类设置使用显式启动配置而非自动版本选择。重建这些组件后，请重新运行设置。设置会检查其是否为最新版本，并仅在替换项准备就绪后才会禁用托管目标的推进。

`tuist teardown cache` 会在移除启动器目标前停止服务，同时为现有项目保留稳定的插件。如果停止服务失败，其启动器仍可用于重启并再次尝试卸载。成功卸载后，生成过程无法重新创建该服务。

### 配置 Xcode 构建设置 {#configure-xcode-build-settings}

对于现有的 Xcode 项目，请复制由 `tuist setup cache` 打印的构建设置到你的项目的“构建设置”或现有的 `.xcconfig` 文件中。该命令会打印你账户的配置；它不会生成配置文件或编辑你的 Xcode 项目。保留 `$(inherited)` 以扩展 `OTHER_SWIFT_FLAGS` ，从而保留其他编译器选项。

这些设置包括：

```
COMPILATION_CACHE_ENABLE_CACHING = YES
COMPILATION_CACHE_ENABLE_PLUGIN = YES
COMPILATION_CACHE_PLUGIN_PATH = $HOME/.local/state/tuist/libtuist_cas_plugin.dylib
COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock
COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES = YES
COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES
OTHER_SWIFT_FLAGS = $(inherited) -cas-plugin-option tuist-instance=your-org/your-project
```

请注意， `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH`，以及 `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 需要作为 **用户自定义构建设置** 添加，因为 Xcode 的构建设置界面中未直接提供这些选项。

> [!NOTE]
> **插件路径**
>
> `libtuist_cas_plugin.dylib` 是 Tuist 附带的编译缓存插件，位于 `tuist` 可执行文件旁边。 `tuist setup cache` 将其复制到 `$HOME/.local/state/tuist/libtuist_cas_plugin.dylib`，以及 `COMPILATION_CACHE_PLUGIN_PATH` 指向该副本。该路径在每台机器上都相同，并且在更新 Tuist 时不会改变，因此你可以将此设置与项目一起提交。设置和新启动的代理会从选定的 Tuist 包中刷新该副本；从较旧的检出运行设置不会降级较新的插件。

> [!NOTE]
> **每个项目一个套接字**
>
> `tuist setup cache` 在每台机器上安装单个缓存代理，因此每个项目都使用相同的 `COMPILATION_CACHE_REMOTE_SERVICE_PATH`。 `tuist-instance` 插件选项用于标识项目。
>
> Xcode 将 `OTHER_SWIFT_FLAGS` 仅传递给 Swift 编译器，而不会传递给构建系统自身执行的缓存查询。这些查询会通过同一构建中 Swift 编译器的选项来识别项目。 `tuist build`, `tuist test` 和 `tuist xcodebuild` 也会直接将项目传递给他们。没有 Swift 代码且通过其他方式构建的项目，例如纯 `xcodebuild` 或 Xcode 应用，可以在套接字路径后添加项目： `COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock?tuist-instance=your-org/your-project`。否则，在缓存代理尚未见过该项目的机器上进行的首次构建（例如在作业之间重置的 CI 机器），可能会重新编译一些已缓存的文件。

> [!IMPORTANT]
> **`COMPILATION_CACHE_REMOTE_SERVICE_PATH` 用于共享 C 和 Objective-C**
>
> 很容易将此设置理解为“缓存服务所在位置”并将其视为可选。它也是决定是否共享 C、Objective-C、预编译模块和预编译头文件的开关：构建系统仅在配置了远程缓存服务时才会对这些内容运行缓存。如果省略它，你仍然可以共享 Swift 编译，但在任何以前未构建过该项目的机器上，每个 C/Objective-C 文件和每个模块都会被重新编译。

> [!NOTE]
> **并发缓存查询**
>
> `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 让构建系统在执行构建时并行进行远程缓存查找，而不是在构建的执行通道中每次只处理几个。对于从远程缓存未命中或需要恢复大量编译结果的构建，这能显著缩短完成时间。

你也可以在运行以下命令时指定这些设置 `xcodebuild` 通过添加以下标志，例如：

```
xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILATION_CACHE_ENABLE_PLUGIN=YES \
    COMPILATION_CACHE_PLUGIN_PATH=$HOME/.local/state/tuist/libtuist_cas_plugin.dylib \
    COMPILATION_CACHE_REMOTE_SERVICE_PATH=$HOME/.local/state/tuist/cas-proxy.sock \
    COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES=YES \
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
    'OTHER_SWIFT_FLAGS=$(inherited) -cas-plugin-option tuist-instance=your-org/your-project'
```

> [!NOTE]
> **Xcode 27 及更高版本上的前缀映射**
>
> 在 Xcode 27 及更高版本中， `tuist setup cache` 还会打印 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`，以及 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`。它们使编译缓存键独立于项目和 `DerivedData` 所在的目录。请将它们添加为用户定义的构建设置。启用这些设置会更改所有缓存键，因此下一次构建会重新填充缓存。 `tuist generate` 会在 `enableCaching` 开启时为你自动设置。
>
> 编译器还会将映射后的路径写入代码覆盖率数据中，而 Xcode 无法解析这些路径，因此覆盖率报告会遗漏所有使用前缀映射编译的源文件。打印的设置以及 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 设置会在收集代码覆盖率的构建中关闭前缀映射。 `tuist generate` 也会执行相同的操作。这些构建仍然使用编译缓存，但它们的缓存键取决于项目和 `DerivedData` 路径。
>
> 当你在命令行中将这些设置传递给 `xcodebuild` 时，请对包含 `$(...)`的值使用单引号，就像 `OTHER_SWIFT_FLAGS` 中那样。否则，shell 会将它们展开为空字符串，从而关闭前缀映射：
>
> ```
> xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
>     'SWIFT_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     'CLANG_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_NO=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_YES=NO
> ```

> [!NOTE]
> **生成的项目**
>
> 如果你的项目是由 Tuist 生成的，则无需手动设置这些配置。
>
> 在这种情况下，你只需将 `enableCaching: true` 添加到你的 `Tuist.swift` 文件中：
> ```swift
> import ProjectDescription
>
> let tuist = Tuist(
>     fullHandle: "your-org/your-project",
>     project: .tuist(
>         generationOptions: .options(
>             enableCaching: true
>         )
>     )
> )
> ```

### 带前缀映射的覆盖率 {#coverage-with-prefix-mapping}

默认情况下，生成的项目会禁用覆盖率构建的前缀映射，以保持 Xcode 的覆盖率报告和 `xccov` 正常工作。你可以启用它，以使覆盖率编译结果在不同检出之间共享：

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            enableCaching: true,
            coverage: .coverage(prefixMapping: true)
        )
    )
)
```

该 `TUIST_COVERAGE_PREFIX_MAPPING` 环境变量（`1` 或 `0`）优先于 `prefixMapping`。此选项适用于 Xcode 27 及更高版本，并且需要 `enableCaching`。覆盖率 `tuist test` 上传支持此功能：Tuist 使用 `llvm-cov`来测量运行，它会读取具有映射路径的源文件，并将它们映射回你仓库中的文件。Xcode 自身的覆盖率报告和 `xccov` 仍可能会遗漏这些源文件，如果上传回退到结果包中的 `xccov` 报告，也会因为 `llvm-cov` 导出失败而遗漏这些文件。映射的 `#filePath` 这些值还会影响相对于源文件定位 fixture 的测试；请改为通过显式的运行时检出路径来解析 fixture。如果你自行处理覆盖率，请将每个插桩二进制文件与其 target 的 `$(TARGET_TEMP_DIR)/compilation-prefix-map.json`，它会将虚拟前缀映射回本地目录。启用按项目映射时，请勿将某个 target 的映射复用于所有二进制文件。

coverage-prefix 设置会参与二进制缓存和选择性测试的哈希计算，因为它们控制写入覆盖率产物中的路径。更改此选项或设置 `TUIST_COVERAGE_PREFIX_MAPPING` 不同，即使对于普通构建也会使这些哈希失效。如果开发者和 CI 任务需要共享二进制缓存和选择性测试结果，请保持该值一致。

### 调试生成的项目 {#debugging-generated-projects}

恢复的原生模块需要链接的调试信息以及访问编译缓存。Tuist 使用 dSYM 和每个切片的源标识元数据来预热 Debug 和 Release 模块，即使对于关闭调试符号的配置也会生成调试符号（`GCC_GENERATE_DEBUGGING_SYMBOLS`），然后在替换 target 之前根据使用者的声明源验证元数据。缺失或不兼容的元数据会保留该 target 的源。脚本生成的 `.generated(...)` 源具有声明指纹而非可验证的内容校验和，因此这些 target 保持为源码构建状态，不会发布到原生模块缓存。具有实际内容校验和的生成资源访问器仍然符合条件。不支持的调试信息会跳过受影响 target 的发布，而不会阻塞不相关的产物；源修改和取消仍会导致预热失败。缓存格式已更改，因此由旧版本预热的产物需要重新预热。

对于经过验证的替换，Tuist 在使用者拥有的 dSYM UUID plist 中准备源重定位，并为静态缓存代码链接仅调试的伴随文件。它不会重写缓存的二进制文件，也不会在 LLDB 的持久全局源映射中安装生成者源路径。显式的调试器初始化程序和模块加载器设置仍然具有权威性。在 CI 上（ `CI` 或 `JENKINS_URL` 已设置），执行此操作的 scheme pre-action 会直接退出而不做任何更改，因为那里没有调试器附加到测试。调试符号和源重定位不会修复源相关的运行时文件访问或原生 Xcode 覆盖率报告；覆盖率变体选择和 LLVM 导出仍然是独立的功能。

使用 `enableCaching: true`，Tuist 会为 Run 和 Test 操作配置 LLDB 源映射。当操作具有自定义 LLDB 初始化程序时，Tuist 会先写入其解析后的源映射，然后加载自定义初始化程序以便其扩展或覆盖该映射。否则它会加载 `~/.lldbinit-Xcode` （如果文件存在），回退到 `~/.lldbinit`，然后再替换源映射。它只加载一个 home 文件，恢复每个用户的调试器设置而不会重复加载。替换操作会移除之前运行中的过时映射，并优先于 home 文件源映射；应将需要保留的源映射条目放入操作的自定义初始化程序中。其他 home 设置会被保留。Tuist 的缓存特定模块搜索路径、加载器设置和 Clang 标志随后应用，并优先于用户对这些设置的值。Home 文件错误仍然可见，但不会阻止后续命令加载，且命令不会被回显。当 Tuist 为从模块缓存恢复的二进制文件配置调试时，即使没有 `enableCaching` 且在较早的 Xcode 版本上也适用。

在 Xcode 27 及更高版本上，生成的项目会保留 Xcode 的按项目前缀映射（`SWIFT_ENABLE_PROJECT_PREFIX_MAPPING` 和 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`）处于关闭状态，除非项目显式设置它们。它们的前缀（例如 `/^src`）在每个项目中指向不同的目录，并且 LLDB 仅根据被调试 target 的项目来解析它们。源改为记录在 workspace 级别的前缀下： `/^root` 用于 Tuist 根目录， `/^spm` 用于 Swift 包临时目录，以及 `/^intermediates` 和 `/^products` 用于构建产物。每个前缀在每个项目中都指向同一个目录，因此断点可以在 workspace 中任何项目的源中解析。

Tuist 根目录之外的路径不会被映射。根目录之外的项目的缓存键取决于其检出位置，因此其他检出和机器会缓存未命中。为了使其缓存键独立于检出位置，请在该项目的 manifest 中开启按项目映射：

```swift
let checkoutIndependentSettings = Settings.settings(base: [
    "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
    "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
])
```

将这些设置传递给该 `Project`。当你调试来自另一个项目的 target 时，LLDB 将无法找到该项目的源。Manifest 的项目基础设置优先于项目级的 xcconfig 值，因此请直接在 manifest 中设置它们。

更改这些设置会更改编译缓存键、二进制缓存哈希和选择性测试哈希，因此需要重新预热这些缓存。请在团队中保持一致的选择。

### 缓存上传策略 {#cache-upload-policy}

默认情况下，缓存服务会同时下载和上传产物到远程缓存。你可以使用 `xcodeCache` 选项来控制此行为，在你的 `Tuist.swift` 文件中启用只读模式，在该模式下会下载产物但从不上传：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: false
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

一种常见的模式是仅从 CI 推送产物，因为那里的构建是可重现的，同时保持本地环境为只读。你可以使用 `Environment.isCI`来实现这一点，它会检查 `CI` 大多数 CI 提供者设置的环境变量：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: Environment.isCI
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

通过此设置，本地构建可以从缓存的产物中受益而无需上传，同时 CI 构建会为团队的其他成员填充缓存。

上传策略按项目记录在运行 `tuist setup cache`的机器上。要更改它，请更新 `upload` 并运行 `tuist setup cache` ，然后 `tuist generate` 也适用于 Tuist 生成的项目。之后的上传将遵循新策略，无需在该机器上重启缓存。在同一台机器上同时运行的同一项目的作业共享其策略，因此最新的 `tuist setup cache` 策略将对所有作业生效。

### 存储大小限制 {#store-size-limit}

编译缓存存储会随着每次构建而增长。为了限制项目的存储大小，请在 `storeSizeLimit` 你的 `Tuist.swift` 文件中：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        storeSizeLimit: .gigabytes(20)
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Tuist 会在缓存代理启动时（在任何构建使用这些存储之前）检查项目的每个存储，并在没有构建运行时每 10 分钟检查一次。 `tuist setup cache` 会在代理未运行时启动它，因此运行 `tuist setup cache` 在构建之前并在 `tuist teardown cache` 之后运行它，可以在每个作业开始时限制长期运行 runner 的存储大小。一旦较新的构建写入了大约一半的限制大小，它就会删除存储中最旧的缓存输出，从而使存储大小稳定在限制值附近。在构建运行期间，存储可能会超过限制大小；如果在设置限制时存储已经超过了限制，当新构建写入足够多的数据后，它也会缩小。当多个项目使用同一个存储时（如使用默认位置时），它们中最小的限制将生效。该限制在你运行 `tuist setup cache`的每台机器上生效，因此在更改限制后请再次运行它。已在运行的缓存代理会继续运行，并在下一次检查时应用新限制。

### 模块缓存哈希 {#module-cache-hashes}

编译缓存设置不属于 <.localized_link href="/guides/features/projects/hashing">模块缓存哈希</.localized_link>。Tuist 会将每个 `COMPILATION_CACHE_*` 构建设置以及每个 `-cas-plugin-option` 标志及其值排除在哈希之外。开启或关闭 `enableCaching` 或更改上传策略，会保持 target 的哈希不变，因此已预热好的 <.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link> 二进制文件仍然有效。你可以对比使用和不使用 Xcode 缓存在同一模块缓存下的构建结果。

> [!NOTE]
> **前缀映射设置会被计算哈希**
>
> 在 Xcode 27 及更高版本中， `enableCaching: true` 还会设置 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`，以及 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 设置。这些设置是模块缓存哈希的一部分，因此在 Xcode 27 及更高版本中，开启或关闭 `enableCaching` 会更改 target 的哈希。

### 复用大型输出的部分内容 {#reusing-parts-of-large-outputs}

当服务器支持时，Xcode 缓存会分块传输大型输出，并且仅发送或获取自早期版本以来发生更改的块。这些块保存在一个小型本地缓存中，与 `DerivedData`分开，因此清理编译缓存时它们不会被清除。小型输出、旧版服务器和旧版客户端使用常规的完整输出传输方式。

这减少了下载和上传的数据量，而不是重新编译的数据量。在没有匹配块的冷机器上，仍然会下载整个输出。

### 持续集成 {#continuous-integration}

要在 CI 环境中启用缓存，你需要运行与本地环境相同的命令： `tuist setup cache`.

如果任务通过 `xcode-select` 或 `DEVELOPER_DIR` 选择 Xcode 版本，请务必在运行 `tuist setup cache` 之前完成该操作。Xcode 26 和 Xcode 27 存储编译产物的格式不同，若不按此顺序执行，部分 Tuist 版本将无法命中远程缓存或进行上传。

对于身份验证，你可以使用 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 身份验证</.localized_link> （推荐用于受支持的 CI 提供商）或 <.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link> 通过 `TUIST_TOKEN` 环境变量。

使用 OIDC 身份验证的 GitHub Actions 示例工作流：
```yaml
name: Build

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - run: tuist setup cache
      - # Your build steps
```

请参阅 <.localized_link href="/guides/integrations/continuous-integration">持续集成指南</.localized_link> ，获取更多示例，包括基于令牌的认证以及 Xcode Cloud、CircleCI、Bitrise 和 Codemagic 等其他 CI 平台。

#### 在多次作业间保持状态的 Runner {#persistent-runners}

当作业使用 `TUIST_TOKEN`（或已弃用的 `TUIST_CONFIG_TOKEN`）进行身份验证时，`tuist setup cache` 启动的缓存服务会将该令牌保存在其 LaunchAgent 配置和环境变量中。在服务运行期间，以同一 macOS 用户身份运行的任何作业都可以读取该令牌。每次作业结束后即被丢弃的 Runner（如 Tuist 和 GitHub 托管的 Runner）不受此影响。

**在自托管的 GitHub Actions Runner 上**, 从 Tuist 4.222.0 开始，当作业结束时，服务会自动停止，即使作业失败或被取消也是如此。它会在几秒钟内移除其 LaunchAgent，花费最多两分钟完成待处理的上传，然后退出。在退出之前，令牌仍保留在其环境中。当多个作业共享该服务时，它会在最后一个运行 `tuist setup cache` 的作业结束后停止。一个 macOS 用户只有一个缓存服务，因此使用令牌设置缓存的作业也会替换并随后停止你或另一个作业之前为同一用户设置的服务。

> [!WARNING]
> **在每个作业中运行 `tuist setup cache`**
>
> 如果你曾在某个作业中使用令牌运行过一次 `tuist setup cache`，并依赖后续作业中的该服务，那么这些作业现在将仅使用本地缓存进行构建。请在每个使用缓存的作业中添加 `tuist setup cache`。如果希望在作业结束后保持服务运行，请在每个使用令牌运行 `tuist setup cache` 的作业中传递 `--keep-running` 参数或设置 `TUIST_SETUP_CACHE_KEEP_RUNNING=1`。这样，令牌将保持可读状态，直到你运行 `tuist teardown cache`.

**在其他 CI 提供商以及较早版本的 Tuist 中**, 服务会在作业结束后继续运行。在运行多个作业的自托管 Mac 上，请在每个设置令牌的作业结束时停止该服务，并添加一个在作业失败时也会运行的步骤。例如，在 GitHub Actions 中：

```yaml
      - run: tuist setup cache
      - # Your build steps
      - if: always()
        run: tuist teardown cache
```

`tuist teardown cache` 会停止服务并移除其 LaunchAgent，且不需要令牌。它不会等待仍在进行中的上传，并且会使同一 macOS 用户的其他正在运行的构建仅保留本地缓存。如果机器在该步骤运行前停止，令牌将保留在机器上，直到你在那里运行 `tuist teardown cache`。对于已经运行过此类作业但未添加此步骤的机器，情况同样如此。

在这两种情况下，未完成的上传会保留在磁盘上，并在该机器上下次运行 `tuist setup cache` 时发送，除非编译缓存存储被删除或已过去一个多小时。

如果一台 Mac 同时运行多个作业，请为每个 Runner 分配独立的 macOS 用户。不要将不受信任的作业（如来自 fork 的拉取请求）与包含机密的作业放在同一 macOS 用户下运行。请为这些不受信任的作业使用每次作业结束后即被丢弃的 Runner。如果不受信任的作业已经在此类机器上运行过，请撤销该令牌并创建一个新令牌。

如果你的 CI 提供商支持，请优先使用 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 身份验证</.localized_link>。其会话同样会存储在机器上，但会在一小时内过期。请仅授予账户 token 该作业所需的作用域和项目权限，并设置过期时间。

### CI 上的编译缓存存储 {#compilation-cache-store-on-ci}

编译缓存存储是 Xcode 保存编译输出的本地目录。该 `COMPILATION_CACHE_CAS_PATH` 构建设置决定了其位置，默认位于 `CompilationCache.noindex` 内 `DerivedData`.

#### 有状态存储 {#stateful-store}

若要在构建之间保留存储，请将 `COMPILATION_CACHE_CAS_PATH` (以及 `TUIST_COMPILATION_CACHE_CAS_PATH` 用于 `tuist cache`) 指向同一个持久化路径，并通过 [存储大小限制](#store-size-limit).

## 故障排除 {#troubleshooting}

### 构建警告 Xcode 缓存代理失败 {#cas-proxy-failed}

如果构建显示如下警告，且 Xcode 在其前面加上 `CAS error:` 或 `CAS operation failed:` ，具体取决于哪个编译首先遇到故障：

```
warning: CAS error: The Tuist Xcode cache proxy at /Users/you/.local/state/tuist/cas-proxy.sock failed (proxy connect: No such file or directory (os error 2)). Compilations that needed it used the local cache only, without remote cache hits. Their uploads are kept on disk and sent once the proxy is reachable again. Run `tuist setup cache` if the proxy is not running.
```

，则表示编译缓存无法访问 `tuist setup cache` 安装的本地缓存代理。构建仍会成功，但受影响的编译无法获得远程缓存命中，因此其运行方式与空缓存构建相同。它们的上传内容会保留在磁盘上，并在代理再次处理请求时发送：如果及时恢复，则在同一构建的稍后阶段发送；否则在同一台机器的下一次构建时发送。作业完成后被丢弃的 CI 机器会丢失这些内容。该警告在每次构建中出现一次，显示在 Xcode 的 Issue 导航器和 `xcodebuild` 输出中。

要检查代理是否正在运行，请查找正在监听警告中指定套接字的进程：

```bash
lsof ~/.local/state/tuist/cas-proxy.sock
```

如果该命令没有输出，请运行 `tuist setup cache` 以重新启动代理。在 CI 上，请在每次 `tuist setup cache` 作业中的任何 `xcodebuild` 调用之前运行

### 构建极其缓慢并发出 `CAS error: deadlineExceeded` 警告 {#cas-deadline-exceeded}

如果你的构建耗时远超预期，且 Xcode 构建日志中充满如下警告：

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): No such file or directory (errno: 2)))
note: cache key query failed
```

或：

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): Connection refused (errno: 61)))
```

则 `COMPILATION_CACHE_REMOTE_SERVICE_PATH` 指向了无人监听的套接字，通常是每个项目专用的套接字 (`~/.local/state/tuist/<org>_<project>.sock`)，这是早期版本的 Tuist 配置的。Tuist 不再提供该套接字。Xcode 会在每次编译缓存请求时重试连接，而不是快速失败，这可能导致构建耗时一小时或更久，且 Tuist 无法更改此行为。

修复方法：

- **生成的项目**: 运行 `tuist generate` 再次。
- **其他项目**: 替换 `COMPILATION_CACHE_*` 构建设置与 `tuist setup cache` 输出，如 [配置 Xcode 构建设置](#configure-xcode-build-settings).

如果你未使用 Xcode 缓存，请移除 `COMPILATION_CACHE_*` 构建设置，然后运行 `tuist teardown cache`.

### `uploaded CAS output` 即使禁用上传也会在本地显示 {#uploaded-cas-output-with-upload-disabled}

当 `xcodeCache: .xcodeCache(upload: false)` （或 `upload: Environment.isCI` 在非 CI 机器上）设置后，你仍可能看到 `note: uploaded CAS output ...` 在构建日志中。 `xcodebuild` 无法跳过这些调用，因此 Tuist 仍会接收它们，但不会向 Tuist 服务器发布任何内容。仪表板指标已对此进行处理，因此不会报告虚假的上传流量。

## 相关 {#related}

探索 [Tuist 的共享缓存](https://tuist.dev/cache) 了解工程团队和编码智能体如何复用构建产物。
