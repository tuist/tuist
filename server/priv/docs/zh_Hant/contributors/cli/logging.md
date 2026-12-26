---
{
  "title": "日誌",
  "titleTemplate": ":title · CLI · 貢獻者 · Tuist",
  "description": "Tuist CLI 的日誌運作方式與貢獻者指南。"
}
---
# 日誌 {#logging}

CLI 採用 [swift-log](https://github.com/apple/swift-log) 日誌介面。該套件抽象化了日誌的實作細節，使 CLI 能夠獨立於日誌後端。日誌記錄器透過 task locals 進行依賴注入，並可透過以下方式在任何地方存取：

```bash
Logger.current
```

> [!NOTE]
> Task locals 在使用 `Dispatch` 或 detached tasks 時不會傳遞值，因此若使用這些任務，必須取得該值並傳遞給非同步作業。


## 記錄內容 {#what-to-log}

日誌並非 CLI 的使用者介面，而是用來診斷問題的工具。
因此，提供的資訊越多越好。
在開發新功能時，請設身處地為遇到非預期行為的開發者著想，思考哪些資訊會對他們有所幫助。
請確保使用正確的 [日誌層級](https://www.swift.org/documentation/server/guides/libraries/log-levels.html)，否則開發者將無法過濾掉雜訊。
