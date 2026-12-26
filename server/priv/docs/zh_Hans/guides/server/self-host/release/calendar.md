---
{
  "title": "发布日历",
  "titleTemplate": ":title | 自托管 | 服务端 | 指南 | Tuist",
  "description": "Tuist 服务端和 Kura 的实时版本、近期发布历史以及即将到来的稳定版发布窗口。"
}
---

# 发布日历 {#release-calendar}

关注服务端和 Kura 的当前版本、近期发布以及即将到来的发布窗口。有关渠道保证、镜像锁定和向后移植策略，请参阅<.localized_link href="/guides/server/self-host/release/channels">发布渠道</.localized_link>。.

稳定版升级计划于每周一 06:00 UTC 进行，与<.localized_link href="/cli/release/calendar">CLI 发布列车</.localized_link>同步。只有在计划内的升级成功后，才会切出下一个候选发布版。故障可能会独立延迟任一组件，维护者也可以在计划之外进行发布。未来的时间窗口仅为计划，并非承诺的发布时间。

补丁版本和向后移植按需发布，而非按每周计划进行。下方的历史记录将已发布的版本链接至其发布说明和实际发布日期。

<.release_status status={@release_status} components="server,kura" />
