---
{
  "title": "发布通道",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist 如何通过金丝雀、候选发布和稳定通道交付 CLI，以及如何将团队锁定在值得信赖的版本线上。"
}
---

# 发布通道 {#release-channels}

Tuist CLI 通过三个具有不同稳定性保证的渠道发布。推荐安装的是 **稳定版** ，且更新节奏较慢：不会在每次功能合并时都推进，因此升级不再意味着需要吸收一批不相关的更改。早期采用者仍可以在 **金丝雀**, 以及 **候选发布** 渠道让团队在发布线稳定之前进行充分验证。

## 当前发布 {#live-release-status}

稳定版的发布安排在每周一 06:00 UTC。在计划发布成功后，下一个候选版本将从 `main`切出，随后的金丝雀版本将移至下一个次版本。请参阅 <.localized_link href="/cli/release/calendar">切出，随后的金丝雀版本将推进到下一个次要版本。请参阅</.localized_link> 了解即将开放的发布窗口和最近的发布内容，包括补丁和向后移植。

<.release_status status={@release_status} components="cli" calendar_path="/cli/release/calendar" locale={@locale} />

## 了解即将到来的窗口期和近期发布，包括补丁和向后移植。 {#the-channels}

| 各通道 | 通道 | 版本格式 | 发布节奏 |
| --- | --- | --- | --- |
| ，裸安装或版本线锁定时会排除预发布版本，因此只有通过明确要求才会使用它们。 | `X.Y.0-canary.N` (例如 `4.201.0-canary.42`) | 对 `main` | 1 周 |
| 发布候选版 | `X.Y.0-rc.N` (例如 `4.200.0-rc.1`) | 基于 `main` ，每周一，验证 ~ 切出，验证  | 1 周 |
| 稳定版 | `X.Y.Z` (例如 `4.200.0`, `4.200.1`) | （例如， | **每周一在充分验证后升级** |

金丝雀版和候选版本构建会作为预发布版发布。Mise 和 Homebrew 等工具在解析 `latest`金丝雀和候选发布构建作为预发布版本发布。Mise 和 Homebrew 等工具在解析

### ，裸安装或版本线锁定时会排除预发布版本，因此只有通过明确要求才会使用它们。 {#canary}

对 `main` 的每次提交都会发布一个金丝雀版。金丝雀版始终代表 **下一个未发布的次版本**: 一旦为发布切出一条发布线， `main` 将推进到下一个次版本（例如，从 `4.200.0-canary.42` 到 `4.201.0-canary.1`）。Canary 适合希望尽早获取反馈的早期采用者，或者用于验证你报告或贡献的修复在达到稳定版之前是否按预期运行。

### 发布候选版 {#release-candidate}

当次版本准备发布时，其版本线将被冻结到受保护的 `releases/<major>.<minor>.x` 分支并作为 `X.Y.0-rc.1`。该版本线功能冻结；仅挑选关键修复和回归问题，每个接受的修复都会递增 RC（`-rc.2`, `-rc.3`，…）。观察期顺利结束后，该版本线将提升为稳定版。

### 稳定版 {#stable}

稳定版是推荐的通道，也是所有文档指向的版本。稳定版次版本（`X.Y.0`）仅在候选版本验证通过后才会发布，并且不会 **不会** 在新功能合并到 `main` 时推进。补丁（`X.Y.1`, `X.Y.2`，…）在稳定版本线上仅包含向后移植的修复，绝不包含新功能。

## 选择版本 {#choosing-a-version}

使用 <.localized_link href="/guides/install-tuist">Mise</.localized_link> （推荐）：

```bash
mise use tuist@latest              # Latest stable (recommended)
mise use tuist@4.200               # Pin to a stable line; receives backported fixes only
mise use tuist@4.200.1             # Pin to an exact stable patch
mise use tuist@4.201.0-rc.1        # Opt into a release candidate to soak it
mise use tuist@4.201.0-canary.42   # Opt into a specific canary build
```

使用 Homebrew 时， `brew install --formula tuist` 始终安装最新的稳定版；预发布版不会通过 formula 分发。

## 推荐策略 {#recommended-strategy}

1. **锁定到稳定版本线**, 例如 `tuist@4.200`。该版本线仅接收向后移植的修复，绝不接收新功能，因此日常升级风险极低。
2. **审慎采用新功能。** 当你准备好升级到下一个次版本时，请在候选版本渠道上对其进行验证，然后将版本锁定移至新的稳定版线。
3. **尝试 canary** 在非关键环境中使用，如果你是希望尽早获取最新信号的早期采用者。

## 支持与向后移植 {#support-and-backports}

任何时候都有两个稳定版本线处于活跃维护状态：

| 版本线 | 接收 |
| --- | --- |
| 当前（`X.Y.x`) | 回归和安全修复 |
| 上一（`X.(Y-1).x`) | 仅关键和安全修复 |
| 更早 | 无 - 升级到受维护的版本线 |

修复会首先合入 `main` （金丝雀版）。回归问题和安全修复会被向后移植到当前的稳定版线，而前一个版本线仅接收关键和安全修复。其他错误修复不会被向后移植；它们会随下一个次版本发布。当新版本线晋升为稳定版时，原来的当前版本线变为“前一个”，而原来的“前一个”版本线将停止接收向后移植。

无论使用哪个渠道，Tuist 服务器都保持 <.localized_link href="/cli/compatibility">兼容</.localized_link> 与过去 3 个月内发布的任何 CLI 保持兼容，因此只要在此期间内升级，将版本锁定在稳定版线就不会超出支持窗口。
