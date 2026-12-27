## 機器指標 {#machine-metrics}

建置洞察可以包含在建置期間擷取的機器層級效能指標 (CPU、記憶體、網路和磁碟使用量)。若要啟用此功能，請設定一個輕量型背景常駐程式，持續取樣系統指標：

```bash
tuist setup insights
```

這會執行一個在本機背景取樣指標的常駐程式。資料會由 `tuist inspect build` 自動擷取，並與建置報告一起上傳。

磁碟指標包含讀寫活動，若使用相容的 CLI 和伺服器，還包含 macOS 系統「資料」磁碟區的總空間與可用空間 (`/System/Volumes/Data`)。可用空間不包含可清除空間。「磁碟空間」圖表會在建置期間顯示已使用空間 (總空間減去可用空間) 與總容量，而不僅是在上傳時。它不會測量用於 checkout 或 DerivedData 的獨立外部磁碟區。

升級 CLI 後，請以 `tuist teardown insights` 接著使用 `tuist setup insights`。取樣必須在建置期間執行；較舊的報告和失敗的測量沒有磁碟空間值，且不會顯示為零。磁碟空間取樣遵循現有的 90 天機器指標保留政策。

> [!TIP]
> **CI**
>
> 執行 `tuist setup insights` 在建置前於 CI 機器上執行，以同時擷取這些機器的指標。

若要停止蒐集機器指標，請執行：

```bash
tuist teardown insights
```

這會卸載常駐程式的 LaunchAgent、移除其 plist，並從中刪除取樣的指標和常駐程式日誌 `~/.local/state`，這樣就不會有任何程式在背景繼續執行。
