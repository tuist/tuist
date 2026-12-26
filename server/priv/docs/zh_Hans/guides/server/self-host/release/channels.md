---
{
  "title": "发布渠道",
  "titleTemplate": ":title | 自托管 | Server | 指南 | Tuist",
  "description": "Tuist 如何通过 canary、release candidate 和 stable 渠道发布 server 和 Kura Docker 镜像，以及如何将部署固定到可靠的版本线。"
}
---

# 发布渠道 {#release-channels}

Tuist server 和 Kura 缓存服务器通过三个具有不同稳定性保证的 GHCR 镜像渠道发布。推荐的安装方式是 **stable** ，每周更新一次：它不会在每次功能合并到 `main` 时都推进，因此升级不再意味着吸收一批不相关的更改。早期采用者仍可以在 **canary**, 和 **release candidate** 渠道让你在版本线变为稳定版之前进行充分测试。

server 和 Kura 遵循相同的每周发布节奏，并且与 <.localized_link href="/cli/release/channels">Tuist CLI 的发布计划</.localized_link> 保持同步.

## 当前发布版本 {#live-release-status}

每个组件的当前发布版本如下所示。请查看<.localized_link href="/guides/server/self-host/release/calendar">发布日历</.localized_link>，了解即将到来的发布窗口和最近的发布版本，包括补丁和向后移植。

<.release_status status={@release_status} components="server,kura" calendar_path="/guides/server/self-host/release/calendar" locale={@locale} />

## 各渠道 {#the-channels}

| 渠道 | 版本格式 | 发布节奏 | 是否更新 `:latest`? |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N`（例如 `1.351.0-canary.5`) | 每次提交到 `main` | 否，需显式选择 |
| Release candidate | `X.Y.0-rc.N`（例如 `1.351.0-rc.1`) | 每周一从 `main` 切出，测试 ~1 周 | 否，需显式选择 |
| Stable | `X.Y.Z`（例如 `1.350.2`, `1.351.0`) | 测试无误后每周一晋升 | **是** |

Canary 和 release candidate 构建版本作为 GitHub 预发布版本发布。任何在解析 `:latest` 时排除预发布版本的工具都会跳过它们，因此你只有在显式请求时才会使用这些版本。

### Canary {#canary}

每次提交到 `main` 都会发布一个 canary 镜像。Canary 始终代表 **下一个未发布的次要版本**: ，一旦切出发布版本线，`main` 就会推进到下一个次要版本（例如，从 `1.350.0-canary.42` 推进到 `1.351.0-canary.1`）。Canary 是用于镜像生产环境的预发布环境的合适渠道，能让你尽早获得回归信号，或者在修复进入稳定版之前验证你报告的修复是否按预期运行。

```
ghcr.io/tuist/tuist:1.351.0-canary.5
ghcr.io/tuist/kura:0.55.0-canary.5
```

### Release candidate {#release-candidate}

当次要版本准备好发布时，其版本线会被冻结在受保护的 `releases/server-<major>.<minor>.x`（或 `releases/kura-<major>.<minor>.x`）分支上，并发布为 `X.Y.0-rc.1`。该版本线冻结了所有新功能；只有关键修复和回归问题会被挑选合并，每个被接受的修复都会迭代候选发布版本（`-rc.2`, `-rc.3` 等）。测试期顺利结束后，该版本线将在下周一晋升为稳定版。

```
ghcr.io/tuist/tuist:1.351.0-rc.1
ghcr.io/tuist/kura:0.55.0-rc.1
```

### Stable {#stable}

Stable 是推荐的渠道，也是所有文档指向的渠道。只有在候选发布版本经过充分测试且无误后，才会发布稳定次要版本（`X.Y.0`），并且它不会 **不会** 不会在新功能合并到 `main` 时推进。补丁版本（`X.Y.1`, `X.Y.2` 等）在稳定版本线上仅包含向后移植的修复，绝不包含新功能。`:latest` 仅在稳定版发布时更新。

```
ghcr.io/tuist/tuist:1.351.0
ghcr.io/tuist/kura:0.55.0
ghcr.io/tuist/tuist:latest
ghcr.io/tuist/kura:latest
```

## 周一发布列车 {#the-monday-train}

每周一 UTC 06:00，三个组件的发布列车同步启动：

1. **UTC 06:00** - 发布任务开始运行。每个任务都会将最新的尚未稳定的发布候选版本线提升为稳定版（通常是上周一切出的版本线），如果没有候选版本线则不执行任何操作。
2. **每次提升完成后** - 发布候选任务会从 `main` 切出下一个版本线，因此刚切出的版本线绝不会在同一次运行中被提升。

提升失败会暂缓切出：系统只会选择最新稳定版之上最高的发布候选版本线，因此在失败后继续切出新版本线会导致未发布的版本线被搁置。下一个周一会自动重试被暂缓的版本线。

## 锁定发布频道 {#pinning-a-channel}

在部署清单、Helm values 或 Docker Compose 文件中固定所需的特定标签。例如，使用 Helm chart：

```yaml
server:
  image:
    repository: ghcr.io/tuist/tuist
    tag: "1.350.2"          # Pinned to a stable patch
    # tag: "1.351.0-rc.1"   # Or opt into a release candidate to soak it
    # tag: "1.351.0-canary.5" # Or opt into a specific canary build

kuraRuntime:
  image:
    repository: ghcr.io/tuist/kura
    tag: "0.54.0"           # Same three channels apply to Kura
```

`ghcr.io/tuist/tuist` 和 `ghcr.io/tuist/kura` 上的 `:latest` 标签会跟踪最新的稳定版，仅在周一发布时更新。固定 `:latest` 可让你保持每周的稳定更新节奏而无需手动更新标签；固定特定版本则可让你完全控制升级时机。

## 推荐策略 {#recommended-strategy}

这些频道的存在是为了让你能够将“获取最新修复”与“获取最新功能”解耦。一种安全且省力的默认策略是：

1. **将生产环境锁定在稳定的小版本线**, 例如 `ghcr.io/tuist/tuist:1.351`。该版本线仅接收向后移植的修复，绝不包含新功能，因此日常升级风险极低。当你准备好采用下一个小版本时，再更新锁定版本。
2. **在 canary 或特定的发布候选标签上运行预发环境。** 预发环境可以拦截原本会影响用户的回归问题，且预发环境跟踪的内容越接近 `main`，你就能越早发现这些问题。在当前发布候选版本线上运行预发环境是一个很好的折中方案：它可以充分验证下周一即将成为稳定版的精确代码。
3. **关注 [Server 更新日志](/changelog) 了解实际发布的内容。** 每次稳定版发布都会在此公布，并附带合并的 pull request 列表。

如果你更希望新功能在稳定后自动发布到生产环境，请将生产环境保持在 `:latest`。请注意，该标签会在每周一早晨更新，因此请相应地安排你的部署窗口。

## 向后移植 {#backports}

任何时刻都有两个稳定的 server（和 Kura）版本线处于积极维护状态：当前版本线通过向后移植 pull request 接收回归和安全修复，而前一个版本线仅接收关键和安全修复。更早的版本线不会进行向后移植；请升级到受维护的版本线以获取修复。当新版本线被提升为稳定版时，原来的当前版本线变为“前一个”版本线，而原来的“前一个”版本线则停止接收向后移植。

向后移植会根据需要以 `X.Y.(Z+1)` 补丁版本的形式切出。它们永远不会更新 `:latest`.
