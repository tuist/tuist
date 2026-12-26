## 私人網路上的免憑證回報 {#network-trusted-publishing}

自行託管的部署可讓開發人員無需登入即可發布完成的報告。營運人員必須設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 執行個體並依照說明重新啟動，詳情請參閱 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自行託管指南</.localized_link>。此設定適用於所有支援的專案；儀表板中沒有此設定。請在 scheme post-action 或終端機使用的環境中設定自行託管的 URL 和專案。當缺少憑證時，CLI 會自動探索執行個體原則：

```sh
export TUIST_URL="https://tuist.internal.example"
tuist inspect build
# To publish local test results:
tuist inspect test
```

在確實缺少憑證的情況下，活動日誌和 XCResult 套件會在本地端解析並作為結構化報告傳送。不會提交任何原始封存、附件、涵蓋範圍/歷史紀錄上傳、遠端處理器、分片參考或選擇性執行證據。報告仍然可見，但無法更新已驗證的測試案例狀態或驅動隔離/失敗自動化。儀表板和其他特權命令仍需要登入。除非執行個體另行啟用網路信任的快取存取或已佈建憑證，否則請保持快取整合停用。

存在的憑證仍保持驗證狀態。無效、損毀、空白或被拒絕重新整理的憑證會失敗並保留在磁碟上，因此後續命令不會靜默變成未簽署狀態。請重新登入或明確登出作為刻意的恢復動作。在升級免憑證用戶端之前，請將每個伺服器複本升級至支援探索的版本，並設定最終伺服器 URL 而不使用重新導向。不支援探索的舊版伺服器、停用的執行個體以及探索失敗的情況仍需要驗證。不需要用戶端選擇加入。設定 `TUIST_ACTOR_ID=""` 以獨立省略設定的執行者宣告；已驗證的憑證身分不受影響。
