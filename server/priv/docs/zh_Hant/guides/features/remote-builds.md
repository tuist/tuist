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

代理程式會像您一樣啟動遠端建置，使用 `tuist xcodebuild --remote` 或 `tuist gradle --remote`。啟動建置需要帳戶管理員身分或 `account:remote_builds:write` 權限範圍。該權限範圍可啟動、追蹤及取消帳戶的遠端建置，但不包含管理執行器設定檔、機密或磁碟區；而僅限於特定專案的權杖則只能追蹤及取消這些專案的建置。由其啟動的建置不會收到帳戶的 [建置機密](#secrets). 連線至帳戶的 <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> 和 <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code sessions</.localized_link> 環境在登入時會自動取得這些機密，因此不需要您的權杖。

其他工具可以使用與 CLI 相同的端點：`createRemoteBuild` 會將建置加入佇列，而 `getRemoteBuild` 會傳回其工作與 Preview。請參閱 [API 參考文件](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 的 `start_remote_build` 工具會建置或測試已推送到專案連線儲存庫的 commit；它無法傳送未提交的變更。連線的 Amp orbs 和 Claude Code sessions 中的代理程式可以使用自己的身分權杖來呼叫它。使用 `get_runner_job` 和 `list_runner_job_logs` 追蹤建置。以這種方式啟動的 Gradle 建置會與最新的 Tuist 版本共用其 APK。

## 建置機密 {#secrets}

私有相依性需要憑證，例如私有套件儲存庫的權杖。請將它們儲存為帳戶的建置機密，遠端建置會以環境變數的形式接收這些機密：

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

建置只有在啟動者有權管理這些祕密時，才會接收它們：啟動者必須是帳戶管理員，或是擁有 `account:runners:write` 權限範圍且可存取所有專案的權杖。由於祕密屬於整個帳戶，因此權限僅限於部分專案的權杖永遠不會接收這些祕密。建置會執行啟動者傳送的指令稿，因此任何能夠帶著這些祕密啟動建置的人，都能讀取這些祕密。由代理程式使用 `account:remote_builds:write` 權限啟動的建置（包括 Amp orbs 和 Claude Code 工作階段），則不會接收這些祕密。即使帳戶設為公開，也只有帳戶成員才能列出祕密名稱。

機密值會在工作日誌中被遮蔽。名稱必須以字母或底線開頭，僅包含字母、數字和底線，且不能以 `TUIST_` 開頭，因為這是 Tuist 自行設定的。值最多可容納 32 KB，而一個帳號最多可容納 100 個機密。
