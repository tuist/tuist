---
{
  "title": "Gradle 代码覆盖率",
  "titleTemplate": ":title · 代码覆盖率 · 功能 · 指南 · Tuist",
  "description": "上传由 JaCoCo 测量的 Gradle 项目测试代码覆盖率，并按文件、项目和提交跟踪覆盖率。"
}
---
# Gradle 代码覆盖率 {#gradle-code-coverage}

代码覆盖率可以告诉你测试执行了代码的哪些行。Tuist Gradle 插件使用 JaCoCo 测量测试任务的覆盖率，并在每次测试运行时上传，Tuist 会将一次提交的多次运行合并为一个数据，涵盖整个项目、每个 Gradle 项目以及每个文件。仪表板的 **代码覆盖率** 页面会显示每次提交的覆盖率以及每个分支的趋势。

> [!IMPORTANT]
> **前提条件**
>
> - 已应用 `dev.tuist` Gradle 插件 0.33.0 或更高版本，详见<.localized_link href="/guides/get-started/gradle-project">Gradle 项目入门</.localized_link>
> - 项目需位于 Git 仓库中：在仓库外运行会上传测试结果，但不包含覆盖率

## 设置 {#setup}

### 开启覆盖率 {#turn-coverage-on}

在 `settings.gradle.kts` 的 `tuist` 代码块中开启覆盖率:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

或者通过环境变量为单次调用（如 CI 任务）开启覆盖率，该变量会优先于上述设置生效：

```sh
TUIST_TEST_COVERAGE=1 ./gradlew test
```

开启和关闭覆盖率的测试任务具有独立的构建缓存条目（请参阅 [性能影响](#performance-impact)），因此当 CI 和本地构建共享构建缓存时，建议使用设置：仅在 CI 中开启覆盖率可避免它们复用彼此的测试结果。

开启覆盖率后，插件会将 Gradle 的 `jacoco` 插件应用于每个 JVM 项目。JaCoCo 的代理来自项目的仓库，就像你自己应用该插件一样。已配置 JaCoCo 的项目会保留其设置，其自身的报告也会继续正常工作。

该插件仅报告仓库代码的覆盖率，因此它将 JaCoCo 限制在此范围内：除非测试任务自行设置 JaCoCo 的 `includes`，否则代理仅对仓库编译的类所在的包进行插桩。在依赖项也包含类的包中（例如 `android.util.Log` 的测试替身），它仅对仓库中该包的类进行插桩。依赖项、Android 框架和测试框架在无插桩状态下运行，这有助于保持 JaCoCo 数据和测试任务的构建缓存条目较小。

当某次运行的覆盖率不完整时，插件会记录一条警告说明原因，例如构建未运行其测试的项目。没有单元测试的项目（如 `test` 任务没有测试源码的 JVM 库，或仅有插桩测试的 Android 库）不会被计入遗漏。

### Android 项目 {#android-projects}

该插件测量 Android 项目的本地单元测试，例如 `testDebugUnitTest`。在设备或模拟器上运行的插桩测试不会被测量。

如果单元测试使用了 Robolectric，请告诉 JaCoCo 包含 Robolectric 加载的类。Robolectric 在其自己的类加载器中定义应用类，而 JaCoCo 默认会跳过此类类，因此这些测试运行的代码会显示为未覆盖。在 Android 项目的 `build.gradle.kts` 中:

```kotlin
pluginManager.withPlugin("jacoco") {
    tasks.withType<Test>().configureEach {
        extensions.configure<JacocoTaskExtension> {
            isIncludeNoLocationClasses = true
            excludes = listOf("jdk.internal.*")
        }
    }
}
```

该代码块仅在开启覆盖率时生效，因为此时插件才会应用 `jacoco`.

Android 单元测试默认在 JUnit 4 上运行，它会记录覆盖率，但不会记录 [每个测试运行了哪些代码](#per-test-evidence)。要记录这些信息，请通过 JUnit Vintage 在 JUnit Platform 上运行它们。

### 覆盖率路径 {#coverage-paths}

默认情况下，Tuist 会测量仓库中测试运行的每个文件。当仓库包含其他项目时（如 monorepo），请使用 `paths` 将覆盖率和<.localized_link href="/guides/features/selective-testing/gradle#monorepos">基于覆盖率的测试选择</.localized_link>限制为属于当前构建的文件:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**", "!app/src/main/java/com/example/generated/**"))
    }
}
```

- **模式。** 相对于 `settings.gradle.kts` 所在目录（即根项目目录）的通配符，因此 `**` 表示整个构建，`../shared/**` 可到达同级目录。`*` 和 `?` 限制在单个目录内，而 `**` 可匹配任意数量的目录。这些规则与选择性测试的 `trackedFiles` 相同，且相对于同一目录.
- **排除项。** 以 `!` 开头的模式会排除其匹配的文件，并优先于其他模式。仅包含排除项的列表会保留其他所有文件。
- **包含的构建和外部项目。** 当 `paths` 至少包含一个非排除模式时，只要包含的构建 (`includeBuild`) 和目录位于根项目之外 (`project(":shared").projectDir = file("../shared")`) 的项目处于代码仓库内，系统就会自动为你添加它们的目录。你的测试会执行这些代码，但 `**` 无法访问它们。

不在 `paths` 中的文件永远不会被存储，因此它们不会出现在任何数据、文件列表或选择性测试读取的逐测试记录中。选择性测试在检查跟踪文件之前，会丢弃 `paths` 之外已更改的文件，因此 Tuist 的默认跟踪文件仅在路径内匹配（请参阅 <.localized_link href="/guides/features/selective-testing/gradle#monorepos">Monorepos</.localized_link>）。如果不设置 `paths`，则不会进行任何过滤。

更改 `paths` 不会使提交变得不完整，也不会强制进行完整运行。你添加的文件将从下一次测量它们的运行开始计入。

### 分片运行 {#sharded-runs}

当你<.localized_link href="/guides/features/test-sharding/gradle">对测试进行分片</.localized_link>时，每个开启覆盖率运行的分片都会报告其运行的测试的覆盖率，Tuist 会将一次运行的各个分片合并为一个数据。分片有意运行测试套件的一部分，因此不会导致提交的覆盖率不完整。

### 在 CI 上完成每次提交 {#complete-each-commit}

一次提交的覆盖率通常来自多个任务，例如每个分片一个任务。Tuist 无法判断最后一个任务何时完成报告，因此需要你告知它。一旦某次提交的所有测试任务完成，请在依赖于所有这些任务的任务中运行以下命令：

```sh
./gradlew tuistCoverageComplete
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
    - run: ./gradlew tuistCoverageComplete
```

默认情况下，当作业依赖的某个任务失败或被跳过时，该作业会被跳过。`!cancelled()` 无论如何都会运行它：失败的测试仍会报告其覆盖率。优先使用它而不是 `always()`，后者在取消的工作流中所有测试运行完毕前就会完成提交。在其他 CI 提供商中，无论测试作业的结果如何，都设置该作业继续运行。

当单个作业运行某个提交的所有测试时，请将此任务作为测试后的步骤运行，即使测试失败也不例外：包含失败测试的运行依然会报告其覆盖率。

该任务从检出目录的 `HEAD` 读取提交信息，即你的测试所运行的提交；传递 `-Ptuist.coverage.commit=<sha>` 可指定其他提交。它会打印仪表板上显示的该提交的覆盖率，并在该数据为部分数据时予以提示，因此实际覆盖率可能更高。在提交完成之前，其覆盖率显示为 **进行中** ，且不纳入其分支的趋势统计。

完成测试所运行的提交。在 GitHub 的 `pull_request` 事件中，这指的是 `actions/checkout` 检出的合并提交，而非拉取请求的 head 提交。因此，除非你的测试任务也检出了该提交，否则请勿将 `github.event.pull_request.head.sha` 传递给 `-Ptuist.coverage.commit`。

如果没有其他操作完成提交，Tuist 会在最后一次上传的两小时后将其标记为完成。稍后到达的覆盖率仍然计算在内。如果届时你最近提交中都包含的 scheme 缺失，则该提交 **不完整**.

## 工作原理 {#how-it-works}

### Tuist 的测量范围 {#what-tuist-measures}

- **项目。** 每个 Gradle 项目在仪表板上都是一个模块，拥有独立的覆盖率。
- **仅限产品代码。** 从测试源集编译的类属于测试代码。Tuist 会存储它们，但不会将其计入任何统计数据。
- **你的仓库文件。** 一个类会归入其编译所依据的源文件，并位于仓库中的对应路径下。生成的源文件和 Git 忽略的文件不会被报告。
- **每行代码是否执行。** JaCoCo 记录的是代码是否执行，而非执行次数，因此仪表板上的执行计数仅为 0 或 1。

### 每个测试执行的代码 {#per-test-evidence}

对于在 JUnit Platform（JUnit 5，或通过 JUnit Vintage 运行的 JUnit 4）上运行的测试，将覆盖率范围限定为测试的构建（`coverage { scope = "test" }`，或 `TUIST_TEST_COVERAGE_SCOPE=test`）还会记录每个测试运行了哪些代码，以及每个测试类在其测试之外（例如在 `@BeforeAll` 中）执行了什么内容。这使得 Tuist 能够延续某次运行中未包含的测试的覆盖率（请参阅 [跳过的测试](#skipped-tests)）。无需对你的测试进行任何额外修改。

这在每个测试 JVM 一次运行一个测试时有效，这也是 Gradle 运行测试的默认方式，除非你开启了 JUnit 的并行执行。使用 `maxParallelForks` 在多个 JVM 中运行测试类没有问题。在同一个 JVM 中同时运行的测试依然会计入覆盖率，但无法逐一区分。

### 运行 Gradle 构建的测试 {#testkit}

使用 Gradle TestKit 的 `GradleRunner` 运行构建的测试（如 Gradle 插件的自测），会在独立的 Gradle 守护进程中运行被测代码。在 Gradle 9.7 或更高版本中，该插件也会为这些守护进程提供 JaCoCo agent，因此测试构建所运行的代码（包括通过 `withPluginClasspath()` 引入的插件类）都会计入该测试的覆盖率。无需对你的测试进行任何额外修改。

- **Gradle 版本。** TestKit 构建默认运行执行测试的 Gradle 版本，除非测试通过 `withGradleVersion` 指定了其他版本。在 9.7 之前，如果 TestKit 构建包含 Java agent 并使用了配置缓存，Gradle 会使其失败，因此当执行测试的构建使用较旧的 Gradle 时，该插件会排除 TestKit 构建。如果测试选择了 9.7 之前的版本并传递了 `--configuration-cache`，则在使用 agent 时会失败，因此请将其测试任务排除在外（见下文）。
- **守护进程 JVM 参数。** 该插件通过测试 JVM 的 `org.gradle.jvmargs` 传递 agent，Gradle 会读取该参数，而不是 TestKit 构建自身 `gradle.properties` 中设置的参数。因此，当你的测试为其构建设置了 `org.gradle.jvmargs` 时，该插件会使其构建不使用 agent，并记录一条包含所发现参数的警告。若要记录这些构建，请在测试任务上设置这些参数，agent 将被添加到其中：

  ```kotlin
  tasks.withType<Test>().configureEach {
      systemProperty("org.gradle.jvmargs", "-Xmx1g")
  }
  ```

- **内存。** Gradle 通常会在测试 JVM 之间复用其 TestKit 守护进程。启用 agent 后，每个测试 JVM 都会启动自己的守护进程，因此 `maxParallelForks` 会使你的测试保持运行的守护进程数量成倍增加。
- **排除 TestKit 构建。** 在 `settings.gradle.kts` 中使用 `coverage { testKit = false }` 可为所有测试任务关闭此功能，或使用 `systemProperty("tuist.coverage.testkit", "false")` 为单个测试任务关闭。测试自身的代码依然会被计入，但其构建运行的代码不会。如果使用<.localized_link href="/guides/features/selective-testing/gradle">基于覆盖率的测试选择</.localized_link>，请将你的插件源文件列入 `trackedFiles`，这样对这些文件的更改会触发运行所有测试。

### 构建缓存 {#build-cache}

如果 Gradle 从构建缓存恢复了某个测试任务，或者该任务是最新的，则不会运行任何测试，因此其测试会被排除在运行之外，就像你使用 `-x` 排除了该任务一样，且该运行的覆盖率是不完整的。随任务恢复的 JaCoCo 数据不会被测量。相反，只要其测试运行的代码未更改，该项目的覆盖率就会从早期的运行中补充（请参阅 [跳过的测试](#skipped-tests)）。即使所有测试任务都被恢复，构建依然会向 Tuist 报告，作为一次未进行任何测量的部分运行。

### 跳过的测试 {#skipped-tests}

当一次运行排除了某些测试时，只要这些测试运行的代码未更改，Tuist 就会从早期的运行中补充它们所覆盖的内容。如果无法补充，则该提交的覆盖率为 **不完整**. 一次运行排除的内容：

- **被排除的项目测试任务** ，使用 `-x :app:test`。其测试会从代码未更改的最近一次运行中延续。
- **从构建缓存恢复或已是最新的测试任务** （参见 [构建缓存](#build-cache)）。其测试会像被排除的测试任务一样被沿用。
- **<.localized_link href="/guides/features/selective-testing/gradle">基于覆盖率的测试选择</.localized_link>跳过的测试**, 无论是整个项目的测试任务还是单个测试。它们都会以同样的方式被沿用。
- **某些项目的测试** 使用 `./gradlew :core:test`，或 **某些测试** 使用 `--tests`。该次运行仅涵盖你请求的内容，因此除非该提交的另一次运行执行了所有测试，否则该提交是不完整的。
- **在首次失败时停止的测试任务** (`failFast`).

有些测试被故意排除，不会导致提交不完整：

- **构建脚本中的过滤器**, 例如 `filter { excludeTestsMatching(...) }`，用于定义测试套件运行的内容。
- **构建脚本中关闭的测试任务**, 使用 `enabled = false` 或跳过它们的 `onlyIf`。
- **<.localized_link href="/guides/features/test-insights/flaky-tests/gradle">隔离</.localized_link>跳过的测试。** 它们会被排除，就像被移除了一样，因此只有它们覆盖的代码行会被计为未覆盖。
- **其他分片的测试**, 当你 [对测试进行分片](#sharded-runs).

### 完整与不完整的提交 {#commit-status}

| 状态 | 含义 |
| --- | --- |
| 进行中 | 测试运行已上报覆盖率，但 `tuistCoverageComplete` 尚未针对该提交运行，且最后一次上传距离现在不到两小时。 |
| 完整 | 该提交各次运行中的每个测试都已执行、被沿用或被故意排除。 |
| 不完整 | 部分覆盖率无法确定，因此该数值为下限。 |
| 未测量 | 没有运行报告该提交的覆盖率。 |

分支的趋势仅包含完整的提交。

## 性能影响 {#performance-impact}

JaCoCo 会在测试 JVM 加载类时对其进行插桩，因此无论是否开启覆盖率，编译后的类以及编译任务的构建缓存条目都保持不变。读取所有依赖配置的任务（如 SBOM 生成器）也会感知到 JaCoCo 代理，因此开启覆盖率时它们的输出会发生变化。测试执行速度会稍慢，并且插件会在测试任务完成后读取 JaCoCo 的数据。开启和关闭覆盖率的测试任务具有独立的构建缓存条目，因此首次开启覆盖率运行时会执行测试，即使未开启覆盖率时的结果已被缓存。

## 限制 {#limitations}

- **隔离项目和按需配置。** 这类构建不会配置所有项目，因此插件无法判断某次运行排除了哪些项目的测试，且部分项目的测试运行会被视为完整。
- **不提供来自 Fork 的拉取请求的覆盖率。** 覆盖率仅由通过 Tuist 身份验证的运行上传，而 CI 通常会阻止 Fork 的拉取请求访问密钥和身份令牌。

## 查询覆盖率 {#querying}

控制台的 **代码覆盖率** 页面展示了每次提交的覆盖率指标、所属模块和文件，以及每次运行覆盖的代码行数。智能体还可以通过<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 服务器</.localized_link>获取相同的数据。.
