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

Agents 啟動遠端建置嘅方式同你一樣，使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote`。啟動建置需要帳戶管理員或 `account:remote_builds:write` 權限。呢個權限可以啟動、追蹤同取消帳戶嘅遠端建置，但無法管理 runner profiles、secrets 或 volumes，而僅限於某啲專案嘅 token 就只能追蹤同取消嗰啲專案嘅建置。佢啟動嘅建置唔會收到帳戶嘅 [build secrets](#secrets). 連接至帳戶嘅環境所產生嘅 <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 同 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 喺登入時就會自動取得呢個權限，所以唔需要你提供自己嘅 token。

其他工具可以使用同 CLI 一樣嘅 endpoints：`createRemoteBuild` 會將構建加入 queue，而 `getRemoteBuild` 會返返佢嘅 job 同 Preview。請參閱 [API 參考](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 嘅 `start_remote_build` 工具會構建或測試已經推送咗去 project 連接嘅 repository 嘅 commit；佢唔能夠發送未提交嘅改動。連接咗嘅 Amp orbs 同 Claude Code sessions 入面嘅 agents 可以用佢哋自己嘅 identity token 嚟呼叫佢。使用 `get_runner_job` 同 `list_runner_job_logs` 嚟追蹤構建。用呢種方式啟動嘅 Gradle 構建會將其 APK 分享畀最新嘅 Tuist release。

## Build secrets {#secrets}

私有依賴需要憑證，例如私有套件庫嘅 token。請將佢哋儲存為帳戶嘅建置 secrets，遠端建置會以環境變數嘅形式接收佢哋：

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

建置只會喺啟動者有權管理 secrets 嘅情況下先會接收佢哋：即係帳戶管理員，或具有 `account:runners:write` 權限嘅 token。建置會執行啟動者傳送嘅腳本，因此任何能夠帶住 secrets 啟動建置嘅人都可以讀取佢哋。Agents 使用 `account:remote_builds:write` 權限啟動嘅建置，包括 Amp orbs 同 Claude Code sessions，都唔會接收呢啲 secrets。只有帳戶成員先可以列出 secret 名稱，即使帳戶係公開嘅都一樣。

Secret 嘅值會喺 job 嘅 log 入面被遮蔽。名稱必須以字母或底線開頭，只包含字母、數字同底線，並且唔能夠以 `TUIST_` 開頭，因為呢個係 Tuist 自己設定嘅。一個值最大可以容納 32 KB，一個帳戶最多可以容納 100 個 secrets。
