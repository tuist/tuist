---
{
  "title": "沙箱",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "供程式碼代理使用的 Linux 與 macOS 虛擬機器。Tuist 沙箱於閒置時暫停，恢復時檔案、建置產物與工具皆完好無缺。"
}
---
# 沙箱 {#sandboxes}

沙箱是一個虛擬機器，程式碼代理在其中執行指令並編輯檔案。每個代理工作階段都會獲得專屬的沙箱，並在整個工作階段期間保留其簽出的程式碼、建置產物與已安裝的工具。當代理閒置時，沙箱會暫停；下一則訊息會從中斷處恢復執行。

沙箱與 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 運行於相同的機群，並緊鄰團隊的<.localized_link href="/guides/features/cache">快取</.localized_link>，因此代理的建置可以使用與 CI 和本機相同的快取產物。

所有 Tuist 帳戶皆可使用 Linux 與 macOS 沙箱。你可以從以下位置使用：

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: 在 Tuist 上執行 Amp 工作區的 orbs，或透過 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 外掛程式</.localized_link> 為任何 Amp 對話提供 Mac 以進行 Xcode 建置.
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: 在 Tuist 上執行 Claude Managed Agents 工作階段與 Claude Code 雲端工作階段（claude.ai、桌面版與行動版應用程式，以及 `claude --cloud`）。
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: 只需連線一次 Devin，其工作階段即可透過 Devin Outposts 在 Tuist 上執行，讓 Devin 在 Mac 上建置並測試你的應用程式。
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: 在 Tuist 的 Linux 或 macOS 環境中，執行 Google 的 Gemini Managed Agents 自託管環境。
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: 將 Mac 或 Linux 沙盒新增為機器，並從任何工作階段中使用。
- **[Tuist CLI](#cli)**: 從終端機建立沙箱並在其中執行指令，或透過 API 從你自己的工具中執行。
- **[SSH](#ssh)**: `ssh tuist.run` 可使用你 Tuist 設定檔中的 SSH 金鑰存取你的沙箱，無需使用 CLI。

## 開始使用 CLI {#cli}

使用 `tuist sandbox` 從終端機建立沙箱並在其中執行指令.

### 1. 登入 {#cli-log-in}

帳號的任何成員都可以建立並管理其沙箱：

```bash
tuist auth login
```

### 2. 建立沙箱 {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

將 `<account-handle>` 替換為擁有該沙箱之帳號的 handle。若從已設定完整 handle 的 Tuist 專案中執行，可省略 `--account`；此時 CLI 會使用該 handle 中的帳號。

這會建立 Linux 沙箱。傳入 `--platform macos` 來使用 Mac。傳入 `--xcode` 並指定版本，例如 `--xcode 26.1.1`，以使用對應版本的 Mac [Xcode](#xcode)的 Mac；這會隱含 `--platform macos`。傳入 `--vcpus` 與 `--memory-gb` 以獲得更大的 [規格](#platforms), `--guaranteed-vcpus` 以確保 Linux 沙箱擁有更多 [CPU](#guaranteed-cpu)，並使用 `--workspace-gb` 配置更大的磁碟。沙箱自建立起可執行兩小時，每次恢復後也會重新計算兩小時；可傳入 `--lifetime-minutes` 設定介於 5 分鐘到 1 天之間的時間。生命週期結束時，正在執行的指令會被取消，沙箱將暫停並封存，同時保留其檔案，因此被遺忘的沙箱不會繼續消耗你帳號的容量。沙箱開始執行後，指令就會回傳並印出其詳細資訊，包含 ID。當所有主機都在忙碌時（例如 CI 作業佔用了共享 Mac），伺服器會等待 25 秒，若仍無可用主機則建立失敗並回傳 `fleet_busy`；可傳入 `--wait-timeout 5m` 持續嘗試最多 5 分鐘（最長 1 小時），原因會大約每分鐘在 stderr 重複顯示一次。

### 3. 執行指令 {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

指令會在沙箱中以 `bash -l` 執行，若沙箱已暫停則會先恢復。`tuist` 會串流輸出其執行過程並回傳指令的退出狀態；Ctrl-C 可在沙箱中取消該指令。傳入 `--cwd`, 視需要使用 `--env NAME=VALUE` 和 `--timeout` (最長六小時)。若未指定 `--timeout`，指令會在一小時後停止；使用 `tuist sandbox extend` 延長 sandbox 時，該期限會延後至 sandbox 的新到期時間，因此你啟動的伺服器會與 sandbox 同步持續執行。因逾時或 sandbox 生命週期結束而停止的指令，會在其輸出的結尾顯示相關訊息。

指令會脫離 `tuist` 獨立執行，因此連線中斷也不會受影響。若要將長時間的建置放入有時間限制的工具呼叫中（例如代理的呼叫），請傳入 `--wait <seconds>`：當時間先到時，`tuist` 會讓指令繼續執行，以狀態碼 75 退出，並印出 `tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …` 指令，該指令可從中斷處繼續輸出並以指令的狀態碼退出。

### 針對你的檢出目錄執行指令 {#cli-run-checkout}

`tuist exec` 會在它為該次執行建立的沙箱中，針對你的本機檢出目錄執行單一指令，讓測試套件或建置在沙箱中執行，無需你手動管理沙箱：

```bash
tuist exec -- npm test
```

參數會完全按照你輸入的方式傳遞，包含引號。若要執行多個指令或管線，請將它們作為單一帶引號的參數傳遞，例如 `tuist exec -- 'npm ci && npm test'`.

它會建立一個 Linux 沙箱（Mac 則使用 `--platform macos`，或使用 `--snapshot` 從 [快照](#snapshots)）啟動），並如同 `tuist sandbox sync` 般將你的 Git 工作樹鏡像至其中，包含未提交與未追蹤的檔案，接著在你執行指令的對應目錄中執行該指令。輸出會串流回傳，且 `tuist` 會以該指令的狀態碼結束。隨後沙箱會被刪除，即使指令失敗或你按下 Ctrl-C 亦同。`--copy-back <path>` 會將指令寫入的檔案或目錄（如測試報告）帶回檢出目錄中的相同路徑，即使在失敗後也會帶回。

在同一個沙箱中重複執行會更快：傳遞 `--keep` 以保留首次執行所建立的沙箱，接著為後續執行傳遞 `--sandbox <id or name>`。每次執行只會同步變更的檔案，且先前執行的建置產物會保留，讓增量建置與測試執行器能從中斷處繼續。`tuist exec` 絕不會刪除你透過 `--sandbox` 指定的沙箱.

### 常見工作 {#cli-tasks}

這些範例假設你處於已設定的 Tuist 專案中。否則，請在每個指令中加入 `--account <account-handle>`。

| 工作 | 指令 |
| --- | --- |
| 列出沙箱 | `tuist sandbox list` |
| 顯示一個 | `tuist sandbox show <id>` |
| 暫停或繼續 | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| 在到期後繼續執行 | `tuist sandbox extend <id> --lifetime-minutes 240` |
| 將本機 Git 工作樹的檔案鏡像到其中 | `tuist sandbox sync <id>` |
| 在專為該次執行建立的沙箱中，針對你的檢出目錄執行指令 | `tuist exec -- <command>` |
| 擷取已啟動的 iOS 模擬器或 macOS 沙箱的整個螢幕畫面 | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| 匯出或匯入檔案 | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| 刪除 | `tuist sandbox delete <id> --yes` |
| 查看使用情況 | `tuist sandbox analytics` |
| 查看此計費週期的費用、點數與已計費金額 | `tuist sandbox usage`，或 `GET /api/accounts/{handle}/sandboxes/usage` |

新增 `--json` 以取得機器可讀的輸出。請參閱 <.localized_link href="/cli/sandbox">CLI 參考文件</.localized_link> 了解所有選項。若要改為從程式碼驅動沙箱，請透過以下方式使用相同的操作： [Tuist API](https://tuist.dev/api/docs) 在 `/api/accounts/{account_handle}/sandboxes` 下，或讓代理透過 <.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link> 使用它們.

無法互動式登入的工具（例如在 macOS 沙箱中建置的代理外掛程式），可以改用具有 `account:sandboxes:write` 範圍的 <.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link> 進行驗證。它可以執行帳戶成員可以執行的所有操作：建立沙箱、在其中執行命令，以及暫停、繼續、封存和刪除它們。整合設定以及在為整合提供服務的沙箱中執行命令，仍由帳戶管理員負責。

### 在瀏覽器中開啟 HTTP 應用程式 {#https-ports}

在已設定 HTTPS sandbox URL 的伺服器上，公開 macOS 或 Linux sandbox 中的 HTTP 連接埠：

```bash
tuist sandbox expose <sandbox-id> 3200
```

該指令會印出一個穩定的 HTTPS URL 並結束。請在瀏覽器中開啟它並登入 Tuist。每位檢視者都需要獲得在該 sandbox 中執行指令的權限；僅複製 URL 並不會授予存取權限。HTTP 串流和 WebSockets 可透過相同的 URL 運作。

分別啟動應用程式並讓其持續執行。公開連接埠並不會啟動它、恢復暫停的沙盒（除了 [持久沙箱](#persistent) 透過 `wake=true` 公開的連接埠），或延長其生命週期：當生命週期結束時，沙盒會暫停，應用程式會停止，而 URL 會顯示發生時間及如何恢復。`tuist sandbox expose` 會在沙盒過期時列印；執行 `tuist sandbox extend` 可讓其繼續執行，或執行 `tuist sandbox port-forward --keep-alive` 可在轉發執行期間延長其生命週期。例如，使用 `tuist sandbox exec` 在前台啟動已安裝的 `serve-sim`，若希望 CLI 返回而指令繼續執行，可使用 `--wait`。保持啟用 serve-sim 自身的遠端存取驗證：使用 `--auth-token` 的版本需要在 HTTPS URL 上包含相符的 `#token=…` 片段。Tuist 會在登入期間保留該片段，並傳遞應用程式的驗證標頭和 Cookie；它不會取代 serve-sim 的驗證。請勿將應用程式機密放在 URL 查詢字串中。

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

撤銷 URL 會讓應用程式繼續執行，拒絕新請求，並在 45 秒內關閉現有串流。再次公開該連接埠會產生不同的 URL。URL 在暫停/繼續後仍然存在，但只有執行中且未過期的沙箱可達。瀏覽器授權最多持續一小時；重新載入以再次登入。登出用於開啟 URL 的 Tuist 工作階段、失去沙箱存取權限，或組織的 SSO/MFA 要求發生變更，也會使其授權失效。串流必須在閘道重新啟動後重新連線；這與可恢復的 CLI TCP 轉發不同。

程式會使用公開連線埠的存取權杖來存取 URL，而非透過登入。`tuist sandbox ports --json` 與 API 會將其作為 `access_token` 回傳，同時回傳的還有 `access_url`，即包含該權杖作為 `tuist_port_token` 查詢參數的 URL。請將權杖透過 `X-Tuist-Port-Token` 標頭傳送，或直接開啟 `access_url`；瀏覽器開啟後會將權杖儲存在 cookie 中一小時。Tuist 會在請求到達你的應用程式前移除該權杖。每個權杖皆屬於列出或公開該連線埠的使用者，且僅在其仍具有沙盒存取權限時有效：若使用者離開組織、存取權限變更為僅限建立者，或訪客授權範圍縮小，權杖會立即失效。透過 OAuth 應用程式、agent 註冊、Amp 工作區連線、Claude Code 環境或工作負載信任政策取得的權杖，在相關授權遭撤銷或中斷連線後也會失效，其中 OAuth 應用程式會在 30 秒內生效。任何擁有該權杖或 `access_url` 的人皆可存取該連線埠，因此請將其視為機密妥善保管。使用 `rotate_token=true` 重新公開連線埠即可撤銷所有權杖；取消公開連線埠同樣會撤銷所有權杖。

若要與任何擁有 URL 的人分享應用程式，且無需登入或使用權杖，請使用 `visibility=public` 公開它。再次使用 `visibility=members` 公開以使其恢復為私人。公開 URL 可被網際網路上的任何人存取，因此請僅在應用程式具備自己的驗證機制或不包含任何私人資料時，才將其設為公開。

Tuist 會拒絕來自其他來源的沙箱 URL 請求，例如其他網站上的腳本或桌面應用程式的視窗。若公開 URL 的客戶端位於其他來源，請使用 `cross_origin=true` 將其公開 (`PUT .../ports/{port}?visibility=public&cross_origin=true`，或在 `expose_sandbox_port` 中設定 `cross_origin: true`）。這些請求隨後會在沒有任何 Tuist 登入或權杖的情況下送達您的應用程式，並由您應用程式自身的 CORS 標頭決定其他來源可讀取的內容。成員 URL 一律不接受此類請求。

使用 `--json` 取得結構化結果。API 提供 `PUT`（包含選用參數 `visibility` 和 `rotate_token` 查詢參數）、`DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}` 以及 `GET .../ports`。MCP 提供 `expose_sandbox_port`, `list_sandbox_ports` 與 `unexpose_sandbox_port`。這些 URL 無法取代 Amp 的入口，也無法嵌入至 iframe 中。不支援 Service Worker。

### 沙箱內的 Tuist {#tuist-in-sandbox}

macOS 沙箱隨附 Tuist CLI。當你的專案透過 mise 固定 Tuist 版本時（`mise.toml` 或 `.tool-versions`), ），`tuist` 會改為執行該版本，並在命令首次需要時安裝它。你使用 `tuist sandbox exec` 啟動的每個命令，都會將 mise 的 shims（`$HOME/.local/share/mise/shims`）放在 `PATH` 的最前面，而映像檔中的 Tuist 放在最後，因此 `tuist` 和你的其他 mise 工具會在你的命令和 Xcode 建置階段中執行，例如 scheme 的 post-actions。每台 Mac 還在 `/opt/tuist/agent-guide.md` 提供了一份給程式碼代理的指南，該指南從其映像檔產生：包含其 Xcode 和模擬器、儲存庫的位置，以及就緒快照包含的內容。在 Mac 上執行的 Claude Code、Codex 和 Amp 會從其指令檔案中找到它。

你使用 `tuist sandbox exec` 啟動的每個命令也會獲得 Tuist runner 所擁有的內容，因此沙箱中的建置會使用你帳戶的 <.localized_link href="/guides/features/cache">快取</.localized_link>，而無需你傳遞憑證：

- `TUIST_URL`，以及在沙箱主機可達的地方（例如在 macOS 上），同一機架中快取的 `TUIST_CACHE_ENDPOINT`。
- `TUIST_OIDC_TOKEN`，該命令的短期身分識別權杖。Tuist CLI 4.218.0 及更新版本會自動使用它登入；在 4.215.0 到 4.217.x 版本中，請先在同一命令中執行 `tuist auth login`。

該權杖是為每個命令產生的，並且只能在該命令執行期間交換為 Tuist 權杖，因此沙箱永遠不會保存長期憑證。它授予的權限永遠不會超過啟動該命令的人員或權杖對快取所能執行的操作：如果帳戶的快取僅允許權杖寫入，則成員會獲得讀取權限，並且帳戶權杖需要快取範圍（例如 `ci`）以及 `account:sandboxes:write`，沙箱才能使用快取。你使用 `--env` 傳遞的變數具有優先權。

## 透過 SSH 連線 {#ssh}

使用標準 `ssh` 及 Tuist 設定檔中的 SSH 金鑰存取你的沙箱。你不需要 Tuist CLI。

```bash
ssh tuist@tuist.run
```

首次連線時，請在接受前確認 ssh 顯示的主機金鑰指紋為 `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ`。如果你的金鑰尚未加入設定檔，終端機會印出連結與代碼。開啟連結、登入 Tuist、確認頁面顯示相同的代碼並核准。頁面接著會顯示確認代碼：將其輸入終端機，同一個 SSH 工作階段即可繼續。請僅開啟你自己終端機印出的連結，且絕對不要分享確認代碼。你也可以在以下位置新增金鑰： **個人設定 > SSH 金鑰**, ，或在那裡或使用 `ssh-key rm` 將其移除。不支援安全金鑰（`sk-` 金鑰）。

使用 `ssh tuist@tuist.run` 開啟沙箱管理提示字元。`ssh tuist.run` 會傳送你的本機使用者名稱，如果你仍有連結的個人帳號，即可用來選擇沙箱。在提示字元中，執行 `ls` 以找出你的組織代號和沙箱名稱：

| 指令 | 功能說明 |
| --- | --- |
| `ls` | 列出你所屬所有帳號中的沙箱 |
| `new --account my-org` | 在 `my-org` 中建立 Linux 沙箱 |
| `ssh my-org+my-app` | 在 `my-org` 的 `my-app` 中開啟 Shell |
| `whoami` | 顯示你的金鑰以誰的身分登入 |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | 列出或移除設定檔中的 SSH 金鑰 |
| `help` | 列出指令 |

你也可以從終端機列出或建立沙箱，例如 `ssh tuist@tuist.run ls --json` 或 `ssh tuist@tuist.run new --account my-org --macos`.

使用 `--name my-app` 來選擇名稱，而非使用如 `brisk-otter` 等自動生成的名稱。新增 `--repository <owner/name>` 以指定連線至該組織專案的儲存庫。Linux 會從儲存庫的 `[sandbox.linux]` 預建置啟動，並將簽出目錄置於 `/workspace/amp/repo`。使用 `--macos` 時，你會獲得一個 [就緒的 Mac](#ready-macs) 並將簽出目錄置於 `~/work/<name>`.

若要直接連線，請將組織代號放在 `+` 之前，並將沙箱名稱、ID 或唯一 ID 前綴 (至少四個字元) 放在其後。若沒有連結的個人帳號，單獨的名稱會開啟管理提示字元，而不會選擇沙箱。在指令碼中，帶有 `ls` 的單獨目標會列出沙箱而非檔案。

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

在 Linux 上，你以 `/workspace` 中的 `user` 身分登入；在 macOS 上，則以沙箱指令執行者的身分登入。沙箱在你連線期間會保持喚醒狀態。存取權限遵循與 CLI 相同的規則：你需要權限才能在沙箱中執行指令，而移除你的金鑰、離開組織，或是組織的 SSO 或雙重要素驗證需求變更，都會在兩分鐘內關閉所有開啟的工作階段。目前尚不支援 `scp` 和 `sftp`。

若要在本機電腦上開啟沙箱的連接埠（例如開發伺服器的連接埠），請使用 `-L` 進行轉發:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

接著開啟 `http://localhost:3000`。只能轉送沙箱本身的連接埠。在 Linux 上，轉送的連線會在一小時後結束，你的用戶端會開啟另一個連線。

若要在 Mac 上使用自己的 SSH 金鑰複製私人儲存庫，請使用 `ssh -A` 連線。只要連線持續，沙箱就會使用你筆電的 SSH 代理程式，且金鑰不會離開你的筆電，因此 `git clone git@github.com:owner/repo.git` 可以正常運作。任何能在該沙箱中執行指令的人，在你連線期間也能使用你的代理程式，因此請僅將其轉送至你信任的沙箱。Linux 沙箱目前尚不支援代理程式轉送。若要複製檔案，請透過指令進行管道傳輸，例如 `ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt`.

使用 OpenSSH 10 或更新版本時，你也可以使用 `ssh <name>.tuist.run` 連線。SSH 不會告訴伺服器你輸入的主機名稱，因此請在設定 `User` 的任何 `Host *` 區塊上方，新增一次將主機名稱作為使用者名稱傳送的規則:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

此規則涵蓋所有沙箱，包含你之後建立的沙箱。使用 `ssh -V` 檢查你的版本.

如果你有多個 SSH 金鑰，ssh 會依序提供它們，Tuist 會使用你設定檔中的第一個金鑰讓你登入。若要指定金鑰，請將其新增至 `~/.ssh/config`:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## 供程式碼代理使用的 Mac 側車 {#coding-agents}

在 Linux 上執行的程式碼代理（如雲端代理工作階段）能在 macOS 沙箱上建置、測試與執行 Apple 平台程式碼，同時持續在本地端編輯檔案。我們稱此為 *Mac 側車*: 代理僅在檢查自身成果時才會連線至 Mac。在 Amp 中，請安裝 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 外掛程式</.localized_link>。對於其他代理（如 Claude Code 或 Cursor）：

1. 將代理連線到 Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP 伺服器</.localized_link>。其 `create_sandbox` 工具會告訴代理如何驅動 Mac。
2. 在代理執行的位置安裝 Tuist CLI，例如在環境的設定腳本中：`mise use -g tuist@latest`，或 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` (（在 ARM 上使用 `tuist-linux-aarch64`）。
3. 驗證 CLI。MCP 伺服器的登入不會自動帶入，因此請以帳戶成員身分執行 `tuist auth login`，或將 `TUIST_TOKEN` 設定為具有 `account:sandboxes:write` 範圍的 <.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。
4. 如果環境限制了網路存取，請允許 `tuist.dev`。CLI 透過它將檔案上傳至 Mac，因此不需要其他網域。
5. 你可以選擇性地允許代理程式在不需要每次詢問的情況下建立和刪除 Mac。代理程式在呼叫 `create_sandbox` 前會詢問，因為 Mac 會計入你帳戶的限額；在呼叫 `delete_sandbox` 前也會詢問，因為此操作無法復原。在 Claude Code 中，請在 `.claude/settings.json` 內允許這兩項操作，並使用你註冊 MCP server 的名稱（此處為 `tuist`）：

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

若要讓代理程式執行設定，請提供以下提示詞：

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

代理程式會為每個任務建立一台 Mac，並配備 [Xcode](#xcode) 專案所固定的版本：`create_sandbox` 會列出可選擇的 Xcode 版本，並指示代理程式讀取專案的固定版本，例如 `.xcode-version`。在執行每個指令前，它會執行 `tuist sandbox sync`。它會複製 Git 未忽略的檔案，無論是否已提交，之後則只複製變更的檔案。該 Mac 已經具備 [Tuist](#tuist-in-sandbox)、專案固定的版本（若有固定），並已登入你帳戶的快取，代理程式會讀取一次 Mac 的指南。接著，代理程式會使用 `tuist sandbox exec` 執行 `xcodebuild` 等指令，在模擬器中啟動應用程式，並透過 MCP server 的 `get_sandbox_screenshot` 或 `tuist sandbox screenshot` 向你展示畫面，使用 `tuist sandbox cp` 將建置完成的應用程式等結果複製回來，並在任務完成後刪除 Mac。Mac 在最後一個指令執行後會保持執行狀態 10 分鐘，以便下一個任務能立即啟動；`tuist sandbox pause` 可以更早釋放它。閒置的 Mac 隨後會暫停，在其兩小時的生命週期結束時被封存，並在 14 天後刪除；代理程式會在長時間建置前延長其生命週期。

僅使用 MCP server 而沒有 Tuist CLI 的代理程式，仍然可以使用 `start_sandbox_command` 在 Mac 上執行指令，並使用 `read_sandbox_command` 追蹤結果。它只能建置 Mac 上已有的內容，因為 MCP 工具無法存取代理程式的本機檔案：當你的帳戶為該儲存庫準備 Mac 且 Mac 是使用 `repository` 建立時，它擁有儲存庫的預設分支，否則則一無所有，因此代理程式會自行複製所需的內容。

## 為儲存庫準備就緒的 Mac {#ready-macs}

為儲存庫建立的 Mac 可以在啟動時準備好進行建置：預設分支已複製到 `~/work/<name>`，你的預建置指令碼已在該處執行，且建置產物已就位。任何要求帶有該儲存庫之 Mac 的代理程式都會獲得一台，無論它是使用帶有 `repository` 的 MCP server `create_sandbox`、Amp 的 <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac 外掛程式</.localized_link>，還是 `tuist sandbox create --repository owner/name`.

1. 授予 Tuist 存取儲存庫的權限：
   - **GitHub**: 將儲存庫連線至你的其中一個 Tuist 專案 (專案設定 → 整合)。Tuist 會透過你的 GitHub App 安裝來讀取並複製它。
   - **GitLab** (GitLab.com 或自行管理)：將 API 存取權杖新增至你帳號的 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">GitLab CI 連線</.localized_link> (設定 → 整合)。在 GitLab 中將其建立為專案或群組存取權杖，並具備 **Reporter** 角色以及 `read_api` 和 `read_repository` 範圍。Tuist 會讀取 `tuist.toml`，其建置 Mac 會使用該權杖複製預設分支。請參閱 [GitLab 儲存庫](#gitlab-repositories).
2. 提交這些指令碼，並在儲存庫預設分支根目錄的 <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link> 中命名它們：

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   這兩個路徑都是相對於儲存庫根目錄，且必須具備執行權限。兩者皆可省略。
3. 你可以選擇性地固定 [Xcode 與 macOS](#repository-toolchain) 版本，讓儲存庫的 Mac 啟動。

**`prebuild`** 準備 Mac。Tuist 會在預設分支的複製儲存庫中，於一台閒置的建置 Mac 上執行它，設定 `TUIST_SANDBOX_SNAPSHOT=1`，登入你帳戶的<.localized_link href="/guides/features/cache">快取</.localized_link>，最多執行一小時，然後儲存 Mac 的磁碟。請在此處安裝工具和相依性、產生專案並進行建置：

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

為映像檔中最新的 Pro iPhone（Xcode 27.2 上的 iPhone 18 Pro）進行建置：每台準備好的 Mac 一執行就會立即開始啟動它。請勿在預建置中包含機密資訊：它會保留指令碼留在磁碟上的內容。

**`boot`** 在為儲存庫建立的每台 Mac 上，從複製儲存庫中，以使用該 Mac 的人員或代理程式身分，在第一個指令前執行，且僅在冷啟動後再次執行（暫停的 Mac 會保留其記憶體）。請在此處啟動服務並登入需要使用者自身憑證的服務。它最多執行兩分鐘，其輸出會顯示在第一個指令的輸出之前。

`prebuild` 留下的快照即是儲存庫的 **預建置**. 為儲存庫建立的第一台 Mac，或為尚未有預建置的 Xcode 建立的第一台 Mac，會以裸機狀態啟動：它會複製預設分支並自行執行 `prebuild`，同時建置 Mac 會為其後的 Mac 執行預建置。它的指令（包括 `tuist sandbox sync`）會等待該程序完成並顯示指令碼的輸出。

對準備好的 Mac 進行的第一次 `tuist sandbox sync` 只會傳送與預建置提交不同的檔案，因此 Xcode 只會重新建置它們所變更的內容。當缺少預建置時（新的 `prebuild` 路徑、新的 Xcode 或新的映像檔），Tuist 會自行執行預建置；在為儲存庫建立 Mac 期間，若預設分支的提交變更了 `prebuild` 指令碼，也會執行。它不會僅因為預設分支移動就執行：請<.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">從 CI 執行預建置</.localized_link>或<.localized_link href="/guides/features/sandboxes#prebuild-schedule">設定排程</.localized_link>，以使 Mac 保持接近預設分支。 **Sandboxes → Prebuilds** 列出每個儲存庫的預建置指令碼、其最新預建置的提交，以及每次預建置的輸出、耗時和 Mac 準備就緒所需的時間。

每次預建置都在建置 Mac 上執行，通常為 5 到 10 分鐘，並計為一般的 macOS sandbox 分鐘數，如同為儲存庫建立的 Mac 一樣。

### GitLab 儲存庫 {#gitlab-repositories}

透過主機和路徑命名 GitLab 專案，例如 `gitlab.com/group/subgroup/app` 或 `gitlab.example.com/ios/app`，或透過其複製 URL。主機必須是你帳號的 GitLab CI 連線所使用的主機。Tuist 需要該連線的 API 存取權杖才能讀取專案；GitLab runner 本身不參與此過程。

部分事項與 GitHub 不同：

- **權杖僅會傳遞至建置 Mac。** 它是其可讀取的每個專案的長期有效憑證，因此 Tuist 會將其傳遞給執行預建置的建置 Mac，這些 Mac 僅有帳號管理員可以存取，且永遠不會傳遞給為人員或代理建立的 Mac。將專案或群組存取權杖限制在你準備的專案內，可以將此風險降至最低。
- **沒有預建置的 Mac 會在沒有複製的情況下啟動。** 一旦 `tuist sandbox sync` 傳送 checkout 後，它仍會執行 `boot`，但不會自行執行 `prebuild`。請先執行預建置，例如從 CI 執行。
- **沒有預建置排程。** GitLab 專案不會連線至 Tuist 專案，因此請執行預建置 [從 CI](#prebuilds-from-ci)，例如從排程的 pipeline 執行。當 `prebuild` 指令碼變更時，Tuist 仍會執行一次。

### 從 CI 執行預建置 {#prebuilds-from-ci}

在適合的時候從你的 CI 執行預建置：在合併至預設分支後、每晚，或變更預建置指令碼後。使用 `--wait` 時，該作業會列印預建置指令碼的輸出，並在預建置失敗時失敗，因此損壞的指令碼會顯示為失敗的 CI 作業。例如，在 GitHub Actions 上，使用具有 `account:sandboxes:write` 範圍的帳戶權杖：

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

在 GitLab CI 上，使用 `$CI_SERVER_HOST/$CI_PROJECT_PATH` 命名專案，並在預設分支上執行作業，例如從排程的 pipeline 執行：

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

將 `TUIST_TOKEN` 設定為已遮罩的 CI/CD 變數。在 Buildkite 上，傳遞 pipeline 的儲存庫 URL，這適用於 GitHub 和 GitLab 上的儲存庫：

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds` 和 `tuist sandbox create --repository` 需要 Tuist 4.220 或更新版本。命名 GitLab 專案或複製 URL (如這些 GitLab CI 和 Buildkite 範例所示) 需要 Tuist 4.221 或更新版本。帳號成員以及具備 `account:sandboxes:write` 範圍的帳號權杖可以在任何地方啟動預建置：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name` 或 `gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | `POST /api/accounts/<account>/sandboxes/prebuilds` 搭配 `{"repository": "owner/name", "platform": "darwin"}` (或 GitLab 的 `<host>/<path>`)，並可選擇性加上 `"xcode_version"` 和 `"os_version"` |
| MCP | `create_prebuild` |

若未指定 Xcode 或 macOS，預建置會採用該儲存庫所 [所鎖定](#repository-toolchain)的版本組合，若未固定則採用預設 Xcode。即使最新預建置剛完成或過去一小時內有失敗，明確要求的預建置仍會執行。當相同腳本和映像檔的預建置正在執行時，會回傳 `409` 及 `prebuild_in_progress` 程式碼。請前往 **Sandboxes → Prebuilds**, `tuist sandbox prebuilds list` 和 `show <id>`，或 `GET /api/accounts/<account>/sandboxes/prebuilds/<id>`.

### 排程預建置 {#prebuild-schedule}

若要讓 Tuist 自動保持預建置為最新狀態，請開啟與該儲存庫連線之專案的設定，並選擇 **沙盒預建置** 排程：每 6 小時、每日或每週。當該儲存庫正在使用 Mac 時，一旦最新預建置達到該時間長度且預設分支已有更新，Tuist 就會執行新的預建置。該儲存庫所 [所鎖定](#repository-toolchain) 的 Xcode 與 macOS 預建置，只要帳號使用任何 Mac 就會保持最新；其他 Xcode 的預建置僅在 Mac 使用該儲存庫和映像檔時才會重新整理。排程預設為關閉，因為每次預建置都會計費；當帳號中有多個專案連線至該儲存庫時，會套用最頻繁的排程。 **Sandboxes → Prebuilds** 會顯示每個儲存庫的排程，並提供設定該排程之專案的連結。

擁有專案更新權限的使用者和代理程式也可以透過以下方式變更排程：

| 介面 | 每日排程 |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project` 搭配 `{"sandbox_prebuild_interval_hours": 24}` |
| MCP | `update_project` 搭配 `account_handle`, `project_handle` 和 `sandbox_prebuild_interval_hours: 24` |

使用 `6` 表示每六小時，`24` 表示每日，`168` 表示每週，或 `0` 表示停用排程重建。省略該欄位則排程保持不變。此排程適用於所連線儲存庫的 Linux 和 macOS 預建置。可透過 API 的專案回應或 MCP 的 `get_project` 讀取；停用的排程會回傳 `null`。排程預建置會產生一般的沙盒使用費用。

若帳號在 24 小時內未建立或啟用 Mac，自動 macOS 預建置將暫停，並在恢復使用 Mac 時重新符合資格。Linux 沙盒使用不會讓 macOS 排程保持啟用。預建置工作節點和遠端執行不計入沙盒使用量，因此預建置無法維持自身的排程執行。Linux 預建置是依沙盒使用需求觸發，而非由背景排程觸發。明確的預建置要求（包含 CI 作業）仍會在不活動時執行；請另行停用這些 CI 作業以停止計費。

### 固定 Xcode 與 macOS {#repository-toolchain}

儲存庫的 Mac 所啟動的每個 Xcode 和 macOS 都有其專屬的預建置。若要將某個組合設為儲存庫的固定組合，請將其新增至同一個表格：

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode` 為精確的 [Xcode](#xcode) 版本，`os` 為 [macOS 版本](#macos-version)，也就是 `xcode_version` 和 `os_version` 所接受的值。兩者皆可省略：若未指定 `xcode`，Mac 會啟動預設 Xcode；若未指定 `os`，則啟動該 Xcode 映像檔所執行的 macOS。

- **為儲存庫建立且未指定 Xcode 或 macOS 的 Mac 會啟動所固定的組合**, ，未指定組合而啟動的預建置也是如此，例如 `tuist sandbox prebuilds create owner/name`.
- **若 Mac 指定了自己的 Xcode 或 macOS，則會使用該版本。** 若該組合存在預建置，則從中啟動；否則會在第一個指令前執行預建置腳本。
- **若指定 Tuist 未提供的組合，則會被拒絕**, ，而不會啟動其他工具鏈：此時為儲存庫建立 Mac 或預建置將會失敗，並顯示可選擇的組合，直到變更固定組合為止。

儲存庫的 `[sandbox.macos]` 設定會取代該儲存庫在 Claude Code 環境中的 <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">macOS 設定腳本</.localized_link>。預建置會使用一般的 macOS 沙盒分鐘數。

## Linux 與 macOS {#platforms}

**Linux** 沙箱執行 Ubuntu 24.04。每個 Linux 沙箱具備 16 個 vCPU，並會突發使用其所在機器的閒置核心，因此其規格決定了記憶體大小：

- 2 GiB RAM (`--vcpus 1 --memory-gb 2`)
- 4 GiB RAM (`--vcpus 2 --memory-gb 4`，預設)
- 8 GiB RAM (`--vcpus 4 --memory-gb 8`)
- 16 GiB RAM (`--vcpus 8 --memory-gb 16`)
- 32 GiB RAM (`--vcpus 16 --memory-gb 32`)
- 44 GiB RAM (`--vcpus 16 --memory-gb 44`)

**macOS** 沙箱在搭載 Xcode 的 Apple Silicon 上執行：

- 8 vCPU, 8 GiB RAM (預設)
- 8 vCPU, 16 GiB RAM
- 8 vCPU, 24 GiB RAM

### CPU 保證 {#guaranteed-cpu}

每個 Linux 沙箱的每 GiB 記憶體保證有 0.25 個 vCPU，例如 8 GiB 對應 2 個 vCPU，並會使用機器上多餘的閒置核心，最多可達 16 個 vCPU。這非常適合代理程式，因為它們大部分時間在等待，然後突發性地進行建置。當建置需要在繁忙的機器上獲得更穩定的 CPU 時，可以在建立沙箱時保證 1、2、4 或 8 個 vCPU；它將獲得該數值與記憶體保證值中的較大者：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| API 與 MCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **保證值是下限，而非上限。** 擁有 4 個保證 vCPU 的沙箱在核心閒置時仍可突發使用至 16 個。在資源競爭時，每個沙箱會按其保證值的比例獲得 CPU。
- **它將作為最低計費標準。** 運行中的沙箱會根據其使用的 CPU 計費，但絕不會低於其保證值。
- **沙箱的保證值在其生命週期內保持不變。** 若要變更，請建立新的沙箱。
- **macOS 沙箱始終具備其完整規格**, 因此它們不需要設定保證值。

### 記憶體突發 {#memory-bursting}

Linux 沙箱的規格即為其保證可用的記憶體。當處理程序需要更多記憶體時，只要主機仍有空間，沙箱最多可擴增達 16 GiB，並在突發結束後約 25 秒內將記憶體歸還給主機。此上限無法自行設定。

- **計費依據為其規格記憶體與實際使用量中的較大者**, 計算方式為其 VM 實際佔用的記憶體。閒置檔案快取會優先清除，因此不會計入費用。
- **執行中的指令絕不會被暫停或終止以騰出空間。** 當主機記憶體不足時，實際使用量超過其規格的閒置沙箱會優先被暫停。
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### 選擇 Xcode {#xcode}

每個 macOS sandbox 會在一個 macOS 發行版上執行一個 Xcode，這是在建立時由你選擇的。Sandbox 提供與 <.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link> 相同的映像檔，具有相同的預設值，且 sandbox 會啟動 runner profile 搭配該 Xcode 和發行版所執行的映像檔，因此代理程式會使用與你的 CI 相同的工具鏈和模擬器進行建置：

{{runner_macos_releases_table}}

使用 `xcode_version` 選擇 (CLI 中的 `--xcode`)，使用確切版本，與 Runner 設定檔相同：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| API 與 MCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Amp 的 Tuist Mac 外掛程式 | `tuist_mac_start` 搭配 `xcode` |
| Amp orbs | Orb 類型 `macos-xcode-26-1-1` (請參閱 <.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link>) |
| Claude Code 與 Claude Managed Agents | 環境中的 `xcode_version`，或每個 Managed Agents 工作階段（請參閱 <.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>) |
| Gemini Managed Agents | 環境中的 `xcode_version` (請參閱 <.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link>) |

- **若未指定版本**, Mac 會取得預設發行版上的預設 Xcode（如同 runner profile 一樣），或是其儲存庫指定的 Xcode [所鎖定](#repository-toolchain) 的 Xcode（在為其建立時）。
- **若指定 Tuist 未提供的版本，則會被拒絕**, ，錯誤訊息會列出可選擇的版本，讓你知道目前有哪些可用版本。
- **Tuist 不會讀取你儲存庫的 `.xcode-version`.** 你或要求 Mac 的代理會選擇版本，或者儲存庫會在其 [`tuist.toml`](#repository-toolchain) 中鎖定。MCP 工具與 Tuist Mac 外掛程式會指示代理比對專案所鎖定的版本。
- **沙盒會永久保留其 Xcode。** 若要使用其他 Xcode 進行建置，請建立新的沙盒。`xcodebuild -version` 會顯示 Mac 執行的 Xcode 版本。

### 選擇 macOS 版本 {#macos-version}

一個 Xcode 可在多個 macOS 版本上提供，因此僅憑 Xcode 無法決定 Mac 執行的 macOS。請使用 `os_version` 選擇版本 (（CLI 中為 `--os`），名稱與 Runner 設定檔相同，例如 macOS 26 Tahoe 為 `macos-26`，或 macOS 27 Golden Gate 為 `macos-27`：

| 位置 | 方式 |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| API 與 MCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| 儲存庫的 Mac 與預先建置 | 其 `os` [`tuist.toml`](#repository-toolchain) |

- **若未指定版本**, 當 Mac 提供該 Xcode 時，會執行預設發行版，否則會執行提供該 Xcode 的唯一發行版。
- **若指定 Tuist 未提供的組合，則會被拒絕**, 且錯誤會列出每個發行版及其執行的 Xcode，如同 [上方表格](#xcode) 所示。
- **沙盒會永久保留其 macOS。** `sw_vers` 會顯示 Mac 執行的版本。

## 限制網路存取 {#egress}

Linux 沙箱預設可連線至網際網路。若要限制其連線範圍，請為其設定出口白名單：IPv4 位址或 CIDR，以及網域。空白白名單僅允許 Tuist 連線。其他所有連線都會被拒絕，並有 [幾項限制](#egress-limits) 需要注意。

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 建立帶有允許清單的沙箱 | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24`，或 `--no-internet` | 使用 `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}` 或 `"egress": {}` 呼叫 `POST .../sandboxes` | 使用 `egress` 呼叫 `create_sandbox` |
| 變更沙箱的允許清單 | `tuist sandbox egress set <sandbox-id> --allow github.com`（或 `--no-internet`) | 使用 `{"egress": {...}}` 呼叫 `PUT .../sandboxes/{sandbox_id}/egress` | `update_sandbox_egress` |
| 開放沙箱的網際網路存取 | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | 使用 `egress: null` 呼叫 `update_sandbox_egress` |
| 讀取其已存取的目標 | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

在儀表板中， **沙箱 → 網路** 涵蓋帳戶中所有具有允許清單的沙箱，日期範圍最長可達 30 天。其 **概覽** 分頁以圖表顯示隨時間變化的嘗試結果（已封鎖、將封鎖或已允許），位於帳戶的 [政策](#egress-policies)上方。其 **目的地** 分頁會列出所有目的地，每頁 25 筆，每筆包含其所有結果（已封鎖、將封鎖或已允許）的嘗試記錄及其背後的沙箱，你可以搜尋、依結果篩選並排序。目的地頁面會以圖表顯示其依結果分類的嘗試記錄，並列出連線到它的沙箱，若是名稱，還會列出它們連線的位址和連接埠。「 **網路** 」分頁會顯示沙箱自身的允許清單及其流量記錄，由新到舊排列，你可以搜尋、依結果和類型篩選並排序。每一列代表一次查詢或一次連線。若沙箱在 15 秒內進行數百次連線，其重複項目會合併為一列，並標註計算次數，例如 **×40**. 若要變更允許清單，請使用 CLI、API 或 MCP。

- **網域可以是精確名稱，或是 `*.` 加上網域名稱。** `api.github.com` 僅允許該名稱。`*.githubusercontent.com` 允許 `githubusercontent.com` 及其子網域，例如 `raw.githubusercontent.com`。沙箱主機會檢查每個連線要求的網站，並自行連線至該網站，因此允許的網域不會開啟共用其位址的其他網站。網域會開啟 443 埠的 HTTPS 和 80 埠的 HTTP。HTTP/3 會被拒絕，因此用戶端會改用 TCP 上的 HTTPS。
- **位址或 CIDR 會開放該處的任何服務。** Tuist 不會檢查連線要求哪個網站，因此當同一個位址託管多個網站時，建議改用網域。
- **其他名稱和位址都會被拒絕。** 連線至其他位址或網站會立即失敗，查詢其他名稱則會回覆該名稱不存在，因此該名稱的查詢請求不會離開主機。
- **Tuist 持續正常運作。** 沙箱始終可存取 Tuist 伺服器及你帳戶的快取，因此無論允許清單如何設定，`tuist` 指令與 Tuist 快取都能正常運作。 [通訊埠 URL](#https-ports) 並 [SSH](#ssh) 透過其主機而非網路存取沙箱，因此它們也能繼續運作。
- **變更會立即生效。** 執行中的沙箱會在幾秒內取得新的白名單，並中斷不再允許的目的地之現有連線。如果之前沒有白名單或僅為觀察模式，其所有 Web 連線都會關閉並重新連線。暫停或封存的沙箱會在恢復時取得白名單。白名單在暫停、恢復和封存期間會持續保留。
- **[快照](#snapshots) 繼承它。** 從快照建立的沙箱會採用拍攝快照時該沙箱所擁有的允許清單，而從快照建立時無法傳遞其自身的允許清單。
- **僅限 IPv4。** 沙箱沒有 IPv6 位址。允許清單最多可包含 500 個項目。
- **變更沙箱的允許清單或讀取其流量日誌，需要與在其中執行指令相同的存取權限。** 請參閱 [存取權限](#security-access)。網路頁面仍會向所有成員顯示該帳戶的目的地及連線至這些目的地的沙箱。
- **一個帳戶每分鐘最多可進行 60 次變更** 對其沙箱的允許清單及其 [政策](#egress-policies) 變更，且每日總計可達 50 MB，這通常只有極長的允許清單才會達到。超過此限制後，變更將收到 `rate_limited` 錯誤及需等待的時間。
- **macOS 沙箱目前尚不支援允許清單。**

### 白名單無法阻止的情況 {#egress-limits}

Tuist 會讀取連線要求的網站名稱，但不會解密後續內容。這留下了幾種程式碼向外傳送資料的方式：

- **透過允許的網站。** 連線至 `github.com` 的程式碼可以推送至其具有憑證的任何儲存庫。
- **在允許的網站背後。** 某些內容傳遞網路會在要求其他網站的連線上，傳送針對其某個網站的加密請求。許多網路會拒絕此類請求，但這取決於它們的設定。
- **傳送至允許的位址或 CIDR 上的任何服務。**

無論白名單為何，請將程式碼不應存取的機密保留在沙箱之外。

### 在觀察模式下建置允許清單 {#egress-observe}

套件管理工具和建置工具會存取比您預想中更多的主機，例如登錄檔及其 CDN。觀察模式可找出這些主機：沙箱保留其網際網路存取，其日誌會標記允許清單原本會封鎖的內容。

1. 使用 `--egress-observe`（API 和 MCP：在 `egress` 中使用 `"mode": "observe"`）建立沙箱，並搭配允許清單或 `--no-internet`。或者使用 `tuist sandbox egress set <sandbox-id> --observe` 切換執行中的沙箱.
2. 執行工作一次。
3. 執行 `tuist sandbox egress log <sandbox-id>`。它會列出沙箱查詢的每個名稱及其連線的每個位址，狀態為 `allowed`, `would block` 或 `denied`，並列印 `tuist sandbox egress set` 指令以強制執行其連線的所有目標。API 和 MCP 會將其回應為 `suggested_egress`.

- **日誌記錄連線，而非其內容。** 它保留名稱或位址、通訊埠、通訊協定、判定結果及計數，絕不記錄傳送的內容。
- **日誌涵蓋具有允許清單的沙箱**, （已強制執行或已觀察），並保留 30 天。查詢和連線會在發生後約 15 秒顯示。

### 將允許清單重複用作為政策 {#egress-policies}

政策是具名的允許清單，你帳號中的任何 Linux 沙箱都可以使用，例如用於 CI 工作所需主機的 `ci-github`。其中一個政策可設為帳號的預設值，除非建立時指定了其他政策或自己的允許清單，否則 Linux 沙箱會套用此預設值。Claude、Gemini 和 Devin 工作階段以及 Amp orbs 的 Linux 沙箱也會套用此預設值，除非你 [為該代理程式選擇其他政策](#egress-agents).

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 列出政策 | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| 建立政策 | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | 使用 `name` 呼叫 `POST .../sandboxes/egress-policies`, `egress` 並 `default` | `create_sandbox_egress_policy` |
| 變更政策 | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| 刪除政策 | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| 使用政策建立沙盒 | `tuist sandbox create --egress-policy ci-github` | `POST .../sandboxes` 搭配 `"egress_policy": "ci-github"` | `create_sandbox` 搭配 `egress_policy` |
| 將沙盒切換至政策 | `tuist sandbox egress set <sandbox-id> --policy ci-github` | `PUT .../sandboxes/{sandbox_id}/egress` 搭配 `{"egress_policy": "ci-github"}` | `update_sandbox_egress` 搭配 `egress_policy` |

在儀表板中， **沙箱 → 網路** 會列出政策，管理員可在此建立、編輯和刪除政策。「 **網路** 」分頁會顯示沙箱所遵循的政策。

- **沙盒在取得政策時會複製其規則。** 編輯政策只會影響之後建立或切換至該政策的沙盒，因此執行中的工作不會受到影響。刪除政策後，使用過該政策的沙盒仍會保留其規則。
- **快照會遵循政策。** 從遵循政策的沙盒快照建立的沙盒，在建立時會取得該政策當時的規則；若政策已刪除，則會取得快照中複製的規則。
- **沙盒自身的規則會中斷此連結。** 直接變更沙盒的允許清單，表示它不再遵循政策。
- **僅有管理員可以建立、變更和刪除政策。** 成員可以列出政策並將其指派給沙盒。名稱由小寫字母、數字和連字號組成，每個帳號最多可擁有 100 項政策。
- **`"egress": null` 可保留網際網路存取** 在 API 建立時生效，即使帳號有預設政策亦然。macOS 沙盒不會遵循預設政策。

### 代理程式工作階段的政策 {#egress-agents}

你連接的每個代理程式都可以為其新工作階段的 Linux 沙箱設定專屬政策。管理員可在以下位置選擇： **設定 → 整合**, 每個 Claude 或 Gemini 環境旁邊、Devin 下方，或是 Amp 的 orb 提供者下方。對於 Claude Code 環境，請使用 `PATCH .../sandboxes/agent-environments/{agent_environment_id}` 設定 `egress_policy_id`。沒有專屬政策的代理程式會使用帳號的預設政策，被刪除政策的代理程式也是如此。

無論政策如何規定，工作階段始終可以連線至 Tuist 及其代理程式所需的主機：

| 代理程式 | 一律允許 |
| --- | --- |
| Claude Code | `api.anthropic.com`，同時也會傳輸其 Git 流量 |
| Claude Managed Agents | `api.anthropic.com`，以及當工作階段指定 GitHub 儲存庫時的 `github.com` |
| Gemini Managed Agents | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai` 以及 Devin 指派給該工作階段的閘道 |
| Amp orbs | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` 並 `github.com` |

- **`github.com` 代表整個 GitHub**, 不僅限於該工作階段的儲存庫，因此能夠連線至該網域的代理程式也可以推送至其擁有憑證的儲存庫。
- **其他所有項目都必須包含在政策中**, 例如套件登錄檔或其他 Git 主機。請使用 [觀察模式](#egress-observe) 來找出你的工作階段在強制執行政策前會連線至哪些資源。
- **Devin 可以設定自己的政策。** 工作階段的 <.localized_link href="/guides/features/sandboxes/devin#network-policy">Devin 網路政策</.localized_link> 會取代你的設定。
- **現有工作階段會保留其規則。** 新選擇僅適用於之後啟動的工作階段。準備儲存庫快照的設定腳本與預先建置會在無政策的情況下執行。

## 持久沙箱 {#persistent}

持久沙盒是一台可長期保留的 Linux 機器：它沒有使用期限，閒置時會自動休眠，再次使用時則會喚醒。適用於長期使用的開發機，或是需要跨天持續使用同一台機器的代理程式，例如 <.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>.

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 建立一個 | `tuist sandbox create --persistent` | 使用 `{"persistent": true}` 呼叫 `POST /api/accounts/{account_handle}/sandboxes` | 使用 `persistent: true` 呼叫 `create_sandbox` |
| 休眠一個月後刪除 | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | 使用 `persistent: true, retention_days: 30` 呼叫 `create_sandbox` |
| 執行可讓沙盒休眠的伺服器 | `tuist sandbox exec <sandbox-id> --background -- <command>` | `POST .../sandboxes/{sandbox_id}/commands` 並搭配 `{"background": true}` | `start_sandbox_command` 並設定 `background: true` |
| 開啟其 URL 時喚醒沙盒 | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | `expose_sandbox_port` 並設定 `wake: true` |

- **閒置時會休眠。** 在沒有指令、exec 或 SSH 工作階段執行時，它會像任何沙箱一樣暫停。暫停幾個小時後，其檔案以及記憶體（若可）會移至物件儲存，因此在休眠期間不會佔用主機的磁碟空間。
- **任何指令都能將其喚醒。** 暫停的沙箱會在不到一秒內恢復。儲存在儲存空間中的沙箱會在任何有空間的主機上還原，中位數時間約為 15 秒，第 90 百分位數約為 45 秒；如果其記憶體已儲存，它會保留正在執行的程序，否則會使用其檔案開機。
- **背景命令不會讓沙盒保持清醒。** 使用 `background: true` 啟動長效型伺服器（例如開發伺服器或代理伺服器）：它沒有逾時限制、不會在 24 小時上限時被取消，也不會阻止沙盒休眠。其處理程序會隨沙盒休眠，並在喚醒時繼續執行，前提是其記憶體已儲存。它不會取得 Tuist 憑證，因此無法使用你帳戶的快取。背景命令僅適用於持久沙盒，且不接受 `timeout_ms` 參數.
- **公開的連接埠可以喚醒沙盒。** 使用 `wake=true` 公開連接埠，對其 URL 的請求會喚醒沙盒，而不是回應它正在休眠；請求會等待沙盒恢復或還原。將其與背景命令搭配使用，以便在沙盒喚醒時應用程式已在執行。任何能存取該 URL 的人都可以喚醒沙盒，包括連接埠公開時網際網路上的任何人，且你需要為其執行時間付費。
- **不會因不活躍而被刪除**, 僅在你刪除該沙箱或你的帳號時才會將其刪除，除非你在建立時設定了 `retention_days`：在這種情況下，它會在休眠相應天數且未被喚醒後遭到刪除。發生錯誤的沙箱仍會在 30 天後刪除。
- **每次最多執行 24 小時。** 持續執行 24 小時而未暫停的持久沙箱，其指令會被取消，並與檔案一起暫停，類似 Amp Orb；下一個指令會將其喚醒。
- **一週未使用的沙箱會移至更遠的儲存位置休眠。** 休眠七天後，其封存檔會移至具有冗餘副本的物件儲存，喚醒它可能需要多一點時間。
- **沒有使用期限**, 因此不需要 `lifetime_seconds`，也沒有什麼需要延長。指令會保留自己的逾時設定。
- **僅限 Linux。** Mac 的記憶體只能在儲存它的主機上還原，因此 macOS 沙箱保留其使用期限。
- **休眠時需支付其儲存費用。** 請參閱 [定價](#pricing).

## 快照 {#snapshots}

快照會儲存 sandbox 的檔案，讓你可以建立以這些檔案為起點的新 sandbox：只需設定專案一次，然後為每個代理程式任務提供一份全新的副本。它保存的是 sandbox 的磁碟，而非記憶體，因此新 sandbox 中的處理程序會從頭開始。

| 工作 | CLI | API | MCP |
| --- | --- | --- | --- |
| 為 sandbox 建立快照 | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`，可選用 `name` 和 `expires_in_seconds` | `create_sandbox_snapshot` |
| 從快照建立 sandbox | `tuist sandbox create --snapshot <snapshot-id>` | 使用 `{"snapshot_id": "<id>"}` 執行 `POST /api/accounts/{account_handle}/sandboxes` | 使用 `snapshot_id` 的 `create_sandbox` |
| 列出或顯示快照 | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| 刪除快照 | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **Sandbox 會繼續執行。** 執行中的 Linux sandbox 在儲存磁碟時會短暫暫停，其處理程序會繼續執行。執行中的 Mac 會重新啟動，因此其處理程序會停止。
- **快照會儲存在沙盒執行的主機上。** 當該主機的磁碟空間不足時，伺服器最多會花費 25 秒來釋放空間。如果主機仍然沒有可用空間，請求將因 `host_disk_full` 而失敗，且沙盒保持不變。請幾分鐘後再試。
- **新沙箱會採用快照的平台、映像檔、磁碟大小及 [出站允許清單](#egress).** 你仍然可以選擇其規格和使用期限。
- **從快照建立的沙箱必定包含其檔案。** 快照的狀態在上傳至儲存空間前（通常在幾分鐘內）為 `saving`，一旦任何主機都能還原它，狀態就會變為 `ready`。在 `saving` 期間，只有儲存該快照的主機能夠使用它：若該主機沒有可用空間，建立操作最多會等待 25 秒，隨後失敗並回傳 `snapshot_host_busy`。在從新快照建立多個沙箱前，請先等待其狀態變為 `ready`。任何其他失敗情況都會回傳 `snapshot_restore_failed`。這兩種情況都不會在原位建立空的沙箱。
- **快照預設會保留一週。** 設定 `expires_in_seconds` 可將其保留一小時到 30 天。一個帳號最多可容納 20 個快照。
- **只有你使用 CLI、API 或 MCP 建立的 sandbox 才能建立快照**, ，且必須由能在其中執行指令的人員進行。從快照建立 sandbox 遵循與進入其來源 sandbox 內部相同的規則，包括 [僅限建立者存取](#creator-only).

## 定價 {#pricing}

沙箱在執行時需付費。暫停和封存的沙箱及其磁碟是免費的，除了 [持久沙箱](#persistent) 在儲存空間中休眠的情況。快照目前免費。

- **macOS**: $每分鐘 0.05，與 macOS runner 分鐘相同，無論沙盒規格為何。一台 Mac 最多可託管兩個沙盒，因此較小規格的費用相同。
- **Linux**: 依據 Linux runner 費率表計費，每 vCPU 小時 $0.048，加上每 GiB 小時記憶體 $0.006。Linux 沙盒依其使用的 CPU 計費，但絕不會低於其 [保證](#guaranteed-cpu)，並依其規格的記憶體計費，若其 VM 包含更多記憶體則費用更高。2 vCPU / 8 GiB 一小時的費用與 2 vCPU / 8 GB Linux runner 一小時相同，為 $0.144。
- **<.localized_link href="/guides/features/simulators">雲端模擬器與模擬環境</.localized_link>**: $每個 iOS 模擬器或 Android 模擬器每分鐘計費 0.02，從啟動至刪除為止。其運行的 Mac 或 Linux 機器不計費。每分鐘 iOS 模擬器會消耗 0.4 分鐘的免費 macOS 額度，因此 100 分鐘免費 macOS 額度可涵蓋 250 分鐘的模擬器使用時間；每分鐘模擬器則按等值消耗免費 Linux 額度。「使用量」頁面會以專屬卡片顯示模擬器資訊。
- **持久沙箱儲存空間**: 你的 [持久沙箱](#persistent) 在儲存空間中休眠的封存檔總計 10 GiB 以內免費，超出部分依其儲存大小按每 GiB 月 $0.03 計費。兩個各 20 GiB 的休眠沙箱存放一整月的費用為 (40 − 10) × $0.03 = $0.90。

沙盒與執行器共享你帳戶每月的免費 <.localized_link href="/guides/features/runners">執行器</.localized_link> 分鐘，包含 100 分鐘 macOS 與 2,500 分鐘 Linux。1 分鐘 Mac 會消耗 1 分鐘免費的 macOS 分鐘。Linux 使用量會按其數值消耗免費的 Linux 分鐘，費率為每分鐘 $0.0024。沙盒使用量在帳單中會顯示為執行器運算，帳戶中的「使用量」頁面則會逐月顯示明細。

當免費帳戶用完額度時，Tuist 會在下次使用量檢查時取消執行中的指令並暫停沙盒。暫停的沙盒會將檔案保留至預設 [保留期限](#security-retention)。你可以在下個月或升級後重新建立並恢復沙盒。

在 tuist.dev 上，免費額度為每人每月一個：每位通過驗證的 Amp 創作者，在每個 UTC 自然月內，僅能在一個 Tuist 帳號上免費執行 Orb，即該月首次執行 Orb 的帳號。若在該月的其他免費帳號上執行 Orb，這些 Orb 將會被暫停，且無法建立或繼續執行。付費帳號與進行中的 runner 試用不在此限。若需使用其他帳號，請升級該帳號或聯絡支援團隊進行計費審查。

每個帳號每分鐘最多可建立 10 個沙箱。 [聯絡我們](mailto:contact@tuist.dev) 當需要更高的限額時。

## 限制每位成員的沙盒數量 {#member-limit}

你組織的沙盒限制會共同限制所有成員。為防止單一成員用完所有額度，組織管理員也可以限制每位成員同時執行的沙盒數量：

- **儀表板**: 設定 → Sandboxes。開啟 **限制每位成員可執行的沙盒數量**, 輸入數字並儲存。
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings` 會顯示目前的設定。
- **API 與 MCP**: 使用 `PATCH /api/accounts/{account_handle}/sandboxes/settings` 並搭配 `member_limit_enabled` 與 `running_sandboxes_per_member` 參數，或使用 `update_sandbox_settings` 工具。

此限制同時計算 Linux 沙箱和 Mac。已暫停和封存的沙箱不計入限制，因此達到限制的成員可以暫停或刪除一個沙箱以啟動另一個。沙箱會計入建立它的成員額度，無論是透過儀表板、CLI、API 或 MCP、Tuist 為其啟動的 agent 工作階段，或是驗證電子郵件與該成員帳號相符的 Amp Orb。Amp 會在 Orb 啟動約一分鐘後才告訴 Tuist 啟動者是誰，因此在此之前，建立者未知的 Orb 會共享同一位成員的額度；無法啟動的 Orb 會等待空間，如同達到組織限制時一樣。使用帳號 token 建立的沙箱以及 Claude Code 工作階段無法綁定至特定成員，因此僅適用組織限制。達到限制的成員會收到 `member_limit` 錯誤。關閉限制會保留該數值以供下次使用。

此限制會封頂每位成員同時執行的沙盒數量，但不會限制每月花費，組織帳戶會統一結算這些費用。

## 將沙盒存取權限限制為僅限建立者 {#creator-only}

預設情況下，組織的任何成員都可以在其任何沙盒中執行指令。組織管理員可以將此權限限制為僅限每個沙盒的建立者：

- **儀表板**: 設定 → Sandboxes。開啟 **將沙盒存取權限限制為僅限建立者**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **API 與 MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` 搭配 `creator_only_access`，或使用 `update_sandbox_settings` 工具。

啟用此設定後，只有建立沙箱的人才能在其中執行指令、讀寫檔案、轉發或公開連接埠、開啟終端機、使用模擬器，以及變更其 [允許清單](#egress) 或讀取其流量日誌，無論是透過 CLI、API 還是 MCP 皆然。這也包含管理員：一般成員和管理員仍可列出、檢視、暫停、恢復、封存和刪除所有沙箱，但無法進入他人建立的沙箱內部。使用帳戶權杖建立的沙箱，只能使用相同的權杖存取。在記錄權杖之前建立的沙箱，以及由 Amp orb 或 Claude Code 工作階段使用自身憑證建立的沙箱，因為沒有指定建立者，所以在設定啟用期間，沒有人可以進入其內部。為整合服務提供支援的沙箱則遵循其專屬規則：只有管理員可以進入其內部。被拒絕的請求會收到 `forbidden` 錯誤。

## 評估設定時間與總成本 {#measure-value}

從一個儲存庫及其標準建置或測試指令開始。比較在進行單一變更（例如啟用相容的共用快取或準備 [就緒的 Mac](#ready-macs)。請分別記錄以下案例：

- **沒有儲存庫快照的新沙盒：** 從請求到首次成功建置的時間，包含容量等待、開機、簽出、設定與編譯。
- **具有相符儲存庫快照的新 Mac：** 相同的端到端時間，加上快照提交與準備成本。若缺少快照，則會改為採用首次使用路徑。
- **恢復的工作階段：** 從恢復到成功建置的時間，包含保留的檔案與建置產物。這不是冷啟動結果。
- **現有工作階段中的原始碼變更：** 代表性編輯後的同步與建置時間，以及在可用情況下觀察到的快取命中、未命中與傳輸。

重複每個案例並回報樣本數、中位數與觀察到的最慢時間，記錄中需包含失敗與容量拒絕的情況。明確記錄快照狀態與快取狀態：保留的建置產物、恢復的快照輸出與遠端快取下載是不同的重用形式。快速的重複建置無法證明首次使用也很快。

比較相同工作負載的總費用，包含執行中的沙盒使用量、預建置、快取流量以及任何剩餘的 CI 費用。請使用 [計費條款](#pricing) 與你帳戶的「使用量」頁面；Linux CPU 保證也是計費下限。暫停的沙盒不會產生執行中的運算費用，但僅憑此一點無法證明總帳單會更低。請保留<.localized_link href="/guides/features/cache">快取指南</.localized_link>中建置系統特定的先決條件；Linux 或 macOS VM 並不代表跨工具鏈的功能對等。

## 安全性 {#security}

### 隔離 {#security-isolation}

- 每個 sandbox 都是擁有自己核心的獨立虛擬機器。Sandbox 之間或與 CI 作業之間不會共用檔案系統、記憶體或處理程序。
- Sandbox 執行於 Tuist 管理的專屬機器上，與 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 使用相同的機器群.
- 沙盒可以連線至網際網路，除非你或帳號的 [預設政策](#egress-policies) 為其指定 [出站允許清單](#egress)，可將 Linux 沙箱限制為您指定的位址和網域，或僅限 Tuist。白名單具有 [限制](#egress-limits)，因此請像對待 CI 作業一樣，謹慎對待代理從中存取的內容。
- 沙箱無法互相存取，也無法存取其執行的主機或 Tuist 的內部服務。

### 加密 {#security-encryption}

- **傳輸中：** 你透過 CLI、API 或 MCP 傳送至 sandbox 或從其接收的所有內容，皆透過 TLS 傳輸。
- **磁碟與記憶體：** 在 Linux 和 macOS 上，sandbox 的磁碟和暫停 sandbox 的記憶體位於每台機器上的加密磁碟區中。每台機器都有自己的金鑰，Tuist 的伺服器會在機器啟動時釋出該金鑰。
- **Linux 封存與快照** 在上傳前，會使用你帳號的金鑰在機器上進行加密，因此無論儲存在何處都會保持加密狀態。
- **macOS 封存與快照** 遵循儲存空間自身的加密設定。你的帳戶即將支援專屬金鑰，與 Linux 相同。
- **整合憑證**, 例如 Amp 提供者權杖或 Claude 或 Gemini 環境金鑰，皆以加密方式儲存且不會再次顯示。

如果你的帳戶將產物儲存於專屬的 S3 儲存貯體中，沙盒封存檔也會儲存於此，並採用上述加密方式，同時該儲存貯體自身的設定也會一併套用。

### 資料保留 {#security-retention}

- **指令的紀錄** （包含指令、其工作目錄、狀態與結束代碼）會在執行完成後保留 7 天。Tuist 不會儲存你傳遞給指令的環境變數。
- **指令的標準輸入、標準輸出與標準錯誤** 會保留在沙盒自身的磁碟上，並隨沙盒一併刪除。
- **暫停或發生錯誤達 30 天的沙箱將被刪除**, 及其磁碟和封存檔。 [持久沙箱](#persistent) 休眠期間會持續保留，無論時間長短，直到你將其刪除為止；發生錯誤的沙箱則會在 30 天後刪除。Amp orbs 遵循 Amp 的規則：Linux orbs 會保留至 Amp 將其刪除，而 macOS orbs 則會在 7 天後刪除。
- **快照預設會保留一週。** 請參閱 [快照](#snapshots).
- **刪除沙盒會一併刪除其磁碟、記憶體與封存檔。** 完成使用後請刪除沙盒，以便盡早清除其中的內容。

### 存取權限 {#security-access}

- 沙盒屬於某個帳戶，其任何成員都可以使用和管理它們，除非管理員 [將存取權限限制為僅限建立者](#creator-only)。帳戶權杖需要 `account:sandboxes:write` 範圍才能執行指令或讀取其輸出。
- 為整合服務（如 Amp orb 或 Claude Code 工作階段）提供支援的沙箱，會保留該工作階段的工作內容與憑證：一般成員可以檢視、暫停、恢復、封存和刪除這些沙箱，但只有管理員可以在其中執行指令、上傳檔案、變更其 [允許清單](#egress) 或讀取其流量日誌。只有管理員可以連線整合服務。來自整合服務的工作階段只能存取該整合服務所連線之帳戶的沙箱。
- 少數擁有基礎設施存取權限的 Tuist 工程師在維護服務或調查問題時，可能會存取沙盒資料。

若要回報漏洞，請發送電子郵件至 [incidents@tuist.dev](mailto:incidents@tuist.dev)。如有其他安全性問題，請發送電子郵件至 [contact@tuist.dev](mailto:contact@tuist.dev).
