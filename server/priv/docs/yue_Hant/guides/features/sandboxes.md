---
{
  "title": "Sandboxes",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "專為編程代理而設嘅 Linux 同 macOS 虛擬機。Tuist Sandboxes 閒置時會暫停，恢復時檔案、建置產物同工具都會完好無缺。"
}
---
# 沙盒 {#sandboxes}

沙盒係一個虛擬機，編碼代理喺入面執行指令同編輯檔案。每個代理工作階段都有自己嘅沙盒，喺整個階段期間保留 checkout、建置產物同已安裝嘅工具。當代理閒置時，沙盒會暫停；下一則訊息會喺離開嘅位置恢復佢。

Sandboxes 同 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 運行喺同一個機群，並喺你團隊嘅 <.localized_link href="/guides/features/cache">快取</.localized_link> 旁邊，因此代理嘅建置可以使用同你嘅 CI 同本機一樣嘅快取產物。

所有 Tuist 帳戶都可以使用 Linux 同 macOS Sandboxes。你可以透過以下方式使用：

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: 喺 Tuist 上運行你 Amp 工作區嘅 orbs，或者使用 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 插件</.localized_link> 為任何 Amp 對話提供 Mac 進行 Xcode 建置.
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: 喺 Tuist 上運行 Claude Managed Agents 工作階段同 Claude Code 雲端工作階段（claude.ai、桌面同流動應用程式，以及 `claude --cloud`）。
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: 只需要連接一次 Devin，佢嘅 session 就會透過 Devin Outposts 喺 Tuist 上運行，等 Devin 可以喺 Mac 上 build 同 test 你嘅 app。
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: 喺 Tuist 上運行 Google 嘅 Gemini Managed Agents 自託管環境，支援 Linux 或 macOS。
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: 將 Mac 或 Linux 沙盒加入為機器，並可從任何工作階段入面使用。
- **[Tuist CLI](#cli)**: 從終端機或透過 API 從你自己嘅工具建立沙盒並喺入面執行指令。
- **[SSH](#ssh)**: `ssh tuist.run` 會用你 Tuist profile 入面嘅 SSH keys 連接你嘅沙盒，唔需要使用 CLI。

## 開始使用 CLI {#cli}

使用 `tuist sandbox` 從終端機建立沙盒並喺入面執行指令.

### 1. 登入 {#cli-log-in}

帳戶嘅任何成員都可以建立同管理其沙盒：

```bash
tuist auth login
```

### 2. 建立沙盒 {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

將 `<account-handle>` 替換為擁有該沙盒嘅帳戶 handle。如果你喺一個已設定完整 handle 嘅 Tuist 項目入面運行，可以省略 `--account`；CLI 會自動使用該 handle 對應嘅帳戶。

呢個會建立一個 Linux sandbox。加入 `--platform macos` 參數即可使用 Mac。加入 `--xcode` 同版本號，例如 `--xcode 26.1.1`，即可使用指定版本嘅 Mac [Xcode](#xcode)嘅 Mac；呢個會隱含 `--platform macos`。傳入 `--vcpus` 同 `--memory-gb` 以取得更大 [規格](#platforms), ，傳入 `--guaranteed-vcpus` 以確保 Linux 沙盒獲得更多 [CPU](#guaranteed-cpu)，同埋用 `--workspace-gb` 分配更大嘅磁碟。沙盒由建立起計會運行兩個鐘，每次恢復後亦會重新計兩個鐘；可以傳入 `--lifetime-minutes` 設定 5 分鐘到一日之間嘅時間。當 lifetime 結束時，運行中嘅指令會被取消，沙盒會暫停並歸檔，同時保留所有檔案，咁就算忘記咗嘅沙盒都唔會繼續消耗你帳戶嘅資源。指令會喺沙盒開始運行後返回，並印出包括 ID 喺內嘅詳細資料。當所有 host 都忙碌時（例如 CI jobs 佔用咗共用 Mac），伺服器會等待 25 秒，如果仲係無就就會以 `fleet_busy` 錯誤建立失敗；可以傳入 `--wait-timeout 5m` 繼續嘗試最多 5 分鐘（最長一個鐘），原因會大約每分鐘喺 stderr 重複顯示一次。

### 3. 執行指令 {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

指令喺沙盒中以 `bash -l` 運行，若已暫停會先恢復。`tuist` 會串流輸出無論運行幾耐，並以指令狀態退出；Ctrl-C 會喺沙盒中取消佢。傳入 `--cwd`, 視乎需要加上 `--env NAME=VALUE` 同 `--timeout`（最長六小時）。如果冇指定 `--timeout`，指令會喺一小時後停止；使用 `tuist sandbox extend` 延長 sandbox 會將截止時間延至 sandbox 嘅新到期時間，令你啟動嘅伺服器可以同 sandbox 一樣持續運行。如果指令因為超時或 sandbox 生命週期結束而停止，輸出結尾會顯示相應提示。

指令喺脫離 `tuist` 嘅情況下運行，因此連線中斷亦能繼續。要將長時間建置放入有時間限制嘅工具呼叫（例如代理嘅呼叫）中，請傳入 `--wait <seconds>`：當時間先到時，`tuist` 會保持指令運行，以 75 退出，並打印 `tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …` 指令，該指令會喺停止嘅地方繼續輸出並以指令嘅狀態退出。

### 喺你嘅 checkout 執行指令 {#cli-run-checkout}

`tuist exec` 會喺為本次執行建立嘅 sandbox 入面，對你本機 checkout 執行指令，令測試套件或 build 可以喺隔離環境執行，免去你管理 sandbox 嘅麻煩：

```bash
tuist exec -- npm test
```

參數會按你輸入嘅原樣傳遞，包括引號。若要執行多個指令或 pipeline，請將佢哋包喺一個帶引號嘅參數入面，例如 `tuist exec -- 'npm ci && npm test'`.

佢會建立一個 Linux sandbox（Mac 用 `--platform macos`，或者用 `--snapshot` 從 [snapshot](#snapshots)啟動），並好似 `tuist sandbox sync` 咁將你嘅 Git worktree 同步入去，包括未 commit 同 untracked 嘅檔案，然後喺對應你本機目錄嘅位置執行指令。輸出會即時串流返嚟，`tuist` 會根據指令嘅狀態碼退出。其後 sandbox 會被刪除，即使指令失敗或者你按咗 Ctrl-C 都一樣。`--copy-back <path>` 可以將指令產生嘅檔案或目錄（例如測試報告）複製返 checkout 嘅相同路徑，即使執行失敗都適用。

喺同一個 sandbox 重複執行會更快：加上 `--keep` 參數可以保留首次執行時建立嘅 sandbox，其後再用 `--sandbox <id or name>` 指定後續執行。每次只會同步有變更嘅檔案，之前嘅 build 產物亦會保留，令增量 build 同測試執行器可以接續未完成嘅工作。`tuist exec` 絕唔會刪除你用 `--sandbox` 指定嘅 sandbox.

### 常見工作 {#cli-tasks}

呢啲例子假設你已經喺一個設定好嘅 Tuist 項目入面。如果唔係，請喺每個指令加上 `--account <account-handle>`。

| 工作 | 指令 |
| --- | --- |
| 列出沙盒 | `tuist sandbox list` |
| 顯示一個 | `tuist sandbox show <id>` |
| 暫停或恢復 | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| 令佢過期後繼續運行 | `tuist sandbox extend <id> --lifetime-minutes 240` |
| 將本地 Git worktree 嘅檔案鏡像入去 | `tuist sandbox sync <id>` |
| 喺為本次執行建立嘅 sandbox 入面對你嘅 checkout 執行指令 | `tuist exec -- <command>` |
| 截取已啟動嘅 iOS Simulator 或 macOS sandbox 嘅全螢幕 | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| 將檔案複製入去或出嚟 | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| 刪除 | `tuist sandbox delete <id> --yes` |
| 查看用量 | `tuist sandbox analytics` |
| 查看今個帳單週期的費用、點數同已出帳金額 | `tuist sandbox usage`，或 `GET /api/accounts/{handle}/sandboxes/usage` |

加入 `--json` 以獲取機器可讀嘅輸出。有關所有選項，請參閱 <.localized_link href="/cli/sandbox">CLI 參考</.localized_link>。若要改為從程式碼驅動 sandbox，請透過 [Tuist API](https://tuist.dev/api/docs) 下嘅 `/api/accounts/{account_handle}/sandboxes`，或讓 agent 透過 <.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link> 使用佢哋.

無法互動登入嘅工具（例如喺 macOS sandbox 入面構建嘅 agent plugin），可以改用帶有 `account:sandboxes:write` 權限範圍嘅 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> 進行驗證。佢可以執行帳戶成員可以執行嘅所有操作：建立 sandbox、喺入面運行指令，以及暫停、恢復、封存同刪除佢哋。整合設定，以及喺為整合提供服務嘅 sandbox 入面運行指令，仍然由帳戶管理員負責。

### 喺你嘅瀏覽器入面開啟 HTTP 應用程式 {#https-ports}

喺設定咗 HTTPS sandbox URL 嘅伺服器上，喺 macOS 或 Linux sandbox 入面公開一個 HTTP port：

```bash
tuist sandbox expose <sandbox-id> 3200
```

指令會印出一個穩定嘅 HTTPS URL 然後結束。喺瀏覽器打開佢並登入 Tuist。每個檢視者都需要權限先可以喺嗰個 sandbox 入面執行指令；複製 URL 並唔會授予存取權。HTTP streaming 同 WebSockets 都係透過同一個 URL 運作。

獨立啟動應用程式並保持運行。公開端口並唔會啟動應用程式、恢復暫停嘅 sandbox (除咗 [持久沙盒](#persistent) 用 `wake=true` 公開嘅端口)，或者延長佢嘅生命週期：當生命週期結束時，sandbox 會暫停，應用程式會停止，而 URL 會顯示暫停時間同埋如何恢復。`tuist sandbox expose` 會印出 sandbox 過期時間；執行 `tuist sandbox extend` 可以保持佢運行，或者用 `tuist sandbox port-forward --keep-alive` 喺 port forward 運行期間延長佢。例如，用 `tuist sandbox exec` 喺前景啟動你安裝嘅 `serve-sim`，如果你想 CLI 喺命令繼續運行時返回，就使用 `--wait`。保持 serve-sim 自身嘅遠端存取認證啟用：使用 `--auth-token` 嘅版本需要 HTTPS URL 上有對應嘅 `#token=…` 片段。Tuist 會喺登入期間保留該片段，並傳遞應用程式嘅認證標頭同 cookies；佢唔會取代 serve-sim 嘅認證。唔好將應用程式機密放喺 URL 查詢字串入面。

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

撤銷 URL 會令應用程式繼續運行、拒絕新請求，並喺 45 秒內關閉現有串流。再次公開該端口會產生唔同嘅 URL。URL 可以喺暫停或恢復後繼續存在，但只有運行中且未過期嘅 sandbox 先可以存取。瀏覽器授權最多持續一個小時；重新載入以再次登入。登出用於開啟 URL 嘅 Tuist 會話、失去 sandbox 存取權，或你組織嘅 SSO 或 MFA 要求發生變更，都會令授權失效。串流必須喺閘道重啟後重新連接；呢個同可恢復嘅 CLI TCP 轉發係分開嘅。

程式會透過開放埠時產生嘅存取權杖存取 URL，而唔係透過登入。`tuist sandbox ports --json` 同 API 會以 `access_token` 形式返回佢，同時仲會返回 `access_url`，即係將權杖設為 `tuist_port_token` 查詢參數嘅 URL。你可以將權杖放入 `X-Tuist-Port-Token` 標頭發送，或者直接打開 `access_url`；瀏覽器打開後會將權杖儲存喺 cookie 入面，有效期為一個鐘。Tuist 會喺請求到達你嘅應用程式之前移除該權杖。每個權杖都屬於列出或開放埠嘅用戶，並且只喺佢哋仍然擁有 sandbox 存取權限時先至有效：如果離開組織、權限改為僅限創作者存取，或者訪客授權範圍收窄，權杖會立即失效。透過 OAuth 應用程式、agent 註冊、Amp workspace 連接、Claude Code 環境或 workload 信任政策獲取嘅權杖，亦會喺相關授權被撤銷或中斷連接後失效，其中 OAuth 應用程式會喺 30 秒內失效。任何擁有該權杖或 `access_url` 嘅人都可以存取該埠，因此請將佢哋視為機密妥善保管。再次開放埠時加上 `rotate_token=true` 參數即可撤銷所有權杖；取消開放埠亦會一併撤銷所有權杖。

要將應用程式分享俾任何擁有 URL 嘅人，而唔需要登入或 token，請使用 `visibility=public` 公開佢。再次使用 `visibility=members` 公開佢以恢復私有。公開 URL 可以俾互聯網上嘅任何人存取，所以只有當應用程式有自己嘅身份驗證或者冇任何私密內容時，先至好將佢設為公開。

Tuist 會拒絕來自其他來源嘅 sandbox URL 請求，例如其他網站上嘅腳本或桌面應用程式嘅視窗。如果公開 URL 嘅客戶端位於其他來源，請用 `cross_origin=true` 將佢公開 (`PUT .../ports/{port}?visibility=public&cross_origin=true`，或者喺 `expose_sandbox_port` 入面用 `cross_origin: true`）。呢啲請求之後會喺沒有任何 Tuist 登入或 token 嘅情況下到達你嘅應用程式，而你嘅應用程式自身嘅 CORS headers 會決定其他來源可以讀取啲乜。Members URLs 永遠唔會接受呢啲請求。

使用 `--json` 獲取結構化結果。API 提供 `PUT`（帶有可選嘅 `visibility` 同 `rotate_token` 查詢參數）以及 `DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}` 同 `GET .../ports`。MCP 提供 `expose_sandbox_port`, `list_sandbox_ports` 同 `unexpose_sandbox_port`。呢啲 URL 唔會取代 Amp 嘅 portals，亦唔可以嵌入喺 iframe 入面。唔支援 Service workers。

### Sandbox 入面嘅 Tuist {#tuist-in-sandbox}

macOS sandbox 內置 Tuist CLI。當你嘅專案透過 mise 固定 Tuist 版本（`mise.toml` 或 `.tool-versions`), ，`tuist` 會改為運行該版本，喺第一次需要該指令時安裝。你用 `tuist sandbox exec` 啟動嘅每個指令，都會將 mise 嘅 shims（`$HOME/.local/share/mise/shims`）放喺 `PATH` 最前面，而映像檔嘅 Tuist 放喺最後，所以 `tuist` 同你其他 mise 工具會喺你嘅指令同 Xcode 構建階段（例如 scheme 嘅 post-actions）入面運行。每部 Mac 亦都喺 `/opt/tuist/agent-guide.md` 攜帶咗一個畀 coding agent 嘅指南，佢係從映像檔生成嘅：包括佢嘅 Xcode 同 simulators、儲存庫嘅位置，以及準備好嘅快照包含嘅內容。喺 Mac 上運行嘅 Claude Code、Codex 同 Amp 會從佢哋嘅指令檔案入面搵到佢。

你用 `tuist sandbox exec` 啟動嘅每個指令亦都會獲得 Tuist runner 擁有嘅嘢，所以 sandbox 入面嘅構建會使用你帳戶嘅 <.localized_link href="/guides/features/cache">快取</.localized_link>，而唔需要你傳遞憑證：

- `TUIST_URL` 以及喺 sandbox 主機可以存取到嘅地方（例如 macOS），同一機架入面快取嘅 `TUIST_CACHE_ENDPOINT`。
- `TUIST_OIDC_TOKEN`，一個用於該指令嘅短效期身份令牌。Tuist CLI 4.218.0 或之後版本會自動使用佢登入；4.215.0 至 4.217.x 版本則需要喺同一指令入面先運行 `tuist auth login`。

令牌係為每個指令生成嘅，並且只能喺該指令運行期間兌換為 Tuist 令牌，所以 sandbox 永遠唔會持有長效期憑證。佢授予嘅權限永遠唔會超過啟動指令嘅人員或令牌對快取嘅操作權限：如果帳戶嘅快取只允許令牌寫入，其成員只會獲得讀取權限；而帳戶令牌需要快取權限範圍（例如 `ci`），同埋 `account:sandboxes:write`，sandbox 先可以使用快取。你透過 `--env` 傳遞嘅變數會優先。

## 透過 SSH 連接 {#ssh}

使用一般嘅 `ssh` 同你 Tuist profile 入面嘅 SSH keys 連接沙盒。你唔需要使用 Tuist CLI。

```bash
ssh tuist@tuist.run
```

第一次連接時，請先檢查 ssh 顯示嘅 host key fingerprint 係咪 `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ` 先好接受。如果你嘅 key 仲未加入 profile，terminal 會印出一條 link 同一個 code。打開條 link，登入 Tuist，確認頁面顯示相同嘅 code 然後批准。頁面其後會顯示一個 confirmation code：喺 terminal 輸入佢，同一個 SSH session 就會繼續。請只打開你自己 terminal 印出嘅 link，絕對唔好分享 confirmation code。你亦可以喺以下位置加入 keys： **個人設定 > SSH 金鑰**, 並喺嗰度或者用 `ssh-key rm` 移除佢哋。唔支援 Security keys（`sk-` keys）。

使用 `ssh tuist@tuist.run` 開啟 sandbox 管理提示符。`ssh tuist.run` 會傳送你嘅本機使用者名稱，如果你仲有連結嘅個人帳戶，就可以用佢嚟選擇 sandbox。喺提示符處，執行 `ls` 搵你嘅組織 handle 同 sandbox 名稱：

| 指令 | 功能 |
| --- | --- |
| `ls` | 列出你屬於嘅所有帳戶入面嘅沙盒 |
| `new --account my-org` | 喺 `my-org` 建立 Linux sandbox |
| `ssh my-org+my-app` | 喺 `my-org` 嘅 `my-app` 開啟 shell |
| `whoami` | 顯示你嘅 key 將你登入為邊個 |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | 列出或移除你 profile 上嘅 SSH keys |
| `help` | 列出所有指令 |

你亦可以喺終端機列出或建立 sandbox，例如 `ssh tuist@tuist.run ls --json` 或 `ssh tuist@tuist.run new --account my-org --macos`.

使用 `--name my-app` 嚟自訂名稱，而唔係使用系統產生嘅名稱例如 `brisk-otter`。加入 `--repository <owner/name>` 以連結該組織項目嘅 repository。Linux 會從 repository 嘅 `[sandbox.linux]` 預先建置開始，checkout 位於 `/workspace/amp/repo`。使用 `--macos` 嘅話，你會獲得一個 [準備好嘅 Mac](#ready-macs) checkout 位於 `~/work/<name>`.

若要直接連線，請將組織 handle 放喺 `+` 前面，sandbox 名稱、ID 或唯一 ID 前綴（至少四個字元）放喺後面。如果冇連結個人帳戶，單獨嘅名稱會開啟管理提示符，而唔係選擇 sandbox。喺腳本中，配合 `ls` 使用單獨嘅目標會列出 sandbox 而唔係檔案。

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

喺 Linux 上，你會以 `/workspace` 入面嘅 `user` 身份登入；喺 macOS 上，則以沙盒指令執行時所用嘅用戶身份登入。沙盒會喺你連接期間保持運作。存取權限遵循同 CLI 一樣嘅規則：你需要權限先可以喺沙盒入面執行指令，而移除你嘅金鑰、離開組織，或者組織嘅 SSO 或雙重認證要求有所變更，都會喺兩分鐘內關閉所有開啟中嘅工作階段。目前仲未支援 `scp` 同 `sftp`。

要喺你部電腦開啟沙盒嘅連接埠，例如開發伺服器嘅連接埠，請用 `-L` 轉發:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

然後開啟 `http://localhost:3000`。只有 sandbox 本身嘅連接埠可以轉發。喺 Linux 上，轉發嘅連線會喺一個小時後結束，你嘅客戶端會開啟另一個連線。

若要在 Mac 上使用你自己嘅 SSH 金鑰複製私有 repository，請使用 `ssh -A` 連線。咁樣 sandbox 就會喺你連線期間使用你筆電嘅 SSH agent，金鑰唔會離開你嘅筆電，所以 `git clone git@github.com:owner/repo.git` 可以正常運作。任何可以喺該 sandbox 執行指令嘅人，都可以喺你連線期間使用你嘅 agent，所以請只將佢轉發畀你信任嘅 sandbox。Linux sandbox 暫時唔支援 agent 轉發。若要複製檔案，可以透過指令管道傳輸，例如 `ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt`.

使用 OpenSSH 10 或之後嘅版本，你亦可以用 `ssh <name>.tuist.run` 連接。SSH 唔會話畀伺服器知你輸入咗邊個 hostname，所以要加一條規則，將佢作為 user name 發送，呢條規則要放喺任何設定咗 `User` 嘅 `Host *` block 上面:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

呢條規則涵蓋所有沙盒，包括你之後建立嘅。用 `ssh -V` 檢查你嘅版本.

如果你有多個 SSH keys，ssh 會逐個提供，而 Tuist 會用你 profile 上嘅第一個幫你登入。要揀選特定嘅 key，請加入 `~/.ssh/config`:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## 專為 coding agent 而設嘅 Mac sidecar {#coding-agents}

喺 Linux 運行嘅 coding agent，例如雲端 agent session，可以喺 macOS sandbox 上編譯、測試同執行 Apple 平台嘅程式碼，同時繼續喺運行環境編輯檔案。我哋將呢個稱為 *Mac sidecar*: agent 只會喺需要檢查自己嘅成果時先會用到 Mac。喺 Amp 中，請安裝 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 插件</.localized_link>。對於其他 agent，例如 Claude Code 或 Cursor：

1. 將 agent 連接到 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link>。佢嘅 `create_sandbox` 工具會告訴 agent 如何驅動 Mac。
2. 喺 agent 運行嘅地方安裝 Tuist CLI，例如喺環境嘅設置腳本入面：`mise use -g tuist@latest`，或 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` (ARM 上使用 `tuist-linux-aarch64`）。
3. 驗證 CLI。MCP server 嘅登入唔會傳遞到佢，所以要么以帳戶成員身份運行 `tuist auth login`，要么將 `TUIST_TOKEN` 設置為帶有 `account:sandboxes:write` 權限範圍嘅 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link>。
4. 如果環境限制網絡存取，請放行 `tuist.dev`。CLI 會透過佢將檔案上傳到 Mac，所以唔需要其他網域。
5. 可選擇性地讓 agent 建立同刪除 Mac，而唔使每次都詢問。Agent 喺呼叫 `create_sandbox` 前會詢問，因為 Mac 會計入你帳戶嘅限額；呼叫 `delete_sandbox` 前亦會詢問，因為呢個操作無法復原。喺 Claude Code 入面，請喺 `.claude/settings.json` 允許呢兩個操作，使用你註冊 MCP server 嘅名稱（呢度係 `tuist`）：

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

如果要 agent 進行設定，請畀佢呢個 prompt：

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

Agent 會為每個任務建立一部 Mac，配備 [Xcode](#xcode) 專案鎖定嘅版本：`create_sandbox` 會列出佢可以揀嘅 Xcode，並指示 agent 讀取專案嘅鎖定版本，例如 `.xcode-version`。喺每個指令前，佢會執行 `tuist sandbox sync`。佢會複製 Git 冇忽略嘅檔案，無論有冇 commit，之後就只會複製有改動嘅。部 Mac 已經有 [Tuist](#tuist-in-sandbox)，如果專案有鎖定版本就係鎖定嘅版本，已登入你帳戶嘅快取，而 agent 只會讀取一次 Mac 嘅指南。之後 agent 會用 `tuist sandbox exec` 執行 `xcodebuild` 等指令，喺 Simulator 啟動 app 並用 MCP server 嘅 `get_sandbox_screenshot` 或 `tuist sandbox screenshot` 顯示畀你睇，用 `tuist sandbox cp` 將編譯好嘅 app 等結果複製返嚟，並喺任務完成時刪除部 Mac。部 Mac 喺最後一個指令執行完後會保持運行 10 分鐘，等下一個任務可以即刻開始；用 `tuist sandbox pause` 可以更快釋放佢。之後暫停嘅 Mac 會喺兩小時生命週期完結時封存，並喺 14 日後刪除；agent 會喺長時間編譯前延長生命週期。

只有 MCP server 而冇 Tuist CLI 嘅 agent，仍然可以用 `start_sandbox_command` 喺 Mac 上執行指令，並用 `read_sandbox_command` 跟進。佢只會編譯 Mac 上已經有嘅嘢，因為 MCP 工具無法存取 agent 嘅本機檔案：如果你帳戶為該 repo 準備咗 Mac 且 Mac 係用 `repository` 建立嘅，就係 repo 嘅預設分支；否則就乜都冇，所以 agent 會 clone 佢需要嘅嘢。

## 為 repo 準備好 Mac {#ready-macs}

為 repo 建立嘅 Mac 可以開機即準備好編譯：預設分支 clone 到 `~/work/<name>`，你嘅 prebuild 腳本喺嗰度執行，編譯產物亦已就位。任何要求帶有 repo 嘅 Mac 嘅 agent 都會獲得一部，無論佢係用 MCP server 嘅 `create_sandbox` 加上 `repository`、Amp 嘅 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 插件</.localized_link>，定係 `tuist sandbox create --repository owner/name`.

1. 賦予 Tuist 存取儲存庫嘅權限：
   - **GitHub**: 將儲存庫連接至你其中一個 Tuist 專案（Project settings → Integrations）。Tuist 會透過你安裝嘅 GitHub App 讀取同 clone 佢。
   - **GitLab** （GitLab.com 或自行管理）：喺你帳戶嘅 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">GitLab CI 連線</.localized_link>（Settings → Integrations）加入 API 存取 token。喺 GitLab 建立佢作為專案或群組存取 token，並具有 **Reporter** 角色以及 `read_api` 同 `read_repository` 權限範圍。Tuist 會讀取 `tuist.toml`，而佢嘅 builder Mac 會使用該 token clone 預設分支。請參閱 [GitLab 儲存庫](#gitlab-repositories).
2. 將腳本 commit 並喺 repo 預設分支根目錄嘅 <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link> 入面命名佢哋：

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   兩個路徑都係相對於 repo 根目錄，而且必須可執行。兩個都可以省略。
3. 可選擇性地鎖定 [Xcode 同 macOS](#repository-toolchain) repo 嘅 Mac 開機時使用嘅版本。

**`prebuild`** 會準備好啲 Mac。Tuist 會喺一部閒置嘅 builder Mac 上執行佢，位於預設分支嘅 clone 入面，設定 `TUIST_SANDBOX_SNAPSHOT=1`，登入你帳戶嘅<.localized_link href="/guides/features/cache">快取</.localized_link>，最多運行一個鐘，然後儲存部 Mac 嘅磁碟。喺呢度安裝工具同依賴、產生專案並編譯：

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

為映像檔最新嘅 Pro iPhone 編譯 (Xcode 27.2 上嘅 iPhone 18 Pro)：每部準備好嘅 Mac 一運行就會開始開機載入佢。唔好將 secrets 放喺 prebuild 入面：佢會保留腳本留喺磁碟上嘅嘢。

**`boot`** 會喺為 repo 建立嘅每部 Mac 上運行，從 clone 入面，以使用該 Mac 嘅人或 agent 身份，喺第一個指令前執行，並且只喺冷開機後再次執行（暫停嘅 Mac 會保留記憶體）。喺呢度啟動服務同登入需要用戶自己憑證嘅嘢。佢最多運行兩分鐘，輸出會喺第一個指令嘅輸出前顯示。

`prebuild` 留下嘅快照就係 repo 嘅 **prebuild**. 第一部為 repo 建立嘅 Mac，或者為仲未有 prebuild 嘅 Xcode 建立嘅 Mac，會以裸機狀態開機：佢會 clone 預設分支並自己運行 `prebuild`，同時一部 builder Mac 會為之後嘅 Mac 運行 prebuild。佢嘅指令，包括 `tuist sandbox sync`，會等待呢個過程並顯示腳本嘅輸出。

第一次對準備好嘅 Mac 執行 `tuist sandbox sync` 時，只會傳送同 prebuild commit 唔同嘅檔案，所以 Xcode 只會重新編譯佢哋改動嘅部分。當缺少 prebuild（新嘅 `prebuild` 路徑、新嘅 Xcode 或新嘅映像檔）時，Tuist 會自動運行 prebuild；並且喺為 repo 建立 Mac 期間，如果預設分支嘅 commit 改變咗 `prebuild` 腳本，亦會運行。佢唔會因為預設分支有更新就運行：<.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">從 CI 運行 prebuild</.localized_link> 或 <.localized_link href="/guides/features/sandboxes#prebuild-schedule">設定排程</.localized_link> 來保持 Mac 貼近預設分支。 **Sandboxes → Prebuilds** 會列出每個 repo 嘅 prebuild 腳本、最新 prebuild 嘅 commit，以及每個 prebuild 嘅輸出、運行時間同 Mac 準備好所需嘅時間。

每個 prebuild 都會喺一部 builder Mac 上運行，通常需時 5 到 10 分鐘，並按一般 macOS 沙盒分鐘計費，同為 repo 建立嘅 Mac 一樣。

### GitLab 儲存庫 {#gitlab-repositories}

使用主機同路徑命名 GitLab 專案，例如 `gitlab.com/group/subgroup/app` 或 `gitlab.example.com/ios/app`，或者使用其 clone URL。主機必須係你帳戶 GitLab CI 連線嘅其中一個。Tuist 需要連線嘅 API 存取 token 嚟讀取專案；GitLab runner 本身並唔會參與。

有啲地方同 GitHub 唔同：

- **Token 只會傳送去 builder Mac。** 佢係每個可讀取專案嘅長期憑證，所以 Tuist 會將佢交畀執行 prebuild 嘅 builder Mac，只有帳戶管理員先可以存取呢啲 Mac，而絕對唔會交畀為人員或 agent 建立嘅 Mac。將專案或群組存取 token 限制喺你準備嘅專案，可以將呢種暴露風險減到最低。
- **冇 prebuild 嘅 Mac 啟動時並冇 clone。** 一旦 `tuist sandbox sync` 傳送咗 checkout，佢仍然會執行 `boot`，但佢本身唔會執行 `prebuild`。請先執行 prebuild，例如從 CI 執行。
- **冇 prebuild 排程。** GitLab 專案唔會連接至 Tuist 專案，所以請執行 prebuild [從 CI](#prebuilds-from-ci)，例如從排程 pipeline 執行。當 `prebuild` 腳本更改時，Tuist 仍然會執行一次。

### 從 CI 運行 prebuild {#prebuilds-from-ci}

喺你方便嘅時候從 CI 運行 prebuild：合併到預設分支後、每晚，或者更改 prebuild 腳本後。使用 `--wait` 時，job 會印出 prebuild 腳本嘅輸出，並喺 prebuild 失敗時失敗，所以損壞嘅腳本會顯示為失敗嘅 CI job。例如，喺 GitHub Actions 上，使用具有 `account:sandboxes:write` scope 嘅帳戶 token：

```yaml
name: Sandbox prebuild
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
jobs:
  prebuild:
    runs-on: ubuntu-latest
    steps:
      - uses: jdx/mise-action@v2
        with:
          mise_toml: |
            [tools]
            tuist = "latest"
      - run: tuist sandbox prebuilds create ${{ github.repository }} --account my-account --xcode 27.2 --wait
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```

喺 GitLab CI 上，使用 `$CI_SERVER_HOST/$CI_PROJECT_PATH` 命名專案，並喺預設分支執行 job，例如從排程 pipeline 執行：

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

將 `TUIST_TOKEN` 設定為 masked CI/CD 變數。喺 Buildkite 上，傳遞 pipeline 嘅儲存庫 URL，呢個方法適用於 GitHub 同 GitLab 上嘅儲存庫：

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds` 同 `tuist sandbox create --repository` 需要 Tuist 4.220 或更新版本。命名 GitLab 專案或 clone URL（如呢啲 GitLab CI 同 Buildkite 範例）需要 Tuist 4.221 或更新版本。帳戶成員同具有 `account:sandboxes:write` 權限範圍嘅帳戶 token 可以喺任何地方啟動 prebuild：

| 邊度 | 點樣 |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name` 或 `gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | `POST /api/accounts/<account>/sandboxes/prebuilds` 配合 `{"repository": "owner/name", "platform": "darwin"}`（或 GitLab 嘅 `<host>/<path>`），並可選擇性加入 `"xcode_version"` 同 `"os_version"` |
| MCP | `create_prebuild` |

如果冇指定 Xcode 或 macOS，prebuild 會使用儲存庫 [鎖定](#repository-toolchain)，或當沒有固定版本時的預設 Xcode。明確的 prebuild 即使最新的一個是新的，或在過去一小時內有失敗，仍會運行。當相同腳本和映像檔的 prebuild 運行時，它會以 `409` 和 `prebuild_in_progress` 代碼回應。請在以下位置追蹤 prebuild 及其腳本輸出： **Sandboxes → Prebuilds**, `tuist sandbox prebuilds list` 和 `show <id>`，或 `GET /api/accounts/<account>/sandboxes/prebuilds/<id>`.

### 排程 Prebuild {#prebuild-schedule}

如果想 Tuist 自動保持 prebuild 最新，請開啟連接咗該儲存庫嘅 project 設定，然後選擇 **Sandbox prebuilds** 排程：每 6 小時、每日或每週。當 Mac 用於該儲存庫時，一旦最新嘅 prebuild 達到指定時間且預設分支有更新，Tuist 就會執行新嘅 prebuild。儲存庫所 [鎖定](#repository-toolchain) 嘅 Xcode 同 macOS prebuild 會喺帳戶使用任何 Mac 時保持最新；其他 Xcode 嘅 prebuild 只喺 Mac 使用該儲存庫同 image 時更新。排程預設為關閉，因為每個 prebuild 都會計費；當帳戶有多個 project 連接咗該儲存庫時，會套用最頻密嘅排程。 **Sandboxes → Prebuilds** 會顯示每個儲存庫嘅排程，並連結到設定該排程嘅 project。

擁有 project 更新權限嘅用戶同 agent 都可以透過以下方式更改排程：

| 介面 | 每日排程 |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project` 並附上 `{"sandbox_prebuild_interval_hours": 24}` |
| MCP | `update_project` 配合 `account_handle`, `project_handle`，以及 `sandbox_prebuild_interval_hours: 24` |

使用 `6` 代表每六小時，`24` 代表每天，`168` 代表每週，或 `0` 停用排程重建。省略該欄位則排程保持不變。排程適用於已連接 repository 的 Linux 和 macOS prebuild。透過 API 的 project 回應或 MCP 的 `get_project` 讀取它；停用的排程會返回 `null`。排程 prebuild 會產生一般的 sandbox 使用費用。

如果帳戶在 24 小時內冇建立或啟用 Mac，自動 macOS prebuild 會暫停，並喺恢復使用 Mac 時重新符合資格。Linux sandbox 使用唔會保持 macOS 排程活躍。Prebuild worker 同遠端執行唔計入 sandbox 使用量，所以 prebuild 無法保持自己嘅排程運行。Linux prebuild 係喺使用 sandbox 時按需觸發，而唔係透過背景排程。明確嘅 prebuild 請求（包括 CI job）無論是否閒置都會繼續執行；請單獨停用該啲 CI job 以停止計費。

### 鎖定 Xcode 同 macOS {#repository-toolchain}

儲存庫嘅 Mac 開機所用嘅每個 Xcode 同 macOS 都有自己嘅 prebuild。要將某個組合鎖定為儲存庫嘅預設，請將佢加入同一個表格：

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode` 是準確的 [Xcode](#xcode) 版本，而 `os` 是 [macOS 版本](#macos-version)，`xcode_version` 和 `os_version` 所採用的值。兩者皆可省略：沒有 `xcode` 時 Mac 會開機預設的 Xcode，沒有 `os` 時則使用 Xcode 映像檔運行的 macOS。

- **為儲存庫建立但冇指定 Xcode 或 macOS 嘅 Mac 會開機鎖定嘅組合**, 沒有指定版本而啟動的 prebuild 也是如此，例如 `tuist sandbox prebuilds create owner/name`.
- **指定咗自己 Xcode 或 macOS 嘅 Mac 會使用該版本。** 如果該組合有 prebuild，佢會從中開機；否則會喺第一個指令前自行執行 prebuild script。
- **Tuist 冇提供嘅配對會被拒絕**, 而唔係開機其他 toolchain：為儲存庫建立 Mac 或 prebuild 會失敗，並顯示你可以選擇嘅組合，直到鎖定嘅組合更改為止。

Repository 的 `[sandbox.macos]` 設定會取代該 repository 的 Claude Code 環境的 <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">macOS 設定腳本</.localized_link>。Prebuild 使用一般的 macOS sandbox 分鐘數。

## Linux 同 macOS {#platforms}

**Linux** 沙盒運行 Ubuntu 24.04。每個 Linux 沙盒配備 16 個 vCPU，並會使用所在機器的閒置核心進行突發處理，因此其規格決定了記憶體：

- 2 GiB RAM (`--vcpus 1 --memory-gb 2`)
- 4 GiB RAM (`--vcpus 2 --memory-gb 4`，預設)
- 8 GiB RAM (`--vcpus 4 --memory-gb 8`)
- 16 GiB RAM (`--vcpus 8 --memory-gb 16`)
- 32 GiB RAM (`--vcpus 16 --memory-gb 32`)
- 44 GiB RAM (`--vcpus 16 --memory-gb 44`)

**macOS** 沙盒運行於配備 Xcode 的 Apple Silicon 上：

- 8 vCPU、8 GiB RAM (預設)
- 8 vCPU、16 GiB RAM
- 8 vCPU、24 GiB RAM

### 保證 CPU {#guaranteed-cpu}

每個 Linux 沙盒每 GiB 記憶體保證有 0.25 個 vCPU（例如 8 GiB 對應 2 個 vCPU），並會使用機器上所有閒置的核心，最多達 16 個 vCPU。這很適合 Agent，因為它們大部分時間在等待，然後突發性地進行編譯。當編譯需要在繁忙的機器上獲得更穩定的 CPU 時，可以在建立沙盒時保證 1、2、4 或 8 個 vCPU；它會取得該保證值與記憶體保證值中的較大者：

| 邊度 | 點樣 |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| API 同 MCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **保證值是下限，而非上限。** 擁有 4 個保證 vCPU 的沙盒在核心閒置時仍可突增至 16 個。在資源競爭時，每個沙盒會按其保證比例獲得 CPU。
- **計費時以此為最低標準。** 運行中的沙盒按其使用的 CPU 計費，但絕不會低於其保證值。
- **沙盒在其生命週期內保持保證值不變。** 若要更改，請建立新沙盒。
- **macOS 沙盒始終擁有其完整規格**, 因此不需要設定保證值。

### 記憶體突發 {#memory-bursting}

Linux sandbox 嘅 shape 係其保證可用嘅記憶體。當 process 需要更多記憶體時，只要機器有足夠空間，sandbox 就會擴展至最多 16 GiB，並喺突發結束後約 25 秒內將記憶體歸還給機器。你無法自行設定呢個上限。

- **計費會以 shape 嘅記憶體同實際使用嘅記憶體兩者中較大嘅為準**, 計算方式為 VM 實際持有嘅記憶體。閒置嘅檔案快取會優先被清除，因此唔會計費。
- **執行中嘅 command 永遠唔會被暫停或終止以騰出空間。** 當機器記憶體不足時，實際使用量超過其 shape 嘅閒置 sandbox 會優先被暫停。
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### 選擇 Xcode {#xcode}

每個 macOS sandbox 都會喺一個 macOS 版本上運行一個 Xcode，呢個係你喺建立佢時選擇嘅。Sandbox 提供同 <.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link> 一樣嘅映像，具有相同嘅預設值，而且 sandbox 會啟動 runner profile 使用嗰個 Xcode 同版本運行嘅映像，所以 agent 會使用同你嘅 CI 一樣嘅工具鏈同模擬器嚟構建：

{{runner_macos_releases_table}}

使用 `xcode_version` 選擇 (CLI 中的 `--xcode`)，使用精確版本，如同 runner 設定檔一樣：

| 邊度 | 點樣 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| API 同 MCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Amp 的 Tuist Mac 外掛程式 | 使用 `xcode` 的 `tuist_mac_start` |
| Amp orbs | orb 類型 `macos-xcode-26-1-1` (請參閱 <.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link>) |
| Claude Code 同 Claude Managed Agents | `xcode_version` 喺環境，或者每個 Managed Agents 工作階段 (見 <.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>) |
| Gemini Managed Agents | 環境上嘅 `xcode_version`（請參閱 <.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link>) |

- **冇指定版本**, Mac 會獲取預設版本上嘅預設 Xcode，就好似 runner profile 咁，或者獲取佢個 repo 嘅 Xcode [鎖定](#repository-toolchain) 喺為其建立時。
- **Tuist 冇提供嘅版本會被拒絕**, 錯誤訊息會列出你可以選擇嘅版本，等你知道而家有邊啲版本可用。
- **Tuist 唔會讀取你 repo 嘅 `.xcode-version`.** 你或者請求 Mac 嘅 agent 會選擇版本，或者 repo 會將其鎖定喺佅 [`tuist.toml`](#repository-toolchain)。MCP 工具同 Tuist Mac 插件會指示 agent 配合專案鎖定嘅版本。
- **Sandbox 會終生保留其 Xcode。** 要用另一個 Xcode 建置，就建立一個新 sandbox。`xcodebuild -version` 會顯示部 Mac 運行邊個 Xcode。

### 選擇 macOS 版本 {#macos-version}

一個 Xcode 可以喺多過一個 macOS 版本上提供，所以單靠 Xcode 決定唔到部 Mac 運行邊個 macOS。請用 `os_version` 選擇版本 (`--os` 喺 CLI 入面)，命名方式同 runner profiles 一樣，例如 `macos-26` 代表 macOS 26 Tahoe，或者 `macos-27` 代表 macOS 27 Golden Gate：

| 邊度 | 點樣 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| API 同 MCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| Repo 嘅 Mac 同 prebuild | `os` 喺佅 [`tuist.toml`](#repository-toolchain) |

- **冇指定發行版**, Mac 會喺提供嗰個 Xcode 時運行預設版本，否則就會運行唯一提供嗰個 Xcode 嘅版本。
- **Tuist 冇提供嘅配對會被拒絕**, 而錯誤會列出每個版本同佢運行嘅 Xcode，就好似 [上面嘅表格](#xcode) 咁。
- **Sandbox 會終生保留其 macOS。** `sw_vers` 會顯示部 Mac 運行邊個版本。

## 限制網絡存取 {#egress}

Linux sandbox 預設可以連接互聯網。要限制佢可以連接嘅範圍，可以為佢設定一個出口白名單：IPv4 地址或 CIDR，以及域名。空白名單只允許 Tuist。其他所有連接都會被拒絕，並有 [幾個限制](#egress-limits) 需要留意。

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 建立帶有允許清單的沙盒 | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24`，或 `--no-internet` | `POST .../sandboxes` 並設定 `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}`，或 `"egress": {}` | `create_sandbox` 並設定 `egress` |
| 更改沙盒的允許清單 | `tuist sandbox egress set <sandbox-id> --allow github.com`（或 `--no-internet`）) | `PUT .../sandboxes/{sandbox_id}/egress` 並設定 `{"egress": {...}}` | `update_sandbox_egress` |
| 開放沙盒連接互聯網 | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | `update_sandbox_egress` 並設定 `egress: null` |
| 查看已連線的目標 | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

在儀表板中， **沙盒 → 網絡** 涵蓋帳戶中所有帶有允許清單的沙盒，日期範圍最長可達 30 天。其 **概覽** 分頁以圖表顯示隨時間變化的連線嘗試結果（已封鎖、將會封鎖或已允許），位於帳戶的 [政策](#egress-policies)上方。其 **連線目標** 分頁列出每個目的地，每頁 25 個，每個目的地都顯示其所有結果（已封鎖、將會封鎖或已允許）嘅嘗試記錄，以及背後嘅沙盒，你可以搜尋、按結果篩選同排序。目的地頁面會以圖表顯示其按結果分類嘅嘗試記錄，並列出到達該目的地嘅沙盒，如果係名稱，仲會列出佢哋連接嘅位址同端口 **網絡** 分頁顯示沙盒嘅允許清單同流量日誌，按最新時間排序，你可以搜尋、按結果同類型篩選同排序。每一行代表一次查詢或一次連接。如果沙盒喺 15 秒內進行數百次操作，重複嘅部分會合併成一行，並標記計算次數，例如 **×40**. 要更改允許清單，請使用 CLI、API 或 MCP。

- **網域可以係完整名稱，或者係 `*.` 加上網域。** `api.github.com` 只允許該名稱。`*.githubusercontent.com` 允許 `githubusercontent.com` 及其子域名，例如 `raw.githubusercontent.com`。Sandbox 嘅主機檢查每個連接請求嘅網站，並自行連接該網站，因此獲允許嘅域名唔會開啟共用同一地址嘅其他網站。域名會開啟 port 443 嘅 HTTPS 同 port 80 嘅 HTTP。HTTP/3 會被拒絕，所以客戶端會改用 TCP 上嘅 HTTPS。
- **地址或 CIDR 會開放該處嘅所有內容。** Tuist 唔會檢查連接佢嘅請求係針對邊個網站，所以當同一個地址提供多個網站時，建議使用域名。
- **其他名稱同地址都會被拒絕。** 連接其他地址或網站會立即失敗，而查詢其他名稱會返回該名稱不存在嘅結果，因此該名稱永遠唔會離開主機。
- **Tuist 繼續正常運作** Sandbox 永遠可以連接 Tuist 伺服器同你帳戶嘅快取，因此無論允許清單點設定，`tuist` 指令同 Tuist 快取都會正常運作。 [Port URL](#https-ports) 同 [SSH](#ssh) 透過主機而非網絡連接 sandbox，所以佢哋亦會繼續正常運作。
- **更改會即時生效。** 運行中嘅 sandbox 會喺幾秒內取得新的白名單，並中斷所有不再獲允許嘅目的地嘅現有連接。如果之前冇白名單，或者只係觀察模式，所有網頁連接都會關閉並重新連接。暫停或封存嘅 sandbox 會喺恢復時取得白名單。白名單會喺暫停、恢復同封存期間保留。
- **[快照](#snapshots) 繼承允許清單。** 從快照建立的沙盒會繼承快照建立時該沙盒的允許清單，而從快照建立時無法傳入自訂的允許清單。
- **僅限 IPv4** Sandbox 冇 IPv6 位址。允許清單最多可容納 500 個項目。
- **更改沙盒嘅允許清單或者讀取佢嘅流量記錄，需要同喺入面執行指令一樣嘅存取權限。** 請參閱 [存取](#security-access). Network 頁面仍然會向每位成員顯示帳戶嘅目的地，以及到達過嗰啲目的地嘅沙盒。
- **一個帳戶每分鐘最多可以進行 60 次變更** 到佢啲沙盒嘅允許清單同埋佢嘅 [政策](#egress-policies) 一齊計算，每日總共 50 MB，只有非常長嘅允許清單先會達到呢個上限。超過上限後，變更會收到 `rate_limited` 錯誤，並附帶需要等待嘅時間。
- **macOS sandbox 暫時未支援允許清單。**

### 白名單無法阻止嘅情況 {#egress-limits}

Tuist 會讀取連接請求嘅網站名稱，但唔會解密後續內容。呢樣會留下幾種方法令代碼可以將數據傳出：

- **透過獲允許嘅網站。** 能夠連接 `github.com` 嘅代碼，可以 push 到任何佢有憑證嘅 repository。
- **喺獲允許嘅網站背後。** 有啲內容分發網絡會喺請求另一個網站嘅連接上，傳送對佢哋其中一個網站嘅加密請求。好多時佢哋會拒絕，但呢個取決於佢哋。
- **傳送到獲允許嘅地址或 CIDR 上嘅任何內容。**

無論白名單點樣，都要將代碼唔應該有嘅機密保留喺 sandbox 之外。

### 在觀察模式下建立允許清單 {#egress-observe}

套件管理工具和建構工具連線的主機比你想像中多，例如套件庫及其 CDN。觀察模式可以找出這些主機：沙盒保持互聯網連線，而其日誌會標記允許清單原本會封鎖的連線。

1. 使用 `--egress-observe` 建立沙盒（API 和 MCP：在 `egress` 中設定 `"mode": "observe"`），並搭配允許清單或 `--no-internet`。或者使用 `tuist sandbox egress set <sandbox-id> --observe` 切換運行中的沙盒.
2. 執行工作一次。
3. 執行 `tuist sandbox egress log <sandbox-id>`。它會列出沙盒查詢的每個名稱及連線的每個位址，標記為 `allowed`、, `would block` 或 `denied`，並印出 `tuist sandbox egress set` 指令以強制執行佢所到達嘅所有目標。API 同 MCP 會以 `suggested_egress` 回應.

- **日誌記錄連線，而非其內容。** 它保留名稱或位址、端口、協議、裁決及計數，絕不記錄傳送的內容。
- **日誌涵蓋帶有允許清單的沙盒，**, 無論是已強制執行或已觀察，並保留 30 天。查詢和連線會在發生後約 15 秒顯示。

### 將允許清單重用為政策 {#egress-policies}

策略係一個有名稱嘅允許清單，你帳戶入面嘅任何 Linux 沙盒都可以使用，例如你嘅 CI 工作需要嘅主機清單 `ci-github`。你可以將其中一個策略設為帳戶預設值，Linux 沙盒會自動套用，除非建立時指定咗其他策略或者自己嘅允許清單。Claude、Gemini 同 Devin 工作階段嘅 Linux 沙盒，以及 Amp orbs 都會套用預設值，除非你 [為該代理選擇另一個策略](#egress-agents).

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 列出政策 | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| 建立政策 | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | `POST .../sandboxes/egress-policies` 並設定 `name`, `egress` 同 `default` | `create_sandbox_egress_policy` |
| 更改政策 | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| 刪除政策 | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| 使用政策建立沙盒 | `tuist sandbox create --egress-policy ci-github` | 使用 `"egress_policy": "ci-github"` 呼叫 `POST .../sandboxes` | 使用 `egress_policy` 呼叫 `create_sandbox` |
| 將沙盒切換至政策 | `tuist sandbox egress set <sandbox-id> --policy ci-github` | 使用 `{"egress_policy": "ci-github"}` 呼叫 `PUT .../sandboxes/{sandbox_id}/egress` | 使用 `egress_policy` 呼叫 `update_sandbox_egress` |

在儀表板中， **沙盒 → 網絡** 列出政策，管理員可以喺度建立、編輯同刪除 **網絡** 分頁顯示沙盒所遵循嘅政策。

- **沙盒喺套用政策時會複製相關規則。** 編輯政策只會影響之後建立或切換至該政策嘅沙盒，因此進行中嘅工作唔會受到影響。刪除政策會令曾經使用該政策嘅沙盒保留原有規則。
- **快照會跟隨政策。** 由跟隨政策嘅沙盒快照建立嘅沙盒，會喺建立時獲取該政策嘅現有規則，或者喺政策刪除後獲取快照嘅副本規則。
- **沙盒自有嘅規則會解除呢個關聯。** 直接變更沙盒嘅允許清單，即係話佢唔再跟隨任何政策。
- **只有管理員可以建立、變更同刪除政策。** 成員可以列出政策並將佢哋套用到自己嘅沙盒。名稱只能使用小寫字母、數字同連字號，每個帳戶最多可以儲存 100 個政策。
- **`"egress": null` 會保留互聯網** 喺 API 建立沙盒時，即使帳戶設有預設政策亦然。macOS 沙盒唔會跟隨預設政策。

### 代理工作階段嘅策略 {#egress-agents}

你連接嘅每個代理都可以為其新工作階段嘅 Linux 沙盒設定專屬策略。管理員可以喺 **設定 → 整合**, 每個 Claude 或 Gemini 環境旁邊、Devin 下方，或者 Amp 嘅 orb provider 下方設定。對於 Claude Code 環境，請使用 `PATCH .../sandboxes/agent-environments/{agent_environment_id}` 設定 `egress_policy_id`。如果代理冇自己嘅策略，或者你刪除咗佢嘅策略，就會使用帳戶預設值。

無論策略點樣設定，工作階段都可以連接 Tuist 同其代理需要嘅主機：

| 代理 | 永遠允許 |
| --- | --- |
| Claude Code | `api.anthropic.com`，同時亦會承載佢嘅 Git 流量 |
| Claude Managed Agents | `api.anthropic.com`，如果工作階段指定咗 GitHub repository 就會包括 `github.com` |
| Gemini Managed Agents | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai` 同 Devin 分配畀工作階段嘅 gateway |
| Amp orbs | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` 同 `github.com` |

- **`github.com` 代表整個 GitHub**, 唔單止係工作階段嘅 repository，所以能夠連接佢嘅代理都可以 push 去佢有憑證嘅 repository。
- **其他所有內容都必須包含喺策略入面**, 例如套件註冊表或者其他 Git 主機。使用 [觀察模式](#egress-observe) 嚟了解你嘅工作階段會連接咩，然後先至強制執行策略。
- **Devin 可以設定自己嘅策略。** 工作階段嘅 <.localized_link href="/guides/features/sandboxes/devin#network-policy">Devin 網絡策略</.localized_link> 會取代你嘅設定。
- **現有工作階段會保留佢哋嘅規則。** 新選擇只會套用於之後啟動嘅工作階段。準備 repository snapshot 嘅設定腳本同預先建構會喺冇策略嘅情況下運行。

## 持久沙盒 {#persistent}

持久沙盒係你保留嘅 Linux 機器：佢冇使用期限，閒置時會休眠，再次使用時就會喚醒。你可以用嚟做長期使用嘅開發機，或者係會喺數日內返回同一部機器嘅 agent，例如 <.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>。.

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 建立一個 | `tuist sandbox create --persistent` | `POST /api/accounts/{account_handle}/sandboxes` 並帶上 `{"persistent": true}` | `create_sandbox` 並設定 `persistent: true` |
| 休眠一個月後刪除 | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | `create_sandbox` 並設定 `persistent: true, retention_days: 30` |
| 運行允許佢休眠嘅伺服器 | `tuist sandbox exec <sandbox-id> --background -- <command>` | 用 `{"background": true}` 執行 `POST .../sandboxes/{sandbox_id}/commands` | 用 `background: true` 執行 `start_sandbox_command` |
| 開啟 URL 時喚醒佢 | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | 用 `wake: true` 執行 `expose_sandbox_port` |

- **閒置時會休眠** 冇任何指令、exec 或 SSH session 運行時，佢會同其他沙盒一樣暫停。暫停幾個鐘後，佢嘅檔案，同埋可以儲存嘅記憶體，都會搬去 object storage，所以休眠期間唔會佔用主機嘅磁碟。
- **任何指令都會喚醒佢** 暫停嘅沙盒會喺一秒內恢復。休眠喺 storage 嘅沙盒會喺任何有空間嘅主機上還原，中位數大約 15 秒，90 百分位數大約 45 秒；如果記憶體有儲存，佢會保留運行中嘅程序，否則就會連同檔案一齊開機。
- **背景命令唔會阻止佢休眠** 用 `background: true` 啟動長期運行伺服器，例如開發伺服器或 agent 伺服器：佢冇超時，唔會喺 24 小時限制時被取消，亦唔會阻止 sandbox 休眠。佢嘅程序會同 sandbox 一齊休眠，並喺喚醒時繼續運行，前提係佢嘅記憶體已儲存。佢唔會獲取 Tuist 憑證，所以唔可以使用你帳戶嘅快取。背景命令僅適用於持久 sandbox，並且唔接受 `timeout_ms`.
- **公開嘅端口可以喚醒佢** 用 `wake=true` 公開端口，對其 URL 嘅請求會喚醒 sandbox，而唔係回覆佢處於休眠狀態；請求會等待，直到 sandbox 恢復或還原。將佢同背景命令配對，確保 sandbox 喚醒時應用程式正在運行。任何可以存取該 URL 嘅人都可以喚醒 sandbox，包括當端口公開時互聯網上嘅任何人，而你需要為佢運行嘅時間付費。
- **唔會因為唔活躍而被刪除**, 只有當你刪除佢或你嘅帳戶時先會刪除，除非你喺建立時設定咗 `retention_days`：咁佢就會喺休眠咗指定日數而冇被喚醒後刪除。如果發生錯誤，依然會喺 30 日後刪除。
- **每次最多運行 24 小時** 如果持久沙盒連續運行 24 小時而冇暫停，佢嘅指令會被取消，並同檔案一齊暫停，就好似 Amp Orb 咁；下一個指令就會喚醒佢。
- **一星期冇用嘅沙盒會休眠喺更遠嘅地方** 休眠七日後，佢嘅封存會搬去有冗餘副本嘅 object storage，喚醒佢可能會耐少少。
- **佢冇使用期限**, 所以唔需要設定 `lifetime_seconds`，亦冇嘢需要延長。指令會保留自己嘅逾時設定。
- **僅限 Linux** Mac 嘅記憶體只能喺儲存佢嘅主機上還原，所以 macOS 沙盒會保留佢哋嘅使用期限。
- **休眠時需支付儲存費用** 請參閱 [收費](#pricing).

## 快照 {#snapshots}

快照會儲存 sandbox 嘅檔案，所以你可以建立以佢哋開始嘅新 sandbox：設定一次 project，然後俾每個 agent 任務一個全新嘅副本。佢儲存嘅係 sandbox 嘅磁碟，而唔係記憶體，所以新 sandbox 入面嘅程序會重新開始。

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 將 sandbox 快照 | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`，可選用 `name` 同 `expires_in_seconds` | `create_sandbox_snapshot` |
| 從快照建立 sandbox | `tuist sandbox create --snapshot <snapshot-id>` | `POST /api/accounts/{account_handle}/sandboxes` 並帶有 `{"snapshot_id": "<id>"}` | 使用 `snapshot_id` 嘅 `create_sandbox` |
| 列出或顯示快照 | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| 刪除快照 | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **Sandbox 會繼續運行。** 運行中嘅 Linux sandbox 會喺儲存磁碟時短暫暫停，而佢嘅程序會繼續運行。運行中嘅 Mac 會重新啟動，所以佢嘅程序會停止。
- **快照會儲存喺執行沙盒嘅主機上。** 當該主機磁碟空間不足時，伺服器會花最多 25 秒清理空間。如果主機依然冇足夠空間，請求會因 `host_disk_full` 而失敗，沙盒狀態保持不變。請等幾分鐘後再試。
- **新嘅 sandbox 會運行快照嘅平台、映像檔、磁碟大小同 [出口允許清單](#egress).** 你仍然可以選擇佢嘅規格同生命週期。
- **從快照建立嘅沙盒必定包含其所有檔案。** 快照嘅狀態會維持喺 `saving`，直到上傳至儲存空間（通常需時幾分鐘），而當任何主機都可以還原該快照時，狀態就會變為 `ready`。喺 `saving` 期間，只有儲存該快照嘅主機先可以還原佢：如果該主機空間不足，建立請求會等待最多 25 秒，然後以 `snapshot_host_busy` 錯誤失敗。喺從新快照建立多個沙盒之前，請先等待狀態變為 `ready`。任何其他失敗都會回傳 `snapshot_restore_failed`。兩者均唔會喺原位建立空沙盒。
- **快照預設會保留一個星期。** 設定 `expires_in_seconds` 可以將保留時間設為一個鐘到 30 日。一個帳戶最多可以儲存 20 個快照。
- **只有你用 CLI、API 或 MCP 建立嘅 sandbox 先可以被快照**, 由可以喺入面執行指令嘅人進行。從快照建立 sandbox 遵循同進入佢所取自嘅 sandbox 入面一樣嘅規則，包括 [僅限建立者存取](#creator-only).

## 收費 {#pricing}

沙盒運行時需要付費。暫停同封存嘅沙盒係免費嘅，佢哋嘅磁碟都係免費，除咗 [持久沙盒](#persistent) 休眠喺 storage 嘅情況。Snapshot 暫時免費。

- **macOS**: $每分鐘 0.05，同 macOS runner 分鐘收費一樣，無論 sandbox 規格。一部 Mac 最多托管兩個 sandbox，所以較細規格嘅收費相同。
- **Linux**: 按 Linux runner 費率表收費，每 vCPU 小時 $0.048 加每 GiB 小時記憶體 $0.006。Linux sandbox 按實際使用嘅 CPU 計費，但絕不會少於其 [保證](#guaranteed-cpu)，以及其規格嘅記憶體，如果佅 VM 有更多記憶體就收更多。2 vCPU / 8 GiB 一小時嘅費用同 2 vCPU / 8 GB Linux runner 一小時一樣，即 $0.144。
- **<.localized_link href="/guides/features/simulators">雲端模擬器與模擬器</.localized_link>**: $每個 iOS 模擬器或 Android 模擬器每分鐘收費 0.02，由啟動至刪除為止。運行佢嘅 Mac 或 Linux 機器唔會計費。每分鐘 iOS 模擬器會消耗 0.4 分鐘免費 macOS 時間，所以 100 分鐘免費 macOS 時間可以涵蓋 250 分鐘模擬器時間；而模擬器每分鐘就按實際價值消耗免費 Linux 時間。使用量頁面會喺獨立卡片顯示模擬器。
- **持久沙盒儲存**: 你嘅 [持久沙盒](#persistent) 休眠喺 storage 嘅封存總共免費 10 GiB，之後按儲存大小計算，剩餘部分每 GiB-month 收費 $0.03。兩個 20 GiB 嘅休眠沙盒保留成個月，費用為 (40 − 10) × $0.03 = $0.90。

Sandbox 會共用你帳戶每月免費嘅 <.localized_link href="/guides/features/runners">runner</.localized_link> 分鐘，即 100 分鐘 macOS 同 2,500 分鐘 Linux。Mac 分鐘會消耗一分鐘免費 macOS 時間。Linux 用量會按其價值消耗免費 Linux 分鐘，每分鐘 $0.0024。Sandbox 用量會以 runner 運算顯示喺你嘅帳單上，帳戶入面嘅「用量」頁面會逐月顯示。

當免費帳戶用完額度後，Tuist 會喺下一次用量檢查時取消執行中嘅指令，並暫停佢嘅 sandbox。暫停嘅 sandbox 會如常保留 [保留期](#security-retention)。你可以喺下個月或升級後重新建立同恢復 sandbox。

喺 tuist.dev，免費額度為每人一個：每位已驗證嘅 Amp 創作者每個 UTC 曆月可喺一個 Tuist 帳戶免費執行 Orb，即係當月首次執行 Orb 嘅帳戶。佢哋喺當月任何其他免費帳戶上執行嘅 Orb 都會被暫停，且無法建立或恢復。付費帳戶及生效中嘅 runner 試用不受此限。如需使用其他帳戶，請將其升級或聯絡支援團隊進行計費審查。

每個帳戶每分鐘最多可以建立 10 個 sandbox。 [聯絡](mailto:contact@tuist.dev) 當你需要更高嘅限額時。

## 限制每位成員嘅 sandbox 數量 {#member-limit}

你機構嘅 sandbox 限制會將所有成員嘅總量封頂。為咗防止單一成員用完所有額度，機構管理員亦可以限制每位成員同時運行嘅 sandbox 數量：

- **儀表板**: 設定 → Sandboxes。啟用 **限制每位成員可同時運行嘅 sandbox 數量**, 輸入數目並儲存。
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings` 會顯示目前嘅設定。
- **API 同 MCP**: 使用 `PATCH /api/accounts/{account_handle}/sandboxes/settings` 並設定 `member_limit_enabled` 同 `running_sandboxes_per_member`，或者使用 `update_sandbox_settings` 工具。

限額會將 Linux 沙盒同 Mac 沙盒合併計算。暫停同歸檔嘅沙盒唔會計入限額，所以達到限額嘅成員可以暫停或刪除一個沙盒嚟啟動另一個。沙盒會計入建立佢嘅成員限額，無論係透過 dashboard、CLI、API 或 MCP、Tuist 為佢啟動嘅 agent session，定係已驗證 email 同佢帳戶匹配嘅 Amp Orb。Amp 會喺 Orb 啟動大約一分鐘後先至話畀 Tuist 知邊個啟動咗佢，所以在此之前，仲未知建立者嘅 Orb 會共用同一個成員嘅限額；無法啟動嘅 Orb 會等待空間，就好似達到組織限額時一樣。用帳戶 token 建立嘅沙盒同 Claude Code sessions 無法綁定到特定成員，所以只會套用組織限額。達到限額嘅成員會收到 `member_limit` 錯誤。關閉限額會保留該數值供下次使用。

呢個限制係封頂每位成員可以同時運行幾多個 sandbox。佢並唔會封頂每月嘅開支，你嘅組織會以單一帳戶統一付款。

## 將 Sandbox 存取權限限制為建立者 {#creator-only}

預設情況下，組織內任何成員都可以喺任何 Sandbox 入面執行指令。組織管理員可以將此權限限制為每個 Sandbox 嘅建立者：

- **儀表板**: 設定 → Sandboxes。啟用 **將 Sandbox 存取權限限制為建立者**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **API 同 MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` 配合 `creator_only_access`，或者使用 `update_sandbox_settings` 工具。

開啟呢個設定後，只有建立沙盒嘅人先可以喺入面執行指令、讀寫檔案、轉發或公開連接埠、開啟終端機、使用模擬器，以及更改佢嘅 [允許清單](#egress) 或者讀取佢嘅流量記錄，無論係透過 CLI、API 定係 MCP 都一樣。呢個限制亦包括管理員：成員同管理員仍然可以列出、查看、暫停、恢復、封存同刪除所有沙盒，但係無法進入其他人建立嘅沙盒內部。用帳戶 token 建立嘅沙盒，只能用同一個 token 進入。喺記錄 token 之前建立嘅沙盒，以及由 Amp orb 或 Claude Code 工作階段用自己嘅憑證建立嘅沙盒，因為無指定建立者，所以喺設定開啟期間無人可以進入佢哋內部。為整合服務嘅沙盒會保留佢哋自己嘅規則：只有管理員可以進入佢哋內部。被拒絕嘅請求會收到 `forbidden` 錯誤。

## 評估設定時間同總成本 {#measure-value}

由一個 repository 同佢正常嘅 build 或 test 指令開始。比較同一個 commit、toolchain、機器配置同指令喺進行一項改動前後嘅表現，例如啟用兼容嘅 shared cache 或準備一個 [準備好嘅 Mac](#ready-macs)。請分開記錄以下情況：

- **冇 repository snapshot 嘅新 sandbox：** 由請求到首次成功 build 嘅時間，包括等待容量、開機、checkout、設定同編譯。
- **配有相符 repository snapshot 嘅新 Mac：** 同樣嘅端到端時間，加上 snapshot commit 同準備成本。如果缺少 snapshot，則會改行首次使用路徑。
- **恢復嘅 session：** 由恢復到成功 build 嘅時間，保留咗檔案同 build 產物。呢個唔係冷啟動嘅結果。
- **現有 session 中嘅原始碼變更：** 代表性編輯後嘅同步同 build 時間，並記錄觀察到嘅快取命中、未命中同傳輸（如有）。

重複每個案例並報告樣本數、中位數同觀察到嘅最慢時間，記錄中需包括失敗同容量拒絕。明確保持 snapshot 狀態同快取狀態：保留嘅 build 產物、恢復嘅 snapshot 輸出同遠端快取下載係唔同形式嘅重用。快速嘅重複 build 並唔代表快速嘅首次使用。

比較相同工作負載嘅總費用，包括運行中嘅 sandbox 使用量、prebuilds、快取流量同任何剩餘嘅 CI 費用。請使用 [計費條款](#pricing) 同你帳戶嘅 Usage 頁面；Linux CPU 保證亦係計費下限。暫停嘅 sandbox 唔會產生運行運算費用，但單憑呢點並唔能確立較低嘅總賬單。請保留 <.localized_link href="/guides/features/cache">快取指南</.localized_link> 中特定 build 系統嘅先決條件；Linux 或 macOS VM 並唔代表跨 toolchain 嘅功能對等。

## 安全性 {#security}

### 隔離 {#security-isolation}

- 每個 sandbox 都係獨立嘅虛擬機，擁有專屬 kernel。Sandbox 之間唔會共享檔案系統、記憶體或處理程序，同 CI jobs 亦不會共享。
- Sandbox 運行於 Tuist 管理嘅專屬機器，同 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 使用同一個機群。.
- 沙盒可以存取互聯網，除非你或你帳戶嘅 [預設政策](#egress-policies) 為佢設定 [出口允許清單](#egress)，可以將 Linux sandbox 限制喺你指定嘅地址同域名，或者僅限 Tuist。白名單有 [限制](#egress-limits)，所以對待 agent 從中可以存取嘅內容，應該同對待 CI job 一樣。
- Sandbox 之間無法互相連接，亦無法連接佢哋運行嘅主機或 Tuist 嘅內部服務。

### 加密 {#security-encryption}

- **傳輸中：** 你透過 CLI、API 或 MCP 傳送到 sandbox 或從中接收嘅所有資料，都會經過 TLS 傳輸。
- **磁碟與記憶體：** 喺 Linux 同 macOS 上，sandbox 嘅磁碟同暫停咗嘅 sandbox 嘅記憶體，都存放喺每部機器上嘅加密卷宗。每部機器都有自己嘅金鑰，Tuist 伺服器會喺機器啟動時發放。
- **Linux 封存與快照** 喺上傳前會喺機器上用你帳戶嘅金鑰加密，所以無論儲存喺邊度都會保持加密狀態。
- **macOS 封存與快照** 跟隨儲存空間自身嘅加密設定。同 Linux 一樣，你帳戶專屬嘅金鑰即將推出。
- **整合憑證**, 例如 Amp provider token 或 Claude 或 Gemini 環境金鑰，都會加密儲存，之後唔會再顯示。

如果你嘅帳戶將 artifacts 儲存喺自己嘅 S3 bucket，sandbox 封存都會傳到嗰度，並如上所述加密，同時會套用該 bucket 自身嘅設定。

### 資料保留 {#security-retention}

- **指令記錄** （指令、其工作目錄、狀態同退出代碼）會喺完成後保留 7 日。Tuist 唔會儲存你傳遞畀指令嘅環境變數。
- **指令嘅 stdin、stdout 同 stderr** 會保留喺 sandbox 自己嘅磁碟上，並隨 sandbox 一齊刪除。
- **暫停或發生錯誤達 30 日嘅 sandbox 會被刪除**, 連同佢嘅磁碟同封存。 [持久沙盒](#persistent) 會喺休眠期間一直保留，無論幾耐，直到你刪除佢哋為止；發生錯誤嘅會喺 30 日後刪除。Amp orbs 跟隨 Amp 嘅規則：Linux orbs 會保留直到 Amp 刪除佢哋，而 macOS orbs 會喺 7 日後刪除。
- **快照預設會保留一個星期。** 請參閱 [快照](#snapshots).
- **刪除 sandbox 會一併刪除其磁碟、記憶體同封存。** 用完 sandbox 後請刪除，以便更快清除入面嘅資料。

### 存取 {#security-access}

- Sandbox 屬於帳戶，任何成員都可以使用同管理佢哋，除非管理員 [將存取權限限制為建立者](#creator-only)帳戶 token 需要 `account:sandboxes:write` scope 嚟執行指令或讀取輸出。
- 為整合服務（例如 Amp orb 或 Claude Code 工作階段）提供支援嘅沙盒，會保留該工作階段嘅工作同憑證：成員可以查看、暫停、恢復、封存同刪除佢哋，但只有管理員可以喺入面執行指令、上傳檔案，以及更改佢哋嘅 [允許清單](#egress) 或者讀取佢哋嘅流量記錄。只有管理員可以連接整合服務。來自整合服務嘅工作階段只能到達該整合服務所連接帳戶嘅沙盒。
- 少數擁有基礎設施存取權限嘅 Tuist 工程師，喺運營服務或調查問題時可以存取 sandbox 資料。

如要報告漏洞，請電郵至 [incidents@tuist.dev](mailto:incidents@tuist.dev)如有其他安全問題，請電郵至 [contact@tuist.dev](mailto:contact@tuist.dev).
