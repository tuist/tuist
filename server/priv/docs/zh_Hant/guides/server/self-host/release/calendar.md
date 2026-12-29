---
{
  "title": "發布日曆",
  "titleTemplate": ":title | 自行託管 | 伺服器 | 指南 | Tuist",
  "description": "即時的 Tuist 伺服器與 Kura 版本、近期發布歷史，以及即將到來的穩定版發布時間窗。"
}
---

# 發布日曆 {#release-calendar}

追蹤目前的伺服器與 Kura 版本、近期發布項目，以及即將到來的發布時間窗。如需頻道保證、映像檔鎖定及回溯移植政策，請參閱<.localized_link href="/guides/server/self-host/release/channels">發布頻道</.localized_link>。.

穩定版發布排定於每週一 UTC 06:00 進行，並與 <.localized_link href="/cli/release/calendar">CLI 發布列車</.localized_link> 同步。下一個發布候選版僅在排定的發布成功後才會建立。若發生失敗，可能會個別延遲任一元件，且維護者也可在排程外進行發布。未來的時間窗僅為計畫，並非承諾的發布時間。

修補版發布與回溯移植會依需求發布，而非按每週排程進行。下方的歷史紀錄會將已發布的版本連結至其發布說明與實際發布日期。

<.release_status status={@release_status} components="server,kura" />
