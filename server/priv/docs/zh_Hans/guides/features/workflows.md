---
{
  "title": "工作流",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "测试每个拉取请求，部署每次推送。使用 Struo 编写，并在 Tuist 的 Runner 上运行。"
}
---
# 工作流 {#workflows}

工作流会在代码变更时进行测试、构建和部署。你可以使用 [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows) 编写，并在仓库根目录的 `struo.star` 中通过 `trigger` 声明运行内容。当有人推送代码或打开拉取请求时，Tuist 会在各自的 <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link> 上运行匹配触发器名称的 target，并将结果作为 GitHub check 报告。

> [!NOTE]
> 工作流目前处于早期访问阶段。请联系我们为你的账户开启此功能。

## 前提条件 {#requirements}

- 已为你的组织安装 Tuist 的 GitHub App，并有权访问该仓库。
- 配置了 Linux runner profile 的 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>，每次运行都会在此 profile 上规划，如果 target 需要，还需配置 macOS profile。
- 能够接收 `push` 和 `pull_request` 事件并读取仓库内容的 GitHub App。请参阅<.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">工作流的 App 权限</.localized_link>.

## 快速开始 {#quick-start}

在根目录的 `struo.star` 中声明 target 及其触发器:

```python
LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

genrule(
    name = "checks",
    srcs = ["checks.sh"] + glob(["lib/**", "test/**"]),
    outs = ["checks.log"],
    cmd_bash = "bash $(location checks.sh) && touch $@",
)

trigger(
    id = "pull-requests",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "checks", "verb": "build", "configuration": LINUX}],
)
```

将其合并到默认分支。下一个拉取请求将运行 `checks`。无需手动开启：`struo.star` 决定运行内容，没有该文件的提交不会运行任何内容。

工作流属于组织。GitHub App 能访问的每个仓库都可以使用工作流，无论是否包含 Tuist 项目。所有运行记录都在组织的 **工作流** 页面。

## 事件 {#events}

| 事件 | 触发条件 | `refs` 匹配内容 |
| --- | --- | --- |
| `vcs.change_proposed` | 打开、重新打开拉取请求，或拉取请求收到新提交、更改基础分支 | 将要合并到的分支 |
| `vcs.ref_changed` | 推送分支或标签 | 该分支或标签 |
| `manual` | 调用 API 或 MCP 服务器 | 要运行的 ref，除非指定其他分支，否则为默认分支 |
| `schedule` | 同上，使用 `schedule` 事件 | 同上 |

Tuist 目前还没有自己的调度器，因此 `schedule` 触发器需要外部组件在合适的时间调用 API。

## 机器 {#machines}

一个事件启动一次运行。Tuist 会在各自全新的 runner 上运行 `invoke` 的每个条目，因此一次运行可以同时在 Linux 和 macOS 上构建。这些条目同时启动，且无法相互等待。所有条目都通过时，运行才算通过。单个条目最多可运行 60 分钟。

包含 `"affected": True` 和动词 `test` 的条目仅运行受变更影响的测试。当 Tuist 无法确定变更内容时（例如在新分支上），它会运行所有测试。

Runner 为 Linux `x86_64` 或 macOS `aarch64`，由条目的 `configuration` 指定。

## 实时跟踪运行 {#graph}

运行页面会将事件启动的所有内容绘制为一个 target 关系图，并在它们启动、命中缓存、通过或失败时实时更新。触发器请求的 target 从一开始就显示在图中，即使在等待机器时也是如此。先运行的在左侧，请求的 target 在右侧。将鼠标悬停在 target 上可查看其等待的内容以及等待它的内容。

需要相同依赖的条目在图中共享该依赖，并显示构建它的机器。在 Linux 和 macOS 上都构建的 target 会分别绘制一次，系统名称显示在其下方。

实际构建中的大多数 target 都是包管理器引入的依赖。当 target 超过 40 个时，图表会将每个 target 生成的内容（如 Cargo 的所有 crate）绘制为一个组，显示其进度以及其中是否有失败项。如果你自己的 target 仍然太多，它会按文件夹将距离你请求的 target 最远的 target 进行分组。

切换到 **时间线** 查看每个 target 的运行时间、并发运行的任务以及导致运行受阻的原因。

### 日志 {#logs}

在图表、时间线或表格中选择一个 target，即可实时查看其运行时的输出。失败的运行会直接定位到出错的 target。当图表仅将某个 target 作为组的一部分绘制时，其名称下方的路径会显示从你请求的 target 到该 target 的依赖关系。超过 20 行的日志会提供搜索功能，以显示匹配的行。

Tuist 将日志保留 90 天，每个 target 的日志大小上限为 16 MiB。 **完整日志**, 位于 target 名称旁边，包含其机器打印的所有内容，例如 `prepare` 脚本的输出。Struo 会隐去 target 声明的密钥，Tuist 会掩码其自身的 token 以及分配给任务的密钥。target 打印的其他所有内容都会被存储，因此请勿打印凭据。

仅组织成员可以读取日志。如果你的组织是公开的，任何登录 Tuist 的用户都可以查看在每次运行开始时被 GitHub 识别为公开的仓库的运行和 target。更改仓库可见性仅影响未来的运行。没有可见性记录的运行将保持私有。

### 所有 target {#targets}

图表下方的表格列出了每个 target，并显示失败原因和运行顺序。你可以搜索或按状态过滤，并选择一个 target 来打开其日志。大型图表会将某些 target 绘制为一个组：选择其中一个即可仅列出其包含的 target。页面地址会保留你的选择，因此你可以分享该链接。

图表需要仓库 [连接到 Tuist 项目](#cache)，因为 Struo 会在那里报告其进度。如果没有连接，图表仅包含触发器请求的 target，其输出位于完整日志中。

## 准备 runner {#prepare}

Struo 已为你安装。请在仓库的 `tuist.toml` 中指定一个脚本名称，用于安装 target 所需的其他工具。:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare` 是一个可执行脚本，相对于仓库根目录，在 target 之前运行。`profile` 指定 runner 配置文件。如果不指定，Tuist 会按名称选择账户中第一个使用 Tuist 镜像的配置文件。两者均从默认分支读取。

Struo action 的结果会根据其输入进行缓存，而输入不包括 `prepare` 安装的工具。请将固定其版本的文件命名为输入，以便在新版本下重新运行该 action。

runner 启动时为空，Struo 会恢复已缓存 target 的输出而无需重新运行。如果 target 在其他位置（如主目录）安装了工具，该工具将会缺失，导致后续需要该工具的 target 失败。请在 `prepare` 中安装工具，或将该工具作为安装它的 target 的输出：

```python
genrule(
    name = "prettier",
    srcs = ["prettier-version.txt"],
    outs = ["prettier"],
    cmd_bash = "npm install --global --prefix $@ prettier@$$(cat $<)",
)

genrule(
    name = "format",
    srcs = glob(["src/**/*.js"]),
    tools = ["prettier"],
    outs = ["format.log"],
    cmd_bash = "$(location prettier)/bin/prettier --check $(SRCS) > $@",
)
```

Struo action 不会继承 runner 的环境。请使用 `env` 设置 `genrule` 所需的内容，或让其脚本自行查找工具。

## 密钥 {#secrets}

发布包或部署的工作流需要凭据。请将其保存在<.localized_link href="/guides/features/remote-builds#secrets">保管库</.localized_link>中，并在以下位置将保管库连接到仓库的工作流： **设置 > 保管库**, 或使用 CLI：

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

只有 **对默认分支的推送** 启动的机器才会以环境变量的形式接收密钥。Pull request、其他分支、标签以及通过 API 或 MCP 服务器启动的运行永远不会接收，其日志中也会注明。重新运行此类推送也会接收密钥，因为它运行的是同一个 commit。

任何能够推送到默认分支的人都可以更改其工作流的运行内容，从而读取密钥。在连接保管库之前，请保护该分支并要求进行代码审查。

target 无法看到 runner 的环境。请在 target kind 中声明密钥，将其传递给需要它的唯一 action。将其保存为 `release/publish.star`:

```python
npm_token = secret("npm", source = secret_from_env("NPM_TOKEN"))

def _publish_impl(ctx):
    run_action(
        argv = ["bash", ctx["attr"]["script"]],
        inputs = [ctx["attr"]["script"]],
        secrets = {"NPM_TOKEN": npm_token},
        cacheable = False,
    )
    return {"label_id": ctx["label"]["id"]}

publish_script = target_kind(
    docs = "Runs a script that publishes a release.",
    attrs = [attr("script", "string", required = True, docs = "Path of the script from the workspace root.")],
    verbs = [verb("run", ["default"])],
    impl = _publish_impl,
)
```

然后在默认分支更改时运行它：

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

如果没有密钥，action 会直接失败而不会运行，因此请勿从 pull request 的触发器调用此类 target。

声明密钥可防止其意外传递给其他 target。但这并非它们之间的隔离墙：同一个 `invoke` 条目的每个 target 及其 `prepare` 脚本都在同一台机器上以同一用户身份运行。Tuist 和 Struo 会掩码日志中的值，但不会掩码 target 写入的文件中的值。

连接到同一仓库的两个保管库不能包含同名的密钥。每次交付都记录在保管库的<.localized_link href="/guides/features/remote-builds#secrets-access">日志</.localized_link>中，并附带接收它的 runner 任务。当 GitHub 重命名仓库时，连接会跟随仓库，而采用旧名称的另一个仓库不会接收任何内容。

## Pull request 与安全性 {#security}

- pull request 的触发器是从其 base commit 读取的，因此 pull request 无法更改其自己的工作流。对 `struo.star` 触发器的更改在合并后生效。
- 来自 fork 的 pull request 不会启动运行。
- 只有对默认分支的推送才能写入连接到其仓库的项目的缓存。所有其他运行只能读取缓存。
- 只有对默认分支的推送才会接收<.localized_link href="/guides/features/workflows#secrets">密钥</.localized_link>.
- pull request 的新 commit 会取消旧 commit 的运行。

若要在工作流通过之前阻止合并，请在该分支的保护规则中要求 `tuist/workflows/<branch>` 检查，例如 `main` 分支的 `tuist/workflows/main`。每个 base branch 都有自己的检查，因此具有相同 commit 但目标为另一个分支的 pull request 无法通过该检查。推送也有自己的检查，例如 `tuist/workflows (push to main)`。未启动任何触发器的 pull request 会将其报告为已跳过，GitHub 会接受此状态。

## 使用缓存 {#cache}

将仓库连接到 Tuist 项目，然后在 `struo.star` 中指定项目名称，以便机器和运行能够重用彼此的结果：

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

Runner 仅登录与其仓库关联的项目，若无关联仓库，则不登录任何项目。

## API 与 MCP {#api}

该 [API](https://tuist.dev/api/docs) 负责启动、列出、读取、取消和重新运行任务。<.localized_link href="/guides/features/agentic-coding/mcp">MCP 服务器</.localized_link>为每项操作提供了对应的工具。一次运行的 `jobs` 即为其 `invoke` 条目。每个条目都包含一个 `workflow_job_id`，runners API 和 `tuist runner job logs` 通过该 ID 获取其日志。

## 限制 {#limitations}

目前，工作流尚不支持 `invoke` 条目间的依赖、路径过滤、服务容器、上传的产物、合并队列或 `schedule` 计划。
