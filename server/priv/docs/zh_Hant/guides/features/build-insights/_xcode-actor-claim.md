## 回報 Actor 宣告 {#report-actor-claim}

建立回報請求時會包含選擇性的 `x-tuist-actor-id` 標頭，僅當你明確設定 `TUIST_ACTOR_ID` 為組織範圍的標籤，例如 `TUIST_ACTOR_ID=employee-123 tuist inspect build`。預設不會傳送任何標籤，且 Tuist 不會偵測作業系統使用者名稱。空的 `TUIST_ACTOR_ID` 會省略回報的識別碼，但不會移除基於憑證的已驗證身分。識別碼必須為 1 至 128 位元組的非空格可列印 ASCII 字元；無效的覆寫將被省略且不會回退。若自訂 Proxy 拒絕不熟悉的標頭，請使用空的環境變數覆寫來選擇退出。

已驗證的個人憑證具有優先權；否則用戶端回報的識別碼會顯示為 **未驗證** ，且絕不會授予權限或自動連結至使用者。識別碼對任何能檢視專案回報的人可見，包括專案公開時的公開檢視者，並包含在資料匯出中，因此請勿包含機密。這適用於建置、測試與指令事件回報。舊版伺服器會忽略此選擇性標頭，新版伺服器則會接受未包含此標頭的舊版用戶端。沒有識別碼的新共用權杖回報會顯示 **未知**, 而非發布組織；歷史回報會保留其先前的歸屬。建置與測試列表會區分已驗證使用者與未驗證的回報識別碼。除非自架執行個體明確啟用免憑證回報且用戶端偵測到該政策，否則仍需要進行驗證。

### Scheme 後續動作 {#actor-claim-post-actions}

Actor 宣告預設為停用。若要為 Scheme 後續動作進行設定，請設定 `TUIST_ACTOR_ID` 於該指令碼中，而非依賴 shell 匯出。從 Dock 啟動的 Xcode 不會繼承來自 `~/.zshrc`。若要使用 Homebrew 明確停用已設定的宣告，請使用：

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export TUIST_ACTOR_ID=""
tuist inspect build
```

使用 Mise 時，請在 Mise 載入環境後覆寫該值：

```sh
$HOME/.local/bin/mise x -C "$SRCROOT" -- env TUIST_ACTOR_ID="" tuist inspect build
```

請使用明確的標籤而非空值來選擇加入。
