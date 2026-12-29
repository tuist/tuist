---
{
  "title": "发布",
  "titleTemplate": ":title | 贡献者 | Tuist",
  "description": "了解 Tuist 持续发布流程的工作原理"
}
---
# 发布

当更改合并到主分支时，Tuist 会自动发布新版本。CLI、服务器和 Kura 缓存服务器均通过发布渠道（金丝雀、候选发布、稳定版）进行发布，以确保推荐的安装方式保持稳定且更新节奏平缓；发布候选版本并将其提升为稳定版是每周有计划的步骤。应用持续发布（iOS 应用仅持续部署到 TestFlight，详见 [此处](#app-store-release)).

## 概述

我们发布以下主要组件：
- **Tuist CLI** - 命令行工具，通过金丝雀、候选发布和稳定版渠道发布 [渠道](#release-channels)
- **Tuist Server** - 后端服务，采用与 CLI 相同的渠道模式发布
- **Kura** - 缓存服务器，采用与 CLI 相同的渠道模式发布
- **Tuist App** - macOS 和 iOS 应用，持续发布（iOS 应用仅持续部署到 TestFlight，详见 [此处](#app-store-release))

每次推送到 `main` 都会为 CLI、服务器和 Kura 发布金丝雀预发布版。只有当维护者提升经过充分验证的候选版本时，才会为这些组件中的每一个发布稳定版，并且每周计划会同步触发这三个发布流程（详见 [发布渠道](#release-channels)）。应用每次推送到 `main`.

## 工作原理

### 1. 提交规范

我们使用 [约定式提交](https://www.conventionalcommits.org/) 来规范提交信息。这使得我们的工具能够理解更改的性质，确定版本升级，并生成相应的更新日志。

格式： `type(scope): description`

#### 提交类型及其影响

| 类型 | 描述 | 版本影响 | 示例 |
|------|-------------|----------------|---------|
| `feat` | 新功能或能力 | 次版本升级 (x.Y.z) | `feat(cli): add support for Swift 6` |
| `fix` | 错误修复 | 补丁版本升级 (x.y.Z) | `fix(app): resolve crash when opening projects` |
| `docs` | 文档更改 | 不发布 | `docs: update installation guide` |
| `style` | 代码风格更改 | 不发布 | `style: format code with swiftformat` |
| `refactor` | 代码重构 | 不发布 | `refactor(server): simplify auth logic` |
| `perf` | 性能改进 | 补丁版本升级 | `perf(cli): optimize dependency resolution` |
| `test` | 测试新增/更改 | 不发布 | `test: add unit tests for cache` |
| `chore` | 维护任务 | 不发布 | `chore: update dependencies` |
| `ci` | CI/CD 更改 | 不发布 | `ci: add workflow for releases` |

对于 CLI，这些版本升级决定了金丝雀版本和更新日志分组。稳定的 CLI 版本是手动切出的次版本系列（`X.Y.0`），而稳定的补丁版本（`X.Y.Z`）仅来自反向移植，因此 `feat` 或 `fix` 通过以下渠道流程触达 CLI 用户，而不是作为即时稳定版本发布。

#### 破坏性更改

破坏性变更会触发主版本升级（X.0.0），并应在提交正文中注明：

```
feat(cli): change default cache location

BREAKING CHANGE: The cache is now stored in ~/.tuist/cache instead of .tuist-cache.
Users will need to clear their old cache directory.
```

### 2. 变更检测

每个组件使用 [git cliff](https://git-cliff.org/) 来：
- 分析自上次发布以来的提交
- 按范围过滤提交（cli、app、server）
- 确定是否有可发布的变更
- 自动生成更新日志

### 3. 发布流水线

当检测到可发布的变更时：

1. **版本计算**: 流水线确定下一个版本号
2. **更新日志生成**: git cliff 根据提交信息生成更新日志
3. **构建过程**: 组件进行构建和测试
4. **产物生成**: 生成特定于发布的产物，如 CLI 捆绑包、校验和以及 `tuist.spec.json` 从以下来源生成的 CLI 规范 `tuist --experimental-dump-help`
5. **创建发布**: 创建包含构建产物的 GitHub 发布
6. **分发**: 将更新推送至包管理器（如 CLI 的 Homebrew）

对于 app，这会在每次合并时生成一个稳定版本。对于 CLI、server 和 Kura，同一个自动化流水线会生成一个 **Canary** 仅限预发布版本；发布候选版和稳定版在每周的发布列车上切出（参见 [发布渠道](#release-channels)).

### 4. 作用域过滤

每个组件仅在发生相关更改时发布：

- **CLI**: 包含 `(cli)` 作用域或无作用域
- **App**: 包含 `(app)` 作用域
- **Server**: 包含 `(server)` 作用域

## 发布渠道

CLI、Server 和 Kura 不会在每次推送到 `main`时提升为稳定版。每个组件通过三个渠道发布，以确保推荐安装的版本稳定且更新缓慢，同时早期采用者可以继续使用每次提交构建的版本。面向用户的文档位于 <.localized_link href="/cli/release/channels">CLI 发布渠道</.localized_link> 和 <.localized_link href="/guides/server/self-host/release/channels">Server 发布渠道</.localized_link>；本节是维护者操作手册。

每个组件使用相同的三个渠道：

| 渠道 | 版本 | 切出方式 |
|---------|---------|--------|
| Canary | `X.Y.0-canary.N` | 自动，在每次涉及组件的推送到 `main` (`<component>-release.yml`时；对于 Kura，由 `server-production-deployment.yml` 当 `kura/` 更改时调用） |
| 发布候选版 | `X.Y.0-rc.N` | 每周一，或手动在 `releases/<component>-<major>.<minor>.x` 分支上（`<component>-rc.yml`) |
| 稳定版 | `X.Y.Z` | 每周一，或手动通过提升经过充分验证的 RC（`<component>-promote.yml`）；补丁通过 `<component>-backport.yml` |

Canary 和 RC 构建作为 GitHub 预发布版本发布（永远不会标记为 "Latest"，永远不会移动 `:latest` GHCR 上的标签，CLI 也永远不会推送到 Homebrew），因此包管理器和镜像解析器只有在明确选择加入时才会获取它们。Canary 始终针对下一个未发布的小版本：一旦切出 RC 分支， `main`的 Canary 将推进到下一个小版本。

托管 Tuist 不会等待稳定版列车：服务器按提交部署，托管的 Canary 和生产环境运行最新的 Kura Canary。部署级联在部署该 Canary 本身之前会先发布它，因此 `kura-release.yml` 没有自己的触发器。仅对 Kura 发布工具的更改（`mise/tasks/kura/**`，以及  `kura-*.yml` 工作流）不会发布 canary 版本。

你无需手动挑选版本号。每个通道的下一个版本均由现有的 git 标签通过  `mise/tasks/<component>/release/channel-version.sh` 派生，下方的工作流会调用它。

发布分支按组件进行命名空间隔离（`releases/server-X.Y.x`, `releases/kura-X.Y.x`, `releases/X.Y.x` 用于 CLI），因此这三个组件的发布线永远不会在同一个次版本号上冲突。

### 每周计划

每周一 UTC 时间 06:00，三个组件的 promote 任务会同步运行： **CLI Promote to Stable**, **Server Promote to Stable**, 和 **Kura Promote to Stable**. 每个任务都会推进最新的尚未稳定的 RC 发布线，通常是上周一创建的发布线。如果不存在这样的发布线，该任务将不发布任何内容。

当 promote 任务完成时，无论结果如何，其对应的  **Release Candidate** 工作流（`cli-rc.yml`, `server-rc.yml`, `kura-rc.yml`）会通过  `workflow_run`  触发，并从  `main`.

如果任一计划任务失败或被取消，系统会向 Slack 发送消息。当发布分支在其最新的 RC 之后还有新提交时，推进任务就会失败。要发布该发布线，请在其上切出一个新的 RC 并手动推进。否则，下一个周一将推进更新的发布线。

### 切出发布候选版本

若要在每周计划之外切出新的发布线（请将下方替换为组件的工作流名称）：

1. 运行 **&lt;组件&gt; Release Candidate** 工作流（例如 `server-rc.yml`），并将  `branch`  输入留空。
2. 它会发布  `X.Y.0-rc.1` ，成功后会创建受保护的  `releases/<component>-X.Y.x`  分支，指向构建的提交。

若要将关键修复或回归问题引入处于浸泡观察期的发布线，请通过 PR 将其 cherry-pick 到发布分支（与 backport 流程相同；CI 不会自动 cherry-pick），然后迭代 RC：

1. 从  `releases/<component>-X.Y.x` 切出分支，cherry-pick 修复，向发布分支发起 PR，解决其中的冲突并合并。
2. 运行 **Release Candidate**  工作流，并将  `branch=releases/<component>-X.Y.x`。它会发布  `X.Y.0-rc.(N+1)` ，从分支 HEAD 构建。

处于浸泡观察期的发布线已冻结功能：只有关键修复和回归问题才会合入其中。

### 发布稳定版

若要在每周计划之外将某个版本线发布为稳定版，需在其 RC 版本经过充分验证且无问题后：

1. 运行 **&lt;组件&gt; 发布为稳定版** 工作流（例如 `server-promote.yml`），并将 `branch=releases/<component>-X.Y.x`.
2. 它会发布带有 semver 标签的镜像，并 `make_latest=true`，移动 GHCR `:latest` 标签和 GitHub 的“Latest”指针。此外，CLI 还会更新 Homebrew formula。

除非分支 HEAD 正好是最新 RC 指向的提交，否则发布流程将拒绝运行。因此，如果在最后一次 RC 之后有任何修复合并到了该版本线，你必须创建一个新的 RC 并让其经过充分验证，然后才能作为稳定版发布。

### 将修复回移至稳定版本线

一旦版本线稳定，请使用仅限 CLI 的 **回溯发布** 工作流（`cli-backport.yml`：将修复 cherry-pick 到 `releases/X.Y.x` 通过 PR，然后使用该分支运行工作流以创建 `X.Y.(Z+1)`。回溯发布永远不会移动“Latest”指针或 Homebrew formula。同时维护两个版本线：当前版本线接受回归和安全修复，上一版本线仅接受关键和安全修复。其他错误修复不会回溯，而是随下一个次要版本发布。

对于 server 和 Kura，请使用 **Server 回溯发布** (`server-backport.yml`）或 **Kura 回溯发布** (`kura-backport.yml`）。发布流程仅发布 RC 的 `X.Y.0` ；它无法修补已稳定的版本线。

1. 从所选 `X.Y` 版本线的最新已发布稳定组件标签开始，并在其现有的 `releases/server-X.Y.x` 或 `releases/kura-X.Y.x` 分支中开启一个精准的修复 PR。较新的次要或主要版本发布不会阻止对受维护版本线进行修补。请保持不相关的 main 分支更改不被引入。
2. 审查并合并源 PR。获取远程发布分支并验证其 **最终合并的顶端**, 包括组件支持的平台以及 TLS 正负对照。预合并头通过并不意味着其他压缩或合并提交就合格。
3. 在获得单独的发布批准后，调度匹配的回溯发布工作流 **从 main**, 设置 `source_sha` 设置为该确切的已验证合并顶端，并将 `base_tag` 设置为当前稳定标签，例如 `server@X.Y.Z` 或 `kura@X.Y.Z`。工作流会推导 `X.Y.(Z+1)`；操作人员无需选择次要版本升级或推广 canary 内容。

规划阶段会刷新确切的远程分支和基础标签，要求所选源等于分支顶端，拒绝未更改的源或组件外部的更改、其信任策略输入和验证，并固定已解析的基础提交。源自 main 的控制会在版本化镜像和 GitHub 发布之前立即重复这些检查。如果源分支、稳定基础或可用版本发生更改，请停止并重新验证，而不是替换为新源。

回溯移植使用现有的多平台发布器，不会移动 GitHub 的“Latest”指针或 GHCR `:latest`。发布与托管部署相互独立：这些工作流不会升级托管服务器或 Kura 集群，不会绕过金丝雀验收，也不会验证已安装的运行时。构建辅助脚本和 Dockerfile 仍来自选定的稳定源。控制机制是发布门禁，而非免密构建作业；构建可在最终门禁前上传未打标签的镜像摘要。镜像发布与 GitHub 发布并非原子操作：若在镜像标签发布后后续门禁失败，请检查部分发布内容并保留其原始源码与产物。切勿替换现有发布或在其标签下使用不同的字节内容。

## 编写优秀的提交信息

由于提交信息直接影响发布说明，因此编写清晰、描述性强的信息非常重要：

### 建议做法：
- 使用现在时：使用“add feature”而非“added feature”
- 简洁且具有描述性
- 当更改针对特定组件时，包含作用域
- 在适用时引用 issue： `fix(cli): resolve build cache issue (#1234)`

### 避免做法：
- 使用“fix bug”或“update code”等模糊的信息
- 在一次提交中混合多个不相关的更改
- 忘记包含破坏性更改信息

### 破坏性更改

对于破坏性更改，请包含 `BREAKING CHANGE:` 在提交正文中：

```
feat(cli): change cache directory structure

BREAKING CHANGE: Cache files are now stored in a new directory structure.
Users need to clear their cache after updating.
```

## 发布工作流

CLI、服务端和 Kura 各自拥有一组通道工作流，遵循相同的结构：

- `<component>-release.yml` - 在每次涉及组件的推送时发布金丝雀版本至 `main` （Kura 使用可重用工作流，当 `server-production-deployment.yml` 发生 `kura/` 更改时调用）
- `<component>-rc.yml` - 每周一发布候选版本（通过 `workflow_run` 提升后），或手动创建或迭代一个
- `<component>-promote.yml` - 每周一 06:00 UTC 将待处理的候选版本提升为稳定版，或手动提升已充分验证的候选版本
- `<component>-build-publish.yml` - 上述三者调用的共享构建和发布流水线

CLI、服务端和 Kura 还具有 `<component>-backport.yml` 用于在稳定分支上发布补丁。组件的所有工作流通过一个 `<component>-publish` 并发组进行序列化，因此版本解析和打标签永远不会竞争。Kura 是例外：其金丝雀版本使用 `kura-canary-publish` ，而其候选版本、提升和回溯移植使用 `kura-stable-publish`，因此长时间的稳定版构建不会阻塞部署级联。标签命名空间是不相交的，因此这两个组不会发生冲突。

Helm chart 和基础架构镜像（CAPI operator、runners controller、xcresult processor image、linux runner image 等）仍然通过 `.github/workflows/server-production-deployment.yml`。它在推送到 `main` 时运行，并为托管部署级联执行金丝雀 → 验收测试 → 生产环境，同时在这些基础架构组件更改时发布它们。app、cache、Gradle 插件、skills、Noora 以及独立的基础架构控制器各自拥有专用的 `*-release.yml` 工作流。它们都共享变更检测： `mise/tasks/release/components.json` 声明每个组件的标签前缀和包含路径，git cliff 将匹配的提交转化为发布说明。

CLI 构建（`cli-build-publish.yml`）还会生成并发布 `tuist.spec.json`  产物（生成自 `tuist --experimental-dump-help`），以便下游工具可以使用命令接口。

## 监控发布

你可以通过以下方式监控发布：
- [GitHub Releases 页面](https://github.com/tuist/tuist/releases)
- GitHub Actions 选项卡中的工作流运行
- 每个组件目录中的更新日志文件

## 优势

这种持续发布方式具有以下优势：

- **快速交付**: 合并后变更立即交付给用户
- **减少瓶颈**: 无需等待手动发布
- **沟通清晰**: 根据提交信息自动生成更新日志
- **流程一致**: 所有组件采用相同的发布流程
- **质量保证**: 仅发布经过测试的变更

## 问题排查

如果发布失败：

1. 检查失败工作流的 GitHub Actions 日志
2. 确保你的提交信息遵循约定式格式
3. 验证所有测试是否通过
4. 检查组件是否构建成功

对于需要立即发布的紧急修复：
1. 确保你的提交具有明确的范围
2. 合并后，监控发布工作流
3. 对于服务端或 App，修复会在下次推送时发布；如有需要，可触发手动发布
4. 对于 CLI，修复会自动进入 canary 版本。若要将其提供给稳定版用户，请将其回移至维护中的稳定版本线（请参阅 [将修复回移至稳定版本线](#backporting-fixes-to-a-stable-line))

## App Store 发布

虽然 CLI 和 Server 遵循上述持续发布流程，但 **iOS App** 但由于 Apple App Store 的审核流程，它属于例外情况：

- **手动发布**: iOS 应用发布需要手动提交至 App Store
- **审核延迟**: 每次发布都必须经过 Apple 的审核流程，这可能需要 1 到 7 天
- **批量变更**: 每次 iOS 发布通常会将多个变更打包在一起
- **TestFlight**: 测试版可在 App Store 发布前通过 TestFlight 分发
- **发布说明**: 必须专门针对 App Store 指南编写

iOS 应用仍遵循相同的提交规范，并使用 git cliff 生成更新日志，但实际向用户发布的频率较低，且采用手动排期。
