---
{
  "title": "Struo 代码覆盖率",
  "titleTemplate": ":title · 代码覆盖率 · 功能 · 指南 · Tuist",
  "description": "上传 Struo 测试目标的行覆盖率、每个测试执行的代码，并按文件、目标和提交进行跟踪。"
}
---
# Struo 代码覆盖率 {#struo-code-coverage}

代码覆盖率可以告诉你测试执行了代码的哪些行。Struo 会独立测量目标的每个测试，上传其运行的每个目标的覆盖率，然后 Tuist 会将一次提交的运行结果汇总为一个数据，涵盖整个项目、每个目标和每个文件。仪表板的 **代码覆盖率** 页面会按提交显示该数据，并展示每个分支的趋势。

> [!IMPORTANT]
> **前提条件**
>
> - 完成<.localized_link href="/guides/get-started/struo-project">Struo 入门</.localized_link>，在 `infrastructure(...)` 调用中配置 Tuist 项目
> - Struo 4.4.0 或更高版本
> - 支持按测试统计覆盖率的目标类型（请参阅 [支持的目标](#supported-targets))
> - 工作区需位于带有 `origin` 远程的 Git 仓库中，并从工作区根目录运行 Struo，该根目录可以是仓库的子目录。

## 设置 {#setup}

### 为目标开启覆盖率 {#turn-coverage-on}

在 `struo.star` 中，为要测量的测试目标设置 `coverage_per_test = True`，并在 `coverage_sources` 中列出统计其覆盖率的产品源:

```python
cargo_workspace(
    name = "Crates",
    srcs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml", "crates/*/src/**/*"],
    manifest = "Cargo.toml",
    lockfile = "Cargo.lock",
    coverage_per_test = True,
    coverage_sources = ["crates/*/src/**/*.rs"],
)
```

Cargo、SwiftPM、Xcode、Nx 和 Turborepo 等工作区类型会将此选择传递给它们生成的测试目标。Cargo 工作区仅将测试二进制文件编译的 `coverage_sources` 传递给每个生成的测试，因此一个列表即可描述整个工作区。

`coverage_sources` 是目标覆盖率测量的范围：范围外的文件永远不会被上传，也不会让选择性测试跳过测试。请勿将测试代码包含在内。

为避免将同一仓库中其他产品的文件计入存储的覆盖率，请在 `struo.star` 的 `coverage(paths = ...)` 调用中列出此工作区的文件。路径模式相对于工作区根目录，以 `!` 开头表示排除。Tuist 从仓库根目录开始为文件命名，因此 `luft/` 中的工作区会报告 `luft/crates/core/src/lib.rs`:

```python
coverage(paths = ["crates/**", "!crates/*/tests/fixtures/**"])
```

### 报告完整运行 {#report-a-full-run}

运行每个测试并报告其覆盖率：

```sh
struo test --all --coverage-report
```

Struo 在独立进程中运行已测量目标的每个测试，使用目标的原生收集器收集覆盖率，并将每个目标的一次运行及其覆盖率和每个测试执行的代码发布到 Tuist。使用 `--all` 时，它会标记该提交的覆盖率已完成，就像 `tuist coverage complete` 对其他构建系统所做的那样，因此该提交会出现在 **代码覆盖率** 页面。测试的输出和退出代码不会改变；报告问题只会打印警告，绝不会导致运行失败。

在默认分支的每次提交上运行它。这些完整运行也是<.localized_link href="/guides/features/selective-testing/struo">基于覆盖率的测试选择</.localized_link>所对比的基线。

## 支持的目标 {#supported-targets}

`coverage_per_test` 适用于 Go、pytest、RSpec、Minitest、Jest、Vitest、Rust libtest、JVM 和 Android 主机测试、ExUnit、CTest、Zig、Bazel、ShellSpec 以及 Apple 主机测试包。每种类型在 [Struo 文档](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) 中列出了其收集器和前提条件。例如，Rust 测试需要工具链的 `llvm-tools` 组件，在 Linux 上还需要 `strace`.

## 工作原理 {#how-it-works}

### Tuist 存储的内容 {#what-tuist-stores}

- **目标。** 每个 Struo 测试目标在仪表板上都是一个独立的目标，拥有自己的覆盖率。其运行的 scheme 是一个带版本的 scope（`struo.coverage.v2.<digest>`），用于标识目标的收集器和配置，因此运行结果只会与以相同方式测量的运行结果进行比较。
- **代码行。** 每个文件的可执行代码行及其运行次数，以及所测量提交时该文件的 Git blob。
- **函数。** 对于基于 LLVM 的收集器（Rust），记录每个文件的函数及其首行、调用次数和覆盖行数。名称会被还原（demangled），泛型函数无论实例化了多少种类型都只计算一次，如同 `tuist cargo test` 中的行为。没有任何测试调用过的函数仍会显示，覆盖率为 0%。
- **按测试的证据。** 每个测试执行了哪些文件，<.localized_link href="/guides/features/selective-testing/struo">测试选择</.localized_link>据此进行决策。对于 Rust，这包括其运行的测试文件（`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`）。它们作为测试代码存储，不包含代码行，且不计入覆盖率数据，与 `tuist cargo test` 的行为一致。

大型报告会存储到对象存储中：超过服务器内联阈值的覆盖率或证据会被压缩上传到 Tuist 签名的 URL，运行结果中会引用该上传而不是直接携带数据。

### Git 历史记录 {#git-history}

每次上报运行都会上传 Tuist 历史窗口内的提交、当前检出分支的 HEAD 以及提交涉及的文件。文件会以 Tuist 已知提交的 Git 原始 diff 形式上传，若是首次提交则上传整棵树，因此每个提交仅占用几千字节。这能将提交映射到对应分支，并让 Tuist 比较提交以进行选择性测试。

### 何时不上报覆盖率 {#when-coverage-isnt-reported}

Struo 仅上报在干净提交上测量了整个 target 的运行所产生的覆盖率：

- **测试失败。** 包含失败项的运行不会发布覆盖率。
- **未提交的更改。** 如果检出包含对已跟踪文件的未提交更改，则测量的是非该提交的代码，因此不会上报任何内容。
- **部分运行。** 缩小至部分测试的运行不会报告其对应目标的任何信息。
- **选择性运行。** `--coverage-selection` 运行会上报其测试和决策，但不上报覆盖率：Tuist 会将跳过的测试的覆盖率从基线向前继承。

被忽略的测试，或启动了 Struo 无法跟踪的进程的测试，其本身没有覆盖率。其所属目标的其余部分仍会被报告，但该测试运行的代码行不计入已覆盖范围，且<.localized_link href="/guides/features/selective-testing/struo">选择性测试</.localized_link>始终会运行它。Struo 会打印适用此情况的测试数量。对于无法测量任何测试的目标，不会报告任何内容。

## 查询覆盖率 {#querying}

仪表板的 **代码覆盖率** 页面会显示每个提交的覆盖率数值、对应的 target 和文件，以及每个文件包含的函数。智能体还可以通过 <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 服务器</.localized_link> 获取相同的数据。.
