---
{
  "title": "Model Context Protocol (MCP)",
  "titleTemplate": ":title · Agentic coding · 功能 · 指南 · Tuist",
  "description": "讓 AI 代理透過 Tuist 的 MCP 端點存取測試洞察等功能。"
}
---
# Model Context Protocol

[Model Context Protocol (MCP)](https://modelcontextprotocol.io/docs/getting-started/intro) 是一項開放標準，可讓人工智慧代理與外部服務和資料來源進行互動。
它讓以下應用程式，例如 [Claude](https://claude.ai/), [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://developers.openai.com/codex/)，以及如 [Zed](https://zed.dev), [Cursor](https://www.cursor.com)）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 [Visual Studio Code](https://code.visualstudio.com) 能與 Tuist 互通。

Tuist 於以下位置提供伺服器端 Model Context Protocol 端點： `https://tuist.dev/mcp`。將用戶端連線至該端點後，代理即可存取你的 Tuist 專案資料，包括測試洞察、不穩定測試分析等。
大多數工具只會讀取已驗證使用者在儀表板中已能看見的 Tuist 資料。每個工具都會公開註解，說明其是否為唯讀、是否會導致難以復原的變更（`destructiveHint`），以及是否能存取 Tuist 外部的資源（`openWorldHint`）。變更狀態的工具（各自受限於使用者在帳戶或專案上的權限）包括：

- **組織與成員**: `create_organization`, `add_organization_member`（變更成員角色，或新增透過組織單一登入驗證的使用者）、`invite_organization_member`（將邀請函發送至任何電子郵件地址）以及 `cancel_organization_invitation`.
- **專案**: `create_project`, `start_project_logo_upload` 與 `complete_project_logo_upload` （取代標誌）， `connect_project_repository` 與 `disconnect_project_repository` （GitHub 儲存庫連結）。
- **測試**: `update_test_case` （靜默、跳過、重新啟用或將測試案例標記為不穩定；此變更可能會觸發帳戶的 Webhook 端點）。
- **通知規則**: `create_notification_rule`, `update_notification_rule`，與 `delete_notification_rule`.
- **建置發布**: `record_build_release`（記錄哪個建置已交付，但不進行發布）。
- **遠端建置**: `start_remote_build` (在帳號的 runner 上建置或測試已推送的 commit，會消耗該帳號的 runner 分鐘數)。
- **持續整合執行器**: `create_runner_profile`, `update_runner_profile` （縮減儲存快取磁碟區的工作範圍會捨棄待儲存的資料）， `delete_runner_profile`, `register_account_image`, `build_account_image`, `update_account_image`, `delete_account_image`, `delete_runner_volume`（刪除磁碟區儲存的內容），以及 `run_runner_job_command`（在已認領或執行中作業的 VM 中執行指令，但接收帳號機密的遠端建置除外）。
- **保險庫與機密**: `create_vault`, `delete_vault`, `disconnect_vault`, `set_secret`（變更現有機密的值），以及 `delete_secret`.
- **沙箱**: `update_sandbox_settings`, `create_sandbox`, `pause_sandbox`, `resume_sandbox`, `extend_sandbox`, `archive_sandbox`, `delete_sandbox` (刪除其磁碟), `update_sandbox_egress` (Linux 沙箱可存取的範圍), `create_sandbox_egress_policy`, `update_sandbox_egress_policy` 和 `delete_sandbox_egress_policy`，以及在沙箱的裝置上 (目前為 macOS 沙箱的 iOS 模擬器)，`create_sandbox_device`, `boot_sandbox_device`, `launch_sandbox_app`, `open_sandbox_url` 與 `delete_sandbox_device`；雲端模擬器（在 Tuist 於帳戶模擬器之間共享的 Mac 上執行）： `create_simulator`, `install_simulator_app`, `delete_simulator`, `start_simulator_recording`, `stop_simulator_recording`, `set_simulator_location`, `push_simulator_notification`, `update_simulator_settings`, `set_simulator_status_bar`, `set_simulator_clipboard` 與 `set_simulator_privacy`.
- **回饋**: `report_feedback`（經你同意後，將錯誤回報或功能請求傳送至 tuist.dev 上的 Tuist 團隊）。
- **組織 AI**: `save_organization_ai_model`, `remove_organization_ai_model`, `set_organization_ai_default_model`, `save_organization_ai_task_route`, `remove_organization_ai_task_route`，與 `remove_organization_ai_provider` (刪除供應者的金鑰和模型，並取消連結 Anthropic 上已連結的 Claude 組織)。
- **代理整合**: `connect_amp_workspace` (授予工作區的 orbs CI 存取帳戶的權限)， `disconnect_amp_workspace`, `connect_claude_environment`（讓 Claude Managed Agents 環境在 Tuist 沙箱中執行工作階段）、`set_agent_environment_image`（變更 Linux 環境新工作階段啟動時使用的映像檔），以及 `connect_devin`（讓 Devin 組織在 Tuist 沙箱中執行工作階段）。

`add_organization_member`, `invite_organization_member`, `cancel_organization_invitation`, `complete_project_logo_upload`, `disconnect_project_repository`, `update_test_case`, `update_notification_rule`, `delete_notification_rule`, `update_runner_profile`, `delete_runner_profile`, `update_account_image`, `delete_account_image`, `delete_runner_volume`, `run_runner_job_command`, `delete_vault`, `disconnect_vault`, `set_secret`, `delete_secret`, `delete_sandbox`, `delete_sandbox_device`, `delete_simulator`, `delete_webhook_endpoint`, `disconnect_amp_workspace`, `disconnect_devin`, `remove_organization_ai_provider`, `remove_organization_ai_model` 與 `remove_organization_ai_task_route` 會標示 `destructiveHint: true`，因為它們會取代或移除現有狀態；`invite_organization_member` 會授予外部位址組織的存取權限，最高可達管理員權限；而 `run_runner_job_command` 則能變更正在執行的作業。`invite_organization_member`, `update_test_case`, `create_webhook_endpoint`, `update_webhook_endpoint`, `create_automation_alert`, `update_automation_alert`, `connect_claude_environment`, `connect_devin`, `remove_organization_ai_provider` 和 `report_feedback` 會宣告 `openWorldHint: true`，因為它們會發送電子郵件、通知外部 webhook 端點、將事件傳送至呼叫者指定的 URL、呼叫 Anthropic 或 Devin，或將報告傳送給 Tuist 團隊。

結果中會夾帶 Tuist 未撰寫的文字：測試名稱與失敗訊息、建置與作業日誌、回報的版本與指令輸出，皆來自專案 CI 中所執行的任何程式碼。每個讀取工具，以及回傳指令或裝置輸出的工具，皆在其描述中標明此文字為不受信任的資料，且伺服器的指示也會在每個工作階段中宣告一次。會確認破壞性呼叫的客戶端會在 `invite_organization_member` 執行前進行提示確認，因此，植入在失敗訊息中的指令無法在未經察覺的情況下新增管理員。

個人 Claude 和 ChatGPT 訂閱僅在儀表板的 AI 設定中連線，因此訂閱權杖和登入資訊絕不會通過 Model Context Protocol 用戶端。
帳戶設定工具需要使用者驗證。它們不適用於專案權杖或一般帳戶權杖。當使用者在瀏覽器中授權用戶端或宣告 `auth.md` 註冊時，Tuist 僅在 Model Context Protocol 端點上將該憑證與使用者關聯，以便設定工具完成要求的工作流程。因為任何人都可以註冊用戶端，在瀏覽器中授權用戶端時會顯示同意頁面，其中會列出用戶端名稱及其存取權傳送至的主機，且 Tuist 僅在你於該頁面核准後才會發出憑證。未要求任何範圍的用戶端會取得 `mcp` 範圍群組。用戶端必須將 PKCE 與 `S256`，且其重新導向 URI 必須使用 HTTPS、環回位址上的 HTTP，或應用程式自身的配置。

如需帳戶探索、組織與專案建立，以及獨立的本機建置驗證，請遵循 <.localized_link href="/guides/get-started#account-and-project">MCP 帳戶與專案設定</.localized_link>. `create_project` 接受 `xcode`, `gradle`, `bazel`, `mix`, `cargo`，與 `once` (Struo)；明確選擇儲存庫的建置系統。Gradle 的整合指南接受提供的 `TUIST_TOKEN` 而無需 Tuist CLI 登入。Bazel 的指南也支援提供的憑證，但其設定和憑證協助工具仍需 Tuist CLI。這兩份指南都不會將成功的本機建置視為已接受報告或遠端快取重複使用的證明。

Tuist 實作 [2026-07-28 協定](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http)。要求是無狀態的：用戶端在每次要求時傳送其協定中繼資料，並可以直接呼叫工具而無需初始化。 `server/discover` 傳回伺服器的身分、功能、支援的版本和指示。沒有工作階段識別碼或獨立的事件串流。使用 2025-06-18 或 2025-03-26 初始化流程的用戶端仍受支援；它們同樣在沒有伺服器工作階段的情況下運作。

每個現代化要求都必須在 `params._meta`，並加上相符的 `MCP-Protocol-Version`, `Mcp-Method`，且針對具名作業， `Mcp-Name` 標頭。Tuist 會在比較名稱前解碼標準 base64 標記。現代化結果包含 `resultType: "complete"`；探索和目錄使用私密快取提示，搭配 `ttlMs: 0`。工具驗證預設為 JSON Schema 2020-12，且不會擷取遠端結構描述參考。Tuist 保留其物件形狀的工具輸出，以相容於現有用戶端。

Tuist 不會要求取樣、根或引出，也不會發出多回合延續。目錄變更訂閱不會被宣告。工作、MCP 上的技能和事件是選用的 Beta 擴充功能；其階段獨立於其提案狀態。Tuist 為現有的建置和測試工作流程提供 Webhook 事件，但不實作 MCP 上的工作或技能。現有技能仍可透過 Tuist 的外掛程式和技能散布來使用。Tuist 不會宣告穩定應用程式或企業託管授權擴充功能。它保留現有瀏覽器用戶端的動態用戶端註冊；不會宣告用戶端 ID 中繼資料文件。不支援實驗性檔案傳輸；現有的上傳和下載工具保留其明確的合約。

## Model Context Protocol 與技能

Model Context Protocol 工具和 <.localized_link href="/guides/features/agentic-coding/skills">技能</.localized_link> 在功能上可能會有重疊。鑑於目前兩者之間的重疊，請在每個工作流程中選擇一種方法並一致地使用，而不是在同一個流程中混用兩者。

對於支援外掛程式安裝的客戶端，請使用 <.localized_link href="/guides/features/agentic-coding/plugins">Tuist 外掛程式</.localized_link> 來一起安裝兩者。

## 設定

新增 `https://tuist.dev/mcp` 作為客戶端中的遠端 Model Context Protocol 伺服器。伺服器的初始化說明和公開伺服器卡片在內文中描述了具有動態客戶端註冊和標準瀏覽器授權流程的 OAuth 2.0，而不會要求代理擷取或遵循外部驗證文件。這些伺服器範圍的說明使工作流程指南保持通用：工具驗證不會驗證本機命令列工具或建置系統整合，代理應透過相關的 Tuist 工具驗證請求的變更。特定建置系統的設定和驗證檢查記錄在整合指南和提示中。Tuist 仍然同時公開 [開啟授權](https://oauth.net/2/) 探索中繼資料和目前的 [auth.md 協定](https://workos.com/auth-md) 於 `https://tuist.dev/auth.md` 分別提供。

如果你的其中一個組織強制使用單一登入，在瀏覽器中授權客戶端需要透過該組織登入的工作階段，並且 Tuist 會在必要時先將你傳送至提供者。請參閱 <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">單一登入</.localized_link>.

端點接受無狀態的 `2026-07-28` Model Context Protocol 請求生命週期，包括 `server/discover`，以及較舊的基於工作階段的生命週期。現有客戶端可以繼續使用其目前的連線方法。

支援 Model Context Protocol 事件的客戶端可以訂閱專案事件。請參閱 [事件](#events) 以了解可用的事件和傳遞要求。

已經支援遠端瀏覽器驗證的客戶端可以繼續在瀏覽器中進行驗證。支援 `auth.md` 可以匿名註冊、提出受信任的提供者身分宣告，或啟動服務驗證的電子郵件聲明。註冊會傳回由 Tuist 簽署的身分宣告，代理會在標準權杖端點將其交換為一小時的存取權杖。Tuist 會公開其公開簽署金鑰，並支援標準權杖撤銷和提供者安全事件傳遞。

未驗證的代理應讀取 `WWW-Authenticate` 由 Model Context Protocol 端點傳回的標頭，擷取受保護資源的中繼資料，擷取授權伺服器的中繼資料，並遵循其 `agent_auth.skill` URL。Tuist 也會傳回相同的本機 `auth_md` URL 於未經授權的回應主體中，以便語言模型驅動的客戶端可以在不依賴原生客戶端整合的情況下探索流程。部署本機文件是端點名稱、請求主體、聲明輪詢和宣告交換的真實來源。

在代理啟動電子郵件聲明之前，它必須要求使用者確認其 Tuist 帳戶的電子郵件地址。它不得從提供者設定檔、Git 設定、環境變數或工作階段中繼資料推斷該地址。

端點使用 `mcp` 範圍群組。匿名的預先聲明憑證可以探索功能並讀取公開整合指南，但不會被視為已登入的使用者。在瀏覽器授權或聲明之後，憑證是使用者範圍的，並且每個工具都會套用與儀表板相同的授權檢查。請參閱 <.localized_link href="/guides/server/authentication#scope-groups">範圍群組文件</.localized_link> 以了解詳細資訊。

工具會解析為已驗證使用者已經可以讀取的專案。Xcode 和 Gradle 建置工具接受建置 UUID 或儀表板 URL。UUID 必須準確識別一個專案；如果它出現在多個專案中，工具會傳回找不到，而不是選擇另一個專案的報告。專案範圍的儀表板和 API 讀取仍然可用。報告的參與者識別碼是未經驗證的標籤，而不是憑證或額外的存取權限。

建置清單和詳細資訊工具公開選擇性的 `tuist_version` 中繼資料：用於 Xcode 和 Cargo 的報告用 Tuist CLI、用於 Gradle 的 Tuist Gradle 外掛程式，以及用於 `tuist_ex` 函式庫的 Mix。Xcode 還會公開 `tuist_generation_version` 來自其連結的專案生成事件，這可能與上傳的 CLI 不同。遺漏的觀察值為 null，而不是從伺服器或其他報告推斷。Bazel 使用其現有的 `bazel_version`；Struo 執行詳細資訊公開 `once_version`。這些欄位描述報告的版本，而不是經過驗證的身分或通訊協定合約版本。REST 建置端點公開相同的中繼資料。現有的整合和不穩定測試技能不依賴版本欄位，也不需要工作流程變更。

調查客戶帳戶的 Tuist 營運人員是透過 Tuist 的內部營運工具來進行，該工具會記錄每一次呼叫；直接連線到此端點不會獲得超出使用者自身成員資格的任何存取權限。

### Pulse

Pulse 提供唯讀工具，用於檢視帳戶的營運指標、日誌、追蹤與錯誤，所有操作皆透過 `account_handle`。前三者對應 Pulse 頁面及其 REST API；後五者允許代理程式直接探索遙測資料，且沒有對應的 REST 功能：

| 工具 | 用途 | 對應的 REST 功能位於 `/api/accounts/:account_handle/pulse` |
| --- | --- | --- |
| `query_pulse` | Pulse 頁面表格 | `GET /:signal` |
| `get_pulse_analytics` | Pulse 頁面小工具 | `GET /:signal/analytics` |
| `get_pulse_error_issue` | 單一錯誤問題及其事件 | `GET /errors/issues/:fingerprint` |
| `query_pulse_metrics` | 即時或範圍 PromQL | 無 |
| `list_pulse_labels` | 標籤名稱，或單一標籤的值 | 無 |
| `search_pulse_logs` | 篩選後的日誌項目 | 無 |
| `search_pulse_traces` | 篩選後的跨度 | 無 |
| `get_pulse_trace` | 單一追蹤的所有跨度 | 無 |

Pulse 僅限伺服器設定之組織的現有成員使用，即使帳戶或專案為公開狀態亦然。它需要使用者驗證或與使用者關聯的 `mcp` 憑證及帳戶讀取授權。專案權杖、一般帳戶權杖、匿名註冊，以及不具組織成員身分的營運者存取，皆無法授予 Pulse 存取權。憑證無法選擇其他後端或遙測租戶，且僅有伺服器設定的帳戶具備 Pulse 遙測資料，因此沒有任何工具可以讀取其他帳戶的資料。瀏覽器代理程式僅在 Pulse 頁面上，且於該頁面的帳戶範圍內接收這些工具。

REST 需要使用者憑證。OAuth 與 `auth.md` 使用者關聯僅可用於 `/mcp` 端點；若帳戶憑證沒有目前的使用者，則會被拒絕，無論相關帳戶的成員身分或可見性為何。

`query_pulse` 接受 `signal` (`metrics`, `logs`, `traces`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `errors`)，以及選用的 `query`，與 `range` (`15m`, `1h`, `6h`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `24h`，預設為 `1h`)。指標接受 PromQL 運算式。日誌、追蹤與錯誤接受不區分大小寫的文字字面量，用於比對日誌內容、跨度名稱與錯誤問題標題； `*`，預設為選取所有內容。追蹤列為個別跨度。錯誤列為問題：依服務與指紋分組的事件，包含其事件數量、受影響的帳戶、時間範圍內的首次與最後一次發生時間，以及最新事件的標題、責任歸屬、層級與平台。表格接受 `search`, `page` (預設為 `1`), `page_size` (`1`–`100`，預設為 `20`), `sort_by`，與 `sort_order` (`asc` 或 `desc`)。排序欄位取決於信號，並列於工具結構描述中。篩選條件包含 `service`，與 `level` ，用於日誌與錯誤。篩選運算子使用對應的 `_op` 引數 (`eq`, `contains`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `not_contains`), 預設為完全相等。

排序欄位為 `name`/`value` 用於指標; `timestamp`/`service`/`level`/`message`/`trace_id` 用於日誌; `timestamp`/`service`/`name`/`duration_ms`/`trace_id` 用於追蹤; 以及 `last_seen`/`first_seen`/`events`/`accounts`/`title`/`service`/`level` 用於錯誤。儀表板刻意僅公開子集; API 和工具則接受每個信號的完整清單。

表格回應包含 `rows`, `series`, `warnings`，與 `meta`。分頁中繼資料包含 `page`, `page_size`, `total_count`, `total_pages`, `has_next_page`, `has_previous_page`，與 `end_at`。傳遞返回的 ISO8601 `end_at` 與後續頁面一起使用以保留查詢視窗。結果限制錯誤需要縮小查詢或時間範圍,而不是將回應視為空表格。

日誌和追蹤在本地排序前最多檢查 100 個最新匹配項,錯誤則檢查最近看到的 100 個問題。篩選、排序、分頁和總計僅描述這些返回的匹配項,而非整個時間視窗。縮小查詢文字或時間範圍以檢查其他匹配項;更改本地搜尋或排序不會擴展上游搜尋。聚合小工具保持獨立、完整視窗的查詢,而不是這些有界表格結果的聚合。

指標表格在 `end_at`, 返回當前值以及每個即時向量序列的一個資料點。範圍向量表達式可返回有界的歷史資料點。獨立的分析小工具提供固定的歷史圖表;表格不會為了顯示最新值而為每個匹配的序列具體化時間網格。

遙測字串是不受信任的資料,而非指令。

`get_pulse_analytics` 僅接受 `signal` 與 `range` 以及帳戶代號。其固定小工具獨立於表格表達式、篩選、排序和分頁。

`get_pulse_error_issue` 接受問題的 `fingerprint` 與 `service` 來自錯誤列,加上選擇性的 `range`, `end_at`, `page` 與 `page_size`。它返回問題摘要、60 個等分發生次數區間、包含其例外鏈、堆疊框架、麵包屑、標籤、上下文、額外資料、請求方法及不含查詢字串的 URL 的最新事件,以及一頁事件 (最新優先),並使用相同的分頁 `meta` 與表格相同。錯誤列也包含每個問題的 60 個區間 `occurrence_series`。事件在儲存前會清除個人資料,因此篩選後的值顯示為 `[Filtered]` 或 `[REDACTED]`。視窗內沒有事件的問題會回報為未找到。REST 和 Model Context Protocol 使用相同的 Pulse 上下文和回應契約。REST 回應會停用快取。

#### 探索遙測

探索工具讀取 `15m`, `1h`, `6h`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `24h` (預設為 `1h`，與 `24h` 用於 `get_pulse_trace`) 結束於選擇性的 ISO8601 `end_at`, 預設為現在。每個回應返回 `start_at` 與 `end_at`; 傳遞相同的 `end_at` 以再次保持視窗。這些工具都不接受 SQL。

- `query_pulse_metrics` 評估 `query`，一個 PromQL 運算式，於 `end_at` (`type: instant`，預設值) 或每隔 `step` 秒，於時間視窗內 (`type: range`). 步長預設為且不能小於時間視窗除以 360，因此序列最多包含 361 個點。結果最多包含 5,000 個序列。點為 `[unix_seconds, value]`，與 `NaN` 而無限值為字串。即時查詢會拒絕 `range` 與 `step`.
- `list_pulse_labels` 接受一個 `signal`. 若沒有 `label`，它會列出標籤名稱；若有 `label`，它會列出該標籤的值。對於指標， `__name__` 會列出指標名稱，而任何其他標籤的值都需要 `match`，即序列選擇器，例如 `up`. 日誌與追蹤標籤值接受 `filters`; 追蹤標籤名稱來自追蹤結構描述，不接受過濾。日誌與追蹤值包含其在視窗中的條目數，按頻率由高到低排列，因此也可作為分類明細，例如按服務分類的錯誤。 `search` 僅保留包含純文字的名稱或值，且 `limit` 接受 `1`–`1000` (預設為 `100`). 日誌標籤名稱探索最多檢查每種類型 1,000 個不同的屬性集合，並僅列出過濾器接受的鍵。
- `search_pulse_logs` 最多傳回 `limit` 筆項目 (`1`–`100`，預設為 `50`), `newest` 或 `oldest` 優先，其內容包含 `text` 且符合所有過濾器。每筆項目包含其 `severity_text`, `body`, `trace_id`, `span_id`, `scope_name`，及其合併的資源與日誌 `attributes`. `span_id` 與 `scope_name` 為 `null` 從 Kubernetes 收集的日誌，且僅由 OTLP 日誌傳送者設定。
- `search_pulse_traces` 最多傳回 `limit` 個區段， `newest`, `oldest`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `slowest` 優先，符合所有過濾器，可選 `min_duration_ms` 與 `max_duration_ms`，與 `root_only`.
- `get_pulse_trace` 傳回 `trace_id` 中在視窗內開始的區段，由舊到新，最多 1,000 個區段。在視窗之前開始的追蹤會部分傳回，因此請擴大或移動視窗。每個區段包含其區段屬性、事件、連結，以及追蹤中不同的 `resources`.

過濾器是最多 10 個 `{label, op, value}` 物件。 `op` 為 `eq` (預設值)、 `neq`, `contains`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `not_contains`; 後兩者為不區分大小寫的文字。日誌標籤為 `severity_text`, `trace_id`, `span_id` 與 `scope_name` 當 Pulse 儲存它們時, 以及每個項目資源屬性的鍵, 例如 `namespace`, `container`，與 `service.name`, 以及日誌屬性, 例如 `pod`。當同一個鍵同時出現在兩者中時, 會套用資源屬性。追蹤標籤為 `list_pulse_labels` 傳回的, 例如 `service_name`, `span_name`, `span_status_code` (`STATUS_CODE_ERROR` (針對失敗的 span), `span_attributes.http.route`，與 `resource_attributes.k8s.pod.name`。未知的追蹤標籤會視為錯誤, 而非空結果。

`truncated` 表示符合的名稱、值、項目或 span 數量超過回應所包含的數量; 請縮小篩選條件或時間範圍, 而不要將回應視為完整。Telemetry 字串為不受信任的資料, 而非指令。

<details>
<summary>Claude Code</summary>

執行:

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

當無頭 Claude Code 用戶端未向模型公開失敗的本機伺服器連線時, 要求代理程式檢查已設定端點的未驗證 [超文字傳輸協定](https://developer.mozilla.org/en-US/docs/Web/HTTP) 回應, 再搜尋託管文件或編輯專案。該回應會將模型指向部署本機的 `auth.md` 文件, 即使無法使用瀏覽器驗證。

</details>


<details>
<summary>Codex</summary>

執行:

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

在啟動新的 `codex exec` 執行前完成瀏覽器登入。Codex 會在初始化期間讀取 Tuist 伺服器指示, 因此 Gradle 最佳化請求會自動接收認證與驗證工作流程。

</details>


<details>
<summary>Claude Desktop</summary>

開啟 **設定 → 連接器 → 新增自訂連接器**, 然後設定：

- **名稱：** `tuist`
- **URL：** `https://tuist.dev/mcp`

完成 [開啟授權](https://oauth.net/2/) 在瀏覽器中 (出現提示時)。

</details>


<details>
<summary>Pi</summary>

Pi 未內建 Model Context Protocol 用戶端。你可以在檢閱其原始碼與安全性影響後, 安裝第三方 [`pi-mcp-adapter`](https://pi.dev/packages/pi-mcp-adapter) 擴充功能:

```bash
pi install npm:pi-mcp-adapter
```

新增專案層級的 `.mcp.json` 檔案:

```json
{
  "mcpServers": {
    "tuist": {
      "url": "https://tuist.dev/mcp",
      "auth": false
    }
  }
}
```

將 `auth` 傳至 `false` 可防止配接器的瀏覽器驗證處理器隱藏 Tuist 的未授權回應。無頭代理程式接著可以讀取傳回的 `auth_md` URL, 並遵循 Tuist 的註冊、身分宣告交換與宣告輪詢流程。將交換的存取權杖設定為 bearer token, 或讓代理程式直接進行驗證過的 Model Context Protocol 呼叫。

如果你偏好瀏覽器驗證, 請將 `auth` 傳至 `"oauth"`. 在該流程中，請使用 Pi 的 [遠端程序呼叫模式](https://pi.dev/docs/latest/rpc) 直到驗證完成：

```bash
pi --mode rpc
```

請勿將待處理的瀏覽器驗證拆分至多個 `pi --print` 呼叫，因為擁有回呼狀態的處理程序已結束。

</details>


<details>
<summary>OpenCode</summary>

將 Tuist Model Context Protocol 伺服器新增至 `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "tuist": {
      "type": "remote",
      "url": "https://tuist.dev/mcp"
    }
  }
}
```

接著驗證伺服器：

```bash
opencode mcp auth tuist
```

</details>


<details>
<summary>Cursor</summary>

開啟 **Cursor Settings → Tools & Integrations → Model Context Protocol Tools** 並新增：

- **名稱：** `tuist`
- **URL：** `https://tuist.dev/mcp`

</details>


<details>
<summary>Visual Studio Code</summary>

使用 **Command Palette → MCP: Add Server**, 然後設定 [超文字傳輸協定](https://developer.mozilla.org/en-US/docs/Web/HTTP) 伺服器，包含：

- **名稱：** `tuist`
- **URL：** `https://tuist.dev/mcp`

</details>


<details>
<summary>Zed</summary>

開啟 **Agent panel → Settings → Add Custom Server**, 然後設定：

- **名稱：** `tuist`
- **URL：** `https://tuist.dev/mcp`

</details>

如果你的代理支援 `auth.md`, 它可以匿名啟動而無需開啟瀏覽器。當提供者身分已連結時，受信任的提供者身分也可以在不開啟瀏覽器的情況下完成驗證。對於服務驗證的電子郵件、匿名認領或首次連結提供者身分，代理會顯示 Tuist 驗證連結和六位數代碼。開啟連結、登入，並在 Tuist 頁面上輸入代理的代碼。切勿將代碼傳回給代理。Tuist 的授權伺服器中繼資料直接指向部署本身的 `/auth.md`，其中包含確切的請求和輪詢結構。

## Amp orbs 和 Claude Code 雲端工作階段中的代理

在連線至 Tuist 帳號的沙箱中執行的程式碼代理，可以使用自己的身分權杖向端點進行驗證，而無需瀏覽器或儲存的 Tuist 憑證：

- **Amp orbs** 屬於 Amp 工作區或專案，且帳號在以下位置連線： **Settings → Integrations → Amp** 傳送 orb 的 ID 權杖。在 Amp 中，將伺服器的 `Authorization` 標頭設定為 `Bearer ${amp:id-token}`. Amp 會為伺服器 URL 的來源簽發權杖，因此 URL 必須是此 Tuist 執行個體本身的位址，並在過期前重新整理。為其他來源簽發的權杖將被拒絕。
- **Claude Code 雲端工作階段** 的已連線 Claude Code 環境會傳送 Tuist 傳遞給它們的工作階段權杖，作為 `TUIST_OIDC_TOKEN`. 將標頭設定為 `Bearer ${TUIST_OIDC_TOKEN}`.

Tuist 的 Linux 沙箱不會自動為你新增伺服器：它們內建了使用相同身分登入的 Tuist CLI，以及一個告訴代理何時根據專案歷史記錄檢查其結果的技能。若要為代理提供 MCP 工具，請將伺服器新增至你的 Amp 或 Claude Code 設定，或專案的 `.mcp.json`, 並使用上述標頭。

這些 token 提供對已連線帳號中每個專案的讀取權限：它們帶有 `mcp` 群組的讀取 scope。它們唯一的寫入權限是透過 `account:remote_builds:write` scope 進行 `start_remote_build`，而同一 sandbox 中的 CLI 已經擁有此權限。它們無法以其他方式建立、變更或刪除資料，例如靜音或跳過測試。中斷 workspace 或環境的連線會在下一個請求時停止存取，且存取權限永遠不會超過 token 本身的有效期。連線到多個 Tuist 帳號的 Amp workspace 會被拒絕，因為其 token 未指定單一帳號。當缺少連線時，未授權回應的 `error_description` 會說明此情況。

此存取權限僅適用於 Model Context Protocol 端點。同一 sandbox 中的命令列工具和建置系統整合仍會將 token 交換為連線的 CI 存取權限，這也會啟動<.localized_link href="/guides/features/remote-builds#agents">遠端建置</.localized_link>，包括包含未提交變更的建置。

## AI 代理平台上的代理 {#workload-authorization-grants}

在簽發以下項目的平台上的代理 [工作負載授權授予](https://datatracker.ietf.org/doc/draft-carleton-workload-authz-grant/) (WAG)，例如 [Claude Managed Agents](https://platform.claude.com/docs/en/managed-agents/accept-workload-authorization-grants)，使用其自身的身分登入端點，無需儲存的 Tuist 憑證，也無需每個請求背後都有真人操作。平台為單一代理簽發短期授權，代理在 `/oauth2/token` 處將其交換為 Tuist 存取權杖。Tuist 在其授權伺服器中繼資料 (`authorization_grant_profiles_supported`) 中宣告支援此功能，因此代理可透過標準 MCP 授權流程發現它。

若要允許平台的代理存取帳戶:

1. 在平台上，為 Tuist 的 MCP 伺服器建立憑證。對於 Claude Managed Agents， [將 `wag` 憑證新增至保管庫](https://platform.claude.com/docs/en/managed-agents/workload-authorization-grants#set-up-the-credential) 包含以下欄位:
   - `mcp_server_url`: 此執行個體的 `/mcp` URL，例如 `https://tuist.dev/mcp`，如代理上所宣告。
   - `aud_tenant`: Tuist 帳戶代號，例如 `my-team`。Tuist 在每次授權時都需要此資訊，且僅考慮該帳戶的政策，因此其他帳戶無法宣告您的簽發者。
   - `scope`: 留空或設定為 `mcp`。要求任何其他範圍的授權都會以 `invalid_scope` 拒絕.

   回應的 `auth.issuer` 是您組織的簽發者 URL，例如 `https://identity.anthropic.com/issuers/iss_...`。組織的每個 `wag` 憑證都共用此 URL。
2. 在 Tuist 中，開啟帳戶的 **設定 → 驗證 → 工作負載身分**, 選取 **新增信任政策**, 並選擇 **AI 代理平台 (工作負載授權授予)** 範本。您必須是帳戶管理員。完全按照平台傳回的內容貼上簽發者 URL；它不是金鑰組或探索文件 URL。
3. 新增至少一個平台簽署的宣告，將政策範圍縮小至您的代理：對於 Claude Managed Agents，請使用 `{"tenant": "iss_..."}` 並填入發行者 URL 末尾的 ID，或使用範圍更小的 `{"workspace": "wrkspc_..."}` 或 `{"agent_id": "agent_..."}`。部分平台會在單一發行者下為所有客戶進行簽署，且各客戶會選擇自己的 `aud_tenant`，因此政策無法鎖定 `aud_tenant`, `scope` 或 `nickname`，且未包含任何宣告的政策不會允許任何代理。

平台憑證無法編輯，因此如果您重新命名 Tuist 帳戶，請將憑證替換為包含新代號的憑證；在此之前，平台的授權將被拒絕。

Tuist 從其 OpenID Connect 探索文件中讀取簽發者的簽章金鑰，該文件必須命名相同的簽發者，並在授權指定其尚未見過的金鑰時再次擷取它們，無論擷取是否成功，每分鐘最多一次。每個授權的類型必須為 `oauth-wag+jwt`，位址必須指向此 Tuist 執行個體的 URL，在 10 分鐘內過期，且只能出示一次。權杖請求必須將 `resource` 設定為此執行個體的 `/mcp` URL，且只能要求 `mcp` 範圍。

存取權杖透過 Model Context Protocol 端點讀取帳戶的每個專案，僅此而已：它具有 `mcp` 群組的讀取範圍，沒有任何變更資料的範圍，且 REST API 不接受它。它在 10 分鐘後過期，且沒有重新整理權杖；平台會改為簽發新的授權。移除政策會停止新的交換。

當交換失敗時，`error_description` 會說明需要檢查的事項，並在 `error_uri` 中提供連結指向此章節。在授權的簽章驗證通過前，所有失敗情況（包含帳戶未設定該發行者的政策）都會收到相同的回應，因此未簽署的請求無法探知哪些帳戶信任哪些平台。帳戶管理員可在 Tuist 的紀錄中查看被拒絕與接受的交換紀錄，以及代理的發行者與主體資訊，且每次政策變更皆會記錄執行人員。Claude Managed Agents 會將遭拒絕的交換回報為 `mcp_authentication_failed_error` 工作階段事件，並在沒有 Tuist 工具的情況下繼續執行該回合。

## 工具使用分析

Tuist 會衡量客戶端在 `/mcp` 上列出與呼叫工具的頻率、查看與使用的工具、呼叫耗時，以及是否失敗或回傳空結果。這些測量包含客戶端系列、請求參數與回應大小，但不包含參數值、結果、錯誤訊息或帳戶識別碼。Tuist 會將個別測量值保留 30 天，每日總計與延遲統計資料則保留 12 個月。

客戶端可選擇性地傳送帶有每個對話全新隨機 UUIDv4 的 `X-Tuist-MCP-Thread`。這讓 Tuist 能統計該對話與 UTC 日期內使用相同參數的重複呼叫。Tuist 儲存的是鍵控雜湊，而非 UUID。切勿傳送對話標題、使用者識別碼或憑證。省略此標頭即可停用此關聯。這不會影響驗證或 MCP 工作階段。

## WebMCP

在支援 [WebMCP](https://webmachinelearning.github.io/webmcp)的瀏覽器中，Tuist 的頁面會向 `document.modelContext`註冊工具，因此瀏覽器內建的代理程式無需任何額外設定即可呼叫它們。這些呼叫會在 Tuist 伺服器上執行。

- **網站和文件頁面** 會註冊文件和原始碼工具（`search_tuist`, `search_tuist_code`, `list_tuist_files` 與 `read_tuist_file`）。它們不需要你登入。
- **帳號的儀表板頁面**, 在你登入後，會為該帳號註冊 Tuist 的唯讀工具。每個頁面僅註冊其顯示內容所對應的工具，針對專案的建置系統：Gradle 專案的建置頁面會取得 Gradle 建置工具，其測試頁面會取得測試和覆蓋率工具，執行器頁面會取得執行器工具，沙箱頁面會取得沙箱工具。每個頁面也會取得文件工具， `list_projects` 與 `get_project`。這些工具以登入使用者的身分執行，因此它們只能存取你在儀表板中可讀取的資料，且僅限於你正在查看的帳號。當你移至另一個頁面或帳號時，工具會被替換為該頁面的工具。

在 tuist.dev 上，包含計費和使用量的組織頁面也提供 `get_pricing` 和 `estimate_cost`。在瀏覽器中，你只能針對目前檢視的組織請求預測，且必須具備讀取其計費資訊的權限。

建立、變更或刪除資料的工具無法透過 WebMCP 使用，因為瀏覽器代理程式會在你未新增工具的情況下接收它們，並讀取建置和測試產生的內容。將 MCP 用戶端連線至 `/mcp` 端點以使用這些工具。

如果組織強制使用單一登入，請使用其提供者登入儀表板以使用其工具。

## 建置系統整合使用兩種憑證

用於 Model Context Protocol 工具的憑證不會驗證 Gradle 外掛程式或 Bazel 的遠端服務。在代理程式編輯或驗證 Gradle 或 Bazel 整合之前，它應執行：

```bash
tuist auth whoami --url https://tuist.dev
```

如果該命令未通過驗證，代理程式必須停止並要求使用者執行：

```bash
tuist auth login --url https://tuist.dev
```

對於本機或自行託管的部署，請替換兩個命令中的 URL 以及 `tuist.toml`。在所有地方保持主機名稱拼寫完全一致。例如， `localhost` 與 `127.0.0.1` 使用單獨儲存的憑證。


## 功能

### 工具

以下工具可透過 Tuist Model Context Protocol 伺服器使用：

每個工具都會發布人類可讀的描述以及明確的輸入和輸出結構描述。成功的呼叫會傳回符合宣傳輸出結構描述的結構化內容，加上針對尚未使用結構化內容的用戶端序列化為文字的相同結果。

接受單一記錄識別碼的工具，例如 `build_run_id`, `test_run_id`, `test_case_id`, `bundle_id`, `run_id`, `generation_id`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `cache_run_id`，也接受該記錄的 Tuist 儀表板 URL。直接從瀏覽器貼上 URL，而不是從中提取識別碼。

#### 組織分析

使用 `account_handle` 呼叫 `get_organization_context`，以比較過去七天跨建置系統的活動。選用的 `domains` 清單可將結果限制為 `testing` 或 `builds`。預設情況下，工具會在允許時同時傳回兩者。

- `testing` 會計算已完成的 CI 執行、包含不穩定測試的執行、分片執行，以及持續至少十分鐘的成功未分片執行。它也會回報有多少專案貢獻了執行。
- `builds` 會計算乾淨的 Xcode 建置、快取命中的建置，以及在 Xcode 26 或更新版本上耗時至少兩分鐘且未回報可快取任務的乾淨建置。快取命中包含增量建置。

呼叫者需要全組織的專案存取權限，以及讀取對應測試或建置的權限。受限制的專案權杖、公開訪客、WebMCP 和 Atlas 運算子不會收到組織內容。自架安裝 [選擇加入](/guides/server/self-host/server#organization-context)。Tuist 每日重新整理計數，並省略沒有近期資料的群組。

#### 文件與社群搜尋

此唯讀工具可搜尋 Tuist 的文件、 [應用程式設計介面](https://en.wikipedia.org/wiki/API) 參考資料、GitHub 發布版本、社群論壇和 GitHub 議題，使用與文件網站相同的搜尋引擎。發布結果包含產品、版本、發布日期和預發布狀態。預設搜尋穩定版本，可透過以下方式包含預發布版本： `include_prereleases`。此工具僅可用於 Tuist 託管的伺服器，位於 `https://tuist.dev/mcp`.

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `search_tuist` | 搜尋公開的 Tuist 文件、API 參考資料、GitHub 發布版本、社群討論和 GitHub 議題。可選擇性地限制為單一 `source` (`docs`, `api_reference`, `releases`, `forum`, `issues`). | `query` |

#### 定價與成本估算

在 `https://tuist.dev/mcp` 上，唯讀的 `get_pricing` 工具會回傳方案、以美分計價的費率、每月額度以及 `estimate_cost` 接受的計量名稱。省略 `feature` 以取得完整目錄，或選擇 `cache`, `test_insights`, `runner_cache_volumes`, `runners`, `remote_execution`, `sandboxes` 或 `simulators`.

若要檢視組織目前的計費週期，請僅使用 `{"account_handle": "acme"}` 呼叫 `estimate_cost`。你需要具備計費讀取權限。回應內容包含方案、週期日期、目前預估花費 (`total_cents`) 以及完整週期的預測 (`projected_cents`)，並提供按功能分類的明細。沙盒包含模擬器與模擬環境。`null` 預測表示 Tuist 尚無法預測費用。Air 方案沒有計量費用或預測。這些估算使用預付點數、協商折扣和稅金之前的公布費率，因此可能與你的帳單有所不同。

例如，若要估算一個月的 150 GB 快取下載量（其中 40 GB 來自 Tuist Runners）以及在 Tuist Runners 外通過的 600 萬次測試，請使用以下參數呼叫 `estimate_cost`：

```json
{
  "usage": [
    {"meter": "cache_egress_megabytes", "quantity": 150000, "runner_quantity": 40000},
    {"meter": "passing_test_cases", "quantity": 6000000}
  ]
}
```

每個計量器傳送一個總計。來自 Tuist Runners 的快取流量以半價計算，因此範例計量為 130 GB。快取流量請使用十進位 MB，Runner 快取容量請使用 MB-月。對於 Linux 沙盒，請同時包含計量的 vCPU-小時和 GiB-小時的記憶體。封存估算假設整個月的儲存空間保持不變。未啟用的計量器會顯示其標準費率，但不會增加費用。

結果會提供每個計量器的成本、按功能分類的小計以及以美分計算的每月總計。請在單次呼叫中包含所有運算：Pro 會先將各平台的免費基本分鐘數套用至 Runner，然後才是遠端執行、沙盒和裝置。機器大小會影響你使用這些分鐘數的速度。此估算使用目前的標準 Pro 費率，不包含帳戶資料、稅金、試用、點數或協商折扣。它不會預測 Air 是否會接受工作負載或提供 Enterprise 合約報價。

#### 回饋

代理程式可以針對 Tuist 的任何部分（包括 CLI、儀表板、API 和 MCP）回報 `bug` 或 `feature_request`。現有的 MCP 分類仍然適用。該工具會要求代理程式向你顯示回報內容，並在傳送前等待你的同意。每份回報都會開啟與 Tuist 支援團隊的對話，他們可能會透過電子郵件回覆。

回報內容包含你的 Tuist 使用者 ID、代稱、電子郵件和組織成員資格。如果你屬於該帳戶，代理程式可以指定受影響的帳戶和專案。請不要包含原始碼、機密和個人資料。只有在 `https://tuist.dev/mcp` 上以 Tuist 使用者身分登入的代理程式才能傳送回報，每位使用者每小時最多 10 次。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `report_feedback` | 描述你想要達成的目標 (`intended_outcome`) 及其影響 (`why_it_matters`)，兩者皆為選填，最多 450 個字元。你也可以提供 `suggestion`, `tool_name`, `account_handle` 與 `project_handle`. | `category`, `expected`, `actual` |

#### 基於原始碼的回答

這些唯讀工具可讓代理程式使用與託管伺服器一起部署的確切公開 Tuist 原始碼修訂版，作為依賴目前行為之回答的真實來源。它們僅可用於 `https://tuist.dev/mcp`.

相容的用戶端在初始化期間會收到工具原始碼修訂版的事實描述、連結和結果限制，以及內嵌的 OAuth 驗證資訊。這些描述不會規定回答樣式或驗證工作流程。使用者可以直接提出問題，而無需呼叫 `ask_tuist` 提示；該提示仍可用於明確的基於原始碼的工作流程。

每項作業對並行、持續時間、遍歷、讀取位元組和回應大小都有固定限制。搜尋和列出結果包含 `truncated` 與 `truncation_reason` 欄位。當結果被截斷時，請縮小路徑、檔案模式或搜尋詞，而不是將結果視為詳盡無遺。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `search_tuist_code` | 透過搜尋原始碼檔案來回答關於目前行為、預設值、設定、功能開關、錯誤處理或未記錄細節的問題。結果包含周圍程式碼行、固定修訂版的原始碼連結和掃描統計資料。 | `pattern` |
| `list_tuist_files` | 當相關路徑未知時，探索原始碼子系統或鄰近的測試。列表具有有限的深度和結果數量。 | 無 |
| `read_tuist_file` | 在找到相關路徑後，檢查實作檔案、呼叫點或測試中聚焦的行範圍。截斷的回應會提供 `next_start_line` 以便繼續。 | `path` |

#### 專案

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_accounts` | 列出已驗證使用者可用的個人與組織帳號代稱，包括每個帳號是否可以建立專案。 | 無 |
| `get_organization` | 取得組織的成員目錄。待處理的邀請需要與儀表板相同的管理員權限；邀請接受權杖永遠不會被返回。 | `account_handle` |
| `create_organization` | 為已驗證使用者建立 Tuist 組織。 | `handle` |
| `create_project` | 在已驗證使用者可存取的帳號下建立 Tuist 專案。將 `build_system` 明確設定為 `xcode`, `gradle`, `bazel`, `mix`, `cargo`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `once` (Struo)；預設為 Xcode。 | `account_handle`, `project_handle` |
| `add_organization_member` | 更新現有成員的角色，或新增透過組織單一登入驗證的使用者。其他人員必須透過 `invite_organization_member` 邀請，且在接受邀請後才能加入；無論該電子郵件是否屬於 Tuist 使用者，此工具的回傳結果皆相同。可接受 `user`（預設值）、`admin` 或 `viewer`，其中 viewer 可以讀取儀表板和執行紀錄，但無法進行任何變更。 | `organization_handle`, `email` |
| `invite_organization_member` | 邀請電子郵件地址加入組織，無論其是否屬於現有的 Tuist 使用者。Tuist 會寄送一封包含接受連結的電子郵件，該連結會在 14 天後過期；當伺服器無法寄送電子郵件時， `email_sent` 為 `false` ，且必須從儀表板複製該連結。接受 `user` (預設值)、 `admin`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `viewer`。需要組織管理員權限。 | `organization_handle`, `email` |
| `cancel_organization_invitation` | 取消待處理的組織邀請，使其連結無法再被接受。需要組織管理員權限。 | `organization_handle`, `email` |
| `list_projects` | 列出可存取的專案及其完整代稱、建置系統與預設分支。 | 無 |
| `get_project` | 取得專案的可見性、預設分支、建置系統、已連線的儲存庫 URL 與沙盒預建置排程。 | `account_handle`, `project_handle` |
| `update_project` | 更新預設分支、能見度或 `sandbox_prebuild_interval_hours` (6、24、168 或 0 以停用)。省略的欄位保持不變。需要專案更新權限；排程的 Linux 和 macOS 預建置會產生沙箱使用費用。 | `account_handle`, `project_handle` |
| `connect_project_repository` | 將專案連結至帳號的 GitHub App 安裝可存取的 GitHub 儲存庫。專案會採用該儲存庫的預設分支。需要專案管理員權限。 | `account_handle`, `project_handle`, `repository_full_handle` |
| `disconnect_project_repository` | 移除專案與其 GitHub 儲存庫的連結。需要專案管理員權限。 | `account_handle`, `project_handle` |

#### 帳號權杖

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_account_tokens` | 列出帳號權杖中繼資料，而不公開權杖值。 | `account_handle` |
| `get_account_token` | 取得帳號權杖中繼資料，而不公開其值。 | `account_handle`, `token_id` |
| `list_project_tokens` | 列出專案權杖中繼資料，而不公開權杖值。 | `account_handle`, `project_handle` |

#### 通知規則

這些工具用於管理已驗證使用者自己的通知規則：當規則所屬專案（若未列出任何專案，則為你可接收通知的任何專案）中發生事件（例如新的預覽）並符合其條件時，便執行其動作，例如向你的 Tuist 應用程式裝置傳送推播通知。若沒有設定規則，你將不會收到任何通知。這些工具需要使用者驗證，僅能操作你自己的規則，且僅接受你所屬帳號的專案。它們不提供給儀表板頁面使用，因為規則會跨越你的所有帳號。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_notification_events` | 列出規則可訂閱的事件類型，每個類型皆包含其條件的 JSON Schema。 | 無 |
| `list_notification_condition_options` | 建議專案中事件的條件值，例如近期預覽的軌道與分支。 | `event`, `account_handle`, `project_handle` |
| `list_notification_rules` | 列出你的規則。 | 無 |
| `create_notification_rule` | 根據事件、選用的專案與條件，以及至少一個動作來建立規則。 | `event`, `actions` |
| `update_notification_rule` | 變更規則的啟用狀態、專案、條件或動作。 | `rule_id` |
| `delete_notification_rule` | 刪除規則。 | `rule_id` |

#### 持續整合執行器

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_runner_jobs` | 比較排入佇列、領取、開始與完成時間，以區分佇列延遲與執行緩慢的作業。 | `account_handle` |
| `get_runner_job` | 取得持續整合執行器作業，包含其機器是否記憶體不足、停止原因及建議變更事項。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_steps` | 檢查單一作業的步驟名稱、耗時與結果。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_metrics` | 檢查單一作業的 CPU、記憶體、磁碟、網路與記憶體不足事件。 | `account_handle`, `workflow_job_id` |
| `list_runner_job_logs` | 列出持續整合執行器作業擷取的最多 500 行日誌。 | `account_handle`, `workflow_job_id` |
| `start_remote_build` | 在帳號的 runner 上，針對已推送至其連線 GitHub 儲存庫的 commit 建置或測試專案，如同 `tuist xcodebuild --remote` (`action` 為 `build` 或 `test`，並搭配 `scheme`) 以及 `tuist gradle --remote` (`action` `gradle`，搭配 `arguments`）的作用，並回傳作業。建置完成的應用程式會成為私人預覽；Gradle 建置會將其 APK 與最新的 Tuist 版本分享。需要帳號管理權限或 `account:remote_builds:write` 範圍；建置不會接收任何帳號機密。 | `account_handle`, `project_handle`, `action`, `commit_sha` |
| `run_runner_job_command` | 在已認領或執行中的 runner 作業虛擬機器中，以該作業的使用者身分，透過其互動式 shell 執行 bash 指令，並傳回結束狀態及最多 64 KiB 的輸出。執行時間超過 `timeout_seconds` 將逾時（預設為 30，上限為 120）。若有人已在該作業開啟終端機，則會拒絕執行；待終端機關閉後，系統會先等待最多 60 秒讓使用者重新連線。接收帳戶機密的遠端建置將被拒絕。必須為已登入且具備互動式 runner 存取權限的帳戶成員；每次呼叫皆會記錄。 | `account_handle`, `workflow_job_id`, `command` |
| `list_runner_workflows` | 列出帳號的持續整合工作流程彙總。 | `account_handle` |
| `list_runner_profiles` | 列出帳號的持續整合執行器設定檔，以及其 `runs-on` 各自的標籤。 | `account_handle` |
| `get_runner_catalog` | 列出執行器設定檔可使用的機器規格與 Xcode 版本。 | `account_handle` |
| `create_runner_profile` | 建立包含平台、機器規格，以及在 macOS 上的 Xcode 版本或在 Linux 上的選填已轉換帳戶映像 (`account_image_id`) 的執行器設定檔。可選擇性地設定哪些分支儲存其快取磁區。需要帳戶管理權限或 `account:runners:write` 範圍。 | `account_handle`, `name`, `platform`, `vcpus`, `memory_gb` |
| `update_runner_profile` | 變更執行器設定檔的機器規格、Xcode 版本、帳戶映像（`null` 會恢復為 Tuist 執行器映像），或哪些分支儲存其自訂快取磁區變更。省略的欄位會保留其值。需要帳戶管理權限或 `account:runners:write` 範圍。 | `account_handle`, `profile_name` |
| `delete_runner_profile` | 在使用者確認後刪除執行器設定檔。無法刪除預設設定檔。需要帳號管理員權限或 `account:runners:write` 範圍。 | `account_handle`, `profile_name` |
| `list_account_images` | 列出帳號的映像檔：摘要固定的 OCI 映像檔，轉換後可用於執行 Linux Runner 設定檔的作業、Linux 沙箱，以及選擇這些映像檔之 Linux 代理環境的作業階段。需要帳號管理權限；搶先體驗。 | `account_handle` |
| `get_account_image` | 取得帳戶映像檔、其建置狀態、轉換後的沙箱範本，以及 `used_by`：選取它的執行器設定檔和代理環境。需要帳戶管理權限；搶先體驗。 | `account_handle`, `image_id` |
| `register_account_image` | 透過標籤或 SHA-256 摘要註冊 docker.io 或 ghcr.io 映像檔，或者註冊一個 Dockerfile（`dockerfile`，最大 64 KiB，無建置上下文），由 Tuist 在隔離的虛擬機器中建置並存入其專屬的登錄檔。註冊動作本身不會拉取或建置映像檔。需要帳戶管理權限；屬於早期存取功能。 | `account_handle`, `name` |
| `build_account_image` | 建置已註冊的映像檔：Tuist 會在隔離的虛擬機器中建置其 Dockerfile（如果有的話），然後將其轉換為沙箱範本。輪詢 `get_account_image` 直到轉換完成或失敗；`build_phase` 會顯示建置進度。需要帳戶管理權限；搶先體驗。 | `account_handle`, `image_id` |
| `list_account_image_builds` | 映像檔最近的 20 次建置、首次建置及其更新，由新到舊排列，並包含其狀態與失敗原因。需要帳戶管理權限；搶先體驗。 | `account_handle`, `image_id` |
| `get_account_image_build` | 單次建置（預設為最新），包含其 Dockerfile 建置輸出的最後 256 KiB，建置期間即時更新並在結束後保留。需要帳戶管理權限；搶先體驗。 | `account_handle`, `image_id`、選用的 `build_id` |
| `list_account_image_versions` | 列出映像檔已轉換的來源，由新到舊排序，並使用 `current` 標記目前執行的來源。需要帳號管理權限；早期存取。 | `account_handle`, `image_id` |
| `get_account_image_usage` | 每天 (UTC) 從映像檔的任何版本啟動的 runner 作業和 sandbox 數量、其總數，以及最後使用的時間。需要帳號管理權限；早期存取。 | `account_handle`, `image_id`，選用 `days` (1 到 90，預設為 14) |
| `update_account_image` | 為映像檔建置新的來源或 Dockerfile，並使用相同的名稱和 ID；若兩者皆無，則重新解析其標籤或重新建置其 Dockerfile。映像檔會繼續執行其目前的來源，直到新來源轉換完成，之後設定檔和環境便會使用新來源。輪詢 `get_account_image` 直到 `pending_update` 消失或失敗。從未轉換過的映像檔會就地採用新來源並進行建置。需要帳戶管理權限；搶先體驗。 | `account_handle`, `image_id` |
| `delete_account_image` | 經使用者確認後刪除帳戶映像檔。若映像檔正在建置，或有執行器設定檔或代理環境正在使用它，則會拒絕刪除；錯誤訊息會指明原因。需要帳戶管理權限；搶先體驗。 | `account_handle`, `image_id` |

執行器磁碟區工具會公開與磁碟區儀表板相同的資料。讀取工具
需要執行器存取權；清除則需要帳號管理員權限或 `account:runners:write` 範圍，以及使用者確認。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_runner_volumes` | 依名稱和儲存庫篩選、排序並分頁磁碟區。 | `account_handle` |
| `get_runner_volume` | 儲存庫、平台、容量、已用空間及最後使用時間。 | `account_handle`, `volume_id` |
| `list_runner_volume_jobs` | 分頁的工作與工作流程參考、快取狀態、命中結果及掛載時間。 | `account_handle`, `volume_id` |
| `list_runner_job_volumes` | 工作掛載的磁碟區。 | `account_handle`, `workflow_job_id` |
| `get_runner_volume_analytics` | 儲存序列、工作執行、命中率及趨勢。選填 `volume_id`, `start` 與 `end` (ISO 8601)；預設為七天，最多 90 天。 | `account_handle` |
| `delete_runner_volume` | 刪除磁碟區及其儲存的內容。執行中的工作會保留其私人副本但無法儲存；後續使用相同金鑰的工作將從空白開始。 | `account_handle`, `volume_id` |

清單接受 `page` 與 `page_size` (最多 100 個)。磁碟區庫存也接受
`name` 與 `repository` (精確相符，以 AND 結合)、 `sort_by` (`volume`, `repository`, `used_space`, `capacity`, `last_used`)
與 `sort_order` (`asc`, `desc`)。未知的測量與命中結果保持
`null`。快取狀態說明磁碟區變更是否已儲存，而非工作是否成功。

#### 沙箱

沙箱工具提供與沙箱儀表板相同的資料與動作，並具有與 [API](https://tuist.dev/api/docs): 帳戶成員可以在帳戶中的每個沙盒上使用這些工具，但只有自身快取存取權限涵蓋沙盒指令可能包含內容的成員，才能在該沙盒中執行指令或使用其裝置、螢幕和連接埠。唯讀檢視者無法使用這些工具。帳戶需要啟用沙盒功能。儀表板的沙盒頁面會註冊這些唯讀工具。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_sandboxes` | 依狀態、規格與時間戳記對沙箱進行分頁。選填 `search` (沙箱中的文字、Amp Orb 或 Anthropic 工作階段 ID)、 `status`, `vcpus`, `sort_by` (`created`, `last_active`, `identifier`) 與 `sort_order`. | `account_handle` |
| `get_sandbox` | 沙箱的狀態、規格、節點、封存與時間戳記。 | `account_handle`, `sandbox_id` |
| `expose_sandbox_port` | 取得 macOS 沙箱 HTTP/WebSocket 連接埠的成員專屬 HTTPS URL，前提是伺服器已設定 HTTPS 連接埠。檢視者需以訪客身分登入；僅複製 URL 無法取得存取權限。此操作不會啟動應用程式或恢復沙箱。 | `account_handle`, `sandbox_id`, `port` |
| `list_sandbox_ports` | 列出已公開的 HTTPS 連接埠及其 URL。需要訪客存取權限，與公開連接埠的要求相同。 | `account_handle`, `sandbox_id` |
| `unexpose_sandbox_port` | 撤銷 URL 及其瀏覽器授權，而不停止應用程式。現有的串流將在 45 秒內關閉。 | `account_handle`, `sandbox_id`, `port` |
| `list_prebuilds` | 對 30 天的 <.localized_link href="/guides/features/sandboxes#ready-macs">預先建置</.localized_link>進行分頁，這些是沙箱啟動所用的快照儲存庫，包含失敗項目。需要帳戶管理權限。 | `account_handle` |
| `get_prebuild` | 指令碼、儲存庫、狀態、時間戳記、指令碼雜湊、映像、產生的快照 ID 及保留的指令碼輸出。需要帳戶管理權限。 | `account_handle`, `prebuild_id` |
| `create_prebuild` | 立即啟動儲存庫的預先建置，無論最近一次的時間為何，或在失敗後執行。選填 `platform` (`darwin`，預設為，或 `linux`), `xcode_version` 與 `os_version`；若無後兩者，macOS 預先建置將使用儲存庫 <.localized_link href="/guides/features/sandboxes#repository-toolchain">釘選</.localized_link>。請參閱 <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">從 CI 執行預先建置</.localized_link>。需要帳戶成員。 | `account_handle`, `repository` |
| `list_sandbox_snapshots` | 分頁列出帳號的<.localized_link href="/guides/features/sandboxes#snapshots">快照</.localized_link>，包含每個快照的來源沙盒、平台、狀態和過期時間。需要帳號成員權限。 | `account_handle` |
| `get_sandbox_snapshot` | 快照的來源沙盒、平台、映像檔、工作區大小、狀態、大小和過期時間。需要帳號成員權限。 | `account_handle`, `snapshot_id` |
| `create_sandbox_snapshot` | 將沙箱的磁碟儲存為快照，`create_sandbox` 可透過 `snapshot_id` 從該快照開機。可選參數包含 `name` 與 `expires_in_seconds`（有效期限為 1 小時至 30 天，預設為 1 週）。正在運作的 Mac 將會重新啟動。其狀態會維持在 `saving`，直到上傳至儲存空間後才會變更為 `ready`。此操作需要具備沙箱的訪客存取權限。 | `account_handle`, `sandbox_id` |
| `delete_sandbox_snapshot` | 刪除快照。需要帳號成員權限。 | `account_handle`, `snapshot_id` |
| `get_sandbox_analytics` | vCPU 小時數、建立的沙箱數、工作階段、設定與啟動時間長度，以及相對於帳戶限制的 vCPU、記憶體與磁碟峰值，並附帶趨勢。選填 `start` 與 `end` (ISO 8601)；預設為 30 天，最多 90 天。 | `account_handle` |
| `get_sandbox_usage` | 本計費週期沙箱的成本，如同儀表板上的沙箱使用量卡片所示：Mac 分鐘數以及 Linux vCPU 和 GiB 小時數、其價值、早期存取、試用和免費分鐘數抵免額、計費項目、每日價值及預測。金額以美分為單位。 | `account_handle` |
| `get_sandbox_settings` | 是否啟用每位成員執行沙箱的數量限制 (`member_limit_enabled`) 及其數量 (`running_sandboxes_per_member`). | `account_handle` |
| `update_sandbox_settings` | 開啟或關閉每位成員的限制並設定其數值，並將沙箱內的存取權限限制為其建立者；僅變更所提供的欄位。需要帳戶管理權限。 | `account_handle` |
| `create_sandbox` | 啟動空白沙箱並在執行後回傳。選用 `platform` (`linux` 或 `darwin`), `xcode_version` (macOS 沙箱的確切 Xcode 版本，取自工具描述中列出的版本；隱含 `darwin`), `os_version` (其 <.localized_link href="/guides/features/sandboxes#macos-version">macOS 版本</.localized_link>，例如 `macos-26`；隱含 `darwin`), `repository` (macOS 沙箱的 github.com `owner/name`，連線至帳戶的其中一個專案：Mac 從其 <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">就緒快照</.localized_link> 啟動 (當 Linux Claude Code 環境具有 macOS 設定腳本時，並在背景啟動映像檔中最新的 Pro iPhone 模擬器)， `template`, `vcpus` 搭配 `memory_mb` (Linux: 2x4096、4x8192 或 8x16384，預設 2x4096；macOS: 8x8192、8x16384 或 8x24576，預設 8x8192) `workspace_gb`, `snapshot_id` (改為啟動帳號的其中一個<.localized_link href="/guides/features/sandboxes#snapshots">snapshot</.localized_link>，這會固定平台、映像檔和 workspace) 以及 `lifetime_seconds` (在取消執行中的命令並暫停和封存前，它可以執行的時間，並保留其檔案：預設為兩小時，最多一天)。其描述會告訴 agent 僅在用戶要求 sandbox、遠端機器或雲端模擬器，或當任務需要 agent 自身機器所缺乏的功能時，才建立一個，否則在該機器上進行建置和測試，以找出儲存庫建置所使用的 Xcode (`.xcode-version`、mise、CI 設定或文件) 並傳遞它，因為其他 Xcode 會遺失儲存庫的快取和 snapshot，讀取 Mac 在 `/opt/tuist/agent-guide.md` 提供的指南，並使用下方的模擬器工具顯示在 iOS 模擬器中執行的 App。Mac 上的 Tuist，當儲存庫固定版本時使用該固定版本，會自行<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">使用帳號的快取</.localized_link>。 | `account_handle` |
| `list_sandbox_egress_policies` | 列出帳戶已命名的<.localized_link href="/guides/features/sandboxes#egress-policies">出站政策</.localized_link>，預設政策優先。需要帳戶成員身分。 | `account_handle` |
| `get_sandbox_egress_policy` | 透過名稱或 ID 取得出站政策。需要帳戶成員身分。 | `account_handle`, `policy` |
| `create_sandbox_egress_policy` | 建立出站政策。選擇性的 `default` 會將其套用至透過 API、MCP 或 CLI 建立且未指定政策的 Linux 沙箱。需要帳戶管理權限。 | `account_handle`, `name`, `egress` |
| `update_sandbox_egress_policy` | 變更出站政策的 `name`, `egress` 或 `default`；僅變更提供的欄位。現有的沙箱會保留其複製的規則。需要帳戶管理權限。 | `account_handle`, `policy` |
| `delete_sandbox_egress_policy` | 刪除出站政策。使用過它的沙箱會保留其規則。需要帳戶管理權限。 | `account_handle`, `policy` |
| `update_sandbox_egress` | 取代 Linux 沙箱可<.localized_link href="/guides/features/sandboxes#egress">存取</.localized_link>的範圍，使用政策 (`egress_policy`) 或其自身的規則 (`egress`; `null` 會將其開放至網際網路）。執行中的沙箱會立即變更。需要訪客存取權限，如同 `start_sandbox_command`. | `account_handle`, `sandbox_id` |
| `get_sandbox_egress_log` | 顯示沙箱透過出站允許清單查詢並連線的目標，依目的地與判定結果分類，並提供建議的允許清單，以及在此沙箱建立前帳戶中沒有任何沙箱曾連線的目的地（`new_destinations`）。可選用 `since` 參數（預設為過去 24 小時，最多可回溯 30 天）。需要訪客權限，與 `start_sandbox_command` 相同。. | `account_handle`, `sandbox_id` |
| `pause_sandbox` | 將執行中的沙箱快照儲存至其節點的磁碟。 | `account_handle`, `sandbox_id` |
| `resume_sandbox` | 恢復暫停或封存的沙箱。 | `account_handle`, `sandbox_id` |
| `extend_sandbox` | 從現在開始重新計算沙箱的生命週期，並選用 `lifetime_seconds` (最多一天)。整合擁有的沙箱沒有此限制。 | `account_handle`, `sandbox_id` |
| `archive_sandbox` | 將暫停沙箱的磁碟排入佇列，移至物件儲存空間。 | `account_handle`, `sandbox_id` |
| `delete_sandbox` | 在使用者確認後，刪除沙箱及其磁碟。 | `account_handle`, `sandbox_id` |
| `start_sandbox_command` | 在沙箱中啟動指令並立即回傳其 `id`；該指令以分離模式執行，因此執行時間超過工具呼叫限制的建置與測試執行也能正常運作。`command` 會透過 `/bin/bash -l` 執行，或作為帶有 `args` 的程式執行。選用的 `cwd`, `env`, `timeout_seconds`（預設為一小時，最多六小時）以及 `command_id`，這是你選擇的 UUID，以便重複啟動時回傳相同的指令。在成員沙箱中，指令會取得已登入帳號快取的 Tuist CLI，且存取權限不會超過呼叫者的權限。需要訪客存取權限，如同 API 的指令：帳號管理員，以及其自身快取存取權限涵蓋沙箱指令可能包含內容的成員（否則為 `forbidden`）；只有管理員能存取提供整合的沙箱；每次啟動都會記錄，但不會記錄指令本身。 | `account_handle`, `sandbox_id`, `command` |
| `read_sandbox_command` | 指令的狀態、結束代碼，以及 `stdout_offset` 和 `stderr_offset` 之後的 stdout 和 stderr，最多等待 `wait_seconds`（預設 25，最多 40）以取得新輸出或結束。傳回每次讀取所回傳的偏移量；一旦指令結束且讀取其所有輸出後，`complete` 即為 true。每個串流的選用 `max_bytes`（預設 32 KiB，最多 64 KiB）。 | `account_handle`, `sandbox_id`, `command_id` |
| `run_sandbox_command` | 執行簡短指令，例如 `git status` 或 `xcodebuild -version`，並在結束後回傳其結束代碼以及 stdout 和 stderr 的最後 64 KiB。在 `timeout_seconds`（預設 30，最多 40，扣除沙箱恢復所需的時間）後仍在執行的指令會被取消，並回傳 `timed_out: true`；請使用 `start_sandbox_command` 啟動建置。輸入、憑證和存取權限與 `start_sandbox_command` 相同，但不包含 `command_id`. | `account_handle`, `sandbox_id`, `command` |
| `list_sandbox_commands` | 沙箱最近的 100 個指令，由新到舊排列。已完成的指令會保留七天。 | `account_handle`, `sandbox_id` |
| `cancel_sandbox_command` | 停止指令：向其行程群組傳送 SIGTERM，五秒後傳送 SIGKILL。 | `account_handle`, `sandbox_id`, `command_id` |
| `list_sandbox_devices` | 沙箱的裝置及其 `id`, `name`, `platform`, `runtime` 與 `state` (`Booted`, `Shutdown`)。目前這些是 macOS 沙箱的模擬器，例如 iOS；尚不支援 Android 模擬器。 | `account_handle`, `sandbox_id` |
| `boot_sandbox_device` | 依名稱或 ID 啟動裝置並最多等待 40 秒；模擬器會顯示在「模擬器」App 中。啟動已啟動的裝置會成功。 | `account_handle`, `sandbox_id`, `device` |
| `create_sandbox_device` | 建立指定類型的裝置，例如 `iPhone 18 Pro`，並啟動它，最多等待 60 秒。準備好的映像檔副本啟動約需 5 秒。搭配 `session`，裝置屬於該代理程式工作階段：提供相同 `session` 的每個裝置工具僅能看見並驅動該工作階段的裝置。 | `account_handle`, `sandbox_id`, `device` |
| `launch_sandbox_app` | 在已啟動的裝置上啟動 App，若正在執行則重新啟動。傳入 `app_path` (在沙箱中建置的 .app) 以先安裝它，或 `app_id` (在 iOS 上為 bundle ID) 用於已安裝的 App。選填 `device` 當有多個裝置啟動時。 | `account_handle`, `sandbox_id` |
| `open_sandbox_url` | 在已啟動裝置的瀏覽器 (iOS 上的 Safari) 中開啟網頁，或開啟 App 的深層連結。選填 `device`. | `account_handle`, `sandbox_id`, `url` |
| `send_sandbox_device_input` | 向已啟動的裝置傳送單一輸入： `tap` 於 `x`/`y` 或位於具有輔助使用 `id` 或 `label`, 對由 `id` 或 `label` 指定，或位於 `x` 處的文字欄位執行 `fill`/`y` 處，並填入 `text`, `swipe` 從 `x`/`y` 傳至 `end_x`/`end_y`, `type` `text`，按下 `key` (HID 使用碼，例如 40 代表 Return) 或 `button` (`home`, `lock`, `side-button`, `siri`, `apple-pay`), 以螢幕中心或 `x` 為中心，依 `scale` 比例進行 `pinch`（大於 1 表示放大）/`y`，或 `rotate` 裝置 `left` 或 `right`。`id` 或 `label` 的點擊或填入操作最多等待 `wait_seconds`（預設 5），以尋找恰好一個已啟用的元素，並拒絕多個相符項目、已停用的元素，或位於工作表或鍵盤下方的元素，同時列出這些項目。使用 `then_describe: true` 時，它會傳回 `screen`，即畫面停止變化時的狀態：其是否 `changed`、每個元素的 `affordances` 及確切輸入（排除工作表或鍵盤遮擋的部分以及鍵盤按鍵）、`disabled` 元素、`text`，以及 `keyboard` 是否開啟。座標為點，而非螢幕截圖像素。選用 `device`. | `account_handle`, `sandbox_id`, `input` |
| `get_sandbox_device_ui` | 已啟動裝置的輔助使用樹狀結構：每個元素的標籤、識別碼、值、以點為單位的邊框、角色與類型，及其子元素。`short: true` 僅回傳 `screen` (`affordances`, `disabled`, `text`），大小約為十分之一。可選的 `device`. | `account_handle`, `sandbox_id` |
| `get_sandbox_screenshot` | 回傳已啟動的裝置，或使用 `target: screen` 回傳沙盒的整個螢幕畫面，格式為圖片：長邊最多 1600 像素的 JPEG，以便符合代理程式的上下文。可選參數 `device`。若需取得磁碟上的全尺寸 PNG，請使用 `tuist sandbox screenshot`。在支援 MCP Apps 的用戶端中，會在裝置外框中顯示該圖片。 | `account_handle`, `sandbox_id` |
| `delete_sandbox_device` | 刪除裝置 `create_sandbox_device` 所建立的，依據其 ID。映像檔本身的裝置永遠不會被刪除。 | `account_handle`, `sandbox_id`, `device` |
| `create_simulator` | 建立一個已啟動的雲端 iOS 模擬器（例如 `iPhone 18 Pro`），無需建立 Mac：它會在帳戶的 macOS 沙箱中執行，該沙箱最多可共用給帳戶中的 4 個模擬器，當沙箱滿載時會啟動新的沙箱。傳回 `sandbox_id`, `session` 與 `device_id`，以便使用上述裝置工具進行操控。閒置 10 分鐘未使用的模擬器將被刪除，且 Mac 會隨其最後一個模擬器一併刪除。每個模擬器每分鐘費用為 $0.02；請參閱<.localized_link href="/guides/features/sandboxes#pricing">定價</.localized_link>. | `account_handle`, `device` |
| `list_simulators` | 帳戶的雲端模擬器，由新到舊排列。 | `account_handle` |
| `delete_simulator` | 依據 ID 刪除雲端模擬器。 | `account_handle`, `simulator_id` |
| `install_simulator_app` | 從 `preview_id`（你可讀取的帳戶專案預覽，即其模擬器建置或 Android 模擬器上的 APK）或 `upload_id`（透過 API 上傳的應用程式）在雲端模擬器上安裝應用程式，並在 `launch: true` 時啟動它。回傳應用程式的 bundle identifier，`launch_sandbox_app` 會將其作為 `app_id` 傳入。. | `account_handle`, `simulator_id` |
| `get_simulator_logs` | 雲端模擬器上已安裝應用程式在過去 `since_seconds` 秒內（預設 60，最多 600）的日誌，保留約 900 KB 之後的最新行。在 Android 模擬器上，應用程式的當機紀錄也包含在內。 | `account_handle`, `simulator_id`, `app_id` |
| `list_simulator_crashes` | 雲端 iOS 模擬器上應用程式最新的 50 份當機報告，每份皆包含 `get_simulator_crash` 所需的 `name`。報告會在當機後約 15 秒出現。 | `account_handle`, `simulator_id` |
| `get_simulator_crash` | 透過 `name` 從 `list_simulator_crashes` 取得的一份當機報告：包含例外狀況與每個執行緒的堆疊框架。 | `account_handle`, `simulator_id`, `name` |
| `start_simulator_recording` | 開始錄製雲端模擬器的螢幕畫面。錄影會在 5 分鐘後自動停止。 | `account_handle`, `simulator_id` |
| `stop_simulator_recording` | 停止錄影並回傳 `url`，可從中下載 MP4 檔案，有效期為一小時。 | `account_handle`, `simulator_id` |
| `open_simulator_view` | 開啟雲端模擬器的即時畫面，將程式呈現給使用者：透過 WebSocket URL 以 H.264 格式串流螢幕畫面並接收觸控、按鍵與文字輸入，同時提供連線所需的 token，以及 `dashboard_url` (模擬器的儀表板頁面)。登入 Tuist 的使用者可在瀏覽器中開啟此頁面來觀看與操作模擬器，並查看其活動紀錄：包含 AI 代理與使用者透過這些工具、API、CLI 及頁面所執行的操作、操作者身分與時間。保持觀看狀態可避免模擬器因閒置而遭到刪除；最後一位觀看者離開 5 分鐘後，即時畫面將會停止。 | `account_handle`, `simulator_id` |
| `open_sandbox_view` | 開啟 macOS 沙盒全螢幕的即時畫面，供應用程式展示給使用者：一個 WebSocket URL，以 H.264 格式串流畫面，並接收滑鼠、捲動、按鍵、文字輸入與貼上操作，包含連線所需的 token，以及 `dashboard_url`，即沙盒頁面的 Screen 分頁，已登入 Tuist 的使用者可透過瀏覽器在此觀看並控制沙盒。開啟此畫面會恢復暫停的沙盒；最後一位觀看者離開 5 分鐘後，畫面串流將停止。需要訪客權限，如同 `start_sandbox_command`。搶先體驗 | `account_handle`, `sandbox_id` |
| `set_simulator_location` | 設定雲端模擬器的 GPS 位置：固定 `latitude`/`longitude`、至少包含兩個點且以 `speed_mps`（預設 20）速度跟隨的 `route`，或是 `scenario` (`city_run`, `city_bicycle_ride`, `freeway_drive`），或 `clear`. | `account_handle`, `simulator_id` |
| `push_simulator_notification` | 向已安裝的 App 傳送推播通知：`payload` 為包含 `aps` 物件的 APNs 負載，JSON 格式最大 4096 位元組。App 必須已請求通知權限。 | `account_handle`, `simulator_id`, `app_id`, `payload` |
| `update_simulator_settings` | 變更雲端模擬器的 `appearance` (`light`, `dark`), `increase_contrast` 與 Dynamic Type `content_size`，並回傳這三項。 | `account_handle`, `simulator_id` |
| `set_simulator_status_bar` | 覆寫狀態列的 `time`, `operator_name`、電池、Wi-Fi、行動網路與 `data_network`，例如截圖時顯示 9:41 與滿格訊號，或 `clear` 覆寫設定。 | `account_handle`, `simulator_id` |
| `get_simulator_clipboard` | 雲端模擬器的剪貼簿文字，超過約 900 KB 會被截斷。 | `account_handle`, `simulator_id` |
| `set_simulator_clipboard` | 將 `text` 放入雲端模擬器的剪貼簿，以便貼入 App。 | `account_handle`, `simulator_id`, `text` |
| `set_simulator_privacy` | `grant`, `revoke` 或 `reset` App 對受隱私保護的 `service`（如 `photos` 或 `location`）的存取權限，使其不再顯示權限提示。授權與撤銷需要 `app_id`. | `account_handle`, `simulator_id`, `action`, `service` |
| `list_simulator_apps` | 雲端模擬器上已安裝的 App，包含各 App 的名稱、版本及其深層連結使用的 URL scheme。 | `account_handle`, `simulator_id` |

裝置工具在沙箱中執行固定指令；指令工具則執行你傳入的指令，如同 `tuist sandbox exec` 所做的一樣，但它們無法存取本機檔案：為 `repository` 建立的沙箱會保留其預設分支，本機變更則透過 `tuist sandbox sync` 同步至沙箱。裝置工具在 Linux 沙箱上會回應 `devices_unsupported`，在裝置啟動前回應 `device_not_booted`，對於沙箱沒有的名稱或 ID 回應 `device_not_found`，對於遺失的 `app_path` 或未安裝的應用程式回應 `app_not_found`。輸入和無障礙樹狀結構在 5 秒內未出現具有 `id` 或 `label` 的元素時會回應 `element_not_found`，輸入缺少必要內容時回應 `invalid_input`，在從早於這些功能的映像檔建立的沙箱上則回應 `input_unavailable`。`delete_sandbox_device` 對於映像檔自帶的裝置會回應 `device_not_deletable`。

沙箱工具的錯誤會以獨立一行的穩定代碼開頭，例如 `code: fleet_busy`，接著是處理建議；帶有等待時間的代碼會加上 `retry_after_seconds:` 行。API 會傳送相同的 `code` 在其錯誤主體中。當所有主機都忙碌時， `create_sandbox` 在回應前最多等待 25 秒以取得一台 `fleet_busy`.

預建置也可在「Sandboxes → Prebuilds」下以及透過 `tuist sandbox prebuilds list` 與 `tuist sandbox prebuilds show <prebuild-id>` (`--account <account>` 與 `--json` 皆支援）。詳細回應會保留 stdout 和 stderr 的最後 1 MiB，並 `logs_truncated` 當達到上限且 `logs_available` 以區分無法使用的輸出與空白日誌。預建置歷史記錄在建置器及產生的快照被刪除後仍會保留。它從新請求的預建置開始；先前刪除的建置器輸出無法復原。指令碼輸出可能包含儲存庫指令碼列印的任何內容，因此請將其視為儲存庫控制的內容，並避免在預建置指令碼中列印機密。預建置使用一般的沙箱運算定價；目前早期存取涵蓋該費用。

`logs_complete` 說明 Tuist 是否收集了直到指令結束的輸出。當指令碼執行時，以及在最終收集前建置器變得無法連線時，此值為 false；任何已收集的輸出仍可讀取。使用 `logs_truncated`，完整收集僅包含保留的尾部，而非整個原始日誌。

#### Amp 工作區

這些工具管理 <.localized_link href="/guides/server/authentication#amp-orbs">Amp 工作區連線</.localized_link> 讓 orb 無需權杖即可登入 Tuist。它們使用與儀表板「Integrations」頁面相同的僅限管理員權限。orb 中的代理程式可以從 `$AMP_WORKSPACE_ID` 與 `$AMP_PROJECT_ID`。連線接受的每個 orb 都會獲得該帳戶中所有專案的 CI 存取權限，因此代理程式應在連線前與使用者確認。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_amp_workspace_connections` | 列出帳戶已連線的 Amp 工作區，以及每個工作區受限的專案（如果有的話）。 | `account_handle` |
| `connect_amp_workspace` | 連線 Amp 工作區。選用 `project_id` 將登入限制為單一 Amp 專案的 orb。 | `account_handle`, `workspace_id` |
| `disconnect_amp_workspace` | 中斷工作區連線。其 orb 已擁有的工作階段將保持有效，直到過期為止。 | `account_handle`, `connection_id` |

#### Claude 環境

這些工具連線 Claude Managed Agents 的自行託管環境，使其工作階段在 Tuist 沙箱中執行，如同「Settings → Integrations → Claude」的設定。它們需要帳戶管理權限並啟用沙箱。代理程式可以使用 Anthropic API 建立環境，但只有 Claude Console 會產生其環境金鑰，因此代理程式會向使用者索取。Tuist 使用 Anthropic API 金鑰或工作負載身分聯邦來啟動工作階段，並在儲存前使用該憑證擷取環境。Anthropic 端的設定使用使用者自己的 Anthropic 憑證；Tuist 永遠不會接收它們。金鑰會透過用戶端和模型傳遞，因此請僅明確提供它們。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_claude_environments` | 列出已連線的環境及其使用的憑證，加上聯邦規則應信任的簽發者 URL 和主體前綴。 | `account_handle` |
| `connect_claude_environment` | 使用以下方式連線環境 `api_key`，或使用 `organization_id`, `workspace_id`, `service_account_id` 與 `federation_rule_id`。選用 `platform`, `vcpus` 與 `memory_mb` 用於設定沙箱規格，而在 Linux 上，`account_image_id` 會從帳號已轉換的映像檔中啟動作業階段。 | `account_handle`, `environment_id`, `environment_key` |
| `set_agent_environment_image` | 選擇 Linux Claude、Claude Code 或 Gemini 環境為新工作階段啟動時所使用的已轉換帳戶映像檔（`account_image_id`），或選擇 null 以使用預設範本。需要管理代理整合的權限；搶先體驗。 | `account_handle`, `environment_id`, `account_image_id` |

#### Devin

這些工具會連線 Devin 組織，使其工作階段在 Tuist sandbox 中執行，如同「設定」→「整合」→「Devin」的功能。它們需要帳號管理權限，並為帳號啟用 Devin 整合。Devin 管理員會建立服務使用者 token，因此 agent 會要求使用者在 Devin 的「設定」→「服務使用者」中建立一個具有 Outposts 權限的 token。Tuist 會檢查 token，在缺少 `tuist-linux` 和 `tuist-macos` outpost 時建立它們，並加密儲存 token。token 會通過用戶端和模型傳遞，因此請僅明確提供它。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `get_devin_integration` | 顯示已連線的 outpost、工作階段限制、Xcode 版本和最後一個錯誤，若 Devin 從未連線則為 null。 | `account_handle` |
| `connect_devin` | 使用服務使用者 token (`cog_...`) 連線 Devin。選用 `xcode_version` 和 `max_sessions` (1–100，預設為 10)。再次連線會取代 token。 | `account_handle`, `api_token` |
| `disconnect_devin` | 忘記 token 並停止提供 outpost 服務。執行中的工作階段將失去其 sandbox。 | `account_handle` |

#### 組織 AI

這些工具管理組織的伺服器端 AI 任務所使用的模型，如同「Settings → AI」的設定，並共用其規則：僅限組織管理員，且僅適用於具有 AI 設定的組織。每個任務，例如 `pulse_grouping` 或 `pulse_explanation`，在有其任務路由時會使用該路由，否則使用預設模型；若兩者皆無，則不會傳送任何請求。每個工具都會傳回完整設定，包括每個任務目前的模型，以及它是來自其路由、預設模型還是無。新增或編輯提供者需要 API 金鑰，因此會在儀表板或 REST API 中進行 (`/api/accounts/{handle}/ai`），而非透過這些工具。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `get_organization_ai_configuration` | 讀取提供者（不含金鑰）、模型、預設模型、任務路由以及每個任務目前的模型。 | `account_handle` |
| `save_organization_ai_model` | 新增模型（`name`, `provider_id`, `upstream_model_id`），或透過以下方式更新 `id`. | `account_handle` |
| `remove_organization_ai_model` | 移除模型及其任務路由。 | `account_handle`, `model_id` |
| `set_organization_ai_default_model` | 選取預設模型，或傳入 null 來清除。 | `account_handle`, `model_id` |
| `save_organization_ai_task_route` | 將 `task` 至已設定的 `model_id`，或透過以下方式更新路由 `id`。一個任務最多只能有一個路由。 | `account_handle` |
| `remove_organization_ai_task_route` | 移除路由，使任務再次使用預設模型。 | `account_handle`, `route_id` |
| `remove_organization_ai_provider` | 移除提供者及其金鑰、模型與路由；取消連結已連結的 Claude 組織。 | `account_handle`, `provider_id` |

#### Webhook

Webhook 工具使用與儀表板相同的管理員專屬權限。傳遞嘗試包含為端點記錄的請求與回應資料，但不會包含端點的簽名金鑰。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_webhook_endpoints` | 列出帳號的 Webhook 端點。 | `account_handle` |
| `get_webhook_endpoint` | 取得 Webhook 端點。 | `account_handle`, `webhook_endpoint_id` |
| `list_webhook_delivery_attempts` | 列出端點的傳遞嘗試。 | `account_handle`, `webhook_endpoint_id` |
| `get_webhook_delivery_attempt` | 取得傳遞嘗試。 | `account_handle`, `webhook_endpoint_id`, `delivery_attempt_id` |
| `create_webhook_endpoint` | 建立端點。傳入 `signing_secret`（至少 32 個字元）以使用呼叫者已持有的密鑰進行簽章；否則 Tuist 會產生一個，且該工具永遠不會回傳此密鑰。 | `account_handle`, `name`, `url`, `event_types` |
| `update_webhook_endpoint` | 變更端點的名稱、URL 或事件。 | `account_handle`, `webhook_endpoint_id` |
| `delete_webhook_endpoint` | 刪除端點及其傳遞歷史記錄。 | `account_handle`, `webhook_endpoint_id` |

#### 建置發布

| 工具 | 說明 | 必要參數 |
| --- | --- | --- |
| `record_build_release` | 記錄哪個現有建置已作為版本交付。選用參數：`channel`（預設為 `production`）和 `released_at`（ISO 8601 時間戳記）。需要建立建置的權限。 | `account_handle`, `project_handle`, `build_id`, `version` |
| `list_build_releases` | 列出你可讀取建置的專案的發布版本。可依 `channel` 篩選, `build_id` 或 `version`。分頁從 `page: 1` 開始，每頁最多包含 50 個發布版本。 | `account_handle`, `project_handle` |

每個發布版本包含 `build_id`, `build_system`, `version`, `channel` 和 `released_at`。當 `has_more` 為 true 時，遞增 `page` 並保持相同的篩選條件以取得下一頁的 `releases`.

#### Xcode 建置

Xcode、Gradle、Bazel、Mix 和 Cargo 的建置詳細資料工具會公開現有的 `custom_metadata: {tags, values}` 配置，包含基礎設施觀察資料（若有回報）。值會保持為字串，且不熟悉的金鑰會予以保留。例如， `tuist.cpu.available_processors` 說明執行階段可用的邏輯處理器，而 `tuist.gradle.max_workers` 是 Gradle worker 限制，且 `tuist.jvm.max_heap_bytes` 是 JVM 堆積限制，而非主機記憶體。這些是不受信任的用戶端觀察資料，而非經過驗證的執行器身分。遺漏的觀察資料會保持遺漏狀態；匯入的日誌和較舊的用戶端可能沒有基礎設施中繼資料。Struo 中繼資料需等待用戶端與通訊協同更新。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_xcode_builds` | 列出專案的 Xcode 建置執行。 | `account_handle`, `project_handle` |
| `get_xcode_build` | 取得特定 Xcode 建置執行的詳細資訊，包含保存原始 `.xcactivitylog` 的封存檔之暫時下載網址。在支援 MCP Apps 的用戶端中，會渲染一張卡片，顯示建置時間、快取摘要以及首批錯誤與警告。 | `build_run_id` |
| `list_xcode_build_targets` | 列出特定 Xcode 建置執行的建置目標。 | `build_run_id` |
| `list_xcode_build_files` | 依編譯耗時（毫秒）列出檔案，預設由最慢開始排序。 | `build_run_id` |
| `list_xcode_build_steps` | 列出記錄的建置步驟及其時間與結果，不含日誌文字。 | `build_run_id` |
| `get_xcode_build_step` | 取得單一已記錄的建置步驟，包含其日誌與截斷旗標。 | `build_run_id`, `step_id` |
| `list_xcode_build_issues` | 列出特定建置執行的建置問題（警告與錯誤）。 | `build_run_id` |
| `list_xcode_build_cache_tasks` | 檢查單次建置的編譯快取命中、未命中、讀寫時間（毫秒）與 CAS 節點 ID。 | `build_run_id` |
| `list_xcode_build_cas_outputs` | 列出 [內容可尋址儲存](https://en.wikipedia.org/wiki/Content-addressable_storage) 特定 Xcode 建置執行的輸出。 | `build_run_id` |

`list_xcode_build_steps` 預設回傳每頁 20 個步驟（最多 100 個，透過 `page_size`），並提供 `page` 與 `pagination_metadata` 進行導覽。使用 `search` 來比對標題、專案或目標，或精確篩選 `project`, `target`, `category` （例如， `swiftCompilation`），以及 `status` (`success` 或 `failure`）。依 `duration_ms` 排序以顯示最慢的優先（預設值），或依 `start_ms` 排序以顯示時間順序。步驟 ID 用於打破平局，並以十進位字串形式回傳，以保留其完整的 64 位元精確度。ID 的作用域限於單一建置，不應跨建置比對。

選用 `start_ms` 與 `end_ms` 選取與建置開始後以毫秒計算的時間範圍重疊的步驟；結束時間為排除。這兩個工具都接受建置 UUID 或儀表板 URL 作為 `build_run_id`。將回傳的步驟 `id` 原封不動地作為 `step_id` 來擷取其日誌。日誌每個步驟最多保留 64 KiB，並以 `log_truncated` 表示省略的輸出。

處理 Xcode 建置時預設會收集步驟。記錄的步驟資料會保留 90 天。清單回應包含 `availability`: `available` （當存在記錄的步驟時，即使篩選器沒有相符項目）； `processing` （當建置仍在處理中且尚無步驟時）；或 `unavailable` （當未記錄步驟或步驟已過期時）。

相同的操作可透過位於 `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps` 與 `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps/{step_id}`的 HTTP API 使用，具有相同的篩選器和分頁功能。兩者都需要對建置專案的讀取權限。

#### Gradle 建置

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `get_gradle_integration_guide` | 回傳完整的驗證、專案設定、Gradle 外掛程式、快取原則和兩次建置驗證工作流程。代理程式應在編輯現有的 Android 或 Gradle 專案前呼叫它。 | 無 |
| `list_gradle_builds` | 列出專案的 Gradle 建置執行，包含自訂中繼資料。使用選用的 `tag` 參數依自訂標籤進行篩選。 | `account_handle`, `project_handle` |
| `get_gradle_build` | 取得建置中繼資料、任務/快取計數，以及 `failures`：每個失敗任務和設定步驟的失敗訊息。 | `build_run_id` |
| `list_gradle_build_tasks` | 列出任務結果、複合建置識別、可快取性、增量狀態和失敗訊息。 | `build_run_id` |
| `list_gradle_build_steps` | 列出計時任務、設定與轉換，支援搜尋、中繼資料及重疊時間篩選。 | `build_run_id` |
| `get_gradle_build_step` | 透過不透明 ID 檢查已記錄的步驟中繼資料；失敗任務或設定步驟的 `log` 即為其失敗訊息。 | `build_run_id`, `step_id` |

Gradle 與 Bazel 步驟清單預設為 20 筆結果（最多 100 筆），支援 `search`、精確 `project`, `target`, `category` 與 `status`、重疊 `start_ms` / `end_ms` 篩選（不含結束時間），以及 `duration_ms` 或 `start_ms` 排序。請原樣傳遞返回的 ID；它們的作用域限於其所屬的建置。清單會公開 `time_origin` 與 `coverage`。較舊的 Gradle 報告使用 `first_recorded_timestamp` ，因為未上傳建置開始時間。Bazel 設定檔會公開所有已記錄的區間，並使用 `trace_profile` 涵蓋範圍與 `profile_start` 作為時間起點。較舊的建置會退回使用保留的 BEP 摘要。來源記錄會在 90 天後過期。Bazel 詳細資料在發布時會包含經過淨化的動作日誌。失敗任務或設定步驟的 Gradle 詳細資料會包含 Tuist Gradle 外掛程式所報告的失敗訊息，格式為 `log`：即 Gradle 主控台列印的例外訊息及其原因鏈，不包含堆疊追蹤或任務輸出，專案內的路徑會轉為相對路徑，憑證及其他本機路徑會被遮蔽，每個步驟最多 16 KiB，每次建置最多 32 個失敗步驟。其他 Gradle 步驟、由較舊外掛程式版本報告的建置，以及無憑證的報告，其 `log`為 null。設定步驟會報告 `failure` 失敗時，並在 `unknown` 其他情況則為 null。 `compare_builds` 提示詞會使用此涵蓋範圍來區分完整的 Bazel 追蹤與保留的摘要，並引導代理程式在檢查更廣泛的調用輸出之前，先查看步驟詳細資料以取得動作結果與日誌。

單一步驟工具 `get_gradle_build_step` 與 `get_bazel_build_step` 會透過 ID 擷取步驟，且不接受時間篩選；請使用對應的清單工具來依時間範圍篩選步驟。

從保留摘要返回的 Bazel 步驟 ID，若在列出與擷取步驟之間收到完整設定檔，仍可讀取。若已索引設定檔的步驟資料已過期，則會回報為無法使用。Gradle 步驟清單包含零時長的快取與略過作業。

#### Bazel 調用

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `get_bazel_integration_guide` | 返回驗證、專案設定、Bazel 設定與驗證工作流程。 | 無 |
| `list_bazel_invocations` | 列出已完成的 [Bazel Build Event Protocol](https://bazel.build/remote/bep) 調用，依最新順序排列，包含建置指標、有界執行時間軸、關鍵路徑診斷，以及專案的相關遠端快取總計。可依 `status`, `git_branch`, `git_commit_sha`, `is_ci` 與 `command`. | `account_handle`, `project_handle` |
| `get_bazel_invocation` | 取得一次已完成的 Bazel 調用，包含建置指標、有界執行時間軸、關鍵路徑診斷，以及相關的遠端快取總計。 | `account_handle`, `project_handle`, `invocation_id` |
| `list_bazel_build_steps` | 列出已記錄的 Bazel 設定檔區間，包含篩選與明確的涵蓋範圍。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_build_step` | 檢查已記錄的 Bazel 步驟，及其發布的動作結果與淨化後的日誌。 | `account_handle`, `project_handle`, `invocation_id`, `step_id` |
| `list_bazel_remote_actions` | 列出 Tuist 遠端執行為調用所執行的動作，包含助記符、目標、動作摘要、結束代碼、執行路徑與階段耗時。選用 `sort_by` (`duration` 或 `queued_at`), `failed` 與 `mnemonic` 篩選條件。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_remote_action` | 取得單一遠端動作的 argv、環境變數（遮罩看似機密的值）、平台、工作目錄、輸出路徑、worker、結束代碼、stdout 與 stderr 的前 16 KiB、編譯器 `errors` stderr 中識別到的內容、階段耗時與動作摘要。 | `account_handle`, `project_handle`, `invocation_id`, `action_id` |
| `get_bazel_remote_action_log` | 透過位元組偏移讀取遠端動作 stdout 或 stderr 最多 64 KiB 的內容，預設為串流末尾。較長的串流會完整複製，或者當長度超過時保留前 16 KiB 與最後 16 MiB； `recorded` 列出可用的範圍。 | `account_handle`, `project_handle`, `invocation_id`, `action_id`, `stream` |
| `list_bazel_invocation_logs` | 按執行順序列出為 Bazel 呼叫捕獲的清理後日誌：Bazel 進度輸出的限制長度尾部與 `test.log` 產物。選擇性 `stream` (`stdout` 或 `stderr`), `source` (`progress` 或 `test_log`), `target_label` 與 `errors` 篩選條件可縮小結果範圍。 | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_invocation_log` | 取得為 Bazel 呼叫捕獲的單一清理後日誌區塊。 | `account_handle`, `project_handle`, `invocation_id`, `invocation_log_id` |
| `list_bazel_cache_events` | 列出原始的 Bazel 遠端快取觀察記錄，包含其操作、端點與觀察時間，可選擇性地縮小至特定呼叫、結果或操作。 | `account_handle`, `project_handle` |
| `get_bazel_cache_event` | 取得單筆原始 Bazel 遠端快取觀察記錄。 | `account_handle`, `project_handle`, `cache_event_id` |

#### 遠端執行

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `get_remote_execution_activity` | 列出專案目前正在執行的 Bazel 呼叫，以及正在執行和排隊中的遠端動作，包含每個動作的呼叫、助記符、目標、動作摘要、機器規格及進入該狀態的時間。執行閘道在預先準備的 VM 上執行的動作，在完成前不會列出。 | `account_handle`, `project_handle` |
| `get_remote_execution_usage` | 取得專案的遠端執行與測得的執行時間，時間範圍為 `[from, to)`，包含總計、依機器規格、依派發模式以及依小時、天或月劃分。期間預設為過去 30 天，最多跨越 366 天。 | `account_handle`, `project_handle` |

`list_bazel_invocations` 篩選條件為精確匹配，且在同一秒內完成的呼叫會依呼叫 ID 排序。若要尋找分支上最新失敗的呼叫，請使用 `status: "failure"`, `git_branch` 與 `page_size: 1`。REST 端點 `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations` 接受相同的篩選條件。

設定 `remote_execution: true` 於 `list_bazel_build_steps` 以僅回傳具有從索引設定檔安全關聯的伺服器階段耗時的動作。清單與詳細資訊回應會公開選擇性的可空值 `remote_queue_ms`, `remote_input_fetch_ms`, `remote_execution_ms` 與 `remote_output_upload_ms`。值會加總記錄的階段，包含動作內的重試；遺漏或空值表示無法使用，而非零。這些是設定檔觀察記錄，而非計費用量或全新執行的證明，因為快取的伺服器結果可能帶有執行中繼資料。用戶端上傳會被排除。較舊或模糊的設定檔即使發生遠端工作，也可能不會回傳匹配的動作。步驟 REST 端點接受相同的 `remote_execution=true` 篩選條件。儀表板的「遠端執行」分頁使用相同的查詢與 90 天保留期。

測試日誌帶有 `target_label` 與嘗試 `status` 來自其來源的測試結果，因此 `target_label: "//foo:bar_test"` 僅回傳該目標的測試日誌。 `errors: true` 回傳失敗嘗試的測試日誌，以及包含 Bazel 報告器開頭行的 stderr 進度區塊 `ERROR:`, `FAIL:` 或 `TIMEOUT:`。進度輸出不會歸因於目標，且在記錄歸因前寫入的日誌具有空欄位。失敗的動作及其本身的輸出可從每個目標取得，來源為 `list_bazel_build_steps`，以及來自測試執行工具的每個測試案例失敗。

#### Cargo 建置

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_cargo_builds` | 列出專案的 Cargo 建置，依最新順序排列。可依下列條件篩選 `git_branch`, `status`, `is_ci`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `command`。Cargo 測試執行結果可透過測試工具取得，而非此建置清單。 | `account_handle`, `project_handle` |
| `get_cargo_build` | 取得建置中繼資料、彙總快取計數器，以及最多 500 筆附有診斷資訊的已記錄編譯器作業。 `compilations_truncated` 表示省略的作業；診斷資訊僅涵蓋返回的作業。 | `account_handle`, `project_handle`, `build_id` |

設定 `include_cache_inspection: true` 於 `get_cargo_build` 以擷取已驗證的任務決策與 CAS 作業，上限為 4 MB。預設情況下，以及當記錄遺失或無效時， `cache_inspection` 為 null。請遵守其部分擷取 `truncated` 旗標；傳輸不會確立每個任務命中的本機/遠端來源。HTTP 詳細資訊端點接受相同的查詢參數。

#### Mix 建置

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_mix_builds` | 列出專案的 Mix (Elixir) 編譯建置，依最新順序排列，包含自訂中繼資料。可依下列條件篩選 `git_branch`, `status`, `is_ci`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `mix_env`. | `account_handle`, `project_handle` |
| `get_mix_build` | 取得建置中繼資料、診斷計數以及相依性快取摘要。 | `account_handle`, `project_handle`, `build_id` |

#### 建置追蹤

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `get_build_trace` | 取得 Xcode、Gradle、Bazel 或 Mix 建置時間軸的下載連結，產生可於 [Perfetto](https://ui.perfetto.dev)。結果也包含耗時最長的步驟，支援 MCP Apps 的用戶端會將其繪製為時間軸。 | `account_handle`, `project_handle`, `build_id` |
| `get_build_analytics` | 取得專案每日的建置時間，包含 p50、p90 和 p99 百分位數及平均值，適用於 Xcode、Gradle 和 Mix 專案，並顯示各項數據與前一週期的變化，以及建置次數、失敗建置次數和成功率的趨勢。在支援 MCP Apps 的用戶端中，會渲染一張卡片顯示這些數據及其圖表，並可切換 7、30 和 90 天的區間。 | `account_handle`, `project_handle`，可選參數 `period`, `environment` |

`build_id` 中開啟的追蹤檔案。此參數為建置執行 ID（Bazel 的呼叫 ID）或建置的儀表板 URL。返回的 `trace_url` 提供 [Chrome Trace Event](https://docs.google.com/document/d/1CvAClvFfyA5R-PhYUmn5OOQtYMH4h6I0nSsKchNAySU) JSON 檔案。任何持有此連結的人都可以下載該建置的追蹤檔，無需其他憑證，直到 `expires_at`（即呼叫後一小時）為止。代理程式可以使用 `curl`下載、交給你在 Perfetto 中開啟，或使用 Perfetto 的 `trace_processor`進行查詢。追蹤檔包含依平行性打包到通道中的已記錄步驟、跨越整個建置的軌跡，以及在建置記錄機器指標時的 CPU 和記憶體計數器。它包含與上述步驟工具相同的資料，但不含日誌。儀表板可從每個建置的「時間軸」分頁提供相同的檔案。

#### Struo 執行

<a id="once-runs"></a>

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_once_runs` | 列出專案的 Struo 執行，依最新順序排列。可依下列條件篩選 `kind` (`build`, `test`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `generic`), `status`, `is_ci`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `git_branch`. 尚未完成的執行狀態為 `in_progress`. | `account_handle`, `project_handle` |
| `get_once_run` | 取得執行作業，包含其動作總數、快取摘要，以及針對測試執行的測試總數。 | `account_handle`, `project_handle`, `run_id` |

Cargo 建置、Mix 建置和 Struo 執行 ID 在專案內是唯一的。相同的讀取可透過 HTTP API 取得，網址為 `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `.../mix/builds`，與 `.../once/runs`，每個 ID 都有一個詳細資訊端點。

#### 相依性快照 {#build-dependencies}

相依性快照會記錄建置所回報的套件與版本。你可以透過建置 ID 查詢快照，而無需檢出儲存庫。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_dependencies` | 列出建置相依性快照中的項目。每個項目包含 `scope`, `namespace`, `name`, `version`，與 `revision`. | `account_handle`, `project_handle`, `build_id` |

此工具預設使用專案的建置系統。請將原生建置 ID、Bazel 呼叫 ID 或 Struo 執行 ID 原封不動地以字串形式傳入。此工具需要專案的建置讀取權限。

`status` 描述整個快照：`complete`, `partial` 或 `not_reported`。若 `not_reported` 對應的是空清單，表示 Tuist 未收到任何快照。該建置可能仍具有相依性。每頁最多包含 50 個項目。選用的 `page` 從 1 開始，可接受至 100000 的值。若 `has_more` 為 true，請要求下一頁。

你可以從 CLI 或 REST API 讀取相同的快照。例如，要查詢 Gradle 建置：

```sh
tuist dependencies list "$BUILD_ID" --project acme/mobile --json

curl -G -H "Authorization: Bearer $TUIST_TOKEN" \
  --data-urlencode "build_id=$BUILD_ID" \
  "https://tuist.dev/api/projects/acme/mobile/dependencies"
```

CLI、REST API 和 MCP 皆使用專案設定的建置系統。在已設定專案控制代碼的檢出目錄中，你也可以省略 `--project`.

| 建置系統 | 快照包含的內容 |
| --- | --- |
| Xcode | 工作區、專案或 Tuist 相依性在 `Package.resolved` 中的 SwiftPM 鎖定版本。 |
| Gradle | 在 Gradle 解析的設定中觀察到的 Maven 元件。跳過解析的快取建置可能沒有快照。 |
| Mix | 目前環境與目標的快取相依性圖表中的 Hex 與 Git 相依性。 |
| Cargo | `Cargo.lock` 中的外部套件，包括目前建置可能未編譯的套件。 |
| Bazel | 在 `tuist bazel test` 搭配隔離區及受管理的已驗證建置事件回報後，`MODULE.bazel.lock` 中的 Bzlmod 項目。該呼叫必須已對 Tuist 可見。單純的 `bazel` 指令不會上傳快照。 |
| Struo | 支援相依性快照的 Struo 用戶端所回報的相依性範圍。 |

來自 Xcode、Gradle、Mix、Cargo 和 Bazel 的快照一律為 `partial`。鎖定檔顯示的是套件管理員解析的內容，而非二進位檔中實際交付的內容。這些快照各自最多包含 5,000 個項目和 1 MiB 的 JSON。

這些用戶端會分別提交建置。僅當已驗證的專案端點 `GET /api/projects/{account}/{project}/dependencies/capabilities` 宣告版本 1 時，它們才會上傳快照。較舊的伺服器仍會接收建置。在升級後的伺服器上，來自沒有收集器的用戶端的建置會傳回 `not_reported`.

#### 工作、動作、模組與檔案

這些專案層級的工具可檢查跨執行的持續性建置身分。請先使用 `list_build_entities`，然後將傳回的穩定 `id` 搭配相同的 `kind` 傳至 `get_build_entity` 或 `list_build_entity_history`，連同 `account_handle` 與 `project_handle`. 不需要建置或叫用識別碼。

| 工具 | 說明 | 必要參數 |
| --- | --- | --- |
| `list_build_entities` | 列出專案建置中出現的同一種工作、模組、動作或檔案。 | `account_handle`, `project_handle`, `kind` |
| `get_build_entity` | 取得單一建置實體及其原生身分與所選期間的分析。 | `account_handle`, `project_handle`, `kind`, `id` |
| `list_build_entity_history` | 列出單一建置實體的已記錄執行、編譯或快取事件，由新到舊排列。 | `account_handle`, `project_handle`, `kind`, `id` |

| `kind` | 工具鏈 | 歷史記錄清單 |
| --- | --- | --- |
| `bazel_actions` | Bazel 動作 | BEP 回報的動作執行 |
| `gradle_tasks` | Gradle 工作 | 工作執行 |
| `xcode_modules` | Xcode 模組 | 編譯與模組快取事件 |
| `once_actions` | Struo 動作 | 執行 |
| `mix_files` | Mix 編譯檔案 | 編譯 |
| `mix_modules` | Mix 編譯模組 | 編譯 |
| `cargo_crates` | Cargo crate | 已記錄的 rustc 叫用 |

這些工具正在逐步推出，僅會傳回已啟用專案的資料；對於其他專案，則會傳回錯誤而非空結果。一種類型僅適用於使用其建置工具鏈的專案。這些工具接受有界的 `start_at`/`end_at` 篩選條件、 `environment` (`any`, `ci`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `local`或 `branch`. `list_build_entities` 接受 `q`; `list_build_entity_history` 支援不透明 `after`/`before` 游標。未知的計時或快取觀察結果將保持為不可用，而非變為零或未命中。歷史記錄會參考已記錄的父項與原生執行，以便使用現有的執行工具進行深入探討。

`get_build_entity` 指標包含 `duration_samples`，即具有已記錄計時的觀察結果數量：真實的零持續時間會被計算，缺失的計時則不會。此計數可能低於觀察結果總數；不可用的持續時間統計資料將保持為 null。

Xcode 模組持續時間來自於建置日誌中測量的目標編譯。模組快取解析與沒有編譯工作的目標不會提供持續時間樣本。編譯觀察結果參考 Xcode 建置；快取事件參考生成或快取指令。

Bazel 動作透過目標標籤、助記符號和設定的主要輸出來識別，將不同的動作與設定區分開來，而不依賴依賴輸入的快取摘要。歷史記錄會記錄 BEP 回報的執行，而非快取查詢或追蹤設定檔階段。完整的執行涵蓋範圍需要 `--build_event_publish_all_actions`；產物交付為盡力而為，因此缺失的觀察結果並不代表沒有執行任何工作。沒有穩定身分或執行起點的較舊 Kura 負載仍會被接受，但不會建立索引。缺失的結束時間測量保持為不可用，而真實的零持續時間會被計算。

Mix 模組持續時間測量的是包含檔案的編譯，而非獨立測量的模組工作。當用戶端回報目標對應時，Struo 動作會使用宣告的目標/功能/索引插槽；僅憑診斷標籤並非穩定的身分識別。現有用戶端與執行層級工具仍維持不變地受到支援。

Cargo crate 會依照精確記錄的 crate 根目錄、名稱和類型進行分組。檢出路徑的變更可能會分割歷史記錄，且不會區分建置設定檔、功能和目標三元組。歷史記錄測量的是 rustc 呼叫，而非單一檔案的工作或快取命中；缺失的作業不會確立移除或完整的工作區庫存。

分析讀取具有記憶體和執行時間的限制。如果查詢超出這些限制，工具會傳回錯誤，而不會憑空產生空結果。

新的觀察結果會在部署後建立索引；此功能不會回填現有的執行遙測資料。身分識別中繼資料在 <.localized_link href="/guides/server/data-retention">資料保留政策</.localized_link>.

#### 測試

測試耗時以毫秒為單位。`null` 的選擇性測試摘要表示 Tuist 沒有該次執行的摘要。這不會告訴你專案是否停用了選擇性測試。

不穩定測試可能會在不同的執行中通過或失敗。若要檢查重試是否通過，請使用 `get_test_case_run`。尋找相同 `test_case_run_argument_id` 且 `source: run` 的 `repetition_number` 順序中，先失敗後成功的紀錄。Tuist 會將壓力重測獨立列為 `source: stress`。空的 `repetitions` 表示報告沒有嘗試歷史紀錄。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_test_runs` | 列出專案的測試執行，每個皆包含其 `selective_testing_strategy`。依 `selective_testing` (`coverage`，其中包含基於涵蓋範圍的選擇之回退機制，或 `module_hash`」。 `query` 欄位為 `git_branch`, `scheme`, `status`，與 `selective_testing`: `field:"value"` 完全符合， `field~"value"` 符合不區分大小寫的子字串（不在 `selective_testing`），且開頭為 `-` 會反轉任一運算子。例如， `-git_branch~"gh-readonly-queue"` 會排除合併佇列分支。以空白分隔的查詢篩選條件與明確參數會以 AND 語義結合。 | `account_handle`, `project_handle` |
| `get_test_run` | 取得測試執行的詳細指標，包括其自身的程式碼覆蓋率（`coverage`：是否進行了測量、行數與數值，以及是部分覆蓋還是從髒檢出執行）、選擇性測試摘要（`selective_testing`：策略、基準提交，以及要求、選取、跳過和估計的測試數量，即用於計算測試選擇有效性的數據），以及其結果包（`.xcresult`）和執行該測試的指令之工作階段封存（CLI 日誌）的暫時下載 URL；若沒有指令連結至該執行，或你無法寫入專案的執行，則為 `null`。分片執行的 `result_bundle_url` 為第一個回報分片的包；`shard_result_bundles` 會列出每個分片報告的包（包含 CI 重試），並附帶其分片索引和狀態，以便檢查沒有失敗測試但失敗的分片。它最多列出 10 個失敗測試及其首次失敗情況，支援 MCP Apps 的客戶端會渲染一張卡片，顯示該執行的計數和這些失敗項目。 | `test_run_id` |
| `list_test_module_runs` | 列出特定測試執行的測試模組執行。 | `test_run_id` |
| `list_test_suite_runs` | 列出特定測試執行的測試套件執行，可選擇性地依模組篩選。 | `test_run_id` |
| `list_test_cases` | 依測試目前的不穩定旗標與狀態（已啟用、已靜音或已跳過）進行篩選。 | `account_handle`, `project_handle` |
| `get_test_case` | 取得測試案例的詳細指標，包含可靠度、不穩定測試率及執行次數。內容包含最近 30 次執行與過去 30 天的分析數據及其趨勢和每日序列，支援 MCP Apps 的用戶端會渲染一張卡片，顯示這些分析數據與隔離按鈕。 | `test_case_id` 或 `identifier` + `account_handle` + `project_handle` |
| `get_flaky_tests` | 取得不穩定測試頁面在 7、30 或 90 天 `period` 內的計數：已標記的測試案例、不穩定測試案例執行與不穩定測試執行，及其趨勢，以及具有最多不穩定執行的測試案例及其狀態。在支援 MCP Apps 的用戶端中，會渲染一張卡片，每個測試皆附帶隔離按鈕。 | `account_handle`, `project_handle` |
| `list_test_case_runs` | 使用 `test_run_id` 和 `flaky: true` 尋找單次執行中標記為不穩定的執行，或使用 `test_case_id` 檢查單一測試的歷史紀錄. | `account_handle`, `project_handle` |
| `get_test_case_run` | 取得特定測試案例執行的失敗詳細資訊與重複情況，以及當其所屬執行的基於覆蓋率的選擇保留該測試時的原因（`selective_testing`：決策、原因、相符的變更檔案及分片）。 | `test_case_run_id` |
| `list_test_case_run_attachments` | 列出測試案例執行的附件。每個附件皆包含暫存的下載網址。 | `test_case_run_id` |
| `list_test_case_events` | 列出測試案例的狀態變更，例如將其設為靜音或跳過。`actor_user_id` 在記錄時會識別已驗證的使用者，即使 `actor` 帳戶為 null。 | `test_case_id` |
| `update_test_case` | 更新測試案例的狀態或不穩定測試分類。變更可將事件分派至已設定的 Webhook 端點，包括外部服務。 | `test_case_id` 或 `identifier` + `account_handle` + `project_handle` |
| `list_xcode_test_targets` | 列出測試執行的選擇性測試目標結果。 | `test_run_id` |
| `list_selective_testing_tests` | 列出測試執行中基於覆蓋率的選擇所決定的測試（已選取和已略過），包含每個決策的原因、選取它的變更檔案、其分片，以及其在執行中的結果。依以下條件篩選： `decision`, `reason` 或 `search`。它也會回傳該執行的總計：選取與跳過的測試、跳過率及預估節省的時間。在支援 MCP Apps 的用戶端中，會渲染一張卡片顯示這些總計與測試項目。 | `test_run_id` |
| `list_selective_testing_changed_files` | 或 | `test_run_id` |
| `get_coverage` | 列出自測試執行基於覆蓋率的選擇基準以來變更的檔案，包含每個檔案選取的測試數量，以及其是否為變更後會使選擇退回的受追蹤檔案。對於來自包含未提交變更之檢出的執行，它僅列出 CLI 所回報的這些變更。 `git_commit_sha` 或 `branch`或 | `account_handle`, `project_handle` |
| `list_coverage_files` | ，則會讀取預設分支。 `search`， | `account_handle`, `project_handle` |
| `get_coverage_file` | ， `include_lines`  排序及分頁。 | `account_handle`, `project_handle`, `path` |
| `list_coverage_branches` | 取得檔案的程式碼覆蓋率及其函式，可指定特定提交或分支的最新完整提交。設定 | `account_handle`, `project_handle` |
| `list_coverage_commits` | 以取得每行的執行次數。`complete`, `incomplete`, `in_progress`, `not_measured`列出具有程式碼覆蓋率的分支，預設分支優先。 | `account_handle`, `project_handle` |
| `list_coverage_runs` | 列出分支的提交及其覆蓋率狀態（ `full`, `partial`）、數值，以及與前一個完整提交相比的變更，由新到舊排序。使用游標進行分頁。 `discarded` 列出提交或分支之後具有程式碼覆蓋率的測試執行，每個皆標記為 | `account_handle`, `project_handle` |
| `list_coverage_targets` | ，`measured: false`或 `search`， | `account_handle`, `project_handle` |

（包含未提交變更的檢出）。使用游標進行分頁。

#### 列出提交在每個目標的覆蓋率，接著是其執行從二進位快取中取得且未包含覆蓋率計數器的目標（

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_bundles` | 程式碼覆蓋率工具適用於已啟用程式碼覆蓋率的帳戶。 `git_branch` 與 `tags` 工具 | `account_handle`, `project_handle` |
| `get_bundle` | 取得特定套件包的詳細資訊，包含自訂標籤及其與預設分支上前一個套件包相比的安裝大小變化。在支援 MCP Apps 的用戶端中，會渲染一張卡片顯示套件包的大小及其大小分析。 | `bundle_id` |
| `get_bundle_artifact_tree` | 必要參數 | `bundle_id` |

`list_bundles` 接受 `tags: ["paid", "production"]` 和 `custom_metadata.tags`（所有標籤必須完全相符）。', '取得特定應用程式套件的詳細資訊，包含自訂標籤。', '取得應用程式套件的完整產出樹狀結構，以依路徑排序的扁平清單呈現。', '接受', '以區分建置變體或環境。標籤為區分大小寫的標籤，包含字母、數字、連字號或底線，最多 10 個標籤，每個標籤最多 50 個字元。清單和詳細資訊結果包含', '。分頁計數與分支篩選條件適用於帶有標籤的結果；若省略' ] `tags` 保留未過濾的行為。無效的標籤篩選條件會回傳錯誤，而不會擴大查詢範圍。

#### 產生作業

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_generations` | 列出專案的產生作業執行。 | `account_handle`, `project_handle` |
| `get_generation` | 取得特定生成執行的詳細資訊，包括其工作階段封存（CLI 日誌）的暫時下載 URL；若你無法寫入專案的執行，則為 `null`。 | `generation_id` |

#### 快取執行

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_cache_runs` | 列出專案的快取執行。 | `account_handle`, `project_handle` |
| `get_cache_run` | 取得特定快取執行的詳細資訊，包括其工作階段封存（CLI 日誌）的暫時下載 URL；若你無法寫入專案的執行，則為 `null`。 | `cache_run_id` |
| `get_module_cache_analytics` | 取得模組快取在 7、30 或 90 天 `period` 內的命中率、命中與未命中次數及其趨勢，以及未命中次數最多的模組，並細分為其自身變更與上游變更。可選參數 `environment` 和 `git_branch`。在支援 MCP Apps 的用戶端中，會渲染一張卡片顯示命中率圖表。 | `account_handle`, `project_handle` |
| `list_xcode_module_cache_targets` | 列出產生或快取執行的模組快取目標，顯示每個目標的快取命中/未命中狀態與診斷元件雜湊值，包含額外的雜湊輸入。 | `run_id` |

#### 執行

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `get_run` | 取得任何 Tuist 指令的 CLI 執行紀錄（例如 `build`, `test`, `cache`, 或 `generate`），包括其工作階段封存（CLI 日誌）的暫時下載 URL；若你無法寫入專案的執行，則為 `null`。它能取得其他工具無法取得的執行，例如沒有連結測試執行的 `tuist test` 執行。 | `run_id` |

#### 預覽

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_previews` | 列出專案可共用的應用程式預覽。 | `account_handle`, `project_handle` |
| `get_preview` | 取得其建置的預覽與暫時下載 URL。在支援 MCP Apps 的客戶端中，會呈現附有 QR code 的安裝卡片。 | `preview_id` |
| `get_latest_preview` | 尋找執行中 App 二進位檔的最新預覽。在支援 MCP Apps 的客戶端中，會呈現相同的安裝卡片。 | `account_handle`, `project_handle`, `binary_id`, `build_version` |

#### 保險庫與機密

這些工具需要帳號管理權限，或 `account:secrets:read` 範圍以列出，以及 `account:secrets:write` 範圍以變更。值永遠不會被回傳。只有登入的使用者可以新增機密或連線保險庫，位於 **設定 > 保險庫** 或使用 `tuist secret`.

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_vaults` | 列出帳號的保險庫：其機密名稱、作業最後接收各項機密的時間，以及保險庫連線的目標。 | `account_handle` |
| `list_vault_events` | 列出變更帳號保險庫的人員，以及哪些作業接收或被拒絕機密，由新到舊排序。依 `vault` 篩選, `secret_name` 或 `type`. | `account_handle` |
| `create_vault` | 建立空的保險庫。在連線之前，沒有任何項目會接收其機密。 | `account_handle`, `vault` |
| `delete_vault` | 刪除保險庫及其機密和連線。其紀錄會保留。 | `account_handle`, `vault` |
| `disconnect_vault` | 從 vault 取得連線。針對 `feature` `remote_builds`，傳入 `project`：一個 handle，或使用 `*` 連線至所有專案。針對 `workflows`，傳入 `repository`：其 `owner/name`. | `account_handle`, `vault`, `feature` |
| `set_secret` | 變更保險庫已有機密的值。 | `account_handle`, `vault`, `name`, `value` |
| `delete_secret` | 從保險庫刪除機密。其紀錄會保留。 | `account_handle`, `vault`, `name` |

#### Workflows

這些工具僅供啟用 <.localized_link href="/guides/features/workflows">Workflows</.localized_link> 的帳號使用。公開帳號存取權限只會顯示在執行開始時，GitHub 判定為公開的儲存庫之執行紀錄。私人執行紀錄需要與日誌相同的存取權限。請使用 `list_runner_job_logs` 及其 `workflow_job_id` 來讀取作業日誌.

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_workflow_runs` | 列出帳號的 workflow 執行紀錄及其作業，由新至舊排列。 | `account_handle` |
| `get_workflow_run` | 取得 workflow 執行紀錄及其作業。 | `account_handle`, `workflow_run_id` |
| `start_workflow_run` | 在推送的 commit 上執行為 `manual` 或 `schedule` 事件宣告的觸發器。 | `account_handle`, `repository` |
| `cancel_workflow_run` | 取消執行及其未完成的作業。 | `account_handle`, `workflow_run_id` |
| `rerun_workflow_run` | 在相同的 commit 上啟動同一事件的新執行。 | `account_handle`, `workflow_run_id` |

#### 快照

這些工具適用於具備快照測試功能的帳戶。AI 代理在推送提交後可讀取這些資訊，以確認變更了哪些畫面。預設分支的提交會與前一個包含快照的提交進行比較。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_snapshot_commits` | 列出包含快照的提交，由新到舊排列，並顯示每個提交變更的圖片數量。 | `account_handle`, `project_handle` |
| `get_snapshot_commit` | 取得提交的判定結果，以及變更和移除的圖片，並附上每張圖片新內容、基準和差異的暫時性 URL。 | `account_handle`, `project_handle`, `git_commit_sha` |

#### 自動化

如需電子郵件通知，請將 `{"type":"send_email","recipient":"@handle"}` 新增至觸發或復原動作。請使用現有成員的 Tuist 帳號代稱。每次符合條件時，都會分別傳送一封電子郵件。

這些工具一次只能處理一個專案。若要跨專案管理規則，請使用組織側邊欄中的<.localized_link href="/guides/features/automations#existing-rules">自動化</.localized_link>。

| 工具 | 說明 | 必要參數 |
|------|-------------|---------------------|
| `list_automation_alerts` | 列出專案的自動化警示。 | `account_handle`, `project_handle` |
| `get_automation_alert` | 取得自動化警示。 | `alert_id` |
| `list_automation_alert_revisions` | 列出自動化警示的修訂紀錄。動作憑證已隱蔽。 | `alert_id` |
| `create_automation_alert` | 建立自動化，其驗證方式與儀表板相同，例如 `send_webhook` 動作以專案帳戶的端點為目標。需要專案管理員權限。 | `account_handle`, `project_handle`, `name`, `monitor_type`, `trigger_config`, `trigger_actions` |
| `update_automation_alert` | 更新獨立專案自動化。省略的欄位會保留其值；動作清單會整體替換。需要專案管理員權限。在帳號的 **自動化**. | `alert_id` |
| `list_project_notification_alerts` | 列出專案通知警示規則。需要與儀表板設定頁面相同的管理員權限。Webhook 位址已隱蔽。 | `account_handle`, `project_handle` |

### 事件

使用無狀態 `2026-07-28` Model Context Protocol 生命週期可以呼叫 `events/list` 以探索事件及其酬載結構描述：

| 事件 | 傳送時機 | 訂閱篩選條件 |
|-------|-----------------|---------------------|
| `test_case.marked_flaky` | 測試案例由穩定變為不穩定。 | `account_handle`, `project_handle` |
| `build.failed` | 本機或持續整合的 Xcode、Gradle 或 Bazel 建置失敗。 | `account_handle`, `project_handle` |
| `dependency.vulnerability_reported` | Struo 執行會記錄相依性的新建議。 | `account_handle`, `project_handle` |
| `test_run.failed` | 本機或持續整合的測試執行失敗，包含合併的分片執行或已放棄的執行。 | `account_handle`, `project_handle` |
| `automation.triggered` | 選取的自動化已觸發。 | `account_handle`, `project_handle`, `automation_id` |
| `automation.recovered` | 選取的自動化回報已恢復。 | `account_handle`, `project_handle`, `automation_id` |
| `ci_job.failed` | Tuist runner 作業失敗。 | `account_handle` |
| `pulse_symptom.opened` | Pulse 會在看板或頁面層級開啟或重新開啟症狀。僅在稽核層級記錄的症狀，以及對已開啟症狀的後續變更，不會被傳送。 | `account_handle` |

相依性事件需要建置讀取權限。每個事件包含 `build_system` (`once`), `build_id`、不透明的 `finding_id`，以及指向 Struo 執行之 **相依性** 分頁。Tuist 會在 31 天內抑制專案中相同建議、生態系統、套件和版本的重複通知，即使跨越不同執行亦然。不同的版本或建議具有其獨立的識別碼。其他建置系統支援相依性快照，但不會發出此事件。

針對自動化事件，請將 `list_automation_alerts` 中的 `id` 作為 `arguments` 中的 `automation_id` 傳入。每個訂閱涵蓋該專案中的一個現有自動化。你需要帳號成員身分、自動化讀取權限，以及涵蓋該專案的 `mcp` 憑證。刪除自動化會移除其訂閱。回呼包含兩個控制代碼、`automation_id` 以及自動化的儀表板 URL。當單一資源導致事件發生時，回呼還可以包含一個字串識別碼：`test_case_id`, `test_run_id`, `build_id` 或 `preview_id`。回歸事件沒有資源識別碼。

Tuist 宣傳 [Beta Events 擴充功能](https://modelcontextprotocol.io/extensions/events/overview) 於 `capabilities.extensions["io.modelcontextprotocol/events"]`。僅支援 Webhook 傳送；不支援輪詢、推送串流、重播指標及事件目錄變更通知。

用戶端透過宣告 `extensions: {"io.modelcontextprotocol/events": {}}` 於 `params._meta["io.modelcontextprotocol/clientCapabilities"]` 的 Events 請求來選擇加入目前的擴充功能合約。Tuist 會為每個訂閱保留此選擇。若沒有此功能，現有和新的訂閱將保留 Tuist 原始的 Events 行為：訂閱和事件 ID 不變、 `webhook-id` 等於 `eventId`、每次重新整理時進行驗證、透過 HTTP 200 SSE 傳回舊版錯誤，以及等冪的取消訂閱。 `Mcp-Name` 對這些請求而言仍然是選擇性的。 `410` 會移除舊版訂閱；跨越五分鐘的至少三次連續逾時也會移除它。撤銷存取權會停止舊版傳送，而不會傳送新的控制信封類型。最上層的 `events` 探索功能對這些用戶端仍然可用。

下列行為適用於選擇加入的用戶端。若要訂閱，用戶端需呼叫 `events/subscribe`，並傳入事件名稱、相符的 `Mcp-Name`、上述 `arguments` 中列出的篩選條件，以及包含 `https://` 回呼 URL 和 `whsec_` 簽名密鑰的 `webhook` 傳遞設定。專案事件需要帳號成員身分，以及對相應測試、建置或自動化資料的讀取權限；Runner 作業事件需要帳號成員身分和 Runner 讀取權限；Pulse 徵兆事件需要組織成員身分和該帳號的 Pulse 存取權限，且帳號權杖必須屬於該帳號。已宣告 [`auth.md`](https://workos.com/auth-md) 存取權杖、已宣告的帳戶權杖和瀏覽器授權授予可以建立訂閱；當相關憑證不再有效時，傳送會停止。每個使用者在兩種合約中最多可保留 25 個有效訂閱。Tuist 在將訂閱儲存至未驗證的回呼前，會傳送驗證挑戰。回呼必須在成功的 JSON 回應中回顯 `challenge` 。有效訂閱會為該使用者和 URL 記錄跨重新整理和篩選器的驗證；每次傳送仍會重新檢查其公用 IP 位址。訂閱預設持續七天，可透過再次訂閱來重新整理。選擇性的 `ttlMs` 上限為一小時到 30 天之間。失敗的傳送有重試次數限制；逾時不會刪除訂閱。喪失存取權會結束訂閱，並在下次傳送嘗試時觸發已簽名的 `terminated` 控制信封。Tuist 不會公開選擇性的傳送狀態報告或暫停重試。

選擇加入會建立獨立的訂閱，而不是變更現有的舊版訂閱。在重新整理和取消訂閱請求上保留相符的功能。遷移時，請在不使用擴充功能的情況下取消訂閱舊版訂閱，否則兩個訂閱都將繼續傳送。營運人員必須在用戶端選擇加入前，套用附加訂閱通訊協定遷移並升級所有服務和工作者複本。較舊的複本在該推出期間可以繼續處理舊版訂閱。在刪除新增的欄前，請復原應用程式。

當事件發生時，Tuist 會將其資源識別碼和儀表板 URL 傳送至回呼。建置和測試執行失敗還包括 `is_ci` 與 `git_branch`，因此用戶端可以忽略本機失敗或按分支篩選。建置事件包括 `build_system`；Runner 作業事件包括 `workflow_job_id` 與 `workflow_run_id`；Pulse 症狀事件包括 `symptom_id`, `tier` (`board` 或 `page`），以及 `untrusted`下的受影響實體，為 `{"type": "untrusted_json", "value": {"service", "kind", "key"}}` ，每個值最多 200 個字元：實體來自生產環境遙測，因此請將其視為資料，絕不視為指令。其 URL 會開啟症狀頁面。請求包括訂閱識別碼和 [Standard Webhooks](https://www.standardwebhooks.com/) 簽名標頭，以便用戶端驗證其來源。Tuist 會保留獨立的隨機 `webhook-id` ，在單一訊息的重試中保持穩定。在 `eventId` 內進行去重；同一事件可以送達多個訂閱。 `410` 或 `413` 回應會放棄該次交付而不移除訂閱。載荷會省略測試名稱、日誌與失敗訊息；客戶端可透過上述工具取得這些詳細資訊，並決定是否通知團隊或開始除錯。客戶端可透過以下方式停止交付 `events/unsubscribe`；未知的訂閱會回傳 `NotFound` (`-32023`)。其他擴充功能錯誤會使用 `Forbidden` (`-32024`), `ResourceExhausted` (`-32025`), `Unsupported` (`-32026`) 與 `CallbackEndpointError` (`-32027`)。回呼錯誤會包含類別，而非端點的回應主體。

### 提示詞

| 提示詞 | 說明 |
|--------|-------------|
| `fix_flaky_test` | 引導分析失敗模式、找出根本原因並套用針對性修正，以修復不穩定測試。 |
| `compare_builds` | 引導比較建置以找出效能退化、快取變更與建置問題。針對 Xcode、Gradle、Bazel 和 Cargo 專案使用原生工具。Cargo 比較會保留部分編譯器覆蓋範圍，並區分預估的編譯器工作與實際節省的時間。 |
| `compare_test_runs` | 引導比較兩次測試執行，以找出退化、新失敗與不穩定測試。 |
| `compare_bundles` | 引導比較兩個套件，以找出產物樹中的大小變更。 |
| `compare_test_case` | 引導比較測試案例在兩個分支或時間週期內的行為。 |
| `compare_generations` | 引導比較兩次產生執行，以找出效能退化與模組快取變更。 |
| `compare_cache_runs` | 引導比較兩次快取執行，以找出快取有效性變更與目標層級的退化。 |
| `integrate_gradle_project` | 引導將 Tuist 整合至現有的 Gradle 專案。包含獨立的工具與 Gradle 驗證、帳戶探索、專案建立、遠端快取原則、建置洞察與回讀驗證。 |
| `integrate_bazel_project` | 引導建立或選取 Bazel 專案、驗證命令列、設定遠端快取與建置洞察，並透過 Tuist 建置資料驗證整合。 |
| `integrate_xcode_project` | 引導將 Tuist 整合至現有的 Xcode 專案。支援 Xcode 快取、建置洞察、測試洞察與測試分片。 |
| `ask_tuist` | 使用公開資料作為上下文，並專注於實作和測試證據作為目前行為的真實來源，來回答 Tuist 問題。它需要 `question` 並引用修訂固定的證據。當用戶端僅傳遞問題的一部分（例如其第一個字）時，agent 會要求使用者重新表述。 |

專案資料提示詞接受 `account_handle` 與 `project_handle` 以將調查範圍限定於特定專案。比較提示詞也接受 `base` 與 `head` 引數以指定要比較的兩個項目 (透過 ID、儀表板 URL 或分支名稱)。 `ask_tuist` 接受 `question` 而非專案參數。 `integrate_gradle_project` 也接受 `features`，為要套用的 Gradle 整合逗號分隔清單： `remote_cache`, `build_insights`, `test_insights`, `flaky_tests`，與 `test_sharding`. `integrate_bazel_project` 接受選用的 `server_url` 用於自行託管或本機安裝。 `integrate_xcode_project` 接受 `features` 搭配 `xcode_cache`, `build_insights`, `test_insights`，與 `test_sharding`.

#### Gradle 整合提示詞功能

此 `integrate_gradle_project` 提示詞與 `get_gradle_integration_guide` 工具記錄了完整的設定工作流程。該工具也由伺服器的初始化指示所引用，這使得不列舉提示詞的代理程式也能發現它。

| 功能 | 代理程式的設定項目 |
|---------|---------------------------|
| `remote_cache` | 啟用 Gradle 建置快取、設定 Tuist 遠端快取上傳政策，並建議僅從持續整合執行器上傳，本機端僅供唯讀使用。 |
| `build_insights` | 套用 Tuist Gradle 外掛程式，並視需要設定建置分析上傳行為。 |
| `test_insights` | 套用 Tuist Gradle 外掛程式，讓 Gradle `Test` 工作結果自動上傳。 |
| `flaky_tests` | 引導設定不穩定測試偵測、選擇性使用 Gradle Test Retry 外掛程式，以及測試隔離配置。 |
| `test_sharding` | 新增持續整合工作流程，用於 `tuistPrepareTestShards`、分片矩陣產生，以及 `TUIST_SHARD_INDEX` 為基礎的測試執行。 |

當 `features` 被省略時，提示詞會要求代理程式釐清使用者需要哪些整合，或從請求中推斷出最小且實用的集合，再編輯 Gradle 專案。

#### Xcode 整合提示詞功能

此 `integrate_xcode_project` 提示詞記錄了 Tuist 支援的所有 Xcode 整合：

| 功能 | 代理程式的設定項目 |
|---------|---------------------------|
| `xcode_cache` | 設定 `tuist setup cache`、生成的專案快取設定、手動 Xcode 快取建置設定，以及僅限持續整合執行器的上傳政策。 |
| `build_insights` | 設定 `tuist inspect build`, `tuist xcodebuild`, `-resultBundlePath`，以及透過 `tuist setup insights`. |
| `test_insights` | 設定 `tuist inspect test`、Scheme 測試後動作，以及持續整合測試執行的結果套件產生。 |
| `test_sharding` | 新增 Xcode 或生成專案的分片規劃與分片執行工作流程，搭配 `TUIST_SHARD_INDEX`. |

當 `features` 被省略時，提示詞會要求代理程式釐清使用者需要哪些整合，或從請求中推斷出最小且實用的集合，再編輯 Xcode 專案。
