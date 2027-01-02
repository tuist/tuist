---
{
  "title": "代码覆盖率",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "跟踪每次测试运行中每个文件和提交的行覆盖率。"
}
---
# 代码覆盖率 {#code-coverage}

代码覆盖率能告诉你测试执行了代码中的哪些行。Tuist 会上传每次测试运行的覆盖率，并将同一提交的所有运行结果按文件和整个项目汇总为一个数值，方便你在仪表板上逐次提交进行跟踪。

<.home_cards>
  <.home_card
    title="Xcode"
    details="Upload the code coverage of Xcode projects tested with tuist xcodebuild test."
    link="/guides/features/test-code-coverage/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Measure code coverage in Tuist generated projects with tuist test, the binary cache, and selective testing."
    link="/guides/features/test-code-coverage/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Upload the line coverage of Elixir projects tested with mix test --cover."
    link="/guides/features/test-code-coverage/elixir"
/>
  <.home_card
    title="Rust"
    details="Upload the line coverage of Rust projects tested with cargo test."
    link="/guides/features/test-code-coverage/rust"
/>
  <.home_card
    title="Gradle"
    details="Upload the code coverage of Gradle projects, with which files each test executed."
    link="/guides/features/test-code-coverage/gradle"
/>
  <.home_card
    title="Struo"
    details="Upload the per-test line coverage of Struo test targets with struo test --coverage-report."
    link="/guides/features/test-code-coverage/struo"
/>
</.home_cards>

## 分支 {#branches}

该 **代码覆盖率** 页面默认打开你的默认分支。其分支下拉菜单还会列出有覆盖率数据但从未提交过拉取请求的分支，以及项目中的长期分支，无论它们是否关联了拉取请求。

若要将分支保留在列表中，例如用于发起拉取请求的发布分支，请在以下位置添加： **项目设置 → 测试选择 → 长期分支**, 通过名称（`develop`）或模式（`release/**`）。模式匹配分支的方式与<.localized_link href="/guides/features/selective-testing#branch-rules">分支规则</.localized_link>相同：`*` 和 `?` 不跨越斜杠，而 `**` 可以跨越斜杠。

下拉菜单最多列出 100 个分支：首先是默认分支，然后是长期分支，最后是其他分支，每组按最近测量的时间倒序排列。其他所有分支的覆盖率数据仍会被收集，并显示在其提交和拉取请求中。

## 拉取请求评论 {#pull-request-comments}

当项目连接到 <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> 时，Tuist 在拉取请求上的运行报告评论会包含一个“覆盖率”部分。当拉取请求最新提交的每次测试运行都已完成报告，并且流水线发出完成信号（例如通过 `tuist coverage complete` 或 `mix tuist.coverage.complete`，具体如各构建系统指南所述）后，该部分才会显示。在此之前，该部分会提示覆盖率仍在收集中。

![拉取请求评论中的“覆盖率”部分，显示总覆盖率、补丁覆盖率以及无测试覆盖的变更行](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

该部分显示：

- **总计**: 该提交处项目的覆盖率及其相对于拉取请求基础提交的变化。如果基础提交没有完整的覆盖率数据，Tuist 会与基础分支上之前最近的具有完整覆盖率的提交进行比较，并指明具体是哪一个。
- **补丁**: 拉取请求新增或修改的代码行的覆盖率。仅计算可执行代码：注释、空行和删除的行会被排除。如果没有变更行是可执行的，该行会相应提示。
- **模块**: 对于包含多个模块的项目，显示每个模块的覆盖率、其变化量以及其在变更行中所占的比例。编译到多个模块中的文件会分别计入每个模块。
- **无测试覆盖的变更行**: 包含未覆盖变更行的每个已更改文件，以及需要关注的行号。
- **覆盖率变化最大的文件**: 覆盖率发生变化的文件，包括拉取请求未直接修改的文件。

增量覆盖率无需额外配置：Tuist 会根据已知的提交记录以及 GitHub 对两个提交的对比结果，自动计算出变更的代码行。覆盖率以拉取请求分叉时的提交为基准进行计算，因此后续合并到基础分支的提交不计入变更。当选择性测试跳过了拉取请求早期推送所执行的测试时，这些测试所覆盖的变更代码行仍计为已覆盖。

## 覆盖率门禁规则 {#coverage-gate-rules}

覆盖率门禁规则将这些数据转化为每个拉取请求上的 `tuist/coverage` 检查，你可以将其设为 [必需的状态检查](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging) 在 GitHub 中。开启 **代码覆盖率门禁** 于 **项目设置 → 代码覆盖率**, 然后设置规则。关闭该功能或未设置规则的项目不会进行检查。该检查仅适用于 GitHub 上的仓库。

每条规则适用于 **项目** 或 **单个模块**, 的名称，名称以“代码覆盖率”中显示的大小写为准。Xcode 模块的名称带或不带扩展名均可生效，因此针对 `Core` 的规则也会覆盖 `Core.framework`。项目和每个模块各可设置一条规则。规则可检查以下任意一项：

| 检查项 | 比较内容 |
| --- | --- |
| **最低覆盖率** | 项目或模块的覆盖率 |
| **覆盖率下降** | 项目或模块相较于基准提交下降的百分点 |
| **最低补丁覆盖率** | 拉取请求在此处更改的代码行的覆盖率 |

当拉取请求更改的可执行代码行数少于你设置的最小规模时，将跳过补丁覆盖率检查，因此微小更改中有一行未覆盖也不会导致检查失败。

每项检查都有一个会导致拉取请求失败的值和一个仅发出警告的值，你可以将其中任意一个留空。警告不会阻止合并。例如，如果项目规则的最低覆盖率在低于 75% 时失败、低于 90% 时警告，且下降幅度在超过 0 个百分点时警告，那么它只会阻止那些导致项目覆盖率低于 75% 的拉取请求。

当拉取请求触及某个模块（即更改了该模块的文件）时，该模块的规则才会生效。当拉取请求更改测试时，覆盖率发生变化的模块也会被视为已触及，因此删除测试也会被检查。没有设置规则的模块永远不会被单独检查。如果检查结果显示提交没有某个模块的覆盖率，请对比规则中的名称与“代码覆盖率”中的名称。

关闭 **代码覆盖率门禁** 会保留你的规则以供日后使用。如果该检查在 GitHub 中是必需的，请先移除该要求：永不报告的必需检查会阻止合并。

一旦流水线发出完成信号，检查就会像评论一样进行报告；如果流水线从未发出信号，则在两小时没有新报告后自动报告。当无法判定某条规则时（例如提交的覆盖率不完整，或没有基准提交具有完整的覆盖率），检查会说明情况且不会阻止合并。当流水线发出完成信号但没有测试运行报告覆盖率时，也会发生同样的情况。

若要在规则失败的情况下强制合并，请点击 **接受** 在 GitHub 的检查项上。任何拥有仓库写入权限的人都可以执行此操作，或者你也可以在设置中指定仅限特定的 GitHub 用户。该操作仅对当前提交有效：下一次推送将重新进行检查。

当多个 Tuist 项目连接到同一个仓库时，第一个设置门禁的项目会报告为 `tuist/coverage`，其他项目则报告为 `tuist/coverage (project)`。设置页面会显示需要设为必需的准确名称。

在私有仓库中，检查和补丁覆盖率需要 Tuist GitHub App 拥有对 **仓库内容**. 如果在该权限被请求之前就已安装了该 App，则 GitHub 组织的所有者必须在 App 的安装设置中接受该权限。启用此检查时，如果缺少该权限，设置页面会发出警告。接受权限后，下一次提交就会触发检查。
