---
{
  "title": "日誌",
  "titleTemplate": ":title · CLI · 貢獻者 · Tuist",
  "description": "Tuist CLI 中日誌嘅運作方式，以及貢獻者指引。"
}
---
# 日誌 {#logging}

CLI 採用咗 [swift-log](https://github.com/apple/swift-log) 日誌介面。呢個套件將日誌實作細節抽象化，令 CLI 無需依賴特定嘅日誌後端。Logger 透過 task locals 進行依賴注入，並可喺任何地方透過以下方式存取：

```bash
Logger.current
```

> [!NOTE]
> Task locals 喺使用 `Dispatch` 或 detached tasks 時唔會傳遞數值，所以如果你用呢啲方式，就需要攞到個值並傳遞俾非同步操作。


## 要記錄啲咩 {#what-to-log}

日誌唔係 CLI 嘅 UI。佢哋係用嚟喺問題出現時進行診斷嘅工具。
因此，你提供嘅資訊越多越好。
開發新功能時，代入遇到異常行為嘅開發者角度，諗下邊啲資訊對佢哋有幫助。
確保你使用正確嘅 [日誌級別](https://www.swift.org/documentation/server/guides/libraries/log-levels.html)。否則開發者就無法過濾啲雜訊。
