---
{
  "title": "伺服器",
  "titleTemplate": ":title | 自行託管 | 伺服器 | 指南 | Tuist",
  "description": "瞭解如何在你的基礎設施上部署 Tuist 伺服器。"
}
---
# 伺服器 {#server}

我們為需要對基礎設施擁有更多控制權的組織提供 Tuist 伺服器的自行託管版本。此版本允許你在自己的基礎設施上託管 Tuist，確保你的資料保持安全與私密。

> [!WARNING]
> **需要授權**
>
> 自行託管 Tuist 需要合法有效的付費授權。Tuist 的本地部署版本僅提供給 Enterprise 方案的組織。如果你對這個版本感興趣，請聯繫 [contact@tuist.dev](mailto:contact@tuist.dev).

## 發布節奏 {#release-cadence}

Tuist 伺服器與 Kura 快取伺服器透過三個 GHCR 映像檔頻道發布： **金絲雀** (每次提交至 `main`), **候選發布版** (每週一發布，測試一週)，以及 **穩定版** (隔週一升級)。只有穩定版會更新 `:latest` 標籤並作為預設解析版本；金絲雀和候選版本是 GitHub 預發布版，你需要透過固定其標籤來選擇使用。Server 和 Kura 遵循相同的每週發布週期，與 <.localized_link href="/cli/release/channels">Tuist CLI 的發布時程</.localized_link> 保持同步。.

我們遵循 [語意化版本控制](https://semver.org/) 以確保可預測的版本控制和相容性。主要版本號用於標記 Tuist 伺服器中的重大變更，這些變更需要與自行託管的使用者進行協調；你不必預期我們會頻繁使用它，如果確實需要，請放心，我們會與你合作確保過渡順利。

請參閱<.localized_link href="/guides/server/self-host/release/channels">發布頻道</.localized_link>頁面，了解每個頻道如何發布、如何在部署中固定特定版本，以及在生產環境保持使用更新緩慢的穩定版，同時讓預發布環境測試即將發布版本的建議策略。

## 瀏覽器工作階段升級 {#browser-session-upgrade}

瀏覽器工作階段在沒有經過驗證的頁面請求或 LiveView 互動的情況下，會於七天後過期，且最晚不會超過驗證後 30 天。「記住我」功能會恢復相同的伺服器端工作階段，且無法延長這兩個期限。活動狀態每分鐘檢查點一次，因此閒置的工作階段可能會提早最多 59 秒過期。WebSocket 心跳、自動重新連線和背景更新不會更新活動狀態。這些期限不會改變機器憑證或 API 權杖的有效期。

在啟動升級後的應用程式處理程序之前，請執行新增的 `users_tokens` 遷移。現有資料列不會回填：其建立時間限制了閒置和絕對過期時間，且在存取強制 SSO 的組織之前，必須重新進行驗證。回呼的提供者、發行者或已驗證的 Workspace，以及自訂 SSO 連線都儲存在伺服器端，並與組織目前的設定進行比較。已連結的帳戶並不能作為工作階段驗證的證明。

在將此政策視為強制執行之前，請升級每個提供服務的 Web 副本。舊版二進位檔案仍可接受其原本的 60 天工作階段，且不會強制執行新的 LiveView 邊界；混合版本在結構描述上相容，但在政策上不等效。請預期使用者需要重新登入。回退到舊版二進位檔案會削弱這些控制；如果必須回退結構描述，請在移除新欄位之前，停止所有讀取新欄位的二進位檔案。切勿延長舊工作階段或推斷來源以避免重新驗證。

## 驗證器應用程式 MFA {#authenticator-app-mfa}

伺服器內建原生驗證器應用程式 (TOTP) 雙因素驗證。開啟頭像選單並選擇 **個人設定 → 安全性 → 啟用 2FA**. 此功能不需要啟用旗標、託管服務相依性或身分識別提供者憑證：只需要 PostgreSQL、下方的遷移、TOTP 驗證器，以及所有服務副本共用的穩定加密金鑰 (`TUIST_SECRET_KEY_ENCRYPTION`，若未設定則回退至 `TUIST_SECRET_KEY_BASE`)。請保持伺服器與驗證器的時間同步。MFA 驗證及其每五分鐘五次錯誤碼的共用額度使用 PostgreSQL 資料列鎖定，而非 Redis。

設定需要在過去五分鐘內登入、將設定金鑰輸入 TOTP 驗證器應用程式，並確認應用程式產生的代碼。系統會顯示十個單次使用的備用代碼，請妥善保存。停用此驗證因素也需要近期登入，並提供未使用的驗證器或備用代碼。變更驗證因素會撤銷其他瀏覽器工作階段。重設密碼不會移除 MFA，但有一個例外：當有人首次驗證由 SCIM 佈建建立或重新命名之帳戶的地址時，Tuist 會移除此前註冊的驗證器應用程式，因為該組織可能已為其註冊。如果擁有者已認領該帳戶、透過已連結的登入方式返回、擁有其組織受信任登入網域中的地址，或擁有 `TUIST_OPERATOR_EMAIL_DOMAIN` 中的地址，則會保留該應用程式。否則，此實作不提供僅憑電子郵件或管理員略過驗證的機制。

一旦註冊，每次新的瀏覽器登入（包括聯邦登入）在取得工作階段或完成基於瀏覽器的 CLI/裝置授權之前，都需要原生第二因素。直接使用密碼和 Apple API 登入會拒絕已註冊的使用者，並指示他們使用瀏覽器登入。已註冊使用者的新電子郵件代理聲明需要經過 MFA 驗證的瀏覽器工作階段；僅限信箱的舊版聲明會被拒絕。現有的 API 權杖、機器憑證、工作負載身分及其更新規則保持不變。這是選擇性的每使用者支援，而非組織範圍的 MFA 強制要求，也不是對身分提供者自身 MFA 政策的驗證。組織 SSO 除了原生因素外，仍需正確設定的提供者/發行者。

註冊、登入、使用恢復密碼或停用 MFA 不需要電子郵件。因素變更通知為盡力而為；傳遞失敗不會撤銷已完成的變更。

執行獨立的新增 `user_mfa`/`users_tokens.mfa_verified_at` 遷移。TOTP 密鑰使用現有的 Vault 加密金鑰；請保留該金鑰及其備份。完成升級 **所有提供驗證服務的副本，再允許 MFA 註冊**. 舊版二進位檔案可以繞過原生 MFA，因此在註冊後，它們不是符合政策的回退目標。移除 MFA 結構描述會銷毀註冊和恢復狀態；請先停止讀取器並保留加密備份。混合版本結構描述相容性並不能證明 MFA 或瀏覽器工作階段控制已強制執行。

## OAuth 升級與復原邊界 {#oauth-upgrade-and-rollback-boundary}

移除 OAuth 實體快取需要對現有安裝進行分階段升級。在部署停止 OAuth 快取失效的版本之前，請先部署來自以下版本的權威讀取相容性發布： [#14040](https://github.com/tuist/tuist/pull/14040) 至 **每個 OAuth 讀取器與寫入器**. 此相容性階段首次出現於 **1.355** 發布系列：`ghcr.io/tuist/tuist:1.355.0-rc.1` 包含此變更；正式環境部署應在升級後使用穩定的 `1.355.x` 發布版本。1.354 或更早版本的安裝必須完成此階段，才能升級至包含移除功能的後續發布版本。請將 1.355 系列僅用於相容性：不要將失效移除功能回溯移植至該系列。

原始相容性提交也可作為 `ghcr.io/tuist/tuist:sha-c8e54471a425` 使用。另一個映像檔僅在保留權威讀取的情況下才適合作為相容性階段 **並保留舊版失效機制** ，同時保留較舊的用戶端。在提供流量服務前，請執行該階段的一般資料庫遷移，包括重新整理權杖查詢索引。

檢查每個環境中的所有 Web 副本、背景工作排程、排程作業以及獨立固定的處理器映像檔。等待相容性部署完成，並在移除失效機制前確認沒有剩餘的快取讀取二進位檔。在自動升級期間，請勿讓浮動映像檔標籤跳過此階段。沒有舊版用戶端的全新安裝不需要中繼部署。

> [!WARNING]
> **保留權威讀取復原目標**
>
> 移除失效機制後，一般滾動復原必須以 #14040 或其他權威讀取版本為目標。即使所有無失效機制程序都已停止，保留的 OAuth 快取項目仍可能過時，且重新啟動的快取讀取副本可能會從對等節點匯入這些項目。
>
> 進一步復原需要停止並排空 **所有** 無失效機制 OAuth 用戶端，然後清除或替換 **每個** 保留的 Boruta 快取參與者，然後再啟動任何快取讀取用戶端。防止保留的參與者重新加入。僅排空輸入或僅重新啟動 Web 副本是不夠的；請與你的 Tuist 支援聯絡人協調此復原作業，而不是自動清除快取或復原資料庫遷移。

## 多副本叢集 {#multi-replica-clustering}

支援的多副本 Web 部署需要 Erlang 叢集來處理跨副本的 Phoenix PubSub 和 Oban PG 通知，而非作為驗證的權威。當 `server.cluster.enabled` 為 false 時，圖表會拒絕多個副本，包括可擴展至超過一個副本的自動擴展器。先前接受的未叢集部署必須規劃此升級，而非繞過防護措施。在變更成員資格之前，請完成 <.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">OAuth 升級順序</.localized_link>，包括移除失效機制。

使用你的機密管理器在發布命名空間中建立私人 Cookie Secret，然後設定其名稱和金鑰：

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

Cookie 必須是高熵的，並由所有參與的 Web 副本共用。切勿使用內嵌在發布映像檔中的 Cookie：擁有發布 Cookie 即授予在其節點上遠端執行的權限。分散式發布啟動現在會拒絕缺少私人 `RELEASE_COOKIE` 或無效連接埠的情況，包括明確設定的 `RELEASE_DISTRIBUTION=name` 或沒有 DNS 探索的 `sname`。非圖表部署也必須設定 `TUIST_CLUSTER_DNS_SERVICE`, `TUIST_CLUSTER_APP_NAME` 以及一致的 Pod IP/節點名稱。探索目前使用 IPv4 A 記錄。

使用一般伺服器連線的 `helm upgrade` 時，將 `cookieExistingSecret` 留空會建立 Cookie Secret，並在後續升級中重複使用其目前值。離線 `helm template`、Argo CD 和其他沒有即時 Secret 查詢的 GitOps 轉譯器無法保留該產生的值；它們必須使用由獨立管理的穩定 Secret 支援的 `cookieExistingSecret`。請勿變更 Cookie 金鑰以隱式輪換運作中的叢集。Cookie 輪換需要協調每個參與者的遷移/重新啟動；僅更新 Secret 並不會更新現有程序。

從映像檔內建 Cookie 進行的首次部署會形成獨立的舊/新成員島，直到所有 Web 副本都使用私人 Secret。請為即時更新規劃遷移視窗。後續的滾動部署會形成混合版本叢集，因此請在實際的舊/新版本之間驗證 PubSub、Oban 通知和對等節點替換。這些通知並非持久傳遞保證。在復原相容版本時，請保留權威讀取復原映像檔並保留相同的私人 Cookie。

僅允許受信任的伺服器對等節點之間使用 EPMD (TCP 4369) 和設定的發布連接埠，切勿允許來自租戶工作負載或公用網路的連線。請驗證環境中實際的輸入/輸出隔離；轉譯 NetworkPolicy 並不能證明執行或後端可達性。在持續負載下的雙副本金絲雀部署必須通過加入、滾動替換和失敗/復原測試後才能升級。DNS 用於探索對等節點，而非在暫時失敗或部分回應時中斷健康節點的連線；實際的節點遺失和 OTP 分割預防仍然適用。libcluster 可能仍會為保留回呼記錄成功的「中斷連線」作業而不關閉連線；請從節點啟動/關閉事件或 `Node.list()` 建立實際成員資格，而非僅依賴該日誌行。

## 持續部署 {#continuous-deployment}

我們建議將正式環境固定至穩定的次要版本系列（例如 `ghcr.io/tuist/tuist:1.351`），以便日常升級僅發布回溯移植的修正程式。穩定系列在發布候選通道上進行一週的浸泡測試後，每週一 UTC 06:00 升級；金絲雀或目前發布候選標籤上的預備環境可以在問題影響你的使用者之前捕捉到回歸問題。請參閱 <.localized_link href="/guides/server/self-host/release/channels">發布通道</.localized_link> 以了解建議的固定策略。

如果你希望在不變更資訊清單的情況下，於新功能穩定時直接採用，請固定 `:latest`。該標籤每週一早晨移動一次，因此請據以排程你的部署視窗。以下是一個 GitHub Actions 工作流程範例，可按照此節奏檢查並部署最新的穩定映像檔：

```yaml
name: Update Tuist Server
on:
  schedule:
    - cron: '0 8 * * 1' # Mondays 08:00 UTC, after the weekly stable promote
  workflow_dispatch: # Allow manual runs

jobs:
  update:
    runs-on: ubuntu-latest
    steps:
      - name: Check and deploy latest version
        run: |
          # Your deployment commands here
          # Example: docker pull ghcr.io/tuist/tuist:latest
          # Deploy to your infrastructure
```

<span id="network-trusted-report-publishing"></span>
<span id="network-trusted-cache-access"></span>

## 網路信任存取 {#network-trusted-access}

自行託管的安裝可以允許受信任網路上的開發人員在未登入的情況下提交洞察、使用快取，或同時執行這兩項操作。儀表板和管理功能仍需要驗證。

僅啟用你需要的功能：

| 伺服器環境變數 | 允許免登入 |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | 提交建置與測試洞察 |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | 讀取和寫入快取的建置輸出 |

這兩個設定預設為 **關閉**, 且相互獨立，並套用於執行個體層級的所有帳戶和專案，包括私人專案。這些設定在託管的 Tuist 上不可用，且不能取代自行託管授權。

當未設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` 時，先前的 `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` 名稱仍可作為相容性回退選項。

> [!WARNING]
> 請僅在強制執行的辦公網路或 VPN 邊界後方啟用這些設定。任何能夠存取已啟用端點的人都可以提交報告，或者在啟用快取存取的情況下，讀取和覆寫快取輸出。這允許偽造的遙測資料、快取中毒和容量耗盡。報告回應也可能洩露私人專案代號和建置系統。Tuist 不會驗證 VPN 成員資格，也不會信任轉送的 IP 標頭作為成員資格的證明。

### 設定執行個體 {#network-trusted-instance-configuration}

1. 使用防火牆或私人入口，將 Tuist 伺服器、每個 Kura HTTP/gRPC 監聽器以及任何 Bazel BES 入口限制在你的受信任網路內。
2. 在升級用戶端之前，請先升級每個伺服器和 Kura 副本。保持 Kura 驗證與 `KURA_AUTH_TUIST_URL` 及其控制平面憑證一起啟用；停用此功能會繞過這些限制。請使用<.localized_link href="/guides/features/cache/self-hosting">自行託管快取指南</.localized_link>來設定你的快取端點.
3. 在每個相關的 Tuist 伺服器副本上設定上述所需的變數，然後重新啟動或重新部署它們。只有確切的值 `true` 才能啟用設定。儀表板中沒有切換按鈕，也沒有單獨的 Kura 旗標。

### 設定用戶端 {#network-trusted-client-configuration}

在每個相容的用戶端上設定最終的自行託管伺服器 URL 和專案。當沒有憑證時，用戶端會自動探索啟用了哪些功能；不需要用戶端選擇加入。探索不會跟隨重新導向。現有的憑證會繼續使用，無效或重新整理失敗的憑證會導致錯誤，而不會匿名回退。請重新登入或明確登出以恢復。

在啟用洞察存取之前，請將所有共用憑證的工具升級至可保留損毀或被拒絕的憑證、拒絕無法讀取的憑證目錄，並從未簽名報告中省略 Git 來源的版本。較舊的工具可能會刪除憑證並無意間允許匿名回退；僅升級伺服器無法修復此問題。如果伺服器缺乏探索支援或回退到較舊的版本，用戶端必須進行驗證。先前的 `TUIST_NETWORK_TRUSTED_PUBLISHING` 用戶端設定不再適用。

- **洞察：** 僅提交已完成的 Xcode、Gradle、Elixir/Mix 和 Bazel 報告，不提供封存、附件、覆蓋率、分片規劃或現有報告的存取。參與者宣告未經證實；未簽名的遙測資料不會驅動受信任的測試證據或自動化。請參閱 <.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, 、<.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link> 和 <.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link> 指南，以了解用戶端設定和隱私權詳細資訊。
- **快取：** 支援 CLI 編譯/模組快取、Bazel 快取和 Gradle 工作快取。快取清除和遠端資產下載仍需要憑證。不支援的用戶端必須繼續進行驗證。
- **Bazel：** 報告需要明確的 `TUIST_BAZEL_BES_BACKEND` 和相容的 Kura。快取和報告選項是獨立啟用的。變更憑證或任一設定後，請重新執行 `tuist bazel setup`；變更編譯快取設定時，請重新執行 `tuist cache config`。

報告請求限制為 8 MB、每分鐘 60 個請求以及每個專案每天 10,000 個請求。報告還限制了其包含的項目數量（例如 20,000 個工作或測試案例）及其整體 JSON 結構。大型儲存庫可以使用 `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES`（最高至伺服器的 50 MB 請求限制）和 `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER`（將每個項目和結構限制相乘）來提高這些限制。超過限制的報告會以 HTTP 413 回應。提高限制會讓受信任網路上的任何人發送比例更大的請求，因此請保持入口主體限制一致。為具有多個副本的部署範圍配額設定共用 Valkey；否則限制為每個處理程序。如果設定的共用配額後端無法使用，則會拒絕未簽名的報告。請同時新增入口連線、主體和速率限制。

### 停用網路信任存取 {#disable-network-trusted-publishing}

將相關變數設定為 `false`，然後重新啟動 **每個相關的伺服器副本**. 舊的副本在替換之前可以繼續接受免憑證請求。在最後一個副本切換後的 60 秒內，新請求的快取存取會停止；傳輸中的傳輸不會被取消。如果需要立即撤銷，請先在入口處封鎖流量。現有報告保留其正常的可見性和保留期限，且經過驗證的用戶端會繼續運作。

## 執行環境需求 {#runtime-requirements}

本節概述在你的基礎架構上託管 Tuist 伺服器的需求。

### 相容性矩陣 {#compatibility-matrix}

Tuist 伺服器已通過測試，並與以下最低版本相容：

| 元件 | 最低版本 | 備註 |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse | {{minimum_supported_clickhouse_version}} | 分析功能所需 |

### 執行 Docker 虛擬化映像檔 {#running-dockervirtualized-images}

我們將伺服器以 [Docker](https://www.docker.com/) 映像檔的形式透過 [GitHub Container Registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

若要執行它，你的基礎架構必須支援執行 Docker 映像檔。請注意，大多數基礎架構供應商都支援此功能，因為它已成為在生產環境中分發和執行軟體的標準容器。

### Postgres 資料庫 {#postgres-database}

除了執行 Docker 映像檔之外，你還需要一個 [Postgres 資料庫](https://www.postgresql.org/) 來儲存關聯式資料。大多數基礎架構供應商在其服務中都包含 Postgres 資料庫（例如， [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **遷移**
>
> Docker 映像檔的進入點會在啟動服務前，自動執行任何待處理的 Schema 遷移。


### ClickHouse 資料庫 {#clickhouse-database}

Tuist 使用 [ClickHouse](https://clickhouse.com/) 來儲存和查詢大量分析資料。ClickHouse 是 **必要** 建置洞察等功能所需的。你可以選擇自行託管 ClickHouse 或使用其託管服務。

> [!NOTE]
> **遷移**
>
> Docker 映像檔的進入點會在啟動服務前，自動執行任何待處理的 ClickHouse 結構描述遷移。

內建的 Docker Compose 和 Helm 嵌入式 ClickHouse 設定會將 ClickHouse 的文字日誌層級從映像檔預設的 `trace` 降低為 `information`，這也是 `system.text_log` 大部分容量的來源。兩者都可以限制 ClickHouse 自身的 `system.*` 操作日誌表，這些表預設是無限制的，但預設為關閉 - 請參閱下文。外部 ClickHouse 部署應在其 ClickHouse 服務中直接設定這些操作日誌。

#### ClickHouse 複製拓撲 {#clickhouse-replication-topology}

Tuist 後端的多複本 ClickHouse 僅支援 ClickHouse Cloud。自行管理的 ClickHouse 為單複本。

匯入遷移會產生純 `MergeTree` 引擎。在 Cloud 上，它會透明地轉換為 `SharedMergeTree`，因此寫入會落在共享物件儲存中，且任何複本數量都適用。在自行管理的 ClickHouse 上，`MergeTree` 僅寫入單一複本的本機磁碟；多複本設定會靜默地將匯入拆分到多個複本，或者以 `UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.` 拒絕 CREATE，具體取決於連線使用者的 `database_replicated_allow_only_replicated_engine` 設定方式。

在自行管理的 ClickHouse 上執行一個包含一個複本的分片，並定期備份 ClickHouse 資料目錄。如果節點遺失，沒有第二個複本可以作為備援。

#### 限制操作日誌保留期限 {#capping-operational-log-retention}

保留期限可套用於 `system.text_log`, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, `system.asynchronous_metric_log` 和 `system.part_log`.

在已有資料的執行個體上啟用它是一次性且單向的操作，這就是為什麼兩個套件都不會為你執行此操作。任何保留視窗都會使這些資料表定義不再符合其設定，因此 ClickHouse 會將每個資料表重新命名並建立新的資料表，如以下所述 [取代的日誌資料表](#superseded-log-tables)。遺留的世代包含到目前為止累積的所有內容，且本身沒有保留限制，因此除非你在同一步驟中回收它，否則它將永久保留在磁碟上，而新視窗僅限制從那時起寫入的資料列。請同時啟用這兩者：

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

該單一 `helm upgrade` 是獨立的，因為將 `ttlDays` 從空白改為設定值會新增直接掛載並滾動更新 ClickHouse Pod：它會重新啟動、取代資料表，然後升級後的 Job 會刪除它們。請使用 `helm upgrade --wait` 進行部署，以便在 Job 執行前滾動更新 Pod；否則世代會在 Job 檢查後才出現，而下一次 `helm upgrade` 才會回收它們。

使用 Docker Compose 時，請取消註解 `docker-compose.yml` 中 `clickhouse` 服務的 `clickhouse-log-ttl.xml` 掛載卷，並在 `.env` 中設定這兩個變數:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

空間回收後，您可以刪除 `supersededTables`/將 `CLICKHOUSE_SUPERSEDED_LOG_TABLES` 改回 `ignore`，這樣後續的 ClickHouse 升級就不會自動捨棄歷史記錄。

#### 被取代的日誌表 {#superseded-log-tables}

ClickHouse 會在啟動時檢查每個系統日誌表是否仍符合其組態。若不符合，它會將現有表重新命名為 `system.<name>_0`，接著是 `_1`, `_2`，依此類推，並建立一個全新的表。這會發生在您變更保留視窗時，以及任何變更系統日誌結構描述的 ClickHouse 升級期間。

重新命名表不會複製其資料，因此不會消耗額外的磁碟空間。被取代的表後續會發生什麼情況取決於其來源表，因為它會保留被取代時即時表所擁有的任何保留設定。首次啟用保留功能時，被取代的表沒有任何保留設定，因此它會保留迄今為止累積的所有歷史記錄，並無限期保留。後續對視窗的變更會取代已帶有 TTL 的表，因此這些記錄會自動過期並留下一個空表。ClickHouse 永遠不會刪除表本身，因此在長期運行的執行個體上，它們無論如何都會累積。

預設情況下會保留被取代的表，這樣升級就不會自動捨棄營運歷史記錄。將原則設定為 `delete` 以改為刪除它們，這會在 `docker compose up` 和每次 `helm upgrade` 時發生:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

使用 Helm chart 時，將相同的原則組態為值：

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

刪除被取代的表可回收其磁碟空間。即時表永遠不會受到影響，自其被取代以來寫入的資料列也不會受到影響。

若要在不變更原則的情況下一次性回收空間，請手動刪除這些表：

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

`system` 資料庫使用 `Atomic` 引擎，它會將一般的 `DROP TABLE` 延遲 `database_atomic_delay_before_drop_table_sec`（預設為八分鐘）。`SYNC` 會立即移除資料，當您因為磁碟已滿而刪除這些表時，這正是您想要的。


### 儲存空間 {#storage}

您還需要一個解決方案來儲存檔案（例如 framework 和 library 二進位檔）。Tuist server 支援 S3 相容儲存空間和 Azure Blob Storage，用於儲存 server 擁有的產物。

> [!TIP]
> **最佳化快取**
>
> 如果您的主要目標是減少快取延遲，您可能不需要自行託管整個 server。您可以在靠近 CI 或開發者網路的地方部署自行託管的 Kura 節點，並將它們連線到託管的 Tuist server 或您自行託管的 server。
>
> 請參閱<.localized_link href="/guides/cache/self-host">自行託管快取指南</.localized_link>.


### 自行託管的 Kura 節點 {#self-hosted-cache-nodes}

若要在自行託管的 Tuist server 上使用自行託管的 Kura 節點：

1. 在 Tuist server 上組態 `KURA_CONTROL_PLANE_CLIENT_ID` 和 `KURA_CONTROL_PLANE_CLIENT_SECRET`。客戶端 ID **必須是 UUID**. 使用<.localized_link href="/guides/cache/self-host#control-plane-client">自行託管快取指南</.localized_link>中的命令產生 UUID 和隨機密鑰，並將它們儲存在您的部署密鑰中。
2. 按照<.localized_link href="/guides/cache/self-host">自行託管快取指南</.localized_link>部署 Kura 節點，使用相同的控制平面憑證。
3. 為每個 Kura 節點組態 `KURA_REGISTRATION_URL` 和 `KURA_ADVERTISED_HTTP_URL`。註冊心跳會告訴 server 哪些就緒且面向客戶端的 Kura 端點可以廣播給 CLI。

## 組態 {#configuration}

服務的組態是在執行時期透過環境變數完成的。鑑於這些變數的敏感性，我們建議將其加密並儲存在安全的密碼管理解決方案中。請放心，Tuist 會極其謹慎地處理這些變數，確保它們永遠不會顯示在日誌中。

> [!NOTE]
> **啟動檢查**
>
> 必要的變數會在啟動時進行驗證。如果缺少任何變數，啟動將會失敗，且錯誤訊息會詳細說明缺少的變數。


### 組織分析 {#organization-context}

自架伺服器預設停用組織分析。設定 `TUIST_ORGANIZATION_CONTEXT_ENABLED=1` 並重新啟動伺服器與 workers，以在本機計算每日統計。已授權的代理可透過 [`get_organization_context` MCP 工具](/guides/features/agentic-coding/mcp).

每天 UTC 04:17，背景作業會從 ClickHouse 讀取過去七天的 CI 測試與 Xcode 建置活動，並替換 PostgreSQL 中的快照。首次重新整理後即可使用組織脈絡。Tuist 會忽略超過 48 小時的快照。

### 授權組態 {#license-configuration}

作為內部部署使用者，您將收到一個授權，需要將其公開為環境變數。該授權用於驗證部署，並確保服務在協議條款內執行。

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | 簽署服務層級協議後提供的授權。接受標準授權金鑰或 base64 編碼的憑證，後者用於 server 無法連線外部服務的氣隙環境。 | 是 | | `******` |

> [!WARNING]
> **到期日**
>
> 授權有到期日。如果授權在 30 天內到期，使用者在使用與伺服器互動的 Tuist 指令時會收到警告。如果您有意續訂授權，請聯繫 [contact@tuist.dev](mailto:contact@tuist.dev).


### 基礎環境設定 {#base-environment-configuration}

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | 從網際網路存取執行個體的基礎 URL | 是 | | <https://tuist.dev> |
| `TUIST_SECRET_KEY_BASE` | 用於加密資訊的金鑰 (例如 cookie 中的工作階段) | 是 | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | 用於產生雜湊密碼的 Pepper | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | 用於產生隨機權杖的金鑰 | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | 先前的 `TUIST_SECRET_KEY_TOKENS`，仍可驗證輪換前發行的權杖。在它們過期 (30 天) 後將其移除 | 否 | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | 當前一個金鑰停止驗證除重新整理權杖以外的所有項目時。若前一個金鑰外洩，請將其設定為最後一台使用舊設定的伺服器停止運作後 24 小時 | 否 | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | 用於敏感資料 AES-GCM 加密的金鑰。超過 32 位元組的值會被截斷為前 32 位元組；建議使用 `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | 以逗號分隔的 `id:base64` 加密金鑰，每個 32 位元組 (`openssl rand -base64 32`)。第一個用於加密新資料；其餘金鑰和 `TUIST_SECRET_KEY_ENCRYPTION` (id `V1`) 仍可解密現有資料。使用 `bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` 將現有資料移至目前金鑰 | 否 | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | 當加密新資料的金鑰不應是 `TUIST_SECRET_KEY_ENCRYPTION_KEYS` 中的第一個時，該金鑰的 ID | 否 | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | 一個或多個 RSA 私密金鑰 (2048 位元或以上)，以 PEM 格式串聯，讓組織能夠使用 `private_key_jwt` 而非客戶端密碼向 OAuth2 SSO 提供者驗證 Tuist。第一個金鑰用於簽章；每個金鑰都會發布在 `/.well-known/sso-client-jwks.json`，並在各自的 `/.well-known/sso-client-certificates/<kid>.pem` 提供憑證。若要輪換，請附加新金鑰，讓組織註冊，然後將其移至首位。若沒有它，組織只能使用客戶端密碼。 | 否 | | |
| `TUIST_USE_IPV6` | 設為 `1` 時，會將應用程式設定為使用 IPv6 位址 | 否 | `0` | `1`|
| `TUIST_LOG_LEVEL` | 應用程式使用的日誌層級 | 否 | `info` | [日誌層級](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | 您的 GitHub 應用程式的 slug，取自 `https://github.com/apps/<slug>`。安裝應用程式時必填。請參閱 <.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link> | 否 | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | 用於 GitHub 應用程式的 base64 編碼私密金鑰，可解鎖額外功能，例如自動發布 PR 留言 | 否 | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | 用於 GitHub 應用程式以解鎖額外功能 (例如自動發布 PR 留言) 的私密金鑰。 **我們建議改用 base64 編碼版本，以避免特殊字元引發的問題** | 否 | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | 電子郵件地址以 `@<this-domain>` 結尾並證明其擁有權的使用者，可以存取維運 URL (`/ops/*`)。未設定時，任何人都無法存取。請參閱 [維運](#operations) | 否 | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | 顯示在儀表板導覽列中作為徽章的標籤，用於識別伺服器執行個體（例如版本號或分支名稱） | 否 | 開發環境中的 Git 分支 | `v1.2.3` |
| `TUIST_WEB` | 啟用 Web 伺服器端點 | 否 | `1` | `1` 或 `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | 允許在未登入的情況下提交建置與測試洞察。請參閱 [網路信任存取](#network-trusted-access) 以了解設定與安全性要求。 | 否 | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | 在未登入情況下提交的報告最大主體大小（壓縮或解壓縮後）。伺服器 50 MB 的請求限制仍然適用。請參閱 [網路信任存取](#network-trusted-access). | 否 | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | 將未登入情況下提交的報告的項目與結構限制相乘。請參閱 [網路信任存取](#network-trusted-access). | 否 | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | 允許在未登入的情況下進行快取讀取與寫入。請參閱 [網路信任存取](#network-trusted-access) 以了解設定與安全性要求。 | 否 | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | 用於傳送追蹤資料的 OpenTelemetry Collector gRPC 端點 | 否 | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | 用於推送日誌的 Loki 相容端點基礎 URL（例如 Grafana Alloy 或 Loki） | 否 | | `http://localhost:3100` |

> [!WARNING]
> **透過 HTTPS 提供應用程式服務**
>
> 工作階段 Cookie 被標記為 `Secure`，因此瀏覽器會在純 `http://` 連線時捨棄它們，導致使用者無法登入。請在伺服器前方終止 TLS（使用帶有內部 CA 憑證的反向代理伺服器即可），並將 `TUIST_APP_URL` 設定為 `https://` URL，即使是內部或僅限 VPN 的部署也是如此。

#### 反向代理伺服器後方的用戶端位址 {#client-addresses-behind-a-reverse-proxy}

伺服器以用戶端位址作為鍵值來處理登入與 API 速率限制，並記錄請求。在反向代理伺服器後方，它會從 `X-Forwarded-For` 讀取該位址，並且只信任私人網路上的代理伺服器（RFC 1918、電信級 NAT、環回、連結本機或 IPv6 唯一本機位址）所寫入的內容：它會取得標頭中最右側的公開位址，因此用戶端無法透過傳送該標頭來選擇自己的位址。帶有連接埠的項目（例如 `203.0.113.7:51234`）也會被讀取。

如果代理伺服器從公開位址連線到伺服器，伺服器會忽略該標頭，並將每個請求視為來自該代理伺服器，因此所有用戶端共享同一個速率限制配額。請透過私人網路將代理伺服器連線到伺服器，以保留每個用戶端的限制。早期版本會從任何連線中取得最左側的 `X-Forwarded-For` 項目。

如果任何您不信任的對象可以透過該私人網路存取伺服器（例如 Kubernetes 叢集中的其他工作負載），它可以自行傳送這些標頭並選擇其位址。請將 `TUIST_TRUSTED_PROXIES` 設定為這些代理伺服器，格式為以逗號分隔的位址、CIDR 範圍和 DNS 名稱清單，伺服器只會信任來自它們的轉寄標頭。DNS 名稱每五秒解析一次，因此選取您的 Ingress 控制器 Pod 的 Headless Service 會在 Pod 被替換時保持清單為最新狀態，例如 `TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`。來自任何其他對等點的請求都會被視為來自該對等點。

一旦設定 `TUIST_TRUSTED_PROXIES`，解析為無位址的名稱將不信任任何代理伺服器。它不會回退到信任每個私人對等點，因此透過代理伺服器的每個請求都會被視為來自該代理伺服器，且所有用戶端共享同一個速率限制配額。在這種情況持續期間，伺服器每分鐘會記錄一次錯誤。如果無法連線到 DNS 伺服器，伺服器會將名稱的最後位址保留最多五分鐘；如果 DNS 伺服器回應該名稱不存在，伺服器會立即捨棄它們。在啟動時，伺服器會等待最多三秒讓名稱解析，然後在不信任它們的情況下啟動並持續重試。請在設定該變數之前建立 Service。

### 資料庫設定 {#database-configuration}

以下環境變數用於設定資料庫連線：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | 存取 Postgres 資料庫的 URL。請注意，URL 必須包含驗證資訊 | 是 | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | Tuist 應用程式資料表所使用的 PostgreSQL schema。當你的資料庫政策不允許使用 `public` schema 時，請設定此值。Schema 名稱必須是未加引號的 PostgreSQL 識別碼。 | 否 | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | 僅供 `Tuist.Release.migrate` 使用的選用 Postgres URL。當 `DATABASE_URL` 指向權限較窄的執行階段角色時，請將其設定為擁有者角色的 URL。 | 否 | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | 執行階段 Postgres 角色，遷移完成後應將應用程式資料表權限授予該角色。當 Web 伺服器不應以結構描述擁有者身分連線時，請將其與 `TUIST_MIGRATION_DATABASE_URL` 搭配使用。 | 否 | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | 否 | 否 | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | SSL [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) 以連線至資料庫。除非啟用 `TUIST_DATABASE_SSL_VERIFY`，否則不會驗證伺服器憑證 | 否 | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | 設為 true 時，資料庫伺服器憑證必須鏈結至受信任的 CA，並與 `DATABASE_URL` 主機相符。需要 `TUIST_USE_SSL_FOR_DATABASE`。建議啟用此功能 | 否 | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | 否 | 否 | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | 否 | 否 | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | (更多資訊) [否](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 否 | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | (更多資訊) [否](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 否 | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | 否 | 否 | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | 否 | 否 | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | 否 | 否 | `5` | `5` |

預設情況下，Tuist 會加密資料庫連線但不驗證伺服器憑證，因此網路路徑上的攻擊者可以冒充資料庫。設定 `TUIST_DATABASE_SSL_VERIFY=1` 以進行驗證。如果您的提供者使用自己的 CA 簽署憑證（如 Amazon RDS 和 Google Cloud SQL），請下載其 CA 套件，將其掛載至容器中，並將 `TUIST_DATABASE_SSL_CA_CERT_FILE` 指向該套件。`DATABASE_URL` 中的主機必須與憑證中的名稱或 IP 位址相符。啟用驗證後，未通過這些檢查的憑證會導致所有資料庫連線失敗，因此啟用後請檢查伺服器日誌中是否有 `Bad Certificate` 或 `Unknown CA` 錯誤。

當 `TUIST_DATABASE_SCHEMA` 不是 `public` 時，在執行 Ecto 遷移鏈之前，發布遷移會建立該結構描述（如果它尚不存在）。如果遷移角色無法建立結構描述，請預先建立該結構描述並使遷移角色成為其擁有者。

Tuist 透過設定工作階段 `search_path` 將連線指向自訂結構描述。某些集區化或代理的 Postgres 設定（例如 PgBouncer，或限制啟動參數的託管資料庫）不會套用此設定，工作階段會退回至 `public`，這在遷移期間會顯示為 `permission denied for schema public`。透過此類設定連線時，請將結構描述固定在角色本身上，以便每個工作階段無論透過何種代理都會在其中啟動：

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### 我們透過 {#authentication-environment-configuration}

身分識別提供者 (IdP) [否](https://en.wikipedia.org/wiki/Identity_provider). 若要使用此功能，請確保伺服器環境中存在所選提供者所需的所有環境變數。 **缺少變數** 將導致 Tuist 略過該提供者。

#### 電子郵件與密碼 {#email-and-password}

內建並預設啟用電子郵件與密碼登入及自助註冊功能。在需要強制使用身分驗證提供者的執行個體上（例如強制實施 SSO 時），您可以將這些功能完全關閉。這會從登入體驗中移除電子郵件/密碼表單、註冊連結和密碼重設流程，並關閉所有對應的伺服器端端點，包括 CLI 使用的電子郵件/密碼端點（`tuist auth`）).

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | 是否可使用電子郵件與密碼進行登入和註冊。設定為 `0` 可從登入頁面移除電子郵件/密碼表單、註冊連結和密碼重設流程，並關閉對應的伺服器端端點 | 否 | `1` | `0` |

#### 停用已設定的身分驗證提供者 {#disabling-a-configured-identity-provider}

預設情況下，只要設定了提供者，它就會顯示為登入選項。若要保持提供者處於已設定狀態（其憑證仍保留設定），同時將其從登入和註冊頁面中移除，請將對應的控制項設定為 `0`。對於 GitHub、Google 和 Apple，這也會關閉登入回呼，因此該方法將完全無法使用。

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | 是否可使用 GitHub 進行登入（請參閱 [GitHub](#github) 章節，瞭解為何 App 與登入共用其憑證） | 否 | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | 是否可使用 Google 進行登入 | 否 | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | 已設定的 Okta 提供者是否顯示為登入選項 | 否 | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | 是否可使用 Apple 進行登入 | 否 | `1` | `0` |

#### GitHub {#github}

我們建議使用 [GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) 進行驗證，但您也可以使用 [OAuth App](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app)。請確保伺服器環境中包含 GitHub 指定的所有必要環境變數。缺少變數將導致 Tuist 略過 GitHub 驗證。若要正確設定 GitHub App：
- 在 GitHub App 的一般設定中：
    - 複製 `Client ID` 並將其設定為 `TUIST_GITHUB_APP_CLIENT_ID`
    - 建立並複製新的 `client secret`，並將其設定為 `TUIST_GITHUB_APP_CLIENT_SECRET`
    - 將 `Callback URL` 設定為 `http://YOUR_APP_URL/users/auth/github/callback`. `YOUR_APP_URL` 也可以是伺服器的 IP 位址。
- 需要以下權限：
  - 儲存庫：
    - 拉取請求：讀取和寫入
  - 帳戶：
    - 電子郵件地址：唯讀

在 `Permissions and events` 的 `Account permissions` 區段中，將 `Email addresses` 權限設定為 `Read-only`.

接著，您需要在 Tuist 伺服器執行的環境中公開以下環境變數：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 應用程式的 client ID | 是 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 應用程式的 client secret | 是 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | 是否可以使用 GitHub 登入。您為平台整合（PR 評論等）設定的 GitHub App 會與登入共用其用戶端憑證，否則它會顯示為登入選項。設定為 `0` 可保留該 App，同時從登入頁面移除 GitHub | 否 | `1` | `0` |

#### Google {#google}

您可以使用 [OAuth 2](https://developers.google.com/identity/protocols/oauth2)來設定 Google 驗證。為此，您需要建立一個類型為 OAuth 用戶端 ID 的新憑證。建立憑證時，請選取「Web Application」作為應用程式類型，將其命名為 `Tuist`，並將重新導向 URI 設定為 `{base_url}/users/auth/google/callback`，其中 `base_url` 是您託管服務執行的 URL。建立應用程式後，複製用戶端 ID 和密鑰，並將它們分別設定為環境變數 `GOOGLE_CLIENT_ID` 和 `GOOGLE_CLIENT_SECRET`。

> [!NOTE]
> **同意畫面範圍**
>
> 您可能需要建立同意畫面。建立時，請確保新增 `userinfo.email` 和 `openid` 範圍，並將應用程式標記為內部。


#### Okta {#okta}

您可以透過 [OAuth 2.0](https://oauth.net/2/) 通訊協定啟用 Okta 驗證。您必須 [建立應用程式](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) 在 Okta 上<.localized_link href="/guides/integrations/authentication/sso#okta">依照這些說明</.localized_link>進行設定.

在設定 Okta 應用程式並取得用戶端 ID 和 Secret 後，你需要設定以下環境變數：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | 用於向 Okta 進行身分驗證的用戶端 ID。該數字應為你的組織 ID | 是 | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | 用於向 Okta 進行身分驗證的用戶端 Secret | 是 | | |

數字 `1` 需要替換為你的組織 ID。這通常是 1，但請在你的資料庫中確認。

### 儲存環境設定 {#storage-environment-configuration}

 Tuist 需要儲存空間來容納透過 API 上傳的產物。 **必須設定其中一種支援的儲存解決方案** 以確保 Tuist 有效運作。

設定 `TUIST_OBJECT_STORAGE_PROVIDER` 以選擇伺服器產物後端：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | 伺服器產物儲存後端。使用 `s3` 代表 S3 相容儲存，或使用 `azure_blob` 代表 Azure Blob 儲存 | 否 | `s3` | `azure_blob` |

#### S3 相容儲存 {#s3compliant-storages}

你可以使用任何 S3 相容的儲存提供者來儲存產物。以下環境變數是向儲存提供者進行身分驗證和設定整合所必需的：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID` 或 `AWS_ACCESS_KEY_ID` | 用於向儲存提供者進行身分驗證的存取金鑰 ID | 是 | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY` 或 `AWS_SECRET_ACCESS_KEY` | 用於向儲存提供者進行身分驗證的秘密存取金鑰 | 是 | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION` 或 `AWS_REGION` | 儲存桶所在的區域 | 否 | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT` 或 `AWS_ENDPOINT` | 儲存提供者的端點 | 是 | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | 用於儲存建置產物的儲存桶名稱 | 是 | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | 用於驗證 S3 HTTPS 連線的 PEM 編碼 CA 憑證。適用於具有自我簽署憑證或內部憑證授權單位的隔離網路環境。 | 否 | 系統 CA 憑證包 | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | 與儲存提供者建立連線的逾時時間（以毫秒為單位） | 否 | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | 從儲存提供者接收資料的逾時時間（以毫秒為單位） | 否 | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | 儲存提供者連線池的逾時時間（以毫秒為單位）。使用 `infinity` 表示無逾時 | 否 | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | 連線池中連線的最大閒置時間（以毫秒為單位）。使用 `infinity` 可無限保持連線活躍 | 否 | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | 每個連線池的最大連線數 | 否 | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | 要使用的連線池數量 | 否 | 系統排程器數量 | `4` |
| `TUIST_S3_PROTOCOL` | 連線至儲存提供者時使用的通訊協定（`http1` 或 `http2`) | 否 | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | 是否應將儲存桶名稱作為子網域（虛擬主機）來建構 URL | 否 | `false` | `1` |

> [!NOTE]
> **從環境變數進行 AWS Web 身分驗證**
>
> 如果你的儲存提供者是 AWS，且希望使用 Web 身分權杖進行驗證，可以將環境變數 `TUIST_S3_AUTHENTICATION_METHOD` 設為 `aws_web_identity_token_from_env_vars`，Tuist 就會使用慣用的 AWS 環境變數來採用此方法。


#### Google Cloud Storage {#google-cloud-storage}
對於 Google Cloud Storage，請參考 [這些文件](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) 以取得 `AWS_ACCESS_KEY_ID` 和 `AWS_SECRET_ACCESS_KEY` 配對。`AWS_ENDPOINT` 應設為 `https://storage.googleapis.com`。其他環境變數與任何其他相容 S3 的儲存空間相同。

#### Azure Blob Storage {#azure-blob-storage}

對於 Azure Blob Storage，請設定 `TUIST_OBJECT_STORAGE_PROVIDER=azure_blob` 並設定 Azure 儲存帳戶憑證：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Azure 儲存帳戶名稱 | 是 | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | 用於簽署 Azure Blob REST 請求與 SAS URL 的儲存帳戶存取金鑰 | 是 | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | 儲存伺服器產物的容器 | 是 | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Blob 服務端點。省略以使用 `https://<account>.blob.core.windows.net` | 否 | 衍生自帳戶名稱 | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | 用於簽署請求與 SAS URL 的 Azure Blob REST API 版本 | 否 | `2020-12-06` | `2020-12-06` |

使用 Helm chart 時，請設定 `server.storage.provider=azure_blob` 並填入 `server.azureBlob.*`。chart 的頂層 `objectStorage` 設定仍保持 S3 相容，因為選擇性的快取與 registry-mirror 工作負載仍需要 S3 相容的儲存空間。若停用這些工作負載且伺服器使用 Azure Blob，請設定 `objectStorage.mode=external` 並將外部物件儲存端點與憑證留空，以避免部署內嵌的 MinIO 服務。

#### 產物保留 {#artifact-retention}

在自行託管的執行個體上，預設會停用產物清理。每種支援的產物類型都有其專屬的環境變數。將變數設定為正整數的天數，即可啟用該產物類型的清理。未設定或留空變數則僅停用該產物類型的清理。

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

使用 Helm chart 時，請將相同的保留期限設定為 map：

```yaml
server:
  artifactRetentionDays:
    cacheArtifacts: 30
    appPreviews: 30
    buildArchives: 60
    runArtifacts: 30
    testAttachments: 30
    shardBundles: 14
```

所有六個金鑰皆為選用。此範例會啟用所有支援的產物類型，並各自擁有獨立的保留期限。省略金鑰或將其值留空，可保持該產物類型的清理為停用狀態。自行託管的保留期限沒有 30 天的上限。若設定的值不是正整數，會導致伺服器在啟動時失敗。

變更保留變數後，請重新啟動伺服器。每個排程的自行託管清理批次在刪除檔案前都會檢查目前的設定，因此取消設定或留空變數，或增加其期限，也能在重新啟動後保護檔案免受待處理作業的刪除。

| 環境變數 | 從物件儲存中移除的產物檔案 |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Xcode 快取、舊版內容可定址儲存快取、模組快取與 Gradle 快取檔案 |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | App 預覽建置與圖示 |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | 目前與舊版的建置封存檔 |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | 儲存在過期執行產物前綴下的所有物件，包括結果套件、呼叫記錄與工作階段封存檔 |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | 測試執行附件 |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | 測試分片套件 |

排程的清理僅會移除產物 blob。它會保留對應的 PostgreSQL 與 ClickHouse 資料列，因此在下載過期後，建置、測試、執行、預覽與分片中繼資料仍可在儀表板中顯示。此設定不會變更 ClickHouse 資料表的保留規則。

### 電子郵件設定 {#email-configuration}

Tuist 需要電子郵件功能來進行使用者驗證與交易通知 (例如密碼重設、帳戶通知)。目前， **僅支援 Mailgun** 作為電子郵件供應商。

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | 用於向 Mailgun 驗證的 API 金鑰 | 是* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | 寄送電子郵件的網域 | 是* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | 顯示在「寄件者」欄位的電子郵件地址 | 是* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | 使用者回覆的選填回信地址 | 否 | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | 略過新使用者註冊的電子郵件確認。啟用後，使用者將自動獲得確認，並可在註冊後立即登入 | 否 | 若未設定電子郵件則為 `true`，若已設定則為 `false` | `true`, `false`, `1`, `0` |

\* 僅當您需要發送電子郵件時，才需要設定電子郵件相關變數。若未設定，將自動略過電子郵件確認

> [!NOTE]
> **SMTP 支援**
>
> 目前不提供通用的 SMTP 支援。如果您需要為內部部署提供 SMTP 支援，請聯絡 [contact@tuist.dev](mailto:contact@tuist.dev) 以討論您的需求。


> [!NOTE]
> **氣隙部署**
>
> 對於沒有網際網路存取權限或未設定電子郵件提供者的內部部署，預設會自動略過電子郵件確認。使用者可在註冊後立即登入。如果您已設定電子郵件但仍想略過確認，請設定 `TUIST_SKIP_EMAIL_CONFIRMATION=true`。若要在已設定電子郵件的情況下要求電子郵件確認，請設定 `TUIST_SKIP_EMAIL_CONFIRMATION=false`.

> [!NOTE]
> **電子郵件配額與密碼重設連結**
>
> 設定電子郵件後，邀請電子郵件（建立、批次或重新發送）限制為每五分鐘每位收件者一封，且每個組織和每位邀請者每小時可突發 50 封並以每小時 50 封的速度補充。取消邀請不會恢復配額，邀請 API 會對配額耗盡的情況回應 `429` 和 `Retry-After`。若有多個複本，請設定共用的 Valkey 以實現整個部署的配額管理；若已設定但無法使用，則會拒絕發送邀請電子郵件。密碼重設連結會在 15 分鐘後過期。


### Git 平台設定 {#git-platform-configuration}

Tuist 可以<.localized_link href="/guides/server/authentication">與 Git 平台整合</.localized_link>，提供額外功能，例如在您的 Pull Request 中自動發布留言。

#### GitHub {#platform-github}

自行託管的 Tuist 伺服器無法安裝在 `https://tuist.dev` 上執行的 GitHub App。GitHub App 會綁定至註冊它的伺服器，因此您的部署需要在 github.com 上擁有自己的 App。

##### 註冊 App {#platform-github-registering-the-app}

[建立 GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) ，由您的 GitHub 組織擁有。除非您建立的是 OAuth App，否則您可以重複使用為驗證所建立的 App。請使用以下內容進行設定，並將 `YOUR_APP_URL` 替換為 `TUIST_APP_URL` 的值:

| 設定 | 值 |
| --- | --- |
| 回呼 URL | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` 和 `YOUR_APP_URL/integrations/github/connect/callback` |
| 設定 URL | `YOUR_APP_URL/integrations/github/setup` |
| 更新時重新導向 | 已啟用 |
| Webhook URL | `YOUR_APP_URL/webhooks/github` |
| Webhook 密鑰 | 任意隨機字串。您將把它設定為 `TUIST_GITHUB_APP_WEBHOOK_SECRET` |

授予以下儲存庫權限：

| 權限 | 存取 |
| --- | --- |
| 內容 | 唯讀 |
| 中繼資料 | 唯讀 |
| Issues | 讀寫 |
| Pull requests | 讀寫 |
| 檢查 | 讀寫 |

授予 **成員：唯讀** 組織權限。在 github.com 設定期間，Tuist 會檢查連結組織安裝的使用者是否為有效的 GitHub 組織擁有者，而不僅僅是擁有其中一個儲存庫存取權限的人。

將 App 訂閱至 `Check run`, `Pull request` 和 `Issue comment` 事件。

保持 **在安裝期間要求使用者授權 (OAuth)** 停用，以便 GitHub 將安裝程式傳送至 Setup URL。Tuist 會使用額外的 `/integrations/github/authorize` 回呼啟動獨立的授權步驟，以驗證安裝所有權。從 Luft 連結 GitHub 帳戶會使用 `/integrations/github/connect/callback` 回呼來了解已登入的 Tuist 使用者對應哪個 GitHub 使用者；Tuist 僅保留 GitHub 使用者 ID 和登入名稱，從不保留權杖。當在 GitHub 上開始安裝時，安裝者接著會選擇一個 Tuist 組織。在 GitHub 組織上的安裝永遠會顯示此選擇；在 Tuist 中開始的安裝則保留其組織。

##### 設定伺服器 {#platform-github-configuring-the-server}

設定以下環境變數，然後重新啟動伺服器：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | App 的 slug，即其公開頁面 URL `https://github.com/apps/<slug>` 的最後一個路徑元件 | 是 | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | 用於驗證安裝所有權的數字 App ID | 是 | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 應用程式的 client ID | 是 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 應用程式的 client secret | 是 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | GitHub 應用程式的 base64 編碼私鑰。優先使用此選項而非 `TUIST_GITHUB_APP_PRIVATE_KEY`，後者對平台處理換行字元的方式較為敏感 | 是 | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | 在 GitHub 應用程式上設定的 webhook secret | 否 | | `a4c1e0f2b8d6...` |

> [!IMPORTANT]
> **設定所有必要的 App 憑證**
>
> 「 **安裝 GitHub App** 」按鈕在組織的整合頁面上會保持停用狀態，直到 `TUIST_GITHUB_APP_NAME`, `TUIST_GITHUB_APP_CLIENT_ID`, `TUIST_GITHUB_APP_CLIENT_SECRET` 和私鑰都設定完成。數字 `TUIST_GITHUB_APP_ID` 也是驗證安裝所有權所必需的。安裝 URL 嵌入了 App slug，因此特別缺少 `TUIST_GITHUB_APP_NAME` 會產生一個 GitHub 回應 404 的連結。

伺服器重新啟動後，組織管理員請依照 <.localized_link href="/guides/integrations/gitforge/github">GitHub 整合指南</.localized_link> 安裝 App 並將儲存庫連線至專案.

##### 輪換 App 的憑證 {#platform-github-rotating-credentials}

伺服器在每次使用時都會從這些環境變數讀取 App 的憑證，因此一旦所有伺服器和處理器副本都使用新值重新啟動後，輪換就會生效。

- **私密金鑰：** 在 GitHub 上的 App 設定中，產生新的私密金鑰。GitHub App 可以有多個作用中的金鑰，因此舊金鑰會繼續運作。更新 `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64`（或 `TUIST_GITHUB_APP_PRIVATE_KEY`）並重新啟動所有副本。在滾動重新啟動期間，仍使用舊金鑰執行的副本會繼續運作，且一旦副本使用新金鑰執行，就不再重複使用舊金鑰簽發的安裝權杖。當所有副本都重新啟動後，請在 GitHub 上刪除舊金鑰。
- **Webhook 密鑰：** GitHub 每次只使用一個密鑰簽署傳遞。請同時更新 GitHub 上的密鑰和 `TUIST_GITHUB_APP_WEBHOOK_SECRET`，然後重新啟動。在此期間被拒絕的傳遞會在 App 的 **進階** 設定中顯示為失敗，你可以在該處重新傳遞。
- **用戶端密鑰：** 在 GitHub 上產生第二個用戶端密鑰，更新 `TUIST_GITHUB_APP_CLIENT_SECRET`，重新啟動所有副本，然後在 GitHub 上刪除舊的用戶端密鑰。在兩者都存在期間，GitHub 會同時接受它們。

透過 manifest 流程註冊的 GitHub Enterprise Server App 需改從整合頁面進行輪換；請參閱 <.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">GitHub 整合指南</.localized_link>.

##### OIDC 驗證依賴此設定 {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link> 會根據連線至專案的儲存庫，解析 CI 權杖中的儲存庫宣告，且只能透過已安裝的 GitHub App 建立連線。請在 CI 工作流程使用 OIDC 驗證前完成上述設定。

你的 Tuist 伺服器也需要對 CI 提供者的 OIDC 發行者具備出站存取權限，以獲取其簽署金鑰：

| CI 提供者 | 主機 |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([信任政策](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

##### GitHub Enterprise Server {#platform-github-enterprise-server}

上述環境變數僅用於設定 Tuist 的 github.com App。若要改為將 Tuist 與 GitHub Enterprise Server (GHES) 執行個體整合，組織管理員請切換至 **企業伺服器** 整合頁面上的分頁，並輸入 GHES 基礎 URL，Tuist 會引導他們透過 GitHub 的 [App manifest 流程](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) 在其 GHES 執行個體上註冊全新的 Tuist App。新 App 的憑證會針對每個安裝進行加密儲存；不需要額外的 `TUIST_GITHUB_APP_*` 環境變數。

#### Origin {#platform-origin}

自行託管的 Tuist 伺服器需要自己的 Origin app，並使用部署的 URL 和簽署金鑰進行設定。請為每個 Tuist 環境註冊獨立的 app，以確保安裝和憑證保持獨立。

##### 註冊 App {#platform-origin-registering-the-app}

1. 使用支援 Ed25519 的 OpenSSL 產生 Ed25519 簽名金鑰組：

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. 在 [Origin app 設定](https://cursor.com/codebase/settings/apps)中建立 app。將 `origin-app-public.pem` 的內容註冊為其公開簽署金鑰。請妥善保管 `origin-app-private.pem`；你需要將其提供給 Tuist 伺服器，而不是上傳至 Cursor。
3. 配置以下選項，並將 `YOUR_APP_URL` 替換為 Tuist 部署的 HTTPS 基礎 URL：

   | 設定 | 值 |
   | --- | --- |
   | 首頁 URL | `YOUR_APP_URL` |
   | 重新導向 URI | `YOUR_APP_URL/integrations/origin/setup` |
   | Webhook URL | `YOUR_APP_URL/webhooks/origin` |

4. 複製已註冊的 App ID，其開頭為 `app_`.

Tuist 在安裝期間會要求以下權限：

| 範圍 | 用途 |
| --- | --- |
| `repository:pull_requests:read` | 尋找拉取請求及其目前的頭部提交。 |
| `repository:pull_requests:reviews:write` | 讀取、發布和更新報告評論。Origin 包含對應的 review-read 權限。 |
| `repository:metadata:read` | 探索儲存庫並讀取其預設分支。由 Origin 自動授予。 |

請勿選取選擇性的儲存庫 webhook 事件。安裝生命週期通知已足夠；不需要原始碼存取權限、合併權限和 check-run 權限。

##### 設定伺服器 {#platform-origin-configuring-the-server}

設定以下環境變數，然後重新啟動伺服器：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | 從 Origin 應用程式設定複製的 App ID。 | 是 | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | `origin-app-private.pem` 的完整內容，包括 `BEGIN PRIVATE KEY` 和 `END PRIVATE KEY` 行以及所有換行符。 | 是 | | `-----BEGIN PRIVATE KEY-----...` |

將私鑰儲存在部署的機密管理員中。保留其多行 PEM 格式；此設定不接受 base64 編碼的替代值。切勿將私鑰提交至原始碼控制或在日誌中公開。這兩個變數必須屬於同一個已註冊的應用程式。

你的 Tuist 伺服器需要對 `api.cursor.com` 的出站 HTTPS 存取權限。Cursor 必須能夠將請求傳送至 webhook URL，且管理員必須能夠在瀏覽器中返回重新導向 URI。兩個已註冊的 URL 都必須與部署的 HTTPS 基礎 URL 相符。

##### 安裝應用程式 {#platform-origin-installing-the-app}

伺服器重新啟動後，管理員開啟 **設定 → 整合**, 選擇 **連線** 在 Origin 下，並核准應用程式對適當 Origin 帳號和儲存庫的存取權限。Tuist 組織會在此整個流程中保留。直接從 Origin 發起的安裝會提示管理員登入並選擇要連線的 Tuist 組織。接著他們選擇 **新增專案連線** 以將 Tuist 專案連結至原生儲存庫。

請參閱 <.localized_link href="/guides/integrations/gitforge/origin">Origin 整合指南</.localized_link>，了解專案連線和結果上傳需求。安裝應用程式不會啟動建置或測試工作流程；這些工作流程會繼續將結果回報至你的 Tuist 伺服器。

#### Entire {#platform-entire}

自行託管的 Tuist 伺服器需要自己的 Entire 外掛程式，並使用部署的 URL 和簽名金鑰進行設定。Entire 外掛程式需要合作夥伴註冊，因此在開始前請聯絡 Entire。為每個 Tuist 環境註冊獨立的外掛程式，或至少註冊獨立的簽名金鑰，以確保安裝和憑證保持獨立。

##### 註冊外掛程式 {#platform-entire-registering-the-plugin}

1. 使用支援 Ed25519 的 OpenSSL 產生 Ed25519 簽名金鑰組：

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. 按照 Entire 的 [外掛程式註冊指南](https://docs.entire.com/guides/api/plugins/register)。分享 `entire-plugin-public.pem` 的內容，或發佈它的 JWKS URL 作為外掛程式的簽名金鑰。請保密 `entire-plugin-private.pem`；你需要將其提供給 Tuist 伺服器，而非 Entire。
3. 設定以下 URL，將 `YOUR_APP_URL` 替換為 Tuist 部署的 HTTPS 基礎 URL：

   | 設定 | 值 |
   | --- | --- |
   | 安裝後 URL | `YOUR_APP_URL/integrations/entire/callback` |
   | Webhook URL | `YOUR_APP_URL/webhooks/entire` |

4. 請記錄 Entire 確認的外掛程式代稱及其提供的 webhook 簽名金鑰 URL。

請求以下權限：

| 權限 | 用途 |
| --- | --- |
| `contents:read` | 接收 Trail 事件，並尋找包含其頭部提交的開放和草稿 Trail。 |
| `checks:write` | 發佈 Tuist 閘道。 |
| `findings:write` | 發佈並解決失敗與不穩定測試的結果。 |
| `discussions:write` | 發佈並更新摘要留言。未授予此權限的安裝仍會接收閘道和結果。 |

不需要儲存庫寫入權限。如果你將權限新增至現有的註冊，請要求 Entire 更新它，並確認安裝已授予新權限。請參閱 Entire 的 [檢查](https://docs.entire.com/guides/api/plugins/report-checks), [發現](https://docs.entire.com/guides/api/plugins/trail-findings)，以及 [Trail 留言](https://docs.entire.com/guides/api/plugins/trail-comments.md) 合約。

##### 設定伺服器 {#platform-entire-configuring-the-server}

設定以下環境變數，然後重新啟動伺服器：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | Entire 確認的外掛程式 slug。 | 是 | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | `entire-plugin-private.pem` 的完整內容，包括 `BEGIN PRIVATE KEY` 和 `END PRIVATE KEY` 行以及所有換行符。 | 是 | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | 註冊時 Entire 提供的 webhook 簽名金鑰 URL。 | 是 | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | 透過 JWKS 註冊簽名金鑰時的 key ID。 | 否 | | |
| `TUIST_ENTIRE_CORE_URL` | 用於安裝請求的 Entire Core URL。 | 否 | `https://eu.auth.entire.io` | |

將私鑰儲存在部署的 secret manager 中，並保留其多行 PEM 格式。切勿將金鑰提交至原始碼控制或暴露在日誌中。使用 Tuist Helm chart 時，你可以改為將 PEM 儲存在 1Password vault 中，命名為 `ENTIRE_PLUGIN/private_key`，並同時啟用 `server.config.entirePluginKey.enabled` 和 `server.config.managedSecrets`；item 和 field 名稱可透過 `server.config.entirePluginKey.item` 和 `.field` 進行設定。此映射不會設定 slug 或 webhook 簽名金鑰 URL。

你的 Tuist 伺服器需要對 Entire Core 以及服務你儲存庫的區域 Entire API 主機具有出站 HTTPS 存取權限，這些主機均位於 `entire.io` 或 `entire.com` 網域下。Tuist 會驗證安裝收據和 webhook 簽名，簽發短效期的儲存庫範圍 token，且永遠不會將 token 嵌入報告連結中。

##### 啟用整合 {#platform-entire-enabling-the-integration}

在推出應用程式前套用伺服器遷移，然後全域啟用 `entire_trails` 功能標誌，以向所有帳戶或選定帳戶提供此整合。啟用該標誌不會改變誰可以在 Entire 中安裝此外掛程式；若要將其提供給外掛程式所屬的 Entire 專案之外的使用者，請聯絡你的 Entire 聯絡人以獲取允許。此整合獨立於 Tuist 的 CI 執行設定。

如果你復原應用程式，請保留 `entire_trail_reports` 資料表，以便後續升級時可以復原進行中的發布。

接著，管理員會依照<.localized_link href="/guides/integrations/gitforge/entire">Entire 整合指南</.localized_link>安裝外掛程式並將儲存庫連線至專案。安裝外掛程式不會啟動建置或測試工作流程；這些工作流程會繼續將結果報告給你的 Tuist 伺服器。

## 本機測試 {#testing-locally}

我們提供完整的 Docker Compose 設定，包含在部署至你的基礎設施之前，於本機測試 Tuist 伺服器所需的所有相依性：

- PostgreSQL 15
- 用於分析的 ClickHouse 26.5
- 用於協調的 ClickHouse Keeper
- 用於 S3 相容儲存的 MinIO
- 用於本機自架快取測試的 Kura
- 用於資料庫管理的 pgweb

> [!CAUTION]
> **需要授權**
>
> 執行 Tuist 伺服器（包含本機開發執行個體）在法律上需要有效的 `TUIST_LICENSE` 環境變數。如果你需要授權，請聯絡 [contact@tuist.dev](mailto:contact@tuist.dev).


**快速入門：**

1. 下載設定檔：
   ```bash
   curl -O https://tuist.dev/server/self-host/docker-compose.yml
   curl -O https://tuist.dev/server/self-host/clickhouse-config.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-level.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-ttl.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-keeper-config.xml
   curl -O https://tuist.dev/server/self-host/.env.example
   ```

2. 設定環境變數：
   ```bash
   cp .env.example .env
   # Edit .env and add your TUIST_LICENSE, TUIST_SECRET_KEY_BASE, and authentication credentials
   ```

   內建的 ClickHouse 服務接受以下選用營運日誌控制選項：

   | 環境變數 | 說明 | 預設值 | 範例 |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | ClickHouse `system.*` 日誌表（如 `text_log`）的保留視窗（以天為單位）, `query_log`, `trace_log`, `metric_log` 和 `part_log` | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | ClickHouse 伺服器記錄器與 `system.text_log` 層級 | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | 當 ClickHouse 取代系統日誌表時，對其留下的 `<name>_N` 資料表採取的動作。`ignore` 會保留它們，`delete` 會刪除它們 | `ignore` | `delete` |

3. 啟動所有服務：
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   在 Apple Silicon 上，Docker Desktop 會自動拉取 Tuist 與相依性映像檔的 `linux/arm64` 版本。若需在偵錯時強制使用 amd64 模擬，請使用 `DOCKER_DEFAULT_PLATFORM=linux/amd64` 執行 Compose.

   內建的 compose 檔案使用具名 Docker 儲存卷來儲存持久化資料。若將其替換為主機綁定掛載，
   請先建立主機目錄，並確保容器使用者（特別是 ClickHouse 與
   ClickHouse Keeper 資料目錄）對其具有寫入權限。

4. 透過 <http://localhost:8080> 存取伺服器

**服務端點：**
- Tuist Server：<http://localhost:8080>
- Kura 快取 (HTTP + REAPI gRPC 共用單一連接埠)：<http://localhost:4000>
- MinIO Console：<http://localhost:9003> (憑證：`tuist` / `tuist_dev_password`)
- MinIO API：<http://localhost:9002>
- pgweb (PostgreSQL UI)：<http://localhost:8081>
- Prometheus Metrics：<http://localhost:9091/metrics>
- ClickHouse HTTP：<http://localhost:8124>

**常用指令：**

檢查服務狀態：
```bash
docker compose ps
# or: podman compose ps
```

檢視日誌：
```bash
docker compose logs -f tuist
```

停止服務：
```bash
docker compose down
```

重設所有內容 (刪除所有資料)：
```bash
docker compose down -v
```

**設定檔：**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - 完整的 Docker Compose 設定
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - ClickHouse 設定
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - ClickHouse Keeper 設定
- [.env.example](/server/self-host/.env.example) - 環境變數範例檔

## 使用 Helm 的 Kubernetes {#kubernetes-with-helm}

Tuist 提供官方的 Helm chart 用於部署至 Kubernetes。此 chart 將 Tuist server 與內建的基礎架構相依性打包在一起，你可以視需要將其替換為外部提供者。對於快取功能，請使用其專屬的 chart 部署 Kura 節點，並透過 `server.cacheEndpointUrl` 將 server 指向它們，如<.localized_link href="/guides/features/cache/self-hosting">自建快取指南</.localized_link>所述。此 chart 不再部署舊版快取服務；升級時請從你的 values 中移除任何 `cache:` 區塊。

### 安裝 Chart {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

若要鎖定特定的 chart 版本：

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### 授權 {#helm-license}

`server.license.key` 值同時接受標準授權金鑰，以及在斷網安裝環境下使用的 Base64 編碼授權憑證；server 會自動偵測其類型。

使用 `--set` 傳遞授權適用於快速安裝。如果你將 values 存放在版本控制系統中，請將授權存放在 Helm 之外管理的 Kubernetes Secret 中，例如使用 Vault、Sealed Secrets 或 SOPS，並將 chart 指向該 Secret：

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

`existingSecretKeys.key` 下的項目會指定你的 Secret 中存放授權值的欄位名稱，該值可以是授權金鑰，或是在斷網安裝環境下使用的 Base64 編碼授權憑證。`existingSecretKeys` 下的每個項目預設為 chart 本身的鍵名，因此請將你的 Secret 中未包含的項目設定為空字串，如上述的 `certificateBase64` 所示。否則，pod 會參考不存在的鍵而無法啟動。請在安裝或升級 chart 前，於 release namespace 中建立該 Secret。

僅透過單一來源設定授權：`server.license.key` 或 `server.license.existingSecret`。若未設定任何來源或同時使用多種來源，chart 將無法轉譯。透過 `server.extraEnv` 傳遞的授權不被視為來源，因此請改用 `existingSecret`。

### 基礎架構相依性 {#helm-infrastructure-dependencies}

此 chart 管理三種基礎架構相依性：`postgresql`, `clickhouse` 與 `objectStorage`。各項預設為 **內建** 模式，表示 chart 會將它們部署在叢集內部。若要改為指向你自有的外部執行個體，請將相依性的 `mode` 設定為 `external`，並在 `values.yaml` 中填入連線詳細資訊。例如，若要使用外部 PostgreSQL 資料庫：

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    host: your-db-host
    port: 5432
    database: tuist
    username: tuist
    password: your-password
```

如果你在 Helm 之外管理 PostgreSQL 憑證，請將 chart 指向現有的
Kubernetes Secret：

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    port: 5432
    database: tuist
    existingSecret: tuist-postgresql
    existingSecretKeys:
      host: host
      username: username
      password: password
```

chart 會從 Secret 讀取 host、username 和 password，並透過 Kubernetes 環境變數替換組合出
`DATABASE_URL`，因此 password 不會
被轉譯至 Helm manifest 中。Secret 的 password 值應符合 URL 安全規範，
因為它會被插入至資料庫 URL 中。

相同的模式也適用於 `clickhouse` 和 `objectStorage`。請參閱 chart 的 `values.yaml` 中各區段下的 `external` 區塊，以了解完整的可設定欄位。

### 共用排程與標籤 {#helm-shared-scheduling-and-labels}

此 chart 在 `global` 下公開一組共用的 pod 設定，讓維運人員可以調整部署以適應其叢集，而無需為每個工作負載重複設定相同的值：

```yaml
global:
  podLabels:
    environment: production
  imagePullSecrets:
    - name: ghcr-pull-secret
  nodeSelector:
    nodepool: apps
  tolerations:
    - key: dedicated
      operator: Equal
      value: apps
      effect: NoSchedule
```

在以下情況使用這些設定：

- 為每個 pod 新增叢集專屬標籤
- 從私人 registry 提取鏡像映像
- 指定專屬節點集區
- 允許 pod 排程至保留給 Tuist 工作負載的 tainted 節點

### 工作負載身分與服務帳戶 {#helm-workload-identity}

此 chart 會依應用程式工作負載範圍設定服務帳戶，讓你僅在必要時授予身分：

- `server.serviceAccount` 適用於 Tuist server 部署與遷移工作

例如，當 server 在 EKS 上使用外部 S3 儲存貯體時，你可以為 server 工作負載啟用 IRSA，而無需將相同的 IAM 角色附加至內建資料庫：

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### 相容性覆寫 {#helm-compatibility-overrides}

此 chart 將儲存空間與 mesh 專屬的微調設定為選用，以確保預設值具備可攜性：

```yaml
clickhouse:
  embedded:
    service:
      nativePort: 9100
    systemLogs:
      ttlDays: 7
      supersededTables: delete
      level: warning
```

僅在叢集需要時使用這些覆寫：

- `clickhouse.embedded.service.nativePort` 預設為 ClickHouse 的標準 `9000` 原生服務連接埠，當 service mesh 或平台保留區與該連接埠衝突時可以變更。
- `clickhouse.embedded.systemLogs.ttlDays` 預設為空，讓 ClickHouse 對內建內部日誌表（如 `system.text_log`、, `system.query_log`, `system.trace_log`, `system.metric_log` 和 `system.part_log`）保持無限制保留。設定此值會一次性取代這些表，因此請搭配 `supersededTables: delete` 使用 - 請參閱<.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">限制營運日誌保留期</.localized_link>.
- `clickhouse.embedded.systemLogs.level` 預設為內建 ClickHouse server 記錄器與 `system.text_log` 的 `information`。與 `ttlDays` 不同，它不屬於任何表定義的一部分，因此變更它不會取代任何表。
- `clickhouse.embedded.systemLogs.supersededTables` 預設為 `ignore`，並決定當 ClickHouse 取代系統日誌表時，其留下的 `<name>_N` 表會發生什麼情況。將其設定為 `delete` 可在每次 `helm upgrade` 時刪除它們.
- 對 `ttlDays` 和 `level` 的編輯會在 ClickHouse pod 下次重新啟動時生效，因為兩者皆為 `subPath` 掛接，且 chart 在其 ConfigMap 變更時不會滾動更新 StatefulSet。

### 可觀測性 {#helm-observability}

此 Helm Chart 包含可選的可觀測性堆疊 (OpenTelemetry Collector、Prometheus、Grafana、Loki 和 Tempo)。此功能 **預設為停用**. 若要在你的 `values.yaml` 中啟用它:

```yaml
# values.yaml
observability:
  enabled: true
```

啟用後，Grafana 將提供預先設定好的日誌、追蹤和指標下鑽分析功能。若使用外部可觀測性系統，請保持停用此功能，並透過 `server.extraEnv` 設定端點:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### 參數參考 {#helm-values-reference}

如需完整的可設定參數清單，請參閱 Chart 的 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## 部署 {#deployment}

官方 Tuist Docker 映像檔可於以下位置取得：
```
ghcr.io/tuist/tuist
```

發布的映像檔內建了用於處理 `.xcactivitylog` 封存檔的 Linux 建置處理功能，因此自行託管的部署無需執行任何額外服務即可處理建置，`ProcessBuildWorker` Oban 作業會在每個伺服器 Pod 的處理程序中執行。如果你想將建置處理卸載至專屬的 ReplicaSet (例如，獨立於 Web 層擴展解析吞吐量)，請在 Helm Chart 中設定 `processor.enabled: true`：該 Chart 會將相同的映像檔部署為僅消費佇列的消費者 (`TUIST_PROCESSOR_MODE=true`)。請參閱 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) 以了解完整的設定選項。

> [!NOTE]
> `.xcresult` 解析依賴 Xcode 的 `xcresulttool`，因此只能在 macOS 上執行。CLI 會為自行託管的部署透明地處理此問題：`tuist test` 預設為 **本機** 針對任何非 `tuist.dev` 伺服器的處理模式，在開發者機器上解析 xcresult (該機器已具備建置所需的 Xcode) 並上傳結構化結果。測試結果無需任何額外基礎架構即可被匯入。

### 拉取 Docker 映像檔 {#pulling-the-docker-image}

你可以執行以下指令來取得映像檔：

```bash
docker pull ghcr.io/tuist/tuist:latest
```

此映像檔同時發布了 `linux/amd64` 和 `linux/arm64` 版本，因此 Docker 會自動為主機選取原生的 Linux 架構。

或拉取特定版本：
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### 部署 Docker 映像檔 {#deploying-the-docker-image}

Docker 映像檔的部署流程會根據你選擇的雲端供應商和組織的持續部署方式而有所不同。由於大多數雲端解決方案和工具 (例如 [Kubernetes](https://kubernetes.io/)) 都將 Docker 映像檔作為基本單元，本節中的範例應該能很好地與你現有的設定契合。

> [!WARNING]
> 如果你的部署管線需要驗證伺服器是否已啟動並運行，你可以向 `/ready` 傳送 `GET` HTTP 請求，並斷言回應中包含 `200` 狀態碼。


#### Fly {#fly}

若要在 [Fly](https://fly.io/)上部署應用程式，你需要一個 `fly.toml` 設定檔。建議在你的持續部署 (CD) 管線中動態產生它。以下是供你參考的範例：

```toml
app = "tuist"
primary_region = "fra"
kill_signal = "SIGINT"
kill_timeout = "5s"

[experimental]
  auto_rollback = true

[env]
  # Your environment configuration goes here
  # Or exposed through Fly secrets

[processes]
  app = "/usr/local/bin/hivemind /app/Procfile"

[[services]]
  protocol = "tcp"
  internal_port = 8080
  auto_stop_machines = false
  auto_start_machines = false
  processes = ["app"]
  http_options = { h2_backend = true }

  [[services.ports]]
    port = 80
    handlers = ["http"]
    force_https = true

  [[services.ports]]
    port = 443
    handlers = ["tls", "http"]
  [services.concurrency]
    type = "connections"
    hard_limit = 100
    soft_limit = 80

  [[services.http_checks]]
    interval = 10000
    grace_period = "10s"
    method = "get"
    path = "/ready"
    protocol = "http"
    timeout = 2000
    tls_skip_verify = false
    [services.http_checks.headers]

[[statics]]
  guest_path = "/app/public"
  url_prefix = "/"
```

接著，你可以執行 `fly launch --local-only --no-deploy` 來啟動應用程式。在後續的部署中，你需要執行 `fly deploy --local-only`，而不是執行 `fly launch --local-only`。Fly.io 不允許拉取私有的 Docker 映像檔，這就是我們需要使用 `--local-only` 標誌的原因。


## Prometheus 指標 {#prometheus-metrics}

Tuist 在 `/metrics` 公開 Prometheus 指標，以協助你監控自行託管的執行個體。這些指標包括：

### Finch HTTP 用戶端指標 {#finch-metrics}

Tuist 使用 [Finch](https://github.com/sneako/finch) 作為其 HTTP 用戶端，並公開有關 HTTP 請求的詳細指標：

#### 請求指標
- `tuist_prom_ex_finch_request_count_total` - Finch 請求總數 (計數器)
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - HTTP 請求持續時間 (直方圖)
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - 區間：10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s
- `tuist_prom_ex_finch_request_exception_count_total` - Finch 請求例外總數 (計數器)
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### 連線池佇列指標
- `tuist_prom_ex_finch_queue_duration_milliseconds` - 在連線池佇列中等待的時間 (直方圖)
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `pool`
  - 區間：1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - 連線在使用前處於閒置狀態的時間 (直方圖)
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `pool`
  - 區間：10ms, 50ms, 100ms, 250ms, 500ms, 1s, 5s, 10s
- `tuist_prom_ex_finch_queue_exception_count_total` - Finch 佇列例外總數 (計數器)
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### 連線指標
- `tuist_prom_ex_finch_connect_duration_milliseconds` - 建立連線所花費的時間 (直方圖)
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `error`
  - 區間：10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s
- `tuist_prom_ex_finch_connect_count_total` - 連線嘗試總數 (計數器)
  - 標籤：`finch_name`, `scheme`, `host`, `port`

#### 傳送指標
- `tuist_prom_ex_finch_send_duration_milliseconds` - 傳送請求所花費的時間 (直方圖)
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 區間：1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - 連線在傳送前處於閒置狀態的時間 (直方圖)
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 區間：1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms

所有直方圖指標皆提供 `_bucket`, `_sum` 與 `_count` 變體，以供詳細分析。

### 其他指標

除了 Finch 指標外，Tuist 還提供以下指標：
- BEAM 虛擬機器效能
- 自訂業務邏輯指標 (儲存空間、帳號、專案等)
- 資料庫效能 (使用 Tuist 託管基礎架構時)

## 維運 {#operations}

Tuist 在 `/ops/` 下提供一組實用工具，可用於管理你的執行個體。

> [!WARNING]
> **授權**
>
> 只有電子郵件網域符合 `TUIST_OPERATOR_EMAIL_DOMAIN` 的使用者才能存取 `/ops/` 端點。如果未設定此變數，則無人可以存取。請將其設定為你擁有控制權的網域。
>
> 使用者還必須證明其對電子郵件地址的控制權：方法包括點擊確認或重設密碼電子郵件中的連結、使用 Google、GitHub 或 Apple 登入，或是輸入一次性代碼或出示代理登入的已驗證電子郵件。在沒有郵件提供者的情況下預設為自動確認的帳號，在完成上述操作前不符合資格。帳號建立後，只有在地址屬於 `TUIST_OPERATOR_EMAIL_DOMAIN` 時才會記錄證明，因此在設定或變更此變數後，尚未在該網域下證明其地址的運維人員必須重新證明。透過其中一個提供者登入或透過代理登入建立的帳號，從建立時即帶有證明。在沒有郵件提供者的情況下，使用密碼註冊的帳號無法連結這些提供者，因此請透過 Google、GitHub 或 Apple 登入來建立運維人員帳號，或設定郵件提供者。
>
> 在此檢查機制存在之前建立的帳號尚未記錄該證明，因此現有的運維人員在重設密碼或使用其中一個提供者登入一次後，即可重新取得存取權。
>
> 當營運者網域中缺乏該證明的帳號首次以此方式證明其地址時，Tuist 會移除其密碼、通行金鑰以及與組織單一登入提供者的連結，並將其從瀏覽器和 CLI 登出，因為註冊該地址的人可能並非真正的擁有者。對此類帳號進行密碼重設也會執行相同的操作，僅除外設定新密碼的部分。帳號上設定的驗證器應用程式會予以保留；若該驗證器並非屬於擁有者，請代為移除。營運者網域外已確認的帳號會保留其憑證。擁有者可繼續透過提供者登入，或透過重設來設定新密碼。
>
> 透過 SCIM 佈建建立或重新命名的帳號，在擁有者提供證明前，皆不具備任何證明。


- **錯誤 (`/ops/errors`):** 您可以查看應用程式中發生的未預期錯誤。這對於除錯與釐清問題原因非常有幫助；若您遇到問題，我們可能會請您與我們分享這些資訊。
- **儀表板 (`/ops/dashboard`):** 您可以查看提供應用程式效能與運行狀況詳細資訊的儀表板（例如記憶體使用量、執行中的處理程序、請求數量）。此儀表板能協助您了解目前使用的硬體是否足以應付系統負載。
