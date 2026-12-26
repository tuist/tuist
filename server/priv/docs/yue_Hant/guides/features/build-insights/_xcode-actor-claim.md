## 報告行為者聲明 {#report-actor-claim}

建立報告嘅請求會包含選用嘅 `x-tuist-actor-id` 標頭，僅限於你明確將 `TUIST_ACTOR_ID` 設定為組織範圍嘅標籤，例如 `TUIST_ACTOR_ID=employee-123 tuist inspect build`。預設情況下唔會傳送任何標籤，而且 Tuist 唔會偵測作業系統使用者名稱。空白嘅 `TUIST_ACTOR_ID` 會省略報告嘅識別碼，但唔會移除基於憑證嘅已驗證身分。識別碼必須係 1 至 128 位元組嘅非空格可列印 ASCII；無效嘅覆寫會被省略而唔會回退。如果自訂 Proxy 拒絕唔熟悉嘅標頭，請使用空白嘅環境覆寫來退出。

已驗證嘅個人憑證具有優先權；否則客戶端報告嘅識別碼會顯示為 **未驗證** ，而且永遠唔會授予權限或自動連結至使用者。識別碼對任何可以檢視專案報告嘅人都可見，包括專案公開時嘅公開檢視者，並且會包含在資料匯出中，因此請勿包含機密。這適用於建置、測試同指令事件報告。舊版伺服器會忽略選用標頭，而新版伺服器會接受冇該標頭嘅舊版客戶端。冇識別碼嘅新共用權杖報告會顯示 **未知**, 而唔係發佈組織；歷史報告會保留其先前嘅歸因。建置同測試列表會區分已驗證使用者同未驗證嘅報告識別碼。除非自託管實例明確啟用免憑證報告，並且客戶端發現該政策，否則仍然需要驗證。

### Scheme 後續動作 {#actor-claim-post-actions}

行為者聲明預設為停用。要為 Scheme 後續動作設定一個，請設定 `TUIST_ACTOR_ID` 喺該腳本中，而唔係依賴 shell 匯出。從 Dock 啟動嘅 Xcode 唔會繼承來自 `~/.zshrc`嘅變數。要使用 Homebrew 明確抑制已設定嘅聲明，請使用：

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export TUIST_ACTOR_ID=""
tuist inspect build
```

使用 Mise 時，請在 Mise 載入其環境後覆寫該值：

```sh
$HOME/.local/bin/mise x -C "$SRCROOT" -- env TUIST_ACTOR_ID="" tuist inspect build
```

使用明確嘅標籤而唔係空白值來選擇加入。
