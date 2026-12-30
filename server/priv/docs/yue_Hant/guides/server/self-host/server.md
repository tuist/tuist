---
{
  "title": "Server",
  "titleTemplate": ":title | 自行託管 | Server | 指南 | Tuist",
  "description": "了解如何喺你嘅基礎設施上部署 Tuist 伺服器。"
}
---
# Server {#server}

我哋為需要對基礎設施有更多控制權嘅機構提供 Tuist 伺服器嘅自行託管版本。呢個版本允許你喺自己嘅基礎設施上託管 Tuist，確保你嘅數據保持安全同私密。

> [!WARNING]
> **需要授權**
>
> 自行託管 Tuist 需要合法有效嘅付費授權。Tuist 嘅本地部署版本僅供 Enterprise 計劃嘅機構使用。如果你對呢個版本有興趣，請聯絡 [contact@tuist.dev](mailto:contact@tuist.dev).

## 發佈節奏 {#release-cadence}

Tuist 伺服器同 Kura 快取伺服器透過三個 GHCR 映像頻道發佈： **canary** (每次提交到 `main`), **release candidate** (每週一發佈，測試一週)，以及 **stable** (下週一升級)。只有穩定版會移動 `:latest` 標籤並作為預設解析；canary 同 release candidate 係 GitHub 預發佈版本，你需要固定佢哋嘅標籤先會使用。Server 同 Kura 跟住同一個每週列車，與 <.localized_link href="/cli/release/channels">Tuist CLI 嘅發佈時間表</.localized_link> 保持同步。.

我哋遵循 [語義化版本](https://semver.org/) 以確保可預測嘅版本同兼容性。主版本號用於標記 Tuist 伺服器中嘅破壞性變更，呢啲變更需要與自行託管用戶協調；你唔應該預期我哋會使用佢，萬一需要，請放心，我哋會同你一齊確保過渡順利。

請參閱<.localized_link href="/guides/server/self-host/release/channels">發佈頻道</.localized_link>頁面，了解每個頻道係如何發佈、如何喺你嘅部署中固定某個版本，以及建議嘅策略，即係保持生產環境使用緩慢更新嘅穩定版本線，同時讓預發佈環境測試即將到來嘅版本。

## 瀏覽器工作階段升級 {#browser-session-upgrade}

瀏覽器工作階段喺七日内冇經過驗證嘅頁面請求或 LiveView 互動就會過期，並且最遲喺驗證後 30 日過期。「記住我」會恢復相同嘅伺服器端工作階段，並且唔會延長任何一個期限。活動每分鐘檢查點一次，因此閒置嘅工作階段可能會提早最多 59 秒過期。WebSocket 心跳、自動重新連接同背景更新唔會續期活動。呢啲期限唔會改變機器憑證或 API 權杖嘅生命週期。

喺啟動升級後嘅應用程式程序之前，執行新增嘅 `users_tokens` 遷移。現有嘅資料列唔會回填：佢哋嘅建立時間限制咗非活動時間同絕對過期時間，並且佢哋必須重新驗證先可以存取強制 SSO 嘅機構。回呼嘅提供者、發行者或已驗證嘅 Workspace，以及自訂 SSO 連接都儲存喺伺服器端，並與機構目前嘅設定進行比較。已連結嘅帳戶唔係工作階段驗證嘅證明。

喺將政策視為強制執行之前，升級每個提供服務嘅 Web 副本。較舊嘅二進制文件仍然可以接受佢哋以前嘅 60 日工作階段，並且唔會強制執行新嘅 LiveView 邊界；混合版本係結構描述相容嘅，但唔係政策等效嘅。預期用戶需要重新登入。回滾到較舊嘅二進制文件會削弱呢啲控制；如果必須回滾結構描述，請喺刪除新欄位之前停止所有讀取新欄位嘅二進制文件。切勿延長舊工作階段或推斷來源以避免重新驗證。

## 驗證器應用程式 MFA {#authenticator-app-mfa}

伺服器內建原生驗證器 App (TOTP) 兩步驗證。打開頭像選單並選擇 **個人設定 → 安全性 → 啟用 2FA**. 呢個功能唔需要任何啟用 flag、託管服務依賴或者身份供應商憑證：只需要 PostgreSQL、以下嘅 migration、TOTP 驗證器，同埋所有服務副本共享嘅穩定加密金鑰（`TUIST_SECRET_KEY_ENCRYPTION`，fallback 為 `TUIST_SECRET_KEY_BASE`）。請確保伺服器同驗證器嘅時鐘同步。MFA 驗證同埋佢每五分鐘五次失敗密碼嘅共享配額會使用 PostgreSQL 嘅 row lock，而唔係 Redis。

設定需要喺過去五分鐘內登入，將設定金鑰輸入 TOTP 驗證器應用程式，並確認應用程式產生嘅代碼。系統會顯示十個一次性復原代碼，且只會顯示一次；請妥善保管。停用此驗證因素亦需要近期登入記錄，以及未使用嘅驗證器或復原代碼。更改驗證因素會撤銷其他瀏覽器工作階段。重設密碼唔會移除 MFA，但有一個例外：當有人首次驗證由 SCIM 佈建建立或重新命名嘅帳戶電郵地址時，Tuist 會移除之前登記嘅驗證器應用程式，因為組織可能已經代為登記。但如果帳戶擁有者已經認領該帳戶、透過已連結嘅登入方式返回、擁有其所屬組織信任登入網域中嘅電郵地址，或者擁有 `TUIST_OPERATOR_EMAIL_DOMAIN` 中嘅電郵地址，則會保留該應用程式。除咗上述情況，此實作唔會提供僅靠電郵或管理員權限嚟繞過遺失驗證因素嘅機制。

一旦註冊，每次新嘅瀏覽器登入——包括聯邦登入——喺接收工作階段或完成基於瀏覽器嘅 CLI/裝置授權之前，都需要原生第二因素。直接密碼同 Apple API 登入會拒絕已註冊嘅用戶，並指示佢哋使用瀏覽器登入。已註冊用戶嘅新電子郵件代理聲明需要經過 MFA 驗證嘅瀏覽器工作階段；僅限信箱嘅舊聲明會被拒絕。現有嘅 API 權杖、機器憑證、工作負載身份及其續訂規則保持不變。呢個係可選嘅每用戶支援，唔係全機構嘅 MFA 強制要求，亦唔係驗證身份提供者自己嘅 MFA 政策。機構 SSO 仍然需要正確設定嘅提供者/發行者，加上原生因素。

註冊、登入、使用恢復代碼或停用 MFA 唔需要電子郵件。因素變更通知係盡力而為；傳遞失敗唔會撤銷已完成嘅變更。

執行獨立嘅新增 `user_mfa`/`users_tokens.mfa_verified_at` 遷移，喺新二進制文件之前。TOTP 密鑰使用現有嘅 Vault 加密金鑰；請保留該金鑰及其備份。完成升級 **所有驗證服務副本，先允許 MFA 註冊**. 較舊嘅二進制文件可以繞過原生 MFA，因此佢哋唔係註冊後政策相容嘅回滾目標。刪除 MFA 結構描述會破壞註冊同恢復狀態；請先停止讀取器並保留加密備份。混合版本結構描述相容性唔係 MFA 或瀏覽器工作階段控制已強制執行嘅證據。

## OAuth 升級與回退邊界 {#oauth-upgrade-and-rollback-boundary}

移除 OAuth 實體快取需要對現有安裝進行分階段升級。喺部署停止 OAuth 快取失效嘅版本之前，請先部署具備權威讀取相容性嘅版本，來源為 [#14040](https://github.com/tuist/tuist/pull/14040) 至 **每個 OAuth 讀取器同寫入器**. 呢個相容性階段首次出現喺 **1.355** 版本線：`ghcr.io/tuist/tuist:1.355.0-rc.1` 包含咗佢；生產環境部署喺推廣後應該使用穩定嘅 `1.355.x` 版本。安裝喺 1.354 或更早版本嘅系統，必須完成呢個階段先可以升級到包含移除功能嘅後續版本。請保持 1.355 版本線僅作相容用途：唔好將失效移除功能回溯移植到入面。

原始相容性提交都可以用 `ghcr.io/tuist/tuist:sha-c8e54471a425` 取得。另一個映像只有在保留權威讀取嘅情況下 **同保留舊版失效功能** 先至適合用作相容性階段，前提係仲有舊版消費者存在。喺提供流量之前，請執行該階段嘅一般資料庫遷移，包括 refresh-token 查詢索引。

檢查每個環境中嘅所有 web 副本、背景工作排程、排程作業同獨立固定嘅處理器映像。等待相容性部署完成，並確認冇剩餘嘅快取讀取二進位檔案，然後先移除失效功能。喺自動升級期間，唔好讓浮動映像標籤跳過呢個階段。冇舊版消費者嘅全新安裝唔需要中間部署。

> [!WARNING]
> **保持權威讀取嘅回退目標**
>
> 移除失效功能後，一般嘅滾動回退必須針對 #14040 或其他權威讀取版本。即使所有無失效處理程序都已停止，保留嘅 OAuth 快取項目仍可能過時，而且重新啟動嘅快取讀取副本可以從同儕節點匯入佢哋。
>
> 進一步回退需要停止並排空 **所有** 無失效 OAuth 消費者，然後清除或替換 **每個** 保留嘅 Boruta 快取參與者，然後先啟動任何快取讀取消費者。防止保留嘅參與者重新加入。僅排空入口或僅重新啟動 web 副本係唔夠嘅；請与你嘅 Tuist 支援聯絡人協調呢項恢復工作，而唔係自動清除快取或回退資料庫遷移。

## 多副本叢集 {#multi-replica-clustering}

受支援嘅多副本 web 部署需要 Erlang 叢集來處理跨副本嘅 Phoenix PubSub 同 Oban PG 通知，而唔係作為驗證嘅權威。當 `server.cluster.enabled` 為 false 時，圖表會拒絕多個副本，包括可以擴展到超過一個副本嘅自動擴展器。以前接受嘅非叢集部署必須計劃呢次升級，而唔係繞過防護。喺更改成員資格之前，請完成 <.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">OAuth 升級序列</.localized_link>，包括移除失效功能。

使用你嘅秘密管理器喺 release namespace 中建立一個私密 cookie Secret，然後設定佢嘅名稱同金鑰：

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

Cookie 必須係高熵嘅，並由所有參與嘅 web 副本共享。切勿使用嵌入喺已發布映像中嘅 cookie：擁有分發 cookie 即授予喺其節點上遠程執行嘅權限。分發式版本啟動而家會拒絕缺少私密 `RELEASE_COOKIE` 或無效端口嘅情況，包括明確設定嘅 `RELEASE_DISTRIBUTION=name` 或 `sname` 而冇 DNS 發現。非圖表部署亦必須設定 `TUIST_CLUSTER_DNS_SERVICE`, `TUIST_CLUSTER_APP_NAME` 以及一致嘅 pod IP/節點名稱。發現目前使用 IPv4 A 記錄。

使用一般嘅伺服器連接 `helm upgrade` 時，將 `cookieExistingSecret` 留空會建立一個 cookie Secret，並喺後續升級中重用其當前值。離線 `helm template`、Argo CD 同其他冇即時 Secret 查詢嘅 GitOps 渲染器無法保留該生成值；佢哋必須使用由獨立管理嘅穩定 Secret 支援嘅 `cookieExistingSecret`。唔好隱式更改 cookie 金鑰來輪換活躍叢集。Cookie 輪換需要協調每個參與者嘅遷移/重新啟動；僅更新 Secret 唔會更新現有處理程序。

從映像內建 cookie 進行嘅首次部署會形成獨立嘅新/舊成員島，直到所有 web 副本都使用私密 Secret。為即時更新計劃一個遷移視窗。後續嘅滾動部署會形成混合版本叢集，因此請跨實際嘅新/舊版本驗證 PubSub、Oban 通知同同儕替換。呢啲通知唔係持久嘅交付保證。喺回退相容版本時，請保持權威讀取嘅回退映像並保留相同嘅私密 cookie。

僅允許受信任嘅伺服器同儕之間使用 EPMD (TCP 4369) 同設定嘅分發端口，切勿允許租戶工作負載或公共網絡使用。請驗證你環境中實際嘅入口/出口隔離；渲染 NetworkPolicy 並唔證明執行或後端可達性。持續負載下嘅雙副本金絲雀必須喺推廣前通過加入、滾動替換同故障/恢復測試。DNS 用於發現同儕，而唔係喺短暫失敗或部分應答時斷開健康節點嘅連接；真實嘅節點丟失同 OTP 分區預防仍然適用。libcluster 可能仍會為保留回調記錄成功嘅 "disconnected" 操作而唔關閉連接；請從節點上線/下線事件或 `Node.list()` 建立實際成員資格，而唔係僅憑該日誌行。

## 持續部署 {#continuous-deployment}

我哋建議將生產環境固定喺穩定嘅次版本線（例如 `ghcr.io/tuist/tuist:1.351`），咁日常升級就只會發布回溯移植嘅修復。穩定版本線喺 release-candidate 頻道浸泡一週後，會喺每週一 UTC 06:00 推廣；喺金絲雀或當前 release-candidate 標籤上嘅預發布環境可以喺問題到達用戶之前捕獲回退。請參閱 <.localized_link href="/guides/server/self-host/release/channels">發布頻道</.localized_link> 了解推薦嘅固定策略。

如果你寧願喺新功能穩定時直接吸收而唔更改 manifest，請固定 `:latest`。該標籤每週一早上移動一次，因此請相應安排你嘅部署視窗。以下係一個 GitHub Actions 工作流範例，佢會按該節奏檢查並部署最新嘅穩定映像：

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

## 網絡信任存取 {#network-trusted-access}

自行託管嘅安裝可以允許信任網絡上嘅開發者無需登入即可提交洞察、使用快取，或兩者兼備。儀表板同管理功能仍然需要驗證。

只啟用你需要嘅功能：

| 伺服器環境變數 | 允許無需登入 |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | 提交建置同測試洞察 |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | 讀寫快取嘅建置輸出 |

兩個設定都係 **預設關閉**, 獨立嘅，並適用於所有帳戶同專案嘅整個實例，包括私人專案。呢啲功能喺託管嘅 Tuist 上唔可用，亦唔會取代自行託管授權。

當未設定 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` 時，舊有嘅 `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` 名稱仍會作為相容性後備。

> [!WARNING]
> 請務必喺強制執行嘅辦公室網絡或 VPN 邊界後方先啟用呢啲設定。任何能夠存取已啟用端點嘅人都可以提交報告，或者喺啟用快取存取嘅情況下讀取同覆寫快取輸出。呢個情況會允許偽造遙測、快取中毒同容量耗盡。報告回應亦可能會揭露私人專案代號同建置系統。Tuist 唔會驗證 VPN 成員資格，亦唔會信任轉發嘅 IP 標頭作為成員資格證明。

### 設定實例 {#network-trusted-instance-configuration}

1. 使用防火牆或私人入口，將 Tuist 伺服器、每個 Kura HTTP/gRPC 監聽器同任何 Bazel BES 入口限制喺你嘅信任網絡內。
2. 喺升級客戶端之前，請升級每個伺服器同 Kura 副本。保持 Kura 驗證同 `KURA_AUTH_TUIST_URL` 及其控制平面憑證處於啟用狀態；停用佢會繞過呢啲限制。使用<.localized_link href="/guides/features/cache/self-hosting">自行託管快取指南</.localized_link>設定你嘅快取端點.
3. 喺每個相關嘅 Tuist 伺服器副本上設定所需嘅上述變數，然後重新啟動或重新部署佢哋。只有準確嘅值 `true` 先會啟用設定。儀表板冇切換開關或獨立嘅 Kura 旗標。

### 設定客戶端 {#network-trusted-client-configuration}

喺每個相容嘅客戶端上設定最終嘅自行託管伺服器 URL 同專案。當缺少憑證時，客戶端會自動探索啟用咗邊啲功能；唔需要客戶端選擇加入。探索唔會跟隨重新導向。現有憑證會繼續使用，而無效或重新整理失敗嘅憑證會導致錯誤，而唔係匿名後備。請重新登入或明確登出以恢復。

喺啟用洞察存取之前，請將所有共用憑證嘅工具升級至會保留損壞或被拒絕嘅憑證、拒絕無法讀取嘅憑證目錄，並從未簽署嘅報告中省略 Git 來源嘅版本。較舊嘅工具可能會刪除憑證並無意中允許匿名後備；僅升級伺服器無法修復呢個問題。如果伺服器缺乏探索支援或回滾到較舊嘅版本，客戶端必須進行驗證。舊有嘅 `TUIST_NETWORK_TRUSTED_PUBLISHING` 客戶端設定已唔再適用。

- **洞察：** 僅提交已完成嘅 Xcode、Gradle、Elixir/Mix 同 Bazel 報告，唔包括封存、附件、覆蓋率、分片規劃或現有報告存取。參與者聲明未經證實；未簽署嘅遙測唔會驅動受信任嘅測試證據或自動化。請參閱 <.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, <.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link> 同 <.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link> 指南以了解客戶端設定同私隱詳情。
- **快取：** 支援 CLI 編譯/模組快取、Bazel 快取同 Gradle 任務快取。快取清除同遠端資產下載仍然需要憑證。唔支援嘅客戶端必須繼續驗證。
- **Bazel：** 報告需要明確嘅 `TUIST_BAZEL_BES_BACKEND` 同相容嘅 Kura。快取同報告選項係獨立啟用嘅。變更憑證或任一設定後，請重新執行 `tuist bazel setup`；對於編譯快取設定變更，請重新執行 `tuist cache config`。

報告請求限制為 8 MB、每分鐘 60 個請求同每個專案每日 10,000 個請求。報告亦受限於佢哋容納嘅項目數量，例如 20,000 個任務或測試案例，以及整體嘅 JSON 結構。大型儲存庫可以使用 `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` 提高呢啲限制，最高可達伺服器嘅 50 MB 請求限制，並使用 `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` 將每個項目同結構限制相乘。超過限制嘅報告會以 HTTP 413 回應。提高限制會允許信任網絡上嘅任何人發送按比例更大嘅請求，因此請保持入口主體限制一致。為具有多個副本嘅部署配置共用 Valkey 配額；否則限制係以每個處理程序為單位。如果設定嘅共用配額後端唔可用，未簽署嘅報告會被拒絕。亦請新增入口連線、主體同速率限制。

### 停用網絡信任存取 {#disable-network-trusted-publishing}

將相關變數設定為 `false`，然後重新啟動 **每個相關嘅伺服器副本**. 舊副本可以繼續接受無憑證請求，直到被替換為止。喺最後一個副本切換後 60 秒內，新請求嘅快取存取會停止；傳輸中嘅傳輸唔會被取消。如果需要立即撤銷，請先喺入口封鎖流量。現有報告保留其通常嘅可見性同保留期，而經過驗證嘅客戶端會繼續運作。

## 執行環境需求 {#runtime-requirements}

本節概述咗喺你嘅基礎設施上託管 Tuist 伺服器嘅需求。

### 相容性矩陣 {#compatibility-matrix}

Tuist 伺服器已經過測試，並相容以下最低版本：

| 元件 | 最低版本 | 備註 |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse | {{minimum_supported_clickhouse_version}} | 分析功能所需 |

### 運行 Docker 虛擬化映像檔 {#running-dockervirtualized-images}

我哋將伺服器以 [Docker](https://www.docker.com/) 映像檔形式透過 [GitHub Container Registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

要運行佢，你嘅基礎設施必須支援運行 Docker 映像檔。請注意，大部分基礎設施供應商都支援呢個功能，因為佢已經成為喺生產環境中分發同運行軟件嘅標準容器。

### Postgres 資料庫 {#postgres-database}

除咗運行 Docker 映像檔，你仲需要一個 [Postgres 資料庫](https://www.postgresql.org/) 嚟儲存關聯式資料。大部分基礎設施供應商都喺佢哋嘅服務中包含 Postgres 資料庫（例如： [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **遷移**
>
> Docker 映像檔嘅進入點會喺啟動服務前，自動運行任何擱置嘅結構描述遷移。


### ClickHouse 資料庫 {#clickhouse-database}

Tuist 使用 [ClickHouse](https://clickhouse.com/) 嚟儲存同查詢大量分析資料。ClickHouse 係 **必需** 嘅功能（例如建置洞察）。你可以選擇自行託管 ClickHouse 或使用佢哋嘅託管服務。

> [!NOTE]
> **遷移**
>
> Docker 映像檔嘅進入點會喺啟動服務前，自動運行任何擱置嘅 ClickHouse 結構描述遷移。

內置嘅 Docker Compose 同 Helm 嵌入式 ClickHouse 設定會將 ClickHouse 文字日誌級別從映像檔預設嘅 `trace` 降低到 `information`，呢個係 `system.text_log` 大部分容量嘅來源。兩者亦可以限制 ClickHouse 自身嘅 `system.*` 運作日誌表，呢啲表否則係無限制嘅，但預設係關閉嘅 — 請參閱下文。外部 ClickHouse 部署應該直接喺佢哋嘅 ClickHouse 服務中設定呢啲運作日誌。

#### ClickHouse 複製拓撲 {#clickhouse-replication-topology}

Tuist 背後嘅多副本 ClickHouse 僅支援 ClickHouse Cloud。自行管理嘅 ClickHouse 係單副本。

匯入遷移會產生一個普通嘅 `MergeTree` 引擎。喺 Cloud 上，佢會透明噉變成 `SharedMergeTree`，因此寫入會落喺共享物件儲存，任何副本數量都得。喺自行管理嘅 ClickHouse 中，`MergeTree` 只會寫入一個副本嘅本機磁碟；多副本設定要麼會靜默將匯入拆分到唔同副本，要麼會拒絕 CREATE 並報 `UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.`，具體取決於連接用戶嘅 `database_replicated_allow_only_replicated_engine` 設定。

喺自行管理嘅 ClickHouse 上運行一個分片同一個副本，並定期備份 ClickHouse 資料目錄。如果節點丟失，冇第二個副本可以回退。

#### 限制運作日誌保留期 {#capping-operational-log-retention}

保留期可套用於 `system.text_log`, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, `system.asynchronous_metric_log` 同 `system.part_log`.

喺已經有資料嘅實例上開啟呢個功能係一次性、單向嘅步驟，呢個就係點解兩個套件都唔會幫你做。任何保留窗口都會令呢啲表定義唔再符合佢哋嘅設定，所以 ClickHouse 會將每個表重新命名並移開，然後啟動一個新表，正如下面 [已取代嘅日誌表](#superseded-log-tables)。留下嘅舊版本包含迄今累積嘅所有內容，並且冇自己嘅保留期，所以除非你喺同一步驟中回收佢，否則佢會永遠留喺磁碟上，而新窗口只會限制從那時起寫入嘅列。請同時啟用兩者：

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

嗰個單一嘅 `helm upgrade` 係自包含嘅，因為將 `ttlDays` 從空白改為設定會加入直接掛載並滾動 ClickHouse pod：佢會重新啟動、取代啲表，然後升級後嘅 Job 就會刪除佢哋。請使用 `helm upgrade --wait` 部署，以便喺 Job 運行前滾動 pod；否則啲舊版本會喺佢檢查之後先出現，而下一個 `helm upgrade` 就會改為回收佢哋。

使用 Docker Compose 時，請取消註解 `docker-compose.yml` 中 `clickhouse` 服務嘅 `clickhouse-log-ttl.xml` 磁碟區，並喺 `.env` 設定兩個變數:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

空間回收後，你就可以刪除 `supersededTables`/將 `CLICKHOUSE_SUPERSEDED_LOG_TABLES` 改返做 `ignore`，咁之後升級 ClickHouse 時就唔會自動丟棄歷史記錄。

#### 已取代嘅日誌表 {#superseded-log-tables}

ClickHouse 啟動時會檢查每個系統日誌表是否仍然符合其設定。如果唔符合，佢會將現有表重新命名為 `system.<name>_0`，然後係 `_1`, `_2`，如此類推，並建立一個新表。當你更改保留期限，或者任何更改系統日誌 schema 嘅 ClickHouse 升級時，都會發生呢個情況。

重新命名表唔會複製其數據，因此唔會消耗額外磁碟空間。已取代嘅表之後會點樣處理，取決於佢來源嘅表，因為佢會保留被取代時現役表所擁有嘅任何保留設定。你第一次啟用保留功能時，被取代嘅表冇任何保留設定，所以佢會保存迄今為止累積嘅所有歷史記錄並無限期保留。之後更改期限會取代已經帶有 TTL 嘅表，所以呢啲記錄會自動過期並留下一個空表。ClickHouse 永遠唔會刪除表本身，所以喺長期運行嘅實例上，佢哋最終都會累積。

預設情況下會保留已取代嘅表，確保升級時絕唔會自動丟棄運行歷史記錄。將策略設定為 `delete` 以改為刪除佢哋，呢個操作會喺 `docker compose up` 同每次 `helm upgrade` 時發生:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

使用 Helm chart 時，將相同策略設定為 value：

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

刪除已取代嘅表可以回收其磁碟空間。現役表永遠唔會被改動，自佢被取代後寫入嘅列亦唔會受影響。

若要喺唔更改策略嘅情況下一次性回收空間，請手動刪除呢啲表：

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

`system` 數據庫使用 `Atomic` 引擎，佢會將普通嘅 `DROP TABLE` 延遲 `database_atomic_delay_before_drop_table_sec`（預設為八分鐘）。`SYNC` 會立即移除數據，當你因為磁碟已滿而刪除呢啲表時，呢個就係你想要嘅效果。


### 儲存 {#storage}

你仲需要一個解決方案嚟儲存檔案（例如 framework 同 library 二進制檔）。Tuist server 支援 S3 相容儲存同 Azure Blob Storage，用嚟儲存 server 擁有嘅構建產物。

> [!TIP]
> **優化快取**
>
> 如果你嘅主要目標係減少快取延遲，你可能唔需要自行託管成個 server。你可以喺靠近你嘅 CI 或開發者網絡嘅地方部署自行託管嘅 Kura 節點，並將佢哋連接至託管嘅 Tuist server 或你自行託管嘅 server。
>
> 請參閱<.localized_link href="/guides/cache/self-host">自行託管快取指南</.localized_link>.


### 自行託管 Kura 節點 {#self-hosted-cache-nodes}

若要將自行託管嘅 Kura 節點同自行託管嘅 Tuist server 配合使用：

1. 喺 Tuist server 設定 `KURA_CONTROL_PLANE_CLIENT_ID` 同 `KURA_CONTROL_PLANE_CLIENT_SECRET`。Client ID **必須係 UUID**. 使用<.localized_link href="/guides/cache/self-host#control-plane-client">自行託管快取指南</.localized_link>中嘅指令生成 UUID 同隨機 secret，並將佢哋儲存喺你嘅部署 secrets 中。
2. 按照<.localized_link href="/guides/cache/self-host">自行託管快取指南</.localized_link>部署 Kura 節點，使用相同嘅 control-plane 憑證。
3. 為每個 Kura 節點設定 `KURA_REGISTRATION_URL` 同 `KURA_ADVERTISED_HTTP_URL`。註冊心跳會話俾 server 知，佢可以向 CLI 廣播邊啲準備好嘅、面向客戶端嘅 Kura endpoints。

## 設定 {#configuration}

服務嘅設定係喺運行時透過環境變數完成。鑑於呢啲變數嘅敏感性，我哋建議將佢哋加密並儲存喺安全嘅密碼管理解決方案中。請放心，Tuist 會極度謹慎咁處理呢啲變數，確保佢哋永遠唔會顯示喺日誌中。

> [!NOTE]
> **啟動檢查**
>
> 啟動時會驗證必要嘅變數。如果有任何遺漏，啟動將會失敗，錯誤訊息會詳細列出缺失嘅變數。


### 組織分析 {#organization-context}

自託管伺服器預設會停用組織分析。請設定 `TUIST_ORGANIZATION_CONTEXT_ENABLED=1` 並重新啟動伺服器同 workers，以便喺本機計算每日數量。獲授權嘅 agents 可以透過 [`get_organization_context` MCP 工具](/guides/features/agentic-coding/mcp).

每日 UTC 04:17，背景作業會從 ClickHouse 讀取過去七日嘅 CI 測試同 Xcode build 活動，並替換 PostgreSQL 中嘅快照。Context 會喺首次刷新後生效。Tuist 會忽略超過 48 小時嘅快照。

### 授權設定 {#license-configuration}

作為本地部署用戶，你會收到一個授權，你需要將其公開為環境變數。該授權用於驗證部署並確保服務喺協議條款內運行。

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | 簽署服務級別協議後提供嘅授權。接受標準授權金鑰或喺空氣隔離環境中使用嘅 base64 編碼憑證，呢類環境中 server 無法聯絡外部服務。 | 是 | | `******` |

> [!WARNING]
> **到期日**
>
> 授權有到期日。如果授權喺 30 日內到期，用戶使用同伺服器互動嘅 Tuist 指令時會收到警告。如果你有興趣續期授權，請聯絡 [contact@tuist.dev](mailto:contact@tuist.dev).


### 基礎環境設定 {#base-environment-configuration}

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | 從互聯網存取實例嘅基礎 URL | 是 | | <https://tuist.dev> |
| `TUIST_SECRET_KEY_BASE` | 用於加密資訊（例如 cookie 中嘅 session）嘅密鑰 | 是 | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | 用於產生雜湊密碼嘅 Pepper | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | 用於產生隨機 token 嘅密鑰 | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | 之前嘅 `TUIST_SECRET_KEY_TOKENS`，仍可驗證輪替前發出嘅 token。當佢哋過期（30 日）後請移除 | 否 | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | 當上一個金鑰停止驗證除 refresh token 以外嘅其他內容時。如果舊金鑰洩漏，請將時間設定為最後一部使用舊設定嘅伺服器停止運作後 24 小時。 | 否 | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | 用於敏感資料 AES-GCM 加密嘅密鑰。超過 32 位元組嘅值會被截斷至首 32 位元組；建議使用 `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | 否 | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | 以逗號分隔嘅 `id:base64` 加密密鑰，每個 32 位元組 (`openssl rand -base64 32`)。第一個用於加密新資料；其餘密鑰同 `TUIST_SECRET_KEY_ENCRYPTION` (id `V1`) 仍然可以解密現有資料。使用 `bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` 將現有資料遷移到當前密鑰 | 否 | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | 當加密新資料嘅密鑰唔應該係 `TUIST_SECRET_KEY_ENCRYPTION_KEYS` 嘅第一個時，該密鑰嘅 Id | 否 | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | 一個或多個 RSA 私鑰（2048 位元或以上），以 PEM 格式連接，讓機構可以使用 `private_key_jwt` 而非 client secret 向 OAuth2 SSO 供應商驗證 Tuist。第一個密鑰用於簽署；每個密鑰都會發佈於 `/.well-known/sso-client-jwks.json`，並各自有對應嘅憑證位於 `/.well-known/sso-client-certificates/<kid>.pem`。若要輪替，請附加新密鑰，讓機構註冊，然後將其移至首位。如果冇呢個設定，機構就只能使用 client secret。 | 否 | | |
| `TUIST_USE_IPV6` | 設為 `1` 時，會將應用程式設定為使用 IPv6 位址 | 否 | `0` | `1`|
| `TUIST_LOG_LEVEL` | 應用程式使用嘅日誌層級 | 否 | `info` | [日誌層級](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | 你嘅 GitHub app slug，取自 `https://github.com/apps/<slug>`。安裝該 app 時必須提供。請參閱 <.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link> | 否 | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | 用於 GitHub app 嘅 base64 編碼私鑰，可解鎖額外功能，例如自動發佈 PR 留言 | 否 | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | 用於 GitHub app 嘅私鑰，可解鎖額外功能，例如自動發佈 PR 留言。 **建議改用 base64 編碼版本，以避免特殊字元引發問題** | 否 | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | 電郵地址以 `@<this-domain>` 結尾並證明擁有該地址控制權嘅用戶，可以存取 operations URLs (`/ops/*`)。如果未設定，任何人都無法存取。請參閱 [運維](#operations) | 否 | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | 顯示喺 dashboard navbar 嘅 badge 標籤，用於識別 server instance（例如版本號或 branch 名稱） | 否 | dev 環境嘅 Git branch | `v1.2.3` |
| `TUIST_WEB` | 啟用 web server endpoint | 否 | `1` | `1` 或 `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | 允許喺未登入嘅情況下提交 build 同 test insights。請參閱 [網絡信任存取](#network-trusted-access) 以了解設定同安全要求。 | 否 | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | 未登入情況下提交嘅 report 最大 body（壓縮或解壓縮後）。Server 嘅 50 MB 請求限制仍然適用。請參閱 [網絡信任存取](#network-trusted-access). | 否 | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | 將未登入情況下提交嘅 report 嘅 item 同 structure 限制相乘。請參閱 [網絡信任存取](#network-trusted-access). | 否 | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | 允許喺未登入嘅情況下進行 cache 讀寫。請參閱 [網絡信任存取](#network-trusted-access) 以了解設定同安全要求。 | 否 | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | 用於發送 traces 嘅 OpenTelemetry Collector gRPC endpoint | 否 | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | 用於推送 logs 嘅 Loki 兼容 endpoint 嘅 base URL（例如 Grafana Alloy 或 Loki） | 否 | | `http://localhost:3100` |

> [!WARNING]
> **透過 HTTPS 提供 app 服務**
>
> Session cookies 被標記為 `Secure`，因此瀏覽器會喺純 `http://` 連接時丟棄佢哋，導致用戶無法登入。請喺 server 前端終止 TLS（使用帶有內部 CA 證書嘅 reverse proxy 即可），並將 `TUIST_APP_URL` 設定為 `https://` URL，即使係內部或僅限 VPN 嘅部署都係咁。

#### Reverse proxy 背後嘅客戶端地址 {#client-addresses-behind-a-reverse-proxy}

Server 以客戶端地址作為登入同 API rate limits 嘅鍵值，並記錄請求。喺 reverse proxy 背後，佢會從 `X-Forwarded-For` 讀取該地址，並且只信任私人網絡（RFC 1918、carrier-grade NAT、loopback、link-local 或 IPv6 unique local addresses）上嘅 proxy 所寫入嘅內容：佢會提取 header 中最右邊嘅 public address，因此客戶端無法透過發送該 header 來選擇自己嘅地址。帶有 port 嘅條目（例如 `203.0.113.7:51234`）亦會被讀取。

如果 proxy 從 public address 連接到 server，server 會忽略該 header，每個請求都會被視為來自 proxy，因此所有客戶端共享同一個 rate-limit budget。請透過私人網絡將 proxy 連接到 server，以保持每個客戶端嘅限制。早期版本會從任何連接中獲取最左邊嘅 `X-Forwarded-For` 條目。

如果任何你唔信任嘅嘢可以透過該私人網絡到達 server（例如 Kubernetes cluster 中嘅其他 workloads），佢哋可以自己發送呢啲 headers 並選擇自己嘅地址。將 `TUIST_TRUSTED_PROXIES` 設定為 proxies，作為以逗號分隔嘅地址、CIDR ranges 同 DNS names 列表，server 只會信任來自佢哋嘅 forwarding headers。DNS names 每五秒解析一次，因此選擇你嘅 ingress controller Pods 嘅 headless Service 可以喺 Pods 被替換時保持列表最新，例如 `TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`。來自任何其他 peer 嘅請求都會被視為來自該 peer。

一旦設定咗 `TUIST_TRUSTED_PROXIES`，解析為無地址嘅名稱將唔信任任何 proxy。佢唔會回退到信任每個私人 peer，因此透過 proxy 嘅每個請求都會被視為來自 proxy，所有客戶端共享同一個 rate-limit budget。Server 會每分鐘記錄一次錯誤，直到該情況結束。如果無法訪問 DNS server，server 會將名稱嘅最後地址保留最多五分鐘；如果答覆該名稱唔存在，server 會立即丟棄佢哋。喺啟動時，server 會等待最多三秒讓名稱解析，然後喺唔信任佢哋嘅情況下啟動並繼續重試。請喺設定該變數之前建立 Service。

### Database 設定 {#database-configuration}

以下環境變數用於設定 database 連接：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | 存取 Postgres 資料庫嘅 URL。請注意，URL 應該包含認證資訊 | 是 | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | Tuist 應用程式資料表使用嘅 PostgreSQL schema。當資料庫政策唔允許使用 `public` schema 時設定呢個值。Schema 名稱必須係無引號嘅 PostgreSQL 識別碼。 | 否 | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | 可選嘅 Postgres URL，只係由 `Tuist.Release.migrate` 使用。當 `DATABASE_URL` 指向權限較窄嘅執行時期角色時，請將呢個設定為擁有者角色嘅 URL。 | 否 | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | 執行時期 Postgres 角色，migration 完成後應該將應用程式資料表權限授予呢個角色。當網絡伺服器唔應該以 schema 擁有者身份連接時，請配合 `TUIST_MIGRATION_DATABASE_URL` 使用。 | 否 | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | 存取 ClickHouse 資料庫嘅 URL。請注意，URL 應該包含認證資訊 | 否 | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | 當設為 true 時，會使用 [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) 連接資料庫。除非啟用 `TUIST_DATABASE_SSL_VERIFY`，否則唔會驗證伺服器憑證 | 否 | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | 當設為 true 時，資料庫伺服器憑證必須鏈結到受信任嘅 CA，並符合 `DATABASE_URL` 主機。需要 `TUIST_USE_SSL_FOR_DATABASE`。建議啟用呢個選項 | 否 | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | 包含用於驗證資料庫伺服器嘅 CA 憑證嘅 PEM 檔案路徑。如果未設定，會使用作業系統嘅信任儲存區 | 否 | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | 喺連接池中保持開啟嘅連接數量 | 否 | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | 檢查從連接池取出嘅所有連接是否花費超過佇列間隔嘅時間間隔（以毫秒為單位） [（更多資訊）](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 否 | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | 連接池用嚟決定是否應該開始丟棄新連接嘅佇列閾值時間（以毫秒為單位） [（更多資訊）](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | 否 | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | ClickHouse buffer flush 之間嘅時間間隔（以毫秒為單位） | 否 | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | 強制 flush 前嘅最大 ClickHouse buffer 大小（以位元組為單位） | 否 | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | 要執行嘅 ClickHouse buffer 程序數量 | 否 | `5` | `5` |

預設情況下，Tuist 會加密資料庫連接，但唔會驗證伺服器憑證，因此網絡路徑上嘅攻擊者可以冒充資料庫。設定 `TUIST_DATABASE_SSL_VERIFY=1` 嚟進行驗證。如果你嘅供應商使用自己嘅 CA 簽署憑證（例如 Amazon RDS 同 Google Cloud SQL），請下載佢哋嘅 CA 套件，將其掛載到容器入面，並將 `TUIST_DATABASE_SSL_CA_CERT_FILE` 指向該檔案。`DATABASE_URL` 中嘅主機必須符合憑證中嘅名稱或 IP 位址。啟用驗證後，未通過呢啲檢查嘅憑證會導致所有資料庫連接失敗，因此啟用後請檢查伺服器日誌中嘅 `Bad Certificate` 或 `Unknown CA` 錯誤。

當 `TUIST_DATABASE_SCHEMA` 唔係 `public` 時，release migration 會喺執行 Ecto migration 鏈之前建立 schema（如果尚未存在）。如果 migration 角色無法建立 schema，請預先建立該 schema 並使 migration 角色成為其擁有者。

Tuist 透過設定 session `search_path` 將連接指向自訂 schema。某啲池化或代理嘅 Postgres 設定（例如 PgBouncer，或限制啟動參數嘅託管資料庫）唔會套用呢個設定，session 會退回使用 `public`，喺 migration 期間會顯示為 `permission denied for schema public`。透過呢類設定連接時，請將 schema 固定喺角色本身上，咁樣無論使用咩代理，每個 session 都會喺該 schema 中啟動：

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### 認證環境設定 {#authentication-environment-configuration}

我哋透過 [identity providers (IdP)](https://en.wikipedia.org/wiki/Identity_provider)。要利用呢個功能，請確保所選提供者嘅所有必需環境變數都存在於伺服器環境入面。 **缺少變數** 會導致 Tuist 略過該提供者。

#### 電郵同密碼 {#email-and-password}

電郵同密碼登入以及自助註冊為內建功能並預設啟用。喺你要求使用身份提供者嘅實例上（例如強制使用 SSO），你可以完全關閉佢哋。這會從登入體驗中移除電郵/密碼表單、註冊連結同密碼重設流程，並關閉所有對應嘅伺服器端端點，包括 CLI 使用嘅電郵/密碼端點（`tuist auth`).

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | 是否可以使用電郵同密碼登入同註冊。設定為 `0` 以從登入頁面移除電郵/密碼表單、註冊連結同密碼重設流程，並關閉對應嘅伺服器端端點 | 否 | `1` | `0` |

#### 停用已設定嘅身份提供者 {#disabling-a-configured-identity-provider}

預設情況下，只要設定咗提供者，佢就會作為登入選項出現。要保留提供者嘅設定（其憑證保持設定），同時從登入同註冊頁面中移除佢，請將對應嘅開關設定為 `0`。對於 GitHub、Google 同 Apple，這亦會關閉登入回調，因此該方法由始至終都無法使用。

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | 是否可以使用 GitHub 登入（請參閱 [GitHub](#github) 部分了解點解 App 同登入共享其憑證） | 否 | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | 是否可以使用 Google 登入 | 否 | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | 已設定嘅 Okta 提供者是否顯示為登入選項 | 否 | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | 是否可以使用 Apple 登入 | 否 | `1` | `0` |

#### GitHub {#github}

我哋建議使用 [GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) 進行驗證，但你亦可以使用 [OAuth App](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app)。請確保將 GitHub 指定嘅所有必要環境變數包含喺伺服器環境中。缺少變數會導致 Tuist 忽略 GitHub 驗證。要正確設定 GitHub app：
- 喺 GitHub app 嘅一般設定中：
    - 複製 `Client ID` 並將其設定為 `TUIST_GITHUB_APP_CLIENT_ID`
    - 建立並複製新嘅 `client secret`，並將其設定為 `TUIST_GITHUB_APP_CLIENT_SECRET`
    - 將 `Callback URL` 設定為 `http://YOUR_APP_URL/users/auth/github/callback`. `YOUR_APP_URL` 亦可以係你伺服器嘅 IP 位址。
- 需要以下權限：
  - 儲存庫：
    - Pull requests：讀取和寫入
  - 帳戶：
    - 電郵地址：唯讀

在 `Permissions and events` 嘅 `Account permissions` 部分，將 `Email addresses` 權限設定為 `Read-only`.

然後你需要喺 Tuist server 運行嘅環境中公開以下環境變數：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 應用程式嘅 client ID | 是 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 應用程式嘅 client secret | 是 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | 決定是否可以使用 GitHub 登入。你為平台整合 (例如 PR 留言等) 設定嘅 GitHub App 會同登入共用其客戶端憑證，否則佢會作為登入選項出現。設定為 `0` 可以保留該 App，同時從登入頁面移除 GitHub | 否 | `1` | `0` |

#### 你可以透過 {#google}

OAuth 2 [OAuth 2](https://developers.google.com/identity/protocols/oauth2)。為此，你需要建立一個 OAuth 客戶端 ID 類型嘅新憑證。建立憑證時，請選擇「Web Application」作為應用程式類型，將其命名為 `Tuist`，並將重新導向 URI 設定為 `{base_url}/users/auth/google/callback`，其中 `base_url` 係你託管服務運行嘅 URL。建立應用程式後，複製客戶端 ID 同密鑰，並將佢哋分別設定為環境變數 `GOOGLE_CLIENT_ID` 同 `GOOGLE_CLIENT_SECRET`。

> [!NOTE]
> **同意畫面範圍**
>
> 你可能需要建立同意畫面。建立時，請確保加入 `userinfo.email` 同 `openid` 範圍，並將應用程式標記為內部。


#### 你可以透過 {#okta}

OAuth 2.0 [ 協定啟用 Okta 驗證。你必須](https://oauth.net/2/) 建立應用程式 [建立應用程式](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) 喺 Okta 上按照<.localized_link href="/guides/integrations/authentication/sso#okta">呢些指示</.localized_link>.

環境變數

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | 是 | 是 | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | 用於向 Okta 驗證嘅 client secret | 是 | | |

數字 `1` 需要替換為你嘅組織 ID。通常呢個數字會係 1，但請喺你嘅數據庫中確認。

### 儲存環境設定 {#storage-environment-configuration}

 Tuist 需要儲存空間嚟存放透過 API 上傳嘅構建產物， **必須設定其中一種受支援嘅儲存方案，** 先至可以令 Tuist 有效運作。

設定 `TUIST_OBJECT_STORAGE_PROVIDER` 以選擇伺服器構建產物後端：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | 伺服器構建產物儲存後端。使用 `s3` 代表 S3 相容儲存，或 `azure_blob` 代表 Azure Blob Storage | 否 | `s3` | `azure_blob` |

#### S3 相容儲存 {#s3compliant-storages}

你可以使用任何 S3 相容儲存供應商嚟存放構建產物。以下環境變數為驗證同設定與儲存供應商整合所必需：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID` 或 `AWS_ACCESS_KEY_ID` | 用於向儲存供應商驗證嘅存取金鑰 ID | 是 | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY` 或 `AWS_SECRET_ACCESS_KEY` | 用於向儲存供應商驗證嘅秘密存取金鑰 | 是 | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION` 或 `AWS_REGION` | 儲存桶所在嘅區域 | 否 | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT` 或 `AWS_ENDPOINT` | 儲存供應商嘅端點 | 是 | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | 存放構建產物嘅儲存桶名稱 | 是 | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | 用於驗證 S3 HTTPS 連線嘅 PEM 編碼 CA 憑證。適用於具有自簽憑證或內部憑證機構嘅隔離網絡環境。 | 否 | 系統 CA 套件 | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | 與儲存供應商建立連線嘅逾時時間（以毫秒為單位） | 否 | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | 從儲存供應商接收資料嘅超時時間（以毫秒計） | 否 | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | 連接儲存供應商嘅連接池超時時間（以毫秒計）。使用 `infinity` 表示無超時限制 | 否 | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | 連接池中連接嘅最大閒置時間（以毫秒計）。使用 `infinity` 可無限期保持連接活躍 | 否 | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | 每個連接池嘅最大連接數 | 否 | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | 要使用嘅連接池數量 | 否 | 系統排程器數量 | `4` |
| `TUIST_S3_PROTOCOL` | 連接儲存供應商時使用嘅協定（`http1` 或 `http2`) | 否 | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | 是否應該將儲存桶名稱作為子網域（虛擬主機）嚟建構 URL | 否 | `false` | `1` |

> [!NOTE]
> **從環境變數進行 AWS Web Identity 驗證**
>
> 如果你嘅儲存供應商係 AWS，並且想使用 web identity token 進行驗證，可以將環境變數 `TUIST_S3_AUTHENTICATION_METHOD` 設定為 `aws_web_identity_token_from_env_vars`，Tuist 就會使用慣用嘅 AWS 環境變數嚟採用呢個方法。


#### Google Cloud Storage {#google-cloud-storage}
對於 Google Cloud Storage，請跟隨 [呢份文件](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) 嚟獲取 `AWS_ACCESS_KEY_ID` 同 `AWS_SECRET_ACCESS_KEY` 配對。`AWS_ENDPOINT` 應該設定為 `https://storage.googleapis.com`。其他環境變數同任何其他符合 S3 標準嘅儲存一樣。

#### Azure Blob Storage {#azure-blob-storage}

對於 Azure Blob Storage，請設定 `TUIST_OBJECT_STORAGE_PROVIDER=azure_blob` 並設定 Azure 儲存帳戶憑證：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Azure 儲存帳戶名稱 | 是 | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | 用於簽署 Azure Blob REST 請求同 SAS URL 嘅儲存帳戶存取金鑰 | 是 | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | 儲存伺服器產物嘅容器 | 是 | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Blob 服務端點。省略以使用 `https://<account>.blob.core.windows.net` | 否 | 從帳戶名稱衍生 | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | 用於簽署請求同 SAS URL 嘅 Azure Blob REST API 版本 | 否 | `2020-12-06` | `2020-12-06` |

使用 Helm chart 時，請設定 `server.storage.provider=azure_blob` 並填妥 `server.azureBlob.*`。chart 頂層嘅 `objectStorage` 設定依然保持 S3 兼容，因為選用嘅快取同 registry-mirror 工作負載仍然需要 S3 兼容儲存。如果停用呢啲工作負載並改用 Azure Blob，請設定 `objectStorage.mode=external`，並將外部物件儲存端點同憑證留空，以避免部署內置嘅 MinIO 服務。

#### 產物保留 {#artifact-retention}

自託管實例預設停用產物清理。每個受支援嘅產物類型都有獨立嘅環境變數。將變數設定為正整數日數，即可啟用該產物類型嘅清理功能。留空或未設定變數，只會停用對應產物類型嘅清理。

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

使用 Helm chart 時，請將相同嘅時間窗設定為 map：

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

所有六個 key 均為選用。此範例為每個受支援嘅產物類型啟用獨立嘅保留時間窗。省略 key 或留空其值，可保持該產物類型嘅清理處於停用狀態。自託管保留時間窗並無 30 日上限。如果設定嘅值唔係正整數，伺服器會喺啟動時失敗。

更改保留變數後，請重新啟動伺服器。每個排隊中嘅自託管清理批次都會喺刪除檔案前檢查目前設定，因此取消設定、留空變數或增加其時間窗，亦會喺重新啟動後保護檔案免受待處理作業影響。

| 環境變數 | 從物件儲存中移除嘅產物檔案 |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Xcode 快取、舊版內容可定址儲存快取、模組快取同 Gradle 快取檔案 |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | App 預覽建置同圖示 |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | 目前同舊版建置封存 |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | 儲存喺已過期執行產物前綴下嘅所有物件，包括結果 bundle、調用記錄同 session 封存 |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | 測試執行附件 |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | 測試分片 bundle |

排程清理只會移除產物 blob。佢會保留對應嘅 PostgreSQL 同 ClickHouse 資料列，因此建置、測試、執行、預覽同分片元數據喺下載過期後仍可喺儀表板中顯示。此設定唔會更改 ClickHouse 表格嘅保留規則。

### 電郵設定 {#email-configuration}

Tuist 需要電郵功能嚟進行用戶驗證同交易通知（例如重設密碼、帳戶通知）。目前， **僅支援 Mailgun** 作為電郵供應商。

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | 用於向 Mailgun 驗證嘅 API 金鑰 | 是* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | 發送電郵嘅網域 | 是* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | 顯示喺「寄件者」欄位嘅電郵地址 | 是* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | 用戶回覆嘅選用回信地址 | 否 | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | 跳過新用戶註冊嘅電郵確認。啟用後，用戶會自動獲確認並可喺註冊後立即登入 | 否 | 未設定電郵時為 `true`，已設定電郵時為 `false` | `true`, `false`, `1`, `0` |

\* 只有喺你需要發送電郵時，先至需要設定電郵環境變數。如果未設定，會自動跳過電郵確認

> [!NOTE]
> **SMTP 支援**
>
> 目前唔提供通用 SMTP 支援。如果你嘅內部部署需要 SMTP 支援，請聯絡 [contact@tuist.dev](mailto:contact@tuist.dev) 討論你嘅需求。


> [!NOTE]
> **離線部署**
>
> 對於無互聯網連接或未設定電郵供應商嘅本地安裝，預設會自動跳過電郵確認。用戶註冊後可以立即登入。如果你已設定電郵但仍然想跳過確認，請設定 `TUIST_SKIP_EMAIL_CONFIRMATION=true`。如果已設定電郵但要求必須進行電郵確認，請設定 `TUIST_SKIP_EMAIL_CONFIRMATION=false`.

> [!NOTE]
> **電郵配額同密碼重設連結**
>
> 設定電郵後，邀請電郵（新建、批量或重新發送）限制為每五分鐘每個收件人一封，並且每個組織同每個邀請人每小時最多突發 50 封，之後每小時補充 50 封。取消邀請唔會恢復配額，邀請 API 會以 `429` 同 `Retry-After` 回應配額耗盡。如果有多個副本，請設定共用 Valkey 以實現全部署配額；如果已設定但無法使用，邀請電郵將被拒絕。密碼重設連結會喺 15 分鐘後過期。


### Git 平台設定 {#git-platform-configuration}

Tuist 可以<.localized_link href="/guides/server/authentication">同 Git 平台整合</.localized_link>，提供額外功能，例如自動喺你嘅 Pull requests 入面發布留言。

#### GitHub {#platform-github}

自行託管嘅 Tuist 伺服器無法安裝運行喺 `https://tuist.dev` 嘅 GitHub App。GitHub App 綁定到註冊佢哋嘅伺服器，所以你嘅部署需要喺 github.com 擁有自己嘅 App。

##### 註冊 App {#platform-github-registering-the-app}

[建立 GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) 由你嘅 GitHub 組織擁有。你可以重用為驗證建立嘅 App，除非你建立咗 OAuth App。請使用以下設定進行設定，並將 `YOUR_APP_URL` 替換為 `TUIST_APP_URL` 嘅值:

| 設定 | 值 |
| --- | --- |
| 回呼 URL | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` 同 `YOUR_APP_URL/integrations/github/connect/callback` |
| 設定 URL | `YOUR_APP_URL/integrations/github/setup` |
| 更新時重新導向 | 已啟用 |
| Webhook URL | `YOUR_APP_URL/webhooks/github` |
| Webhook 密鑰 | 任何隨機字串。你會將其設定為 `TUIST_GITHUB_APP_WEBHOOK_SECRET` |

授予以下儲存庫權限：

| 權限 | 存取 |
| --- | --- |
| 內容 | 唯讀 |
| 元數據 | 唯讀 |
| Issues | 讀取同寫入 |
| Pull requests | 讀取同寫入 |
| Checks | 讀取同寫入 |

授予 **成員：唯讀** 組織權限。喺 github.com 設定期間，Tuist 會檢查連接組織安裝嘅人士係活躍嘅 GitHub 組織擁有者，而不只係有權存取其中一個儲存庫嘅人。

為 App 訂閱 `Check run`, `Pull request` 同 `Issue comment` 事件。

保持 **安裝期間要求用戶授權 (OAuth)** 停用，令 GitHub 將安裝器傳送至 Setup URL。Tuist 會使用額外嘅 `/integrations/github/authorize` 回調啟動獨立授權步驟，以驗證安裝擁有權。從 Luft 連接 GitHub 帳戶會使用 `/integrations/github/connect/callback` 回調，了解已登入嘅 Tuist 用戶對應邊個 GitHub 用戶；Tuist 只會保留 GitHub 用戶 ID 同登入名稱，絕不會保留 token。當喺 GitHub 開始安裝時，安裝者隨後會選擇 Tuist 組織。喺 GitHub 組織上嘅安裝永遠會顯示呢個選擇；喺 Tuist 開始嘅安裝則會保留其組織。

##### 設定伺服器 {#platform-github-configuring-the-server}

設定以下環境變數，然後重新啟動伺服器：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | App 嘅 slug，即係其公開頁面 URL `https://github.com/apps/<slug>` 嘅最後一個路徑元件 | 是 | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | 數值 App ID，用於驗證安裝擁有權 | 是 | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | GitHub 應用程式嘅 client ID | 是 | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | 應用程式嘅 client secret | 是 | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | GitHub 應用程式經 base64 編碼嘅私鑰。建議優先使用呢個，而唔係 `TUIST_GITHUB_APP_PRIVATE_KEY`，因為後者對你嘅平台處理換行符嘅方式好敏感 | 是 | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | 喺 GitHub 應用程式設定嘅 webhook secret | 否 | | `a4c1e0f2b8d6...` |

> [!IMPORTANT]
> **設定所有必填嘅 App 憑證**
>
> 「 **安裝 GitHub App** 」按鈕喺組織嘅整合頁面上會保持停用，直到 `TUIST_GITHUB_APP_NAME`, `TUIST_GITHUB_APP_CLIENT_ID`, `TUIST_GITHUB_APP_CLIENT_SECRET` 同私鑰都設定好為止。數值 `TUIST_GITHUB_APP_ID` 亦需要用嚟驗證安裝擁有權。安裝 URL 內嵌咗 App slug，所以特別係缺少 `TUIST_GITHUB_APP_NAME` 會產生一個 GitHub 會回應 404 嘅連結。

伺服器重新啟動後，組織管理員可以按照<.localized_link href="/guides/integrations/gitforge/github">GitHub 整合指南</.localized_link>安裝 App 並將儲存庫連接至專案.

##### 輪換 App 憑證 {#platform-github-rotating-credentials}

伺服器每次使用時都會從呢啲環境變數讀取 App 嘅憑證，因此輪換會喺所有伺服器同處理器 replica 以新數值重新啟動後生效。

- **私鑰：** 喺 GitHub 嘅 App 設定中產生新嘅私鑰。GitHub App 可以有多個有效金鑰，所以舊金鑰會繼續運作。更新 `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64`（或 `TUIST_GITHUB_APP_PRIVATE_KEY`）並重新啟動所有 replica。喺滾動重新啟動期間，仲用緊舊金鑰嘅 replica 會繼續運作，而用舊金鑰簽發嘅安裝 token 喺 replica 改用新金鑰後就唔會再被重用。當所有 replica 都重新啟動後，請喺 GitHub 刪除舊金鑰。
- **Webhook 密鑰：** GitHub 每次只會用一個密鑰簽署 delivery。請同時更新 GitHub 上嘅密鑰同 `TUIST_GITHUB_APP_WEBHOOK_SECRET`，然後重新啟動。期間被拒絕嘅 delivery 會顯示為失敗，並出現喺 App 嘅 **進階** 設定中，你可以喺嗰度重新發送。
- **Client 密鑰：** 喺 GitHub 產生第二個 Client 密鑰，更新 `TUIST_GITHUB_APP_CLIENT_SECRET`，重新啟動所有 replica，然後喺 GitHub 刪除舊嘅 Client 密鑰。喺兩者共存期間，GitHub 會同時接受兩者。

透過 manifest flow 註冊嘅 GitHub Enterprise Server App 會改為喺 integrations 頁面進行輪換；請參閱 <.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">GitHub 整合指南</.localized_link>.

##### OIDC 驗證依賴此設定 {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link>會根據連接到你專案嘅儲存庫，解析 CI token 中嘅儲存庫聲明，而連接只能透過已安裝嘅 GitHub App 建立。喺你嘅 CI 工作流程使用 OIDC 驗證之前，請完成以上設定。

你嘅 Tuist 伺服器亦需要出站存取你 CI 供應商嘅 OIDC 發行者，以獲取其簽署金鑰：

| CI 供應商 | 主機 |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([信任政策](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

##### GitHub Enterprise Server {#platform-github-enterprise-server}

以上環境變數只係用嚟設定 Tuist 嘅 github.com App。如果要改為將 Tuist 同 GitHub Enterprise Server (GHES) 實例整合，組織管理員可以切換到 **企業伺服器** 分頁，喺整合頁面輸入 GHES 基礎 URL - Tuist 會引導佢哋完成 GitHub 嘅 [App manifest 流程](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) 喺佢哋嘅 GHES 實例上註冊全新嘅 Tuist App。新 App 嘅憑證會按安裝加密儲存；唔需要額外嘅 `TUIST_GITHUB_APP_*` 環境變數。

#### Origin {#platform-origin}

自託管嘅 Tuist 伺服器需要自己嘅 Origin app，並使用你部署嘅 URL 同簽名金鑰進行設定。請為每個 Tuist 環境註冊獨立嘅 app，確保安裝同憑證保持獨立。

##### 註冊 App {#platform-origin-registering-the-app}

1. 使用支援 Ed25519 嘅 OpenSSL 產生 Ed25519 簽名金鑰配對：

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. 喺 [Origin app 設定](https://cursor.com/codebase/settings/apps)入面建立 app。將 `origin-app-public.pem` 嘅內容註冊為佢嘅公開簽名金鑰。請妥善保管 `origin-app-private.pem`；你需要將佢提供俾 Tuist 伺服器，而唔係上傳到 Cursor。
3. 設定以下選項，將 `YOUR_APP_URL` 替換為你 Tuist 部署嘅 HTTPS 基礎 URL：

   | 設定 | 值 |
   | --- | --- |
   | 主頁 URL | `YOUR_APP_URL` |
   | 重新導向 URI | `YOUR_APP_URL/integrations/origin/setup` |
   | Webhook URL | `YOUR_APP_URL/webhooks/origin` |

4. 複製已註冊嘅 App ID，佢以 `app_` 開頭.

Tuist 喺安裝期間會要求以下權限：

| 範圍 | 用途 |
| --- | --- |
| `repository:pull_requests:read` | 尋找 pull request 同佢哋目前嘅 head commit。 |
| `repository:pull_requests:reviews:write` | 讀取、發佈同更新報告留言。Origin 包含相應嘅 review-read 權限。 |
| `repository:metadata:read` | 探索 repository 並讀取佢哋嘅預設分支。由 Origin 自動授予。 |

保持可選嘅 repository webhook 事件未選取。安裝生命週期通知已經足夠；唔需要原始碼存取權限、合併權限同 check-run 權限。

##### 設定伺服器 {#platform-origin-configuring-the-server}

設定以下環境變數，然後重新啟動伺服器：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | 從 Origin app 設定複製嘅 App ID。 | 是 | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | `origin-app-private.pem` 嘅完整內容，包括 `BEGIN PRIVATE KEY` 同 `END PRIVATE KEY` 行以及所有換行符號。 | 是 | | `-----BEGIN PRIVATE KEY-----...` |

將私鑰儲存喺你部署嘅秘密管理工具中。保留佢嘅多行 PEM 格式；呢個設定唔接受 base64 編碼嘅替換。切勿將金鑰提交到原始碼控制或喺日誌中暴露。兩個變數必須屬於同一個已註冊嘅 app。

你嘅 Tuist 伺服器需要對外 HTTPS 存取 `api.cursor.com`。Cursor 必須能夠將請求傳送到 webhook URL，而管理員必須能夠喺瀏覽器中返回重新導向 URI。兩個已註冊嘅 URL 必須符合你部署嘅 HTTPS 基礎 URL。

##### 安裝 App {#platform-origin-installing-the-app}

伺服器重啟後，管理員會開啟 **設定 → 整合**, 並選擇 **連接** 喺 Origin 下方，並批准應用程式存取適當嘅 Origin 帳戶同儲存庫。整個流程都會保留 Tuist 組織。如果直接從 Origin 發起安裝，系統會提示管理員登入並選擇要連接嘅 Tuist 組織。然後佢哋會選擇 **新增專案連接** 以將 Tuist 專案連結至原生儲存庫。

請參閱 <.localized_link href="/guides/integrations/gitforge/origin">Origin 整合指南</.localized_link> 了解專案連接同結果上傳要求。安裝應用程式唔會啟動建構或測試工作流程；呢啲工作流程會繼續向你嘅 Tuist 伺服器回報結果。

#### Entire {#platform-entire}

自行託管嘅 Tuist 伺服器需要自己嘅 Entire 外掛程式，並使用你部署嘅 URL 同簽名金鑰進行設定。Entire 外掛程式需要合作夥伴註冊，因此請喺開始前聯絡 Entire。為每個 Tuist 環境註冊獨立嘅外掛程式，或至少註冊獨立嘅簽名金鑰，確保安裝同憑證保持獨立。

##### 註冊外掛程式 {#platform-entire-registering-the-plugin}

1. 使用支援 Ed25519 嘅 OpenSSL 產生 Ed25519 簽名金鑰配對：

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. 按照 Entire 嘅 [外掛程式註冊指南](https://docs.entire.com/guides/api/plugins/register)。分享 `entire-plugin-public.pem` 嘅內容，或者發佈佢嘅 JWKS URL，作為外掛程式嘅簽名金鑰。請保密 `entire-plugin-private.pem`；你需要將佢提供畀 Tuist 伺服器，而唔係 Entire。
3. 設定以下 URL，將 `YOUR_APP_URL` 替換為你 Tuist 部署嘅 HTTPS 基礎 URL：

   | 設定 | 值 |
   | --- | --- |
   | 安裝後 URL | `YOUR_APP_URL/integrations/entire/callback` |
   | Webhook URL | `YOUR_APP_URL/webhooks/entire` |

4. 請記下 Entire 確認嘅外掛程式 slug 同佢提供嘅 webhook 簽名金鑰 URL。

要求以下權限：

| 權限 | 用途 |
| --- | --- |
| `contents:read` | 接收 Trail 事件並尋找包含 head commits 嘅開放及草稿 Trail。 |
| `checks:write` | 發佈 Tuist gate。 |
| `findings:write` | 發佈並解決失敗同不穩定測試嘅發現。 |
| `discussions:write` | 發佈並更新摘要評論。未授予此權限嘅安裝仍然會接收 gate 同發現。 |

唔需要儲存庫寫入權限。如果你將權限新增至現有註冊，請要求 Entire 更新並確認安裝已授予新權限。請參閱 Entire 嘅 [Checks](https://docs.entire.com/guides/api/plugins/report-checks), [Findings](https://docs.entire.com/guides/api/plugins/trail-findings)，以及 [Trail comments](https://docs.entire.com/guides/api/plugins/trail-comments.md) 合約。

##### 設定伺服器 {#platform-entire-configuring-the-server}

設定以下環境變數，然後重新啟動伺服器：

| 環境變數 | 描述 | 必填 | 預設值 | 例子 |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | Entire 確認嘅插件 slug。 | 是 | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | `entire-plugin-private.pem` 嘅完整內容，包括 `BEGIN PRIVATE KEY` 同 `END PRIVATE KEY` 行，以及所有換行符。 | 是 | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | 註冊時 Entire 提供嘅 webhook 簽名密鑰 URL。 | 是 | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | 當你透過 JWKS 註冊簽名密鑰時嘅密鑰 ID。 | 否 | | |
| `TUIST_ENTIRE_CORE_URL` | 用於安裝請求嘅 Entire Core URL。 | 否 | `https://eu.auth.entire.io` | |

將私鑰儲存喺你部署嘅 secret manager 並保留其多行 PEM 格式。切勿將密鑰提交到 source control 或喺 log 中曝光。使用 Tuist Helm chart 時，你可以改為將 PEM 儲存喺 1Password vault 中作為 `ENTIRE_PLUGIN/private_key`，並啟用 `server.config.entirePluginKey.enabled` 同 `server.config.managedSecrets`；項目同欄位名稱可透過 `server.config.entirePluginKey.item` 同 `.field` 設定。此映射唔會設定 slug 或 webhook 簽名密鑰 URL。

你嘅 Tuist server 需要對外 HTTPS 存取 Entire Core 以及服務你 repository 嘅區域 Entire API 主機，全部位於 `entire.io` 或 `entire.com` 之下。Tuist 會驗證安裝收據同 webhook 簽名，簽發短期 repository 範圍 token，並永遠唔會將 token 嵌入報告連結中。

##### 啟用整合 {#platform-entire-enabling-the-integration}

喺推出應用之前套用 server migrations，然後全域啟用 `entire_trails` 功能旗標，向所有帳戶或選定帳戶提供此整合。啟用旗標唔會改變邊個可以喺 Entire 安裝插件；如果要喺插件所屬嘅 Entire 項目之外提供，請聯絡你嘅 Entire 聯絡人允許此操作。此整合獨立於 Tuist 嘅 CI 執行設定。

如果你回滾應用，請保留 `entire_trail_reports` 表格，以便日後升級時可以恢復進行中嘅發佈。

管理員其後會按照 <.localized_link href="/guides/integrations/gitforge/entire">Entire 整合指南</.localized_link> 安裝插件並將 repository 連接至項目。安裝插件唔會啟動 build 或 test workflow；呢啲 workflow 會繼續向你嘅 Tuist server 報告結果。

## 本地測試 {#testing-locally}

我哋提供咗一個全面嘅 Docker Compose 設定，包含喺部署到你嘅基礎設施之前，喺本地機器上測試 Tuist server 所需嘅所有依賴項：

- PostgreSQL 15
- 用於分析嘅 ClickHouse 26.5
- 用於協調嘅 ClickHouse Keeper
- 用於 S3 兼容儲存嘅 MinIO
- 用於本地 self-hosted 快取測試嘅 Kura
- 用於資料庫管理嘅 pgweb

> [!CAUTION]
> **需要授權**
>
> 運行 Tuist server（包括本地開發實例）依法需要有效嘅 `TUIST_LICENSE` 環境變數。如果你需要授權，請聯絡 [contact@tuist.dev](mailto:contact@tuist.dev).


**快速開始：**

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

   內置嘅 ClickHouse 服務接受以下可選嘅操作日誌控制：

   | 環境變數 | 描述 | 預設值 | 例子 |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | ClickHouse `system.*` 日誌表（如 `text_log`）嘅保留窗口（以天為單位）, `query_log`, `trace_log`, `metric_log` 同 `part_log` | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | ClickHouse server logger 同 `system.text_log` 級別 | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | ClickHouse 取代系統日誌表時遺留嘅 `<name>_N` 表應該點處理：`ignore` 會保留佢哋，`delete` 會刪除佢哋 | `ignore` | `delete` |

3. 啟動所有服務：
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   喺 Apple Silicon 上，Docker Desktop 會自動拉取 Tuist 同依賴映像嘅 `linux/arm64` 版本。如果要強制使用 amd64 模擬嚟除錯，請使用 `DOCKER_DEFAULT_PLATFORM=linux/amd64` 執行 Compose.

   內置嘅 compose 檔案使用命名 Docker volume 嚟儲存持久化數據。如果你將佢哋替換為 host bind mount，
   請先建立 host 目錄並確保 container 使用者有寫入權限，特別係 ClickHouse 同
   ClickHouse Keeper 嘅數據目錄。

4. 喺 <http://localhost:8080> 存取伺服器

**服務端點：**
- Tuist Server：<http://localhost:8080>
- Kura 快取（HTTP + REAPI gRPC 共用同一個 port）：<http://localhost:4000>
- MinIO Console：<http://localhost:9003>（憑證：`tuist` / `tuist_dev_password`)
- MinIO API：<http://localhost:9002>
- pgweb（PostgreSQL UI）：<http://localhost:8081>
- Prometheus Metrics：<http://localhost:9091/metrics>
- ClickHouse HTTP：<http://localhost:8124>

**常用指令：**

檢查服務狀態：
```bash
docker compose ps
# or: podman compose ps
```

查看日誌：
```bash
docker compose logs -f tuist
```

停止服務：
```bash
docker compose down
```

重設所有內容（刪除所有數據）：
```bash
docker compose down -v
```

**設定檔：**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - 完整嘅 Docker Compose 設定
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - ClickHouse 設定
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - ClickHouse Keeper 設定
- [.env.example](/server/self-host/.env.example) - 環境變數範例檔

## 使用 Helm 部署 Kubernetes {#kubernetes-with-helm}

Tuist 提供官方 Helm chart 用於部署喺 Kubernetes 上。呢個 chart 將 Tuist server 同內建嘅基礎設施依賴打包喺一齊，你可以視乎需要將佢哋替換為外部供應商。快取方面，請使用專屬 chart 部署 Kura nodes，並透過 `server.cacheEndpointUrl` 將 server 指向佢哋，詳情可參考<.localized_link href="/guides/features/cache/self-hosting">自建快取指南</.localized_link>。呢個 chart 已經唔再部署舊版快取服務；升級時請從 values 中移除任何 `cache:` 區塊。

### 安裝 chart {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

要鎖定特定 chart 版本：

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### 授權 {#helm-license}

`server.license.key` 值同時接受標準授權金鑰，同埋針對隔離網絡安裝嘅 Base64 編碼授權憑證；server 會自動偵測係邊一種。

使用 `--set` 傳遞授權適合快速安裝。如果你將 values 儲存喺版本控制系統，請將授權儲存喺 Helm 外部管理嘅 Kubernetes Secret 中，例如使用 Vault、Sealed Secrets 或 SOPS，然後將 chart 指向佢：

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

`existingSecretKeys.key` 下嘅條目會命名你 Secret 中儲存授權值嘅欄位，可以係授權金鑰，或者針對隔離網絡安裝嘅 Base64 編碼授權憑證。`existingSecretKeys` 下嘅每個條目預設為 chart 自身嘅金鑰名稱，因此請將你 Secret 中冇包含嘅條目設定為空字串，就好似上面嘅 `certificateBase64` 咁。否則 pods 會引用唔存在嘅金鑰而無法啟動。請喺安裝或升級 chart 之前，喺 release namespace 中建立 Secret。

只可透過單一來源設定授權：`server.license.key` 或 `server.license.existingSecret`。如果冇設定任何來源或者混合使用來源，chart 會無法渲染。透過 `server.extraEnv` 傳遞嘅授權唔會計入來源，因此請改用 `existingSecret`。

### 基礎設施依賴 {#helm-infrastructure-dependencies}

呢個 chart 管理三個基礎設施依賴：`postgresql`, `clickhouse` 同 `objectStorage`。每個預設為 **內嵌** 模式，即係 chart 會將佢哋部署喺叢集內。如果要指向你自己嘅外部實例，請將依賴項嘅 `mode` 設定為 `external`，並喺你嘅 `values.yaml` 中填入連線詳情。例如，要使用外部 PostgreSQL 資料庫：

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

如果你喺 Helm 之外管理 PostgreSQL 憑證，請將 chart 指向
現有嘅 Kubernetes Secret：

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

Chart 會從 Secret 讀取主機、用戶名同密碼，並組合
`DATABASE_URL`，透過 Kubernetes 環境變數替換，因此密碼唔會
渲染到 Helm manifest 中。Secret 嘅密碼值應該係 URL 安全嘅
因為佢會被插入到資料庫 URL 中。

同樣嘅模式適用於 `clickhouse` 同 `objectStorage`。請參閱 chart 嘅 `values.yaml` 中每個部分下嘅 `external` 區塊，以獲取完整嘅可設定欄位。

### 共用排程同標籤 {#helm-shared-scheduling-and-labels}

Chart 喺 `global` 下公開咗一小組共用 pod 設定，令營運人員可以根據佢哋嘅叢集調整部署，而無需為每個工作負載重複相同嘅值：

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

喺你需要以下操作時使用呢些設定：

- 為每個 pod 加入叢集特定嘅標籤
- 從私人 registry 拉取鏡像映像
- 指向專用節點池
- 允許 pod 調度到為 Tuist 工作負載保留嘅污點節點

### 工作負載身份同服務帳戶 {#helm-workload-identity}

Chart 會按應用程式工作負載劃分服務帳戶範圍，令你可以只喺需要嘅地方授予身份：

- `server.serviceAccount` 適用於 Tuist server 部署同遷移作業

例如，當 server 喺 EKS 上使用外部 S3 儲存桶時，你可以為 server 工作負載啟用 IRSA，而無需將相同嘅 IAM 角色附加到內嵌資料庫：

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### 相容性覆寫 {#helm-compatibility-overrides}

Chart 將儲存同 mesh 特定嘅調整設為選用，令預設值保持可移植：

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

僅喺你嘅叢集需要時先使用呢些覆寫：

- `clickhouse.embedded.service.nativePort` 預設為 ClickHouse 嘅標準 `9000` 原生服務連接埠，當 service mesh 或平台保留區同該連接埠衝突時可以更改。
- `clickhouse.embedded.systemLogs.ttlDays` 預設為空，令 ClickHouse 對內嵌內部日誌表 (例如 `system.text_log`) 保持無限保留, `system.query_log`, `system.trace_log`, `system.metric_log` 同 `system.part_log`。設定佢會覆寫呢些表一次，因此請同 `supersededTables: delete` 一齊採用 - 請參閱<.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">限制營運日誌保留期</.localized_link>.
- `clickhouse.embedded.systemLogs.level` 預設為內嵌 ClickHouse server logger 同 `system.text_log` 嘅 `information`。同 `ttlDays` 唔同，佢唔係任何表定義嘅一部分，因此更改佢永遠唔會覆寫表。
- `clickhouse.embedded.systemLogs.supersededTables` 預設為 `ignore`，並決定當 ClickHouse 覆寫系統日誌表時，佢留下嘅 `<name>_N` 表會發生咩事。將其設定為 `delete` 以喺每次 `helm upgrade` 時刪除佢哋.
- 對 `ttlDays` 同 `level` 嘅修改會喺 ClickHouse pod 下次重新啟動時生效，因為兩者都係 `subPath` 掛載，而且當 ConfigMap 更改時，chart 唔會滾動 StatefulSet。

### 可觀測性 {#helm-observability}

圖表包含一個可選嘅可觀測性堆疊 (OpenTelemetry Collector、Prometheus、Grafana、Loki 同 Tempo)。佢 **預設為停用**. 要喺你嘅 `values.yaml` 入面啟用它:

```yaml
# values.yaml
observability:
  enabled: true
```

啟用後，Grafana 會提供預先設定好嘅 Logs、Traces 同 Metrics 下鑽功能。如果要用外部可觀測性，請保持停用，並透過 `server.extraEnv` 設定端點:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### Values 參考 {#helm-values-reference}

如需完整嘅可設定 values 清單，請參閱圖表嘅 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## 部署 {#deployment}

官方 Tuist Docker 映像可喺以下位置獲取：
```
ghcr.io/tuist/tuist
```

發佈嘅映像內置咗用於處理 `.xcactivitylog` 壓縮檔嘅 Linux build 處理功能，因此自託管部署無需運行任何額外服務即可處理 build——`ProcessBuildWorker` Oban job 會喺每個 server pod 嘅進程內運行。如果你想將 build 處理卸載到專用嘅 replica set (例如，獨立於 web tier 擴展解析吞吐量)，請喺 Helm chart 入面設定 `processor.enabled: true`：該 chart 會將同一映像部署為僅消費 queue 嘅 consumer (`TUIST_PROCESSOR_MODE=true`)。請參閱 [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) 以了解完整嘅設定選項。

> [!NOTE]
> `.xcresult` 解析依賴 Xcode 嘅 `xcresulttool`，因此只能喺 macOS 上運行。CLI 會為自託管部署透明地處理此問題：`tuist test` 預設為 **本機** 處理模式 (針對任何非 `tuist.dev` 嘅 server)，喺開發者機器 (本身已有 Xcode 用於 build) 上解析 xcresult 並上傳結構化結果。測試結果無需任何額外基礎設施即可被接收。

### 拉取 Docker 映像 {#pulling-the-docker-image}

你可以透過執行以下命令來獲取映像：

```bash
docker pull ghcr.io/tuist/tuist:latest
```

該映像同時發佈咗 `linux/amd64` 同 `linux/arm64` 版本，因此 Docker 會自動為 host 選擇原生 Linux 架構。

或者拉取特定版本：
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### 部署 Docker 映像 {#deploying-the-docker-image}

Docker 映像嘅部署過程會根據你所選嘅雲端供應商同機構嘅持續部署方式而有所不同。由於大部分雲端解決方案同工具，例如 [Kubernetes](https://kubernetes.io/)，都將 Docker 映像作為基本單位，因此本節嘅示例應該能很好地配合你現有嘅設定。

> [!WARNING]
> 如果你嘅部署 pipeline 需要驗證 server 是否已啟動並運行，你可以向 `/ready` 發送 `GET` HTTP 請求，並斷言回應中包含 `200` 狀態碼。


#### Fly {#fly}

要喺 [Fly](https://fly.io/)上部署應用程式，你需要一個 `fly.toml` 設定檔。建議喺你嘅持續部署 (CD) pipeline 入面動態生成佢。以下係供你參考嘅示例：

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

然後你可以運行 `fly launch --local-only --no-deploy` 來啟動應用程式。喺後續部署時，唔係運行 `fly launch --local-only`，而係需要運行 `fly deploy --local-only`。Fly.io 唔允許拉取私有 Docker 映像，呢個就係點解我哋需要使用 `--local-only` 旗標。


## Prometheus 指標 {#prometheus-metrics}

Tuist 喺 `/metrics` 公開 Prometheus 指標，以幫助你監控自託管實例。呢啲指標包括：

### Finch HTTP 客戶端指標 {#finch-metrics}

Tuist 使用 [Finch](https://github.com/sneako/finch) 作為其 HTTP 客戶端，並公開有關 HTTP 請求嘅詳細指標：

#### 請求指標
- `tuist_prom_ex_finch_request_count_total` - Finch 請求總數 (counter)
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - HTTP 請求持續時間 (histogram)
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - 區間：10ms、50ms、100ms、250ms、500ms、1s、2.5s、5s、10s
- `tuist_prom_ex_finch_request_exception_count_total` - Finch 請求例外總數（計數器）
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### 連線池佇列指標
- `tuist_prom_ex_finch_queue_duration_milliseconds` - 喺連線池佇列等待嘅時間（直方圖）
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `pool`
  - 區間：1ms、5ms、10ms、25ms、50ms、100ms、250ms、500ms、1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - 連線被使用前閒置嘅時間（直方圖）
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `pool`
  - 區間：10ms、50ms、100ms、250ms、500ms、1s、5s、10s
- `tuist_prom_ex_finch_queue_exception_count_total` - Finch 佇列例外總數（計數器）
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### 連線指標
- `tuist_prom_ex_finch_connect_duration_milliseconds` - 建立連線花費嘅時間（直方圖）
  - 標籤：`finch_name`, `scheme`, `host`, `port`, `error`
  - 區間：10ms、50ms、100ms、250ms、500ms、1s、2.5s、5s
- `tuist_prom_ex_finch_connect_count_total` - 連線嘗試總數（計數器）
  - 標籤：`finch_name`, `scheme`, `host`, `port`

#### 傳送指標
- `tuist_prom_ex_finch_send_duration_milliseconds` - 傳送請求花費嘅時間（直方圖）
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 區間：1ms、5ms、10ms、25ms、50ms、100ms、250ms、500ms、1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - 傳送前連線閒置嘅時間（直方圖）
  - 標籤：`finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - 區間：1ms、5ms、10ms、25ms、50ms、100ms、250ms、500ms

所有直方圖指標都提供 `_bucket`, `_sum` 同 `_count` 變體，用於詳細分析。

### 其他指標

除咗 Finch 指標，Tuist 仲提供以下指標：
- BEAM 虛擬機器效能
- 自訂商業邏輯指標（儲存、帳戶、專案等）
- 資料庫效能（使用 Tuist 託管基礎設施時）

## 運維 {#operations}

Tuist 喺 `/ops/` 下提供一系列工具，方便你管理實例。

> [!WARNING]
> **授權**
>
> 只有電郵域名符合 `TUIST_OPERATOR_EMAIL_DOMAIN` 嘅用戶先可以存取 `/ops/` 端點。如果未設定呢個變數，就冇人可以存取。請將佢設定為你控制信箱嘅域名。
>
> 用戶仲需要證明佢控制緊自己嘅電郵地址：方法包括跟隨確認或重設密碼電郵嘅指示、使用 Google、GitHub 或 Apple 登入，或者輸入一次性代碼或出示代理登入嘅已驗證電郵。自動確認嘅帳戶（即係冇郵件提供者時嘅預設情況）喺完成上述步驟前唔符合資格。帳戶建立後，只有當地址喺 `TUIST_OPERATOR_EMAIL_DOMAIN` 內時先會記錄證明，所以當你設定或更改呢個變數後，未喺該域名下證明過地址嘅管理員需要重新證明。透過其中一個提供者或代理登入建立嘅帳戶，會由建立時就帶有證明。如果冇郵件提供者，用密碼註冊嘅帳戶無法連結呢啲提供者，所以請透過 Google、GitHub 或 Apple 登入嚟建立管理員帳戶，或者設定郵件提供者。
>
> 喺呢項檢查存在之前建立嘅帳戶仲未記錄該證明，所以現有管理員喺重設密碼或者使用其中一個提供者登入一次後，就可以重新取得存取權限。
>
> 當營運者網域內未有證明嘅帳戶首次以該方式驗證地址時，Tuist 會移除其密碼、通行密鑰同組織單點登入供應商嘅連結，並將其從瀏覽器同 CLI 登出，因為註冊該地址嘅人未必係真正擁有者。對呢類帳戶重設密碼會執行相同操作，除咗設定新密碼。帳戶上設定嘅驗證器應用程式會保留；如果唔係擁有者嘅，請為佢哋移除。營運者網域外已確認嘅帳戶會保留其憑證。擁有者可以繼續使用供應商登入，或者透過重設設定新密碼。
>
> 由 SCIM 佈建建立或重新命名嘅帳戶，喺擁有者提供證明之前均無任何證明。


- **錯誤 (`/ops/errors`):** 你可以查看應用程式中發生嘅意外錯誤。呢個功能有助於除錯同了解出錯原因，如果你遇到問題，我哋可能會要求你分享呢啲資訊。
- **儀表板 (`/ops/dashboard`):** 你可以查看提供應用程式效能同健康狀況詳細資訊嘅儀表板（例如記憶體消耗、執行中處理程序、請求數量）。呢個儀表板對於了解你使用嘅硬件是否足夠處理負載非常有幫助。
