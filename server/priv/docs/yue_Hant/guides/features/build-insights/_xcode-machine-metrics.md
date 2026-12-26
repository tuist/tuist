## 機器指標 {#machine-metrics}

Build insights 可以包含喺 build 期間收集嘅機器級效能指標（CPU、記憶體、網絡同磁碟使用量）。要啟用呢個功能，請設定一個輕量級背景 daemon，持續採樣系統指標：

```bash
tuist setup insights
```

呢個會運行一個本地 daemon 喺背景採樣指標。數據會由 `tuist inspect build` 自動收集，並隨 build 報告上傳。

磁碟指標包括讀寫活動，以及（使用相容嘅 CLI 同 server 時）macOS 系統 Data volume 嘅總空間同可用空間（`/System/Volumes/Data`）。可用空間唔包括可清除空間。磁碟空間圖表會顯示 build 期間嘅已用空間（總空間減可用空間）同總容量，而唔係僅顯示上傳時嘅數值。佢唔會量度用於 checkout 或 DerivedData 嘅獨立外部 volume。

升級 CLI 後，請用 `tuist teardown insights` ，然後執行 `tuist setup insights`。採樣必須喺 build 期間運行；較舊嘅報告同失敗嘅量度冇磁碟空間數值，亦唔會顯示為零。磁碟空間採樣遵循現有嘅 90 日機器指標保留政策。

> [!TIP]
> **CI**
>
> 運行 `tuist setup insights` 你嘅 CI 機器上於 build 前執行，以便同樣收集嗰度嘅機器指標。

要停止收集機器指標，請運行：

```bash
tuist teardown insights
```

呢個會卸載 daemon 嘅 LaunchAgent、移除佢嘅 plist，並從 `~/.local/state`刪除採樣嘅指標同 daemon 日誌，確保冇任何嘢喺背景繼續運行。
