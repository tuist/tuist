---
{
  "title": "GitHub",
  "titleTemplate": ":title | Git 代管平台 | 整合 | 指南 | Tuist",
  "description": "了解如何將 Tuist 同 GitHub 整合，以優化工作流程。"
}
---
# GitHub 整合 {#github}

Git 儲存庫係絕大部分軟件項目嘅核心。我哋同 GitHub 整合，直接喺你嘅 pull request 入面提供 Tuist 洞察，並為你節省部分設定，例如同步預設分支。

## 設定 {#setup}

你需要喺你組織嘅 `Integrations` 分頁入面安裝 Tuist GitHub app：
![顯示整合分頁嘅圖片](/images/guides/integrations/gitforge/github/integrations.png)

你亦可以直接從 GitHub 安裝呢個 app。如有需要，請登入 Tuist，授權 GitHub App 以便 Tuist 驗證你對安裝嘅存取權限，然後選擇要連接嘅 Tuist 組織。你必須擁有安裝咗該 app 嘅 GitHub 組織（或個人 GitHub 帳戶）嘅擁有權。僅限你管理嘅 Tuist 組織同你嘅個人 Tuist 帳戶可供選擇。只有當 app 安裝喺你嘅個人 GitHub 帳戶，而且你嘅個人 Tuist 帳戶係唯一選項時，Tuist 先會跳過選擇器。對於 GitHub 組織，即使你嘅個人帳戶係唯一選項，Tuist 都一定會詢問。如果你團隊嘅 Tuist 組織未有列出，請選擇 **之後，你可以喺 GitHub 儲存庫同 Tuist 項目之間加入項目連接：**, 顯示加入項目連接嘅圖片

安裝 app 後，你亦可以唔經 dashboard 直接連接項目：

![CLI：](/images/guides/integrations/gitforge/github/add-project-connection.png)

安裝應用程式後，你亦可以唔經 dashboard 直接連結專案：

- **REST API：** `tuist project repository connect owner/name`，以及 `tuist project repository disconnect` 以移除連結。
- **Model Context Protocol：** `PUT` 同 `DELETE` 喺 `/api/projects/{account_handle}/{project_handle}/vcs-connection`.
- **Model Context Protocol：** `connect_project_repository` 同 `disconnect_project_repository` 工具。

儲存庫必須係 GitHub App 安裝後可以存取嘅，而專案會採用該儲存庫嘅預設分支。帳戶 token 需要 `project:admin:write` 權限範圍。

> [如果你嘅 GitHub 組織使用]
> **IP 白名單**
>
> 如果你嘅 GitHub 組織使用 [GitHub Enterprise Server](https://docs.github.com/en/organizations/keeping-your-organization-secure/managing-security-settings-for-your-organization/managing-allowed-ip-addresses-for-your-organization) 或者你嘅 GitHub 實例設喺防火牆後，請確保將 Tuist 嘅 <.localized_link href="/guides/server/network#outbound-ip-addresses">出站 IP 位址</.localized_link> 加入白名單，等整合可以同你嘅儲存庫通訊。

### Enterprise server {#github-enterprise-server}

Tuist 亦支援整合自行托管嘅 GitHub Enterprise Server (GHES) 實例。喺 GitHub 整合卡片入面，切換至 **由於 GitHub Apps 嘅作用範圍限於單一 GitHub 實例，Tuist 無法喺你嘅 GHES 上重用其 github.com App — 相反，安裝按鈕會引導你通過 GitHub 嘅** 分頁，輸入你嘅 GHES 基礎 URL（例如 `https://github.example.com`），然後點擊安裝。

：GHES 會引導你嘅管理員喺實例上註冊全新嘅 Tuist App，然後將新 App 嘅憑證交返畀 Tuist。Tuist 會按每次安裝加密儲存呢啲憑證，並由始至終用佢哋進行每次 API 調用、webhook 簽名，以及連接到你嘅儲存庫。 [唔需要額外嘅 Tuist 伺服器設定；manifest flow 會自動生成同配置所有嘢。](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest)App 權限同 webhook 事件

Tuist 需要以下

#### 儲存庫權限 {#github-app-permissions}

用於 PR 留言同 bundle 大小檢查： **權限** 用於 PR 評論、bundle 大小檢查同覆蓋率檢查：

| 用途 | 存取 | 權限 |
|---|---|---|
| 元數據 (`metadata`) | 唯讀 | 基本儲存庫元數據；GitHub 規定每個 App 都必須具備 |
| 拉取請求 (`pull_requests`) | 讀寫 | 讀取拉取請求（包括其 head commit SHA），以及列出、發佈和更新 PR 留言 |
| 檢查 (`checks`) | 讀寫 | 建立及更新 check run，包括 bundle 大小與覆蓋率檢查 |
| 內容 (`contents`) | 唯讀 | 讀取並比較 commit，用於私有儲存庫的覆蓋率檢查與 patch 覆蓋率 |

Tuist 使用 `check_run` webhook 事件處理 bundle 大小與覆蓋率檢查嘅動作。manifest flow 會自動設定呢個訂閱。

如果你嘅 App 註冊時未有 **目錄**, 私有儲存庫將無法進行覆蓋率檢查或 patch 覆蓋率，而且 **專案設定 → 程式碼覆蓋率** 喺覆蓋率 gate 開啟時會如此提示。請喺你嘅 GitHub Enterprise Server 實例嘅 App 設定中加入權限，然後喺安裝該 App 嘅位置接受授權。

2026 年 11 月前註冊嘅 App 亦曾要求 **Issues** （讀取與寫入），以及 `Pull request` 與 `Issue comment` 事件。Tuist 唔會用佢哋生成報告同進行檢查。你可以喺 App 設定中移除佢哋；移除權限毋須重新安裝 App 即可生效。

#### Workflows 應用程式權限 {#github-app-workflows}

<.localized_link href="/guides/features/workflows">Workflows</.localized_link> 需要嘅權限比 manifest flow 請求嘅更多。請喺你 instance 嘅 App 設定入面加入呢啲權限，然後喺安裝 App 嘅地方接受新權限：

- **目錄** (`contents`)，唯讀，如果你嘅 App 尚未設定，用嚟接收 push 同 clone 私有儲存庫。
- `Push` 同 `Pull request` 事件，會啟動執行。

#### 輪換憑證 {#rotating-credentials}

Tuist 會儲存你實例嘅 App 私密金鑰同 webhook 秘密。組織管理員可以喺組織整合頁面嘅 GitHub 卡片入面替換兩者，而唔使重新安裝 App：

- **私密金鑰：** 喺你 GitHub 實例嘅 App 設定入面，產生新嘅私密金鑰。撳 **替換私密金鑰…**, ，將下載嘅 PEM 檔案貼入對話框並確認。Tuist 會喺儲存前檢查 GitHub 是否接受該 App 嘅金鑰。然後喺 App 設定入面刪除舊金鑰。GitHub App 可以有多個有效金鑰，所以喺兩個步驟之間唔會有任何功能中斷。
- **Webhook 秘密：** 撳 **輪換 webhook 秘密…** 並喺對話框確認。Tuist 會產生新秘密並透過你嘅 GitHub API 設定到 App。預設情況下，Tuist 會喺之後一小時內繼續接受用舊秘密簽署嘅交付。如果 GitHub 未能確認更新，頁面會顯示 **無法確認秘密更新**. 撳 **重試更新** ，喺檢查 API 連線之後。Tuist 會重新發送已儲存嘅替換，包括重新載入頁面之後；如果回應唔確定，佢唔會恢復舊設定。
- **懷疑 webhook 秘密洩漏：** 揀選 **立即撤銷舊秘密** 喺輪換對話框確認之前。Tuist 會即時停止接受舊秘密，冇重疊期，即使 GitHub 無法確認替換。咁樣可能會中斷交付，直到你重試。要喺唔產生新秘密嘅情況下結束現有重疊，請撳 **撤銷…** 喺 **舊秘密** 列並確認。GitHub 唔會自動重新交付失敗嘅 webhook；復原後請喺 App 嘅進階設定入面重新交付受影響嘅交付。

Tuist 唔會儲存 App 嘅 OAuth 客戶端秘密。你可以喺 App 設定入面刪除客戶端秘密。

如果要在 github.com 上手動設定 App 並配合 self-hosted Tuist 伺服器，請參閱<.localized_link href="/guides/server/self-host/server#platform-github-registering-the-app">self-hosting 指南</.localized_link>.

#### 區分瀏覽器與 API URL {#separate-browser-and-api-urls}

如果工程師透過內部主機名稱存取 GitHub Enterprise，而第三方服務使用外部 proxy，請在點擊安裝前設定這兩個位址：

| 欄位 | 範例 | 使用方 |
|---|---|---|
| **伺服器 URL** | `https://github.internal.company.com` | 你嘅瀏覽器，用於 App 註冊和安裝，以及 Tuist 指向 GitHub 的連結 |
| **API URL** | `https://github-proxy.company.com/api/v3` | Tuist 伺服器，用於 manifest-code 交換、存取權杖、儲存庫存取、PR 留言和檢查 |

API URL 係完整嘅 REST API 基礎 URL，包括 `/api/v3` 或你嘅 proxy 公開嘅等效路徑。Tuist 唔會喺明確指定嘅 API URL 後附加 `/api/v3`。如果一個主機名稱同時適用於你嘅瀏覽器同 Tuist，請留空；現有連線會繼續使用 `<Server URL>/api/v3`.

這兩個位址都必須路由至 **同一個 GitHub Enterprise 實體**. 你嘅瀏覽器只需連線至伺服器 URL，無需連線至 API proxy。Tuist 伺服器只需連線至 API URL，無需連線至內部瀏覽器主機名稱。

對於外部 proxy：

- 使用 Tuist 伺服器信任嘅憑證和解析至公開 IP 位址嘅公開 DNS 嘅 HTTPS。API URL 覆寫唔會繞過 Tuist 嘅私有 IP/SSRF 保護。覆寫必須針對你嘅 Enterprise 實體，而非 `github.com` 或 `*.github.com` 端點。
- 將每個 Tuist <.localized_link href="/guides/server/network#outbound-ip-addresses">出站 IP 位址</.localized_link> 加入白名單.
- 轉發 Tuist 使用嘅 REST API 端點，包括 `POST /api/v3/app-manifests/{code}/conversions`, `POST /api/v3/app/installations/{installation_id}/access_tokens`，以及用於留言和檢查嘅儲存庫 API 端點。呢啲係 GitHub 嘅上游路徑；如果你嘅 proxy 公開唔同嘅前綴，請自行調整。
- 將請求轉發至 GitHub，唔使用 HTTP 重新導向或互動式登入頁面。Tuist 唔會自動跟隨 Enterprise API 重新導向，因此無法繞過公開 IP 檢查。喺設定期間，Tuist 取得 App 憑證之前，必須能夠存取 manifest 轉換端點。GitHub Actions 日誌下載係例外情況：Tuist 僅透過 HTTPS 跟隨簽名封存重新導向，檢查並將每個目的地固定至公開 IP，且唔會轉發安裝權杖。

GitHub 可能會使用其內部主機名稱傳回分頁連結。Tuist 會將已設定 GitHub 實體嘅連結重新基準化至 API URL，並保留你嘅 proxy 路徑前綴；指向唔相關來源嘅連結會被拒絕。

另外，GitHub 必須能夠將 webhook 傳送至 `https://tuist.dev/webhooks/github`（或你 self-hosted Tuist 伺服器上嘅 `/webhooks/github`）。工程師必須能夠返回 Tuist 以完成瀏覽器回呼。API URL 唔會變更呢兩個目的地。

組織管理員亦可以使用 **儲存 API URL** 喺整合卡片中變更或清除 API URL。無需重新安裝 App 或重新連接專案。清除佢會恢復為 `<Server URL>/api/v3`。儲存時會驗證 URL 格式，而非 proxy 連線能力。由於安裝查詢會被快取，webhook 處理可能需要長達一分鐘先會使用變更後嘅位址；已喺途中嘅請求可能仍會使用先前嘅位址。

> [!NOTE]
> **僅限 hosted Tuist 伺服器上嘅 Enterprise 方案**
>
> 喺 hosted Tuist 伺服器（`https://tuist.dev`）上，GitHub Enterprise Server 整合僅提供給 **Enterprise** 方案嘅組織。Self-hosted Tuist 部署可在任何方案中使用。

## 拉取/合併請求留言 {#pull-merge-request-comments}

GitHub app 會發佈 Tuist 執行報告，內容包括 PR 摘要，以及最新 <.localized_link href="/guides/features/previews/xcode#pullmerge-request-comments">預覽</.localized_link> 或 <.localized_link href="/guides/features/selective-testing/generated-xcode-project#pullmerge-request-comments">測試</.localized_link> 嘅連結:

Tuist 會隨着結果產出更新同一則留言。Gradle 建構會按每個 root project 同請求嘅任務組合獨立顯示；重新執行相同任務會取代該次執行嘅先前結果。完整嘅建構記錄仍然可以喺 Tuist 上查閱。

預設會啟用留言，以保留現有整合嘅報告功能。如要為專案關閉或重新開啟留言功能，請前往 **專案設定 → 整合** 並切換 **GitHub → 執行報告留言**. 每個專案都有獨立嘅設定；儲存庫連線仍然喺組織設定中管理。

停用留言並唔會停用建構或測試上傳、GitHub Actions 作業摘要、儲存庫連線或其他 GitHub 整合功能。現有留言唔會被刪除。

![顯示 pull request 留言嘅圖片](/images/guides/integrations/gitforge/github/pull-request-comment.png)

> [!NOTE]
> **要求**
>
> 只有當你的 CI 執行已 <.localized_link href="/guides/server/authentication#continuous-integration">通過驗證</.localized_link> 時，先會發佈留言.

> [!NOTE]
> **`GITHUB_REF`**
>
> 如果你有一個自訂工作流，唔係由 PR commit 觸發，而係例如由 GitHub 留言觸發，你可能需要確保 `GITHUB_REF` 變數設定為 `refs/pull/<PR_NUMBER>/merge` 或 `refs/pull/<PR_NUMBER>/head`.
>
> 你可以加上 `GITHUB_REF` 環境變數前綴嚟執行相關指令，例如 `tuist share`： <code v-pre>GITHUB_REF="refs/pull/${{ github.event.issue.number }}/head" tuist share</code>

## Pull request 產物 {#pull-request-artifacts}

喺 GitHub.com 上，Tuist 亦會將執行報告發佈為 [pull request 產物](https://docs.github.com/en/pull-requests/reference/pull-request-artifacts)。佢會喺 pull request 嘅 **Artifacts** 分頁開啟，並首先顯示需要你留意嘅內容：

- **測試失敗**, ，包含錯誤資訊同埋每個測試在過去 30 日其他 CI 執行中通過嘅次數。
- **不穩定測試** ，即係喺同一個 commit 上失敗同通過嘅測試，以及佢哋上次出現不穩定嘅時間。
- **沒有測試嘅變更程式碼**, ，會喺程式碼中顯示。

其後係按模組同檔案分類嘅 Previews、測試執行、建置同覆蓋率。

![Tuist 執行報告作為 pull request 產物，包含測試、覆蓋率同建置嘅摘要，以及不穩定測試](/images/guides/integrations/gitforge/github/pull-request-artifact.png)

Pull request 產物目前處於公開預覽階段，因此每個想查看報告嘅人都需要喺自己嘅 GitHub 帳戶中啟用佢：

1. 喺 GitHub 上，點擊你嘅頭像，然後 **Feature preview**.
2. 揀選 **Pull Request Artifacts**, ，然後點擊 **Enable**.

Pull request 留言對其他人同 GitHub Enterprise Server 仍然可用。關閉 **執行報告留言** 於 **專案設定 → 整合** 會同時關閉兩者。

## GitHub Actions 作業摘要 {#github-actions-job-summary}

Tuist CLI 同 Gradle 外掛程式會將測試同建構結果寫入 [作業摘要](https://github.blog/news-insights/product-news/supercharging-github-actions-with-job-summaries/) GitHub Actions 中。該摘要會連結到 Tuist 上嘅完整報告，入面提供唔穩定測試同 bundle 大小差異等更豐富嘅洞察。

對於 Gradle，每個成功上傳嘅建構或測試報告都會附加自己嘅摘要，並保留由 `gradle/actions/setup-gradle` 等工具寫入嘅其他內容。這需要包含作業摘要支援嘅外掛程式版本；較舊嘅 Gradle 外掛程式版本只會透過 GitHub App 嘅 PR 留言進行報告。作業摘要唔需要連接 GitHub App，而且停用 **執行報告留言** 並唔會影響佢哋。

當有可用嘅 GitHub Actions 摘要目標時，Gradle 會喺結束前等待上傳同摘要完成，即使啟用了 `uploadInBackground` 都係咁。GitHub 會喺工作流步驟完成時擷取摘要。

![顯示 GitHub Actions 作業摘要中 Tuist 執行報告嘅圖片](/images/guides/integrations/gitforge/github/github-actions-job-summary.png)

這喺配合 [合併佇列](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue)時特別有用。合併佇列執行唔會附加到 pull request，所以唔會發佈留言，但作業摘要仍然會顯示結果。

> [!NOTE]
> **要求**
>
> 作業摘要需要成功上傳報告。喺託管嘅 Tuist 伺服器上，你嘅 CI 執行必須 <.localized_link href="/guides/server/authentication#continuous-integration">通過驗證</.localized_link>。啟用網路信任報告發佈後，自行託管嘅實例亦可以接受免憑證報告。
