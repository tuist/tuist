## 私有網絡上的免憑證報告 {#network-trusted-publishing}

自託管部署可讓開發人員無需登入即可發佈已完成的報告。營運人員必須設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 於實例上，並按照 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自託管指南</.localized_link>。此設定適用於所有支援的專案，且無法透過儀表板進行設定。請在 scheme post-action 或終端機所使用的環境中，設定自託管 URL 與專案。當缺少憑證時，CLI 會自動探索實例政策：

```sh
export TUIST_URL="https://tuist.internal.example"
tuist inspect build
# To publish local test results:
tuist inspect test
```

在確實缺少憑證的情況下，活動日誌與 XCResult 套件會在本地端解析並作為結構化報告傳送。系統不會提交原始封存、附件、覆蓋率/歷史紀錄上傳、遠端處理器、分片參考或選擇性執行證據。報告依然可見，但無法更新已驗證的測試案例狀態，也無法驅動隔離或失敗自動化。儀表板及其他特權指令仍需登入。除非實例另行啟用網絡信任的快取存取，或已配置憑證，否則請保持停用快取整合。

已提供的憑證會保持驗證狀態。無效、損毀、空白或遭拒絕刷新的憑證會直接失敗並保留在磁碟上，確保後續指令不會在未經授權的情況下靜默執行。請重新登入或明確登出以進行復原。在升級免憑證客戶端之前，請將所有伺服器副本升級至支援探索功能的版本，並設定最終伺服器 URL 且不包含重新導向。不支援探索功能的舊版伺服器、已停用的實例以及探索失敗的情況，仍需要驗證。客戶端無需手動啟用。請設定 `TUIST_ACTOR_ID=""` 以獨立省略已設定的 actor claim；已驗證的憑證身分不受影響。
