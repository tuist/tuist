---
{
  "title": "發佈日曆",
  "titleTemplate": ":title | 自行託管 | 伺服器 | 指南 | Tuist",
  "description": "即時 Tuist 伺服器同 Kura 版本、近期發佈歷史，同即將到來嘅穩定版發佈時間。"
}
---

# 發佈日曆 {#release-calendar}

追蹤目前嘅伺服器同 Kura 版本、近期發佈，以及即將到來嘅發佈時間。如需頻道保證、映像檔鎖定同回溯移植政策，請參閱<.localized_link href="/guides/server/self-host/release/channels">發佈頻道</.localized_link>。.

穩定版升級排程喺每週一 UTC 06:00 進行，同<.localized_link href="/cli/release/calendar">CLI 發佈週期</.localized_link>同步。下一個候選版本只喺排程升級成功後先會建立。任何一個組件失敗都可以獨立推遲，而維護者亦可以喺排程之外發佈。未來嘅時間窗口只係計劃，並非承諾嘅發佈時間。

修補版同回溯移植會按需發佈，而唔係按每週排程。以下歷史記錄將已發佈版本連結到佢哋嘅發佈說明同實際發佈日期。

<.release_status status={@release_status} components="server,kura" />
