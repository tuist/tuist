---
{
  "title": "T3 Code",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist Linux 同 macOS 沙盒運行 T3 Code，佢哋會喺 T3 Code 顯示為 Tuist Linux 同 Tuist macOS。"
}
---
# T3 Code {#t3-code}

執行 [T3 Code](https://t3.codes) 喺 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 運行，等你嘅 agent 同佢哋嘅 thread 住喺你保留嘅機器，而唔係你部電腦。喺 T3 Code 入面佢哋會顯示為 **Tuist Linux** 同 **Tuist macOS**, 喺你自己部電腦旁邊，你開 thread 嘅時候可以揀一個。Linux sandbox 係<.localized_link href="/guides/features/sandboxes#persistent">持久</.localized_link>嘅：冇 T3 Code 視窗連接嘅時候佢會休眠，你再開 T3 Code 就會喚醒。Mac 就用嚟做需要 Xcode 嘅工作。

## 系統要求 {#requirements}

- 你部電腦需要安裝 Node.js 22.19 或之後版本。
- T3 Code 桌面應用程式，或者任何瀏覽器。
- 擁有沙盒權限嘅 Tuist 帳戶。使用 `tuist auth login` 登入，或者將 `TUIST_TOKEN` 設定為具有 `account:sandboxes:write` 權限嘅<.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>。

## 將 sandbox 加入桌面應用程式 {#ssh}

桌面應用程式會透過 SSH 連接其他機器，而 Tuist sandbox 就係作為呢啲機器。執行呢個指令一次：

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

佢會建立一個名為 `t3-code-<your handle>` 嘅持久 Linux sandbox 同一個名為 `t3-code-<your handle>-macos` 嘅 Mac sandbox，將 `tuist-linux` 同 `tuist-macos` 主機加到你嘅 `~/.ssh/config` 入面，然後連接每個 sandbox 嚟檢查運作是否正常。第一次連接時，`ssh` 會要求你接受主機金鑰，如果你嘅 SSH 金鑰仲未加到 Tuist 個人檔案，佢會顯示一條連結幫你加入；<.localized_link href="/guides/features/sandboxes#ssh">Connect with SSH</.localized_link> 入面有指紋可以比對。

然後，喺 T3 Code 入面開啟 **設定 > 環境**, 選擇 **新增環境 > SSH** 然後揀 `tuist-linux` 或 `tuist-macos`。T3 Code 會喺 sandbox 入面安裝同啟動佢嘅伺服器，並透過 SSH 連接嚟存取，所以冇嘢係公開嘅，亦都冇配對連結。

- **T3 Code 連接期間 sandbox 會保持喚醒**, 並且由你付費。你中斷連接後，佢閒置時就會暫停。
- **T3 Code 連接時會將佢喚醒**, ，適用於 Linux 同 macOS。休眠咗一段時間嘅 Mac 可能需要幾分鐘先可以恢復。
- **結束 T3 Code 會停止 sandbox 入面嘅伺服器**, 同埋喺嗰度運行嘅 agents。Threads 同檔案會保留。如果你想結束 T3 Code 後 agents 繼續運作，請改用連結開啟 T3 Code，如下所示。

`--platform`, `--name`, `--retention-days` 同 `--account` 嘅運作方式同 `open` 一樣。用其他名稱嘅 sandbox 會獲得例如 `tuist-linux-my-app` 嘅主機名稱.

## 使用連結開啟 T3 Code {#open}

如果你想用瀏覽器、手機，或者喺你結束 T3 Code 後繼續運作嘅 agents，請喺 sandbox 入面運行伺服器並同佢配對：

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

第一次執行時，佢會建立一個名為 `t3-code-<your handle>` 嘅持久 Linux sandbox 同一個名為 `t3-code-<your handle>-macos` 嘅 Mac sandbox，喺兩個 sandbox 安裝 T3 Code 並啟動佢哋嘅伺服器，大概需要半分鐘。之後佢會開啟配對好嘅 T3 Code 應用程式。佢亦會印出可以用瀏覽器配對嘅連結。每個配對連結只可以使用一次。使用預設嘅 `--platform linux` 或者 `--platform macos` 就只會開啟其中一個。

喺另一部裝置再次運行，或者移除配對後再運行，就可以重新配對。佢會重用相同嘅沙盒同伺服器，只需一兩秒。

如果你屬於多過一個 Tuist 帳戶，請加上 `--account <handle>` 或設定 `TUIST_ACCOUNT_HANDLE`。其他選項：

- 使用 `--name <name>` 可以改用另一個 sandbox，例如每個專案一個。使用 `--platform all` 時，Mac sandbox 會喺名稱後面加上 `-macos`。0.4.1 或之前嘅版本將 sandbox 命名為 `t3-code` 同 `t3-code-macos`；你可以傳入呢個名稱嚟繼續使用，或者刪除你自己建立嘅 sandbox。
- `--retention-days <days>` 會喺 Linux 沙盒休眠咗指定日數且冇被喚醒後將其刪除。
- `--restart` 會重新啟動運行中嘅 T3 Code 伺服器，例如為佢提供新嘅 agent 憑證。已配對嘅客戶端會保持配對。
- `--no-open` 只會印出連結，而 `--json` 會將佢哋以 JSON 格式印出。

## 登入你嘅 agent {#agents}

新沙盒冇任何 agent 登入，所以 T3 Code 會要求你設定一個。揀 **設定** 喺 T3 Code 設定入面 Claude、Codex 或其他 agent 旁邊，然後從嗰度登入；喺沙盒運作同喺你部電腦一樣。

如果要喺用 `open` 執行 Claude 時略過呢個步驟，請喺執行 `open` 之前設定 `ANTHROPIC_API_KEY`，或者設定 `claude setup-token` 為 Claude 訂閱印出嘅 `CLAUDE_CODE_OAUTH_TOKEN`。Tuist 會將佢交畀佢啟動嘅 T3 Code 伺服器而唔會儲存，但係 [你機構嘅其他成員可以喺 sandbox 入面讀取佢](#security) 預設情況下。加入 `--restart` 可以將佢交畀已經運行緊嘅伺服器。T3 Code 會運行自己嘅 Codex 副本，佢會忽略 `OPENAI_API_KEY`，所以請喺 T3 Code 登入 Codex。

## 使用連結休眠同喚醒 {#sleep}

喺 Linux：

- **關閉 T3 Code 會令沙盒進入休眠。** 只要有任何 T3 Code 視窗連線，沙盒就會保持喚醒狀態並產生費用。當所有視窗都關閉後，佢會暫停，幾個鐘頭後佢嘅記憶體同檔案就會移轉到儲存空間。
- **開啟 T3 Code 會將其喚醒。** 暫停嘅沙盒可以喺一秒內回應；儲存空間中嘅沙盒則大約需要 15 秒。T3 Code 伺服器喺兩種狀態下都會繼續運行，你嘅 thread 同 agent 都會保留喺離開時嘅狀態。
- **每次最多運行 24 小時。** 如果連續 24 小時無暫停，即使 T3 Code 仍然開啟，沙盒都會暫停，下一次請求會將其喚醒。

喺 macOS：

- **Mac 會運行 T3 Code 6 個鐘** 由 `open` 啟動伺服器開始計，期間你都需要付費，無論 T3 Code 有冇開啟。
- **然後佢會連同檔案一齊休眠。** 佢嘅 repository 同 T3 Code 嘅 thread 會保留 30 日；Mac 會同 CI 共用 host，所以運行中嘅 process 唔會保留。
- **運行 `open --platform macos` 嚟恢復佢。** 大約需要一至兩分鐘，並會再次啟動 T3 Code 伺服器。T3 Code 保持配對，所以 app 會無需新連結即可重新連接。在此之前，T3 Code 會顯示 Tuist macOS 為離線：開啟 T3 Code 唔會喚醒 Mac。

## 安全性 {#security}

**預設情況下，你機構入面任何可以使用 sandbox 嘅成員，都可以喺你嘅 sandbox 入面執行指令**, 從而讀取入面嘅內容：包括 `open` 交畀伺服器嘅 Claude 憑證、你喺 T3 Code 登入用嘅憑證、你嘅 repository 同 thread。佢哋仲可以改變入面運行嘅內容。喺將個人憑證放入 sandbox 之前，請要求機構管理員開啟 <.localized_link href="/guides/features/sandboxes#creator-only">Limit sandbox access to their creator</.localized_link>，或者使用你嘅個人帳戶。如果你已經喺未開啟呢個設定嘅機構入面用過，請將憑證視為已共享並更換佢哋。

`open` 同 `ssh` 只會使用你自己建立嘅 sandbox，並會拒絕使用其他人建立嘅同名 sandbox。使用帳戶 token 建立嘅 sandbox 會被視為由所有持有該 token 嘅人共同建立，所以請使用 `tuist auth login` 登入，而唔好共用 token。喺啟動伺服器之前，`open` 會安裝全新嘅 T3 Code 副本，並核對發布版本嘅 checksum。

透過 [SSH](#ssh)，只有可以存取 sandbox 嘅成員先可以連接，而且 T3 Code 冇 URL。

使用 `open` 時，每個 sandbox 嘅 T3 Code URL 都係公開嘅，因為 T3 Code 應用程式無法登入 Tuist，而且佢會接受來自其他來源嘅請求，因為 T3 Code 應用程式係從自己嘅視窗連接。任何有 Linux URL 嘅人都可以喚醒 sandbox（由你付費），但 T3 Code 只允許透過一次性連結配對嘅客戶端進入。請保持配對連結私密，並喺 T3 Code 嘅設定中移除你唔再使用嘅配對。T3 Code 會將每個已配對客戶端嘅位址顯示為 `127.0.0.1`，因為 Tuist 係從 sandbox 內部連接佢。

## 刪除沙盒 {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

呢個會刪除 sandbox，包括 T3 Code 嘅 threads 同你複製入去嘅所有嘢，以及佢哋喺 `~/.ssh/config` 入面嘅主機. `--platform` 同 `--name` 會好似 `open` 咁揀選佢哋.
