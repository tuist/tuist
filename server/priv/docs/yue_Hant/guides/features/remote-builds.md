---
{
  "title": "遠端構建",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "無需先推送，即可從任何機器（包括 Linux 和雲端代理）喺 Tuist Runners 上構建同測試你嘅 App。"
}
---
# 遠端構建 {#remote-builds}

遠端構建會喺你帳戶嘅其中一個 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 上執行你嘅構建或測試，而你就留喺自己部機度。CLI 會原封不動咁發送你嘅 checkout，包括未提交嘅改動，所以唔需要先推送。然後佢會將 log 串流到你嘅 terminal，並將構建產生嘅結果交返畀你，例如可以喺雲端模擬器度試玩嘅 App。

用途：

- **AI 代理。** Linux 容器入面嘅 coding agent 可以改 code、構建 App 同埋試行，完全唔需要擁有 Mac 或相關 toolchain。
- **你部機跑唔到嘅構建。** 喺 Linux 上構建 iOS App，或者用你未安裝嘅 Xcode 版本嚟構建。
- **解放你部機。** 構建喺其他地方執行時，你部機就可以繼續做其他嘢。

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

要對你嘅 checkout 執行任何其他指令，例如 `tuist exec -- npm test`，請改用<.localized_link href="/guides/features/sandboxes#cli-run-checkout">沙盒</.localized_link>。

## 遠端構建點樣運作 {#how-it-runs}

每次遠端構建都係你帳戶入面一個全新 runner 上嘅 job：

- **你嘅 source，唔係 clone。** CLI 會上傳你所在嘅 commit 同埋未提交改動嘅 patch，包括 untracked files。Runner 永遠唔會 clone 個 repository，所以構建適用於私有 repository 以及只存在於你部機嘅 commit。上傳嘅 source 會喺構建完成大約一日後刪除。
- **CI 嘅快取，唯讀。** Job 會掛載你嘅 CI 喺 Tuist Runners 上保留嘅快取，所以一開始就係熱嘅。佢會讀取快取但永遠唔會儲存，因為你嘅改動仲未經過 review。
- **僅限成員使用嘅 Previews** Build 產生嘅 Preview 包含未提交嘅工作，所以即使專案係公開，都只有擁有存取權限嘅成員先可以開啟。
- **你嘅設定。** Repository 入面嘅 script 會準備好 runner，而帳戶嘅 [build secrets](#secrets) 會賦予佢存取私有 dependencies 嘅權限。

一個 job 最多可以運行 60 分鐘，並會同你嘅 CI jobs 一齊顯示喺帳戶嘅 Runners dashboard 入面。

## 追蹤、分離同取消 {#jobs}

構建指令會追蹤佢嘅 job 直到結束，按 Ctrl-C 可以取消。傳入 `--detach` 可以將 job 加入 queue 並即時返返 dashboard link 同 job ID。然後你可以從任何機器追蹤或停止佢：

| 指令 | 作用 |
| --- | --- |
| `tuist runner job show <job>` | 顯示 job 嘅狀態同結論 |
| `tuist runner job logs <job> --follow` | 輸出 job 嘅 log，並持續輸出直到結束 |
| `tuist runner job cancel <job>` | 取消 job |

## Agents、API 同 MCP {#agents}

Agents 啟動遠端建置嘅方式同你一樣，使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote`。啟動建置需要帳戶管理員或 `account:remote_builds:write` 權限。呢個權限可以啟動、追蹤同取消帳戶嘅遠端建置，但無法管理 runner profiles、secrets 或 volumes，而僅限於某啲專案嘅 token 就只能追蹤同取消嗰啲專案嘅建置。佢啟動嘅建置唔會收到帳戶嘅 [機密](#secrets). 連接至帳戶嘅環境所產生嘅 <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 同 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 喺登入時就會自動取得呢個權限，所以唔需要你提供自己嘅 token。

其他工具可以使用同 CLI 一樣嘅 endpoints：`createRemoteBuild` 會將構建加入 queue，而 `getRemoteBuild` 會返返佢嘅 job 同 Preview。請參閱 [API 參考](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 嘅 `start_remote_build` 工具會構建或測試已經推送咗去 project 連接嘅 repository 嘅 commit；佢唔能夠發送未提交嘅改動。連接咗嘅 Amp orbs 同 Claude Code sessions 入面嘅 agents 可以用佢哋自己嘅 identity token 嚟呼叫佢。使用 `get_runner_job` 同 `list_runner_job_logs` 嚟追蹤構建。用呢種方式啟動嘅 Gradle 構建會將其 APK 分享畀最新嘅 Tuist release。

## Build secrets {#secrets}

私有依賴需要憑證，例如私有 package repository 嘅 token。請將佢哋儲存為 vault 入面嘅機密，並將 vault 連接到需要喺遠端 build 接收佢哋作為環境變數嘅 project。你可以喺以下位置進行呢兩項設定： **Settings > Vaults** 或者使用 CLI：

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

每個儲存嘅機密都有洩漏風險，所以請盡量減少儲存數量。優先使用只能讀取 build 所需內容且會過期嘅憑證，並喺冇人使用時將佢刪除。 **最後使用** vault 頁面會顯示邊啲機密係最近使用過嘅。

除非你連接 vault，否則佢唔會存取任何內容。你可以再次執行指令嚟連接更多 project，或者使用 `--all-projects` 連接所有 project（包括之後新增嘅）。連接同一個 project 嘅兩個 vault 唔可以包含同名嘅機密。

Build 會執行上傳者提供嘅 source，所以啟動 build 嘅人就可以讀取佢接收到嘅機密。因此，只有由已登入且可以管理 account 機密嘅用戶啟動嘅 build 先會接收機密。其他成員、agent 同 account token 啟動嘅 build 唔會接收機密，佢哋嘅 log 亦會顯示呢點。

機密值會喺 job log 中被遮罩。名稱必須以字母或底線開頭，只包含字母、數字同底線，並且唔可以 `TUIST_` 開頭，因為呢個係 Tuist 自己設定嘅。會改變 build 執行內容嘅名稱，例如 `PATH`, `BASH_ENV` 同以 `LD_` 開頭嘅名稱亦會被拒絕。每個值最大可達 32 KB，而每個 account 最多可儲存 100 個機密。

GitHub Actions 作業唔會接收帳戶機密，而係使用 GitHub 自身嘅機密。<.localized_link href="/guides/features/workflows#secrets">Workflows</.localized_link> 就可以從連接至其 repository 嘅 vault 取得。

### 防止機密外洩 {#secrets-reach}

除 vault 外，仲有三樣嘢決定邊個可以存取佢嘅機密：

- 遠端 build 會載入你 repository 嘅 CI job 儲存嘅 <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">cache volumes</.localized_link>。如果任何 branch 都可以儲存佢哋，branch 入面嘅 code 就可能出現喺持有機密嘅 build 入面。請只允許 default branch 儲存。
- 使用你嘅登入身份喺你部機度用 CLI 嘅 agent 會睇落同你一樣，佢嘅 build 亦會接收你 build 所接收嘅機密。請為 agent 賦予獨立身份，例如連接嘅 Amp 或 Claude Code 環境，或者使用 account token。
- 如果 `[remote.linux] profile` 使用 account image，Linux build 就會執行該 image 入面嘅內容。任何可以更改 image 或 profile 嘅人，包括以管理員身份連接到 MCP server 嘅 agent，都可以存取喺其中運行嘅 build 嘅機密。

### 存取與活動 {#secrets-access}

只有 account 管理員、具有 **查看機密** 或 **管理機密** 權限嘅角色，以及具有 `account:secrets:read` 或 `account:secrets:write` scope 嘅所有 project account token，先可以查看或更改 account 嘅 vault。值永遠唔會再次顯示，而且 Tuist 會使用你 account 專屬嘅密鑰對佢哋進行加密。

只有已登入嘅用戶先可以喺 dashboard 或使用 CLI 新增機密或連接 vault。環境變數可以改變 build 嘅執行內容，所以如果 agent 或洩漏嘅 token 可以新增環境變數，佢亦可以讀取 build 嘅其他機密。Account token 同 MCP client 仍然可以更改現有嘅機密值，例如輪換佢哋，或者中斷連接或刪除佢哋。

如果 vault 已連接到所有 project，拒絕將佢從單個 project 中斷連接，或者會導致該 project 嘅 build 繼續接收佢嘅機密。請使用 `--all-projects` 中斷連接，然後再連接需要佢嘅 project。

**Settings > Vaults** 亦會記錄邊個更改咗每個 vault、邊啲 job 接收到佢嘅機密以及邊啲被拒絕。Tuist 會喺 job 接收機密之前記錄傳遞。當 vault 或機密被刪除時，記錄會保留，並且亦可以透過 `tuist secret events`（script 請加 `--json`）、`GET /api/accounts/{account_handle}/vault-events` 同 MCP server 查看。

開啟接收到機密嘅 job 嘅終端機或畫面需要更改機密嘅權限，因為任何進入該 job 嘅人都可以讀取佢哋。
