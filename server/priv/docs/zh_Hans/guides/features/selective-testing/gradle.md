---
{
  "title": "Gradle",
  "titleTemplate": ":title · 选择性测试 · 功能 · 指南 · Tuist",
  "description": "在 Gradle 项目中，利用此前运行的单次测试代码覆盖率，跳过你的更改无法影响的测试。"
}
---
# Gradle 的选择性测试 {#selective-testing-for-gradle}

Tuist Gradle 插件可以跳过你的更改无法影响的测试。它会根据每次测试在之前运行中记录的代码覆盖率，向 Tuist 询问自最近一次全量运行以来你的更改能影响到哪些测试，并仅运行这些测试。

## 前提条件 {#requirements}

- 已应用 `dev.tuist` Gradle 插件，如 <.localized_link href="/guides/get-started/gradle-project">Gradle 项目入门</.localized_link> 中所述
- 为 CI 构建开启<.localized_link href="/guides/features/test-code-coverage/gradle">代码覆盖率</.localized_link>：运行所有测试的构建也会记录每个测试的覆盖率，这正是所有构建进行选择的依据
- 在 JUnit Platform 上运行的测试（JUnit 5，或通过 Vintage 运行的 JUnit 4），需记录每个测试执行了哪些文件
- 你的项目位于 Git 仓库中
- **足够频繁的全量测试运行。** 运行所有测试的构建会成为基线，选择性构建会将其与提交历史中最近的基线进行比较。使用 Gradle 插件 0.33.0 或更高版本时，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定哪些 CI 构建属于此类：默认情况下，默认分支上的所有构建都是如此。如果使用较早版本，请按照 [自行运行所有测试](#running-every-test-yourself) 中所述。

## 配置 {#setup}

在 `settings.gradle.kts` 的 `tuist` 块中，与 coverage 相邻的位置设置覆盖率策略：

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

从命令行或 IDE 进行的本地构建会像没有 Tuist 时一样运行所有测试。若要在本地也进行选择，请设置 `local = true`:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

设置 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` 可在单次构建中开启本地选择性测试，而 `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` 则会将其关闭，无视配置文件中的设置。跳过测试的构建会在输出中说明跳过的测试数量。

### CI 上的分支规则 {#branch-rules-on-ci}

在 CI 上，项目的<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>会决定每次构建是进行选择还是运行所有测试，以及是否记录每个测试的执行情况，因此相同的 `./gradlew test` 命令在所有分支上都适用。默认情况下，默认分支上的构建会运行所有测试，并在需要刷新证据时记录每个测试的执行情况，而其他所有分支则进行选择。请在以下位置更改规则： **项目设置 → 测试选择** 仪表板上的。<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>提供了直接推送到默认分支的团队、发布分支和合并队列的示例。

这些规则需要 Gradle 插件 0.33.0 或更高版本。如果使用较早版本，CI 上的所有构建都会进行选择，因此请按照 [自行运行所有测试](#running-every-test-yourself) 中所述。

### 跟踪的文件 {#tracked-files}

有些文件会影响测试但不会显示在覆盖率中，例如测试读取的 fixture 和资源。请将它们列在 `trackedFiles` 中，作为相对于根项目的 glob 模式：其中任何一个文件发生更改都会运行所有测试。以 `!` 开头的模式会排除文件，包括 Tuist 默认跟踪的文件。

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [> [!NOTE]]
> **默认模式在任意位置匹配，你的模式在构建中匹配**
>
> - **Tuist 的默认模式** 在仓库的任意深度匹配：构建脚本（`*.gradle`, `*.gradle.kts`), `gradle.properties`、版本目录、`gradle.lockfile`、Gradle wrapper 的属性、`buildSrc/**`, `build-logic/**` 和工具链锁定文件（`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties` 会匹配你的构建中的文件、其上方的任何目录以及仓库中其他所有项目中的同名文件。
> - **你的模式**, 包括排除项，均相对于你的根项目目录。如果根项目位于 `android/`, `app/src/test/resources/**` 会跟踪 `android/app/src/test/resources/**`，而 `!**/*.md` 仅停止跟踪 `android/` 下的 Markdown 文件。
>
> 因此，排除项无法阻止其他项目的文件匹配默认模式。请使用 [coverage paths](#monorepos) 来实现。

### Monorepo {#monorepos}

默认跟踪的文件在任意深度匹配，因此在包含其他项目的仓库中，其他项目的 `gradle.properties` 或 `mise.toml` 发生更改会运行你的所有测试。请使用 <.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">coverage paths</.localized_link> 指定属于你构建的文件:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**"))
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Tuist 分两步应用它们：

1. **首先应用 paths。** 你的 paths 之外的已更改文件会被丢弃：它们不会选择任何测试，也永远不会触发全量测试。
2. **然后对剩余文件应用跟踪文件规则。** 跟踪文件模式（包括 Tuist 的默认模式）会与剩余的已更改文件进行匹配。

`paths` 不会关闭任何默认规则；它决定默认规则能看到哪些文件。对于位于 `android/` 且 `paths` 设置为 `**` 的根项目，对 `server/mise.toml` 的更改会在第一步被丢弃，而对 `android/gradle.properties` 的更改仍会匹配默认的 `**/gradle.properties` 并运行所有测试。要停止跟踪你自己的某个文件，请将 `!` 模式添加到 [`trackedFiles`](#tracked-files).

Tuist 会自动将你的 included builds 目录以及根项目目录之外的项目目录（如果它们在仓库内）添加到你的 paths 中。当 paths 之外的代码发生更改时，运行该代码的测试不会被选中，因此请列出你的测试所运行的共享代码。如果没有 `paths`，整个仓库都会被计入。

### 自行运行所有测试 {#running-every-test-yourself}

> [!WARNING]
> **这些设置会覆盖分支规则**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` 和 `coverage` 中的 `scope` 会优先于项目分支规则的决定。在使用忽略这些规则的 0.33.0 之前版本的 Gradle 插件时，或者故意让某个作业表现不同时，请使用它们。

对于需要运行所有测试的构建（例如默认分支的 CI 任务），可通过设置 `TUIST_TEST_SELECTIVE_TESTING=0` 来关闭选择性测试。.

#### 记录每个测试的执行情况 {#recording-what-each-test-executed}

Tuist 根据每个测试执行的代码进行选择，这只有将覆盖率范围限定为测试的构建才会记录。如果没有自定义范围，分支规则会进行选择。使用较早的插件时，设置覆盖率策略后，覆盖率默认限定为测试范围，即使在关闭选择的构建上也是如此。将其范围限定为构建，以仅报告构建的覆盖率：

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

无论哪种范围，报告的覆盖率数据都相同。`TUIST_TEST_COVERAGE` (`1`/`0`）用于开启或关闭覆盖率，而 `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`）为单次构建设置范围，无视配置文件的设置，因此你的 CI 可以仅在默认分支上进行记录：

| 构建执行的操作 | 命令 |
| --- | --- |
| 运行所有测试并记录每个测试的执行情况（默认分支） | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 运行所有测试并报告覆盖率 | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 进行选择、报告覆盖率并记录每个测试的执行情况 | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| 进行选择并报告覆盖率 | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| 进行选择，不报告覆盖率 | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

这些命令假设你的配置中已开启覆盖率（`coverage { enabled = true }`); 当未开启时，`TUIST_TEST_COVERAGE=1` 会为构建开启覆盖率。

仅进行选择而不进行记录的构建会在输出中说明这一点。它不会刷新 Tuist 的选择依据：它通过的测试在下次仍会根据相同的记录来决定，而自上次记录构建以来添加的测试则始终会运行。没有覆盖率的构建在测试失败时也不会为后续选择留下任何痕迹。请在默认分支上保留记录构建：它们会刷新记录并捕获选择性测试遗漏的内容。

## 工作原理 {#how-it-works}

每个运行测试任务的构建，例如 `./gradlew test`, `check` 或 `build`，都会在执行前询问 Tuist 你的更改会影响哪些测试，并打印其决策结果：

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- 未选中任何测试的项目会跳过其测试任务。在其他项目中，Tuist 未选中的测试会通过测试过滤器排除。
- 新测试、上次失败的测试、已更改测试文件中的测试以及没有记录覆盖率的测试始终会运行。参数化测试在其方法运行时总是作为一个整体运行。
- 过滤器是每个测试任务构建缓存键的一部分，因此选择性运行绝不会重用选择了其他测试的运行结果。未更改的选择会保留配置缓存。
- 结合<.localized_link href="/guides/features/test-sharding/gradle">测试分片</.localized_link>, `tuistPrepareTestShards` 仅选择一次并只规划选中的测试，每个分片都会跳过其余测试。
- 隔离的测试会像以前一样继续被跳过。

有时覆盖率不会生效，输出结果会说明原因：所有测试都会运行。这通常发生在缺乏近期基线，或者任何可能影响测试的文件发生更改时，比如构建脚本、版本目录、`gradle.properties`、Gradle wrapper 或你的 [已跟踪文件](#tracked-files)，或者当 Tuist 缺少已检出提交的文件或用于比较的基线时（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

Git 跟踪的文件中未提交的更改同样视为变更，当这些更改导致所有测试都运行时，警告信息会列出最多五个此类文件。未跟踪的文件（如 CI 任务写入的文件）不计入。如果某个已更改的文件既不在任何测试的覆盖率范围内，也不被任何模式跟踪，则不会选中任何测试。选择过程永远不会导致构建失败：如果无法访问 Tuist，则所有测试都会运行。

> [> [!NOTE]]
> **局限性**
>
> 选择过程会读取每个项目的配置，因此在启用了 Isolated Projects 或 configuration on demand 的构建中会被关闭。使用 TestKit 运行 Gradle 构建的测试（如 Gradle 插件的测试）仅在 Gradle 9.7 或更高版本中根据其构建运行的代码进行选择（请参阅<.localized_link href="/guides/features/test-code-coverage/gradle#testkit">运行 Gradle 构建的测试</.localized_link>）；在较旧的 Gradle 中，请将插件的源码列入 `trackedFiles`。覆盖率只能看到测试执行的代码：如果测试的实际输入是 fixture、资源、网络或环境，即使没有覆盖的代码发生变化，测试也可能失败，这就是为什么在默认分支上进行完整运行至关重要。

> [> [!TIP]]
> **测试覆盖率**
>
> 选择性运行的覆盖率报告会省略其跳过的测试。Tuist 的<.localized_link href="/guides/features/test-code-coverage/gradle">代码覆盖率</.localized_link>会从早期的运行中延续这些测试的覆盖率，从而确保该提交的覆盖率数据保持完整。
