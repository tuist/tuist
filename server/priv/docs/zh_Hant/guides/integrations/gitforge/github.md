---
{
  "title": "GitHub",
  "titleTemplate": ":title | Git forges | Integrations | Guides | Tuist",
  "description": "瞭解如何將 Tuist 與 GitHub 整合，以強化工作流程。"
}
---
# GitHub 整合 {#github}

Git 儲存庫是絕大多數軟體專案的核心。我們與 GitHub 整合，直接在 Pull Request 中提供 Tuist 洞察，並為你節省一些設定工作，例如同步預設分支。

## 設定 {#setup}

你需要在組織的 `Integrations` 分頁中安裝 Tuist GitHub App：
![顯示整合分頁的圖片](/images/guides/integrations/gitforge/github/integrations.png)

你也可以直接從 GitHub 安裝該 App。如有需要，請登入 Tuist，授權 GitHub App 以便 Tuist 驗證你的安裝存取權限，並選擇要連線的 Tuist 組織。你必須擁有安裝該 App 的 GitHub 組織（或個人 GitHub 帳號）。僅提供你管理的 Tuist 組織和個人 Tuist 帳號。只有當 App 安裝在你的個人 GitHub 帳號上，且你的個人 Tuist 帳號是唯一選項時，Tuist 才會略過選擇步驟。對於 GitHub 組織，即使你的個人帳號是唯一選項，Tuist 也一定會要求確認。如果團隊的 Tuist 組織未列出，請選擇 **建立組織**, 或要求其中一位管理員將你設為管理員。清單會在頁面開啟期間更新，因此只要你在返回 Tuist 後十分鐘內選擇該組織，它就會出現而無需重新開始。當你從 Tuist 開始時，組織已預先選取，此步驟會被略過。

之後，你可以在 GitHub 儲存庫和 Tuist 專案之間新增專案連線：

![顯示新增專案連線的圖片](/images/guides/integrations/gitforge/github/add-project-connection.png)

App 安裝完成後，你也可以在不使用儀表板的情況下連結專案：

- **CLI：** `tuist project repository connect owner/name`，以及使用 `tuist project repository disconnect` 來移除連結。
- **REST API：** 對 `/api/projects/{account_handle}/{project_handle}/vcs-connection` 執行 `PUT` 和 `DELETE`.
- **Model Context Protocol：** `connect_project_repository` 和 `disconnect_project_repository` 工具。

儲存庫必須是 GitHub App 安裝可以存取的，且專案會採用該儲存庫的預設分支。帳號權杖需要 `project:admin:write` 範圍。

> [!TIP]
> **IP 白名單**
>
> 如果你的 GitHub 組織使用 [IP 白名單](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) 或你的 GitHub 執行個體位於防火牆後方，請確保將 Tuist 的 <.localized_link href="/guides/server/network#outbound-ip-addresses">對外 IP 位址</.localized_link> 加入白名單，以便整合功能能與你的儲存庫通訊。

### GitHub Enterprise Server {#github-enterprise-server}

Tuist 也支援與自行託管的 GitHub Enterprise Server (GHES) 執行個體整合。在 GitHub 整合卡片中，切換至 **Enterprise server** 分頁，輸入你的 GHES 基礎 URL（例如 `https://github.example.com`），然後點擊安裝。

由於 GitHub App 的作用範圍限於單一 GitHub 執行個體，Tuist 無法在你的 GHES 上重複使用其 github.com App。相反地，安裝按鈕會引導你通過 GitHub 的 [App manifest 流程](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest)：GHES 會引導你的管理員在執行個體上註冊全新的 Tuist App，然後將新 App 的憑證交還給 Tuist。Tuist 會針對每次安裝加密儲存這些憑證，並將其用於之後的每一次 API 呼叫、Webhook 簽章以及連結到你的儲存庫。

不需要額外的 Tuist 伺服器設定；manifest 流程會自動產生並配置所有內容。

#### App 權限與 Webhook 事件 {#github-app-permissions}

Tuist 需要以下 **儲存庫權限** 用於 PR 評論、Bundle 大小檢查和覆蓋率檢查：

| 權限 | 存取權 | 用途 |
|---|---|---|
| 中繼資料 (`metadata`) | 唯讀 | 基本儲存庫中繼資料；GitHub 要求每個 App 都必須具備 |
| 拉取請求 (`pull_requests`) | 讀寫 | 讀取拉取請求（包含其 head commit SHA），以及列出、發布與更新 PR 評論 |
| 檢查 (`checks`) | 讀寫 | 建立和更新 check run，包括 Bundle 大小和覆蓋率檢查 |
| 內容 (`contents`) | 唯讀 | 讀取並比較 commit，用於私有儲存庫的覆蓋率檢查和補丁覆蓋率 |

Tuist 使用 `check_run` webhook 事件來處理 Bundle 大小與覆蓋率檢查的動作。Manifest flow 會自動設定此訂閱。

如果你的 App 註冊時未包含 **內容**, 私有儲存庫將無法進行覆蓋率檢查或補丁覆蓋率，且 **專案設定 → 程式碼覆蓋率** 在覆蓋率門檻啟用時會如此提示。請在你的 GitHub Enterprise Server 執行個體的 App 設定中新增此權限，然後在安裝該 App 的位置接受此變更。

2026 年 11 月之前註冊的應用程式還要求了 **Issues** （讀寫），以及 `Pull request` 和 `Issue comment` 事件。Tuist 不會將其用於報告與檢查。你可以在 App 設定中移除它們；移除權限無需重新安裝 App 即可生效。

#### Workflows 的應用程式權限 {#github-app-workflows}

<.localized_link href="/guides/features/workflows">Workflows</.localized_link> 需要的權限超出了 manifest 流程的請求範圍。請在你的執行個體的 App 設定中新增這些權限，然後在安裝該 App 的位置接受新權限：

- **內容** (`contents`），唯讀，若你的 App 尚未具備此權限，以便接收 push 和複製私有儲存庫。
- `Push` 和 `Pull request` 事件，用來啟動執行。

#### 輪換憑證 {#rotating-credentials}

Tuist 會儲存你的執行個體的應用程式私密金鑰和 Webhook 密鑰。組織管理員可以在組織整合頁面的 GitHub 卡片中替換這兩者，而無需重新安裝應用程式：

- **私密金鑰：** 在 GitHub 執行個體的應用程式設定中，產生新的私密金鑰。點擊 **取代私密金鑰…**, 將下載的 PEM 檔案貼到對話方塊中並確認。Tuist 會在儲存前檢查 GitHub 是否接受該應用程式的金鑰。然後在應用程式設定中刪除舊金鑰。GitHub 應用程式可以有多個作用中的金鑰，因此在這兩個步驟之間不會中斷運作。
- **Webhook 密鑰：** 點擊 **輪換 Webhook 密鑰…** 並在對話方塊中確認。Tuist 會產生新的密鑰，並透過你的 GitHub API 將其設定在應用程式上。預設情況下，Tuist 會在接下來的一小時內繼續接受使用舊密鑰簽署的傳遞。如果 GitHub 無法確認更新，頁面會顯示 **無法確認密鑰更新**. 點擊 **重試更新** 在檢查 API 連線後。Tuist 會重新傳送儲存的替換密鑰，包括在重新載入頁面後；它不會在回應不確定時還原舊設定。
- **懷疑 Webhook 密鑰洩漏：** 選取 **立即撤銷舊密鑰** 在輪換對話方塊中，然後再確認。Tuist 會立即停止接受舊密鑰，不會有重疊期，即使 GitHub 無法確認替換密鑰。這可能會中斷傳遞，直到你重試為止。若要在不產生新密鑰的情況下結束現有的重疊期，請點擊 **撤銷…** 在 **先前的密鑰** 列中並確認。GitHub 不會自動重新傳遞失敗的 Webhook；在復原後，請從應用程式的進階設定中重新傳遞受影響的項目。

Tuist 不會儲存應用程式的 OAuth 客戶端密鑰。你可以在應用程式設定中刪除客戶端密鑰。

若要在 github.com 上手動設定 App 並搭配自架 Tuist 伺服器，請參閱<.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">自架指南</.localized_link>.

#### 區分瀏覽器與 API URL {#separate-browser-and-api-urls}

如果工程師透過內部主機名稱存取 GitHub Enterprise，而第三方服務使用外部代理伺服器，請在點擊安裝前設定這兩個位址：

| 欄位 | 範例 | 使用對象 |
|---|---|---|
| **伺服器 URL** | `https://github.internal.company.com` | 你的瀏覽器，用於 App 註冊與安裝，以及從 Tuist 連至 GitHub 的連結 |
| **API URL** | `https://github-proxy.company.com/api/v3` | Tuist 的伺服器，用於 manifest-code 交換、存取權杖、儲存庫存取、PR 評論與檢查 |

API URL 是完整的 REST API 基礎 URL，包含 `/api/v3` 或你的代理伺服器公開的等效路徑。Tuist 不會將 `/api/v3` 附加到明確的 API URL 後。如果你的瀏覽器和 Tuist 都能使用同一個主機名稱，請將其留空；現有連線會繼續使用 `<Server URL>/api/v3`.

兩個位址都必須路由至 **同一個 GitHub Enterprise 執行個體**. 你的瀏覽器只需連線至 Server URL，無需連線至 API 代理。Tuist 的伺服器只需連線至 API URL，無需連線至內部瀏覽器主機名稱。

對於外部代理：

- 使用 HTTPS 並搭配 Tuist 伺服器信任的憑證，且公開 DNS 需解析為公開 IP 位址。API URL 覆寫不會繞過 Tuist 的私有 IP/SSRF 防護。覆寫目標必須是你的 Enterprise 執行個體，而非 `github.com` 或 `*.github.com` 端點。
- 將每個 Tuist <.localized_link href="/guides/server/network#outbound-ip-addresses">出站 IP 位址</.localized_link> 加入白名單.
- 轉發 Tuist 使用的 REST API 端點，包括 `POST /api/v3/app-manifests/{code}/conversions`, `POST /api/v3/app/installations/{installation_id}/access_tokens`，以及用於留言和檢查的儲存庫 API 端點。這些是 GitHub 的上游路徑；如果你的代理公開不同的前綴，請轉換這些路徑。
- 將請求轉發至 GitHub 時，請勿使用 HTTP 重新導向或互動式登入頁面。Tuist 不會自動追蹤 Enterprise API 重新導向，因此無法繞過公開 IP 檢查。在設定期間，Tuist 取得 App 憑證之前，必須能夠連線至 manifest 轉換端點。GitHub Actions 日誌下載是例外情況：Tuist 僅透過 HTTPS 追蹤已簽名封存檔的重新導向，檢查並將每個目的地固定至公開 IP，且不會轉發安裝權杖。

GitHub 可能會使用其內部主機名稱傳回分頁連結。Tuist 會將來自已設定 GitHub 執行個體的連結基準重新設定為 API URL，並保留你代理的路徑前綴；拒絕連線至不相關來源的連結。

另外，GitHub 必須能夠將 webhook 傳送至 `https://tuist.dev/webhooks/github`（或在你自行託管的 Tuist 伺服器上為 `/webhooks/github`）。工程師必須能夠返回 Tuist 以完成瀏覽器回呼。API URL 不會變更這兩個目的地。

組織管理員也可以使用 **儲存 API URL** 整合卡片中的選項來變更或清除現有 Enterprise 整合的 API URL。無需重新安裝 App 或重新連線專案。清除它會還原為 `<Server URL>/api/v3`。儲存時僅會驗證 URL 格式，不會驗證代理連線能力。Webhook 處理最多可能需要一分鐘才能使用變更後的位址，因為安裝查詢結果已快取；已在傳送中的請求可能仍會使用先前的位址。

> [!NOTE]
> **僅限託管 Tuist 伺服器上的 Enterprise 方案**
>
> 在託管的 Tuist 伺服器 (`https://tuist.dev`) 上，GitHub Enterprise Server 整合僅提供給採用 **Enterprise** 方案的組織。自行託管的 Tuist 部署可在任何方案中使用。

## Pull/Merge 請求留言 {#pull-merge-request-comments}

GitHub 應用程式會發布 Tuist 執行報告，其中包含 PR 的摘要，並附有最新 <.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">預覽</.localized_link> 或 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">測試</.localized_link> 的連結:

Tuist 會在結果傳回時更新單一評論。Gradle 建置會針對每個根專案和請求的工作集分別顯示；重新執行相同的工作會取代該次執行的先前結果。完整的建置歷史記錄仍可於 Tuist 上檢視。

預設啟用評論，以保留現有整合的報告功能。若要為專案關閉或重新開啟此功能，請開啟 **專案設定 → 整合** 並切換 **GitHub → 執行報告評論**. 每個專案都有各自的設定；儲存庫連線仍於組織設定中管理。

停用評論不會停用建置或測試上傳、GitHub Actions 作業摘要、儲存庫連線或其他 GitHub 整合功能。現有的評論不會被刪除。

![顯示 Pull Request 評論的圖片](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [!NOTE]
> **必要條件**
>
> 僅當你的 CI 執行已 <.localized_link href="/guides/server/authentication#continuous-integration">驗證</.localized_link> 時，才會發布評論.

> [!NOTE]
> **`GITHUB_REF`**
>
> 如果你有一個自訂工作流程，不是由 PR 提交觸發，而是例如由 GitHub 評論觸發，你可能需要確保 `GITHUB_REF` 變數設定為 `refs/pull/<PR_NUMBER>/merge` 或 `refs/pull/<PR_NUMBER>/head`.
>
> 你可以使用帶前置 `GITHUB_REF` 環境變數的方式來執行相關命令，例如 `tuist share`： <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## 拉取請求產出物 {#pull-request-artifacts}

在 GitHub.com 上，Tuist 也會將執行報告發布為 [拉取請求產出物](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts)。它會在拉取請求的 **產出物** 分頁中開啟，並首先顯示需要您關注的事項：

- **測試失敗**, ，包含錯誤資訊以及在過去 30 天內其他 CI 執行中各測試通過的頻率。
- **不穩定測試** ，即在同一個 commit 上失敗又通過的測試，以及它們上次發生不穩定的時間。
- **未包含測試的變更行**, ，顯示在程式碼中。

接下來是依模組和檔案分類的預覽、測試執行、建置和覆蓋率。

![Tuist 執行報告作為拉取請求產出物，包含測試、覆蓋率和建置的摘要，以及不穩定測試](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

拉取請求產出物目前處於公開預覽階段，因此每位想要查看報告的使用者都需要在自己的 GitHub 帳號中啟用它：

1. 在 GitHub 上，點擊您的個人頭像，然後選擇 **功能預覽**.
2. 選取 **拉取請求產出物**, ，然後點擊 **啟用**.

拉取請求留言對其他所有人以及 GitHub Enterprise Server 仍然可用。關閉 **執行報告評論** 在 **專案設定 → 整合** 會同時關閉這兩者。

## GitHub Actions 作業摘要 {#github-actions-job-summary}

Tuist CLI 和 Gradle 外掛程式會將測試與建置結果寫入 [作業摘要](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/)  GitHub Actions 中。該摘要會連結至 Tuist 上的完整報告，其中提供不穩定測試和套件大小差異等更豐富的洞察。

對於 Gradle，每個成功上傳的建置或測試報告都會附加其自身的摘要，並保留由 `gradle/actions/setup-gradle` 等工具寫入的其他內容。這需要包含作業摘要支援的外掛程式版本；較舊的 Gradle 外掛程式版本僅透過 GitHub 應用程式的 PR 評論進行報告。作業摘要不需要連線 GitHub 應用程式，且停用 **執行報告評論** 不會影響它們。

當 GitHub Actions 摘要目的地可用時，Gradle 會在結束前等待上傳和摘要完成，即使啟用了 `uploadInBackground` 也是如此。GitHub 會在工作流程步驟完成時擷取摘要。

![顯示 GitHub Actions 作業摘要中 Tuist 執行報告的圖片](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

這在搭配 [合併佇列](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue)時特別有用。合併佇列執行不會附加至 Pull Request，因此不會發布評論，但作業摘要仍會呈現結果。

> [!NOTE]
> **必要條件**
>
> 作業摘要需要成功上傳報告。在託管的 Tuist 伺服器上，你的 CI 執行必須經過 <.localized_link href="/guides/server/authentication#continuous-integration">驗證</.localized_link>。當啟用網路信任的報告發布時，自行託管的執行個體也可以接受免憑證的報告。
