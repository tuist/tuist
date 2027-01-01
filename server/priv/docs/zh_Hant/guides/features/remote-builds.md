---
{
  "title": "遠端建置",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "無需事先推送，即可從任何機器（包括 Linux 和雲端代理程式）在 Tuist 的 Runner 上建置和測試你的 App。"
}
---
# 遠端建置 {#remote-builds}

遠端建置會在你的帳號的其中一個 <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link> 上執行建置或測試，而你可以留在本機上。CLI 會原封不動地傳送你的工作目錄，包含未提交的變更，因此無需事先推送。接著，它會將日誌串流傳輸到你的終端機，並將建置產生的結果（例如可在雲端模擬器上嘗試的 App）回傳給你。

適用情境：

- **代理程式。** Linux 容器中的程式碼代理程式可以修改程式碼、建置 App 並進行測試，無需擁有 Mac 或相關工具鏈。
- **本機無法執行的建置。** 從 Linux 建置 iOS App，或使用你未安裝的 Xcode 版本進行建置。
- **釋放本機資源。** 當建置在其他地方執行時，讓你的電腦保持可用狀態。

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

若要針對你的簽出執行任何其他指令，例如 `tuist exec -- npm test`，請改用<.localized_link href="/guides/features/sandboxes#cli-run-checkout">沙盒</.localized_link>。

## 遠端建置的運作方式 {#how-it-runs}

每次遠端建置都是在你帳號的全新 Runner 上執行的工作：

- **你的原始碼，而非複製品。** CLI 會上傳你所在的 commit 以及未提交變更的 patch（包含未追蹤的檔案）。Runner 永遠不會複製儲存庫，因此建置適用於私有儲存庫以及僅存在於你本機上的 commit。上傳的原始碼會在建置完成約一天後刪除。
- **CI 的快取，唯讀。** 該工作會掛載你的 CI 保留在 Tuist Runner 上的快取，因此啟動時已具備資料。它會讀取這些快取但不會儲存，因為你的變更尚未經過審查。
- **僅供成員使用的預覽** 建置產生的預覽包含未提交的程式碼，因此即使專案是公開的，也只有擁有專案存取權限的成員才能開啟。
- **你的設定。** 儲存庫中的指令碼會準備 Runner，而帳號的 [建置機密](#secrets) 可讓它存取私有相依性。

一個工作最多可執行 60 分鐘，並會與你的 CI 工作一同顯示在帳號的 Runners 儀表板中。

## 追蹤、分離與取消 {#jobs}

建置指令會追蹤其工作直到結束，而 Ctrl-C 可以取消它。傳遞 `--detach` 可將工作加入佇列並立即返回其儀表板連結和工作 ID。然後可以從任何機器追蹤或停止它：

| 指令 | 說明 |
| --- | --- |
| `tuist runner job show <job>` | 顯示工作的狀態與結論 |
| `tuist runner job logs <job> --follow` | 列印工作的日誌，並持續列印直到結束 |
| `tuist runner job cancel <job>` | 取消工作 |

## 代理程式、API 與 MCP {#agents}

代理程式會像您一樣啟動遠端建置，使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote`。啟動建置需要帳戶管理員身分或 `account:remote_builds:write` 權限範圍。該權限範圍可啟動、追蹤及取消帳戶的遠端建置，但不包含管理執行器設定檔、機密或磁碟區；而僅限於特定專案的權杖則只能追蹤及取消這些專案的建置。由其啟動的建置不會收到帳戶的 [機密](#secrets). 連線至帳戶的 <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 和 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 環境在登入時會自動取得這些機密，因此不需要您的權杖。

其他工具可以使用與 CLI 相同的端點：`createRemoteBuild` 會將建置加入佇列，而 `getRemoteBuild` 會傳回其工作與 Preview。請參閱 [API 參考文件](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 的 `start_remote_build` 工具會建置或測試已推送到專案連線儲存庫的 commit；它無法傳送未提交的變更。連線的 Amp orbs 和 Claude Code sessions 中的代理程式可以使用自己的身分權杖來呼叫它。使用 `get_runner_job` 和 `list_runner_job_logs` 追蹤建置。以這種方式啟動的 Gradle 建置會與最新的 Tuist 版本共用其 APK。

## 建置機密 {#secrets}

私有相依性需要憑證，例如私有套件儲存庫的權杖。請將它們作為機密儲存在保管庫中，並將保管庫連線至接收它們作為環境變數的遠端建置專案。你可以在以下位置執行這兩項操作： **設定 > 保管庫** 或使用 CLI：

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

每一個儲存的機密都有可能洩漏，因此請盡量減少儲存數量。建議使用僅能讀取建置所需內容且會過期的憑證，並在無人使用時將其刪除。 **最後使用時間** 在保管庫頁面上會顯示哪些機密被使用過。

保管庫在連線之前不會生效。你可以再次執行指令將其連線至更多專案，或使用 `--all-projects` 將其連線至所有專案（包含後續新增的專案）。連線至同一專案的兩個保管庫不能包含同名的機密。

建置會執行呼叫者上傳的原始碼，因此啟動建置的人可以讀取它接收到的機密。這就是為什麼只有由已登入且能管理帳號機密的人員啟動的建置才會接收機密。由其他成員、代理程式和帳號權杖啟動的建置不會接收機密，其日誌中也會說明這一點。

機密值會在工作日誌中被遮蔽。名稱必須以字母或底線開頭，僅包含字母、數字和底線，且不能以 Tuist 自行設定的 `TUIST_` 開頭。會改變建置執行內容的名稱（例如 `PATH`）, `BASH_ENV` 以及以 `LD_` 開頭的名稱也會被拒絕。一個值最多可容納 32 KB，一個帳號最多可容納 100 個機密。

GitHub Actions 作業不會接收帳戶機密，而是使用 GitHub 本身的機密。而 <.localized_link href="/guides/features/workflows#secrets">工作流程</.localized_link> 則可從連線至其儲存庫的密鑰庫中取得。

### 確保機密安全 {#secrets-reach}

保管庫外部的三個因素也會決定誰可以存取其機密：

- 遠端建置會載入你的儲存庫 CI 作業所儲存的<.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">快取磁碟區</.localized_link>。如果任何分支都可以儲存它們，來自分支的程式碼可能會出現在包含機密的建置中。請僅允許預設分支進行儲存。
- 使用你的登入憑證在你的機器上執行 CLI 的代理程式，其行為與你相同，其建置也會接收你所能接收的機密。請為代理程式指派專屬的身分識別，例如已連線的 Amp 或 Claude Code 環境，或是帳戶權杖。
- 如果 Linux 建置的 `[remote.linux] profile` 使用帳戶映像檔，它將執行該映像檔中的內容。任何能變更映像檔或設定檔的人（包括以管理員身分連線至 MCP 伺服器的代理程式），都能存取在其中執行的建置機密。

### 存取與活動 {#secrets-access}

僅限帳戶管理員、擁有 **檢視機密** 或 **管理機密** 權限的角色，以及擁有所有專案 `account:secrets:read` 或 `account:secrets:write` 範圍的帳戶權杖，才能檢視或變更帳戶的保管庫。值不會再次顯示，且 Tuist 會使用帳戶專屬金鑰進行加密。

只有在儀表板或使用 CLI 登入的使用者，才能新增機密或連線保管庫。環境變數可以變更建置執行的內容，因此能新增機密的代理程式或洩漏的權杖，也能讀取建置的其他機密。帳戶權杖和 MCP 用戶端仍可變更現有權杖的值（例如輪換），以及中斷連線或刪除它們。

如果保管庫已連線至所有專案，系統會拒絕將其從單一專案中斷連線，否則會導致該專案的建置繼續接收其機密。請先使用 `--all-projects` 將其中斷連線，然後再連線需要它的專案。

**設定 > 保管庫** 也會記錄誰變更了每個保管庫、哪些作業接收了其機密，以及哪些作業被拒絕。Tuist 會在作業接收機密前記錄傳遞情況。刪除保管庫或機密時，紀錄仍會保留，也可透過 `tuist secret events`（為腳本新增 `--json`）、`GET /api/accounts/{account_handle}/vault-events` 以及 MCP 伺服器取得。

開啟接收過機密的作業的終端機或畫面，需要具備變更機密的權限，因為在作業中的任何人都能讀取這些機密。
