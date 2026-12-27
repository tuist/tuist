---
{
  "title": "Grafana",
  "titleTemplate": ":title | 整合 | 指南 | Tuist",
  "description": "喺 Grafana 監控 Tuist 建置健康狀況、耗時同快取節省，並為團隊設定警示。"
}
---

# Grafana 整合 {#grafana}

Tuist 資料來源讓你喺 Grafana 使用建置、測試同快取指標，包括耗時、失敗次數同快取節省時間。圍繞團隊關注嘅專案同指標建置儀表板，或者將 Tuist 指標同公司現有儀表板嘅其他資料來源結合。使用 Grafana 嘅警示規則同通知渠道，喺建置變慢或失敗增加時通知團隊。

## 可用指標 {#metric-definitions}

表格列出可讀標籤同佢哋嘅查詢識別碼。建置健康狀況查詢使用 `metric` 欄位中嘅識別碼；建置同測試耗時查詢則選擇 `average`, `p50`, `p90` 或 `p99` 喺 `series` 欄位中。

### 建置次數同可靠性

| 指標 | 識別碼 | 量度內容 |
| --- | --- | --- |
| 建置次數 | `builds` | 記錄嘅建置次數。 |
| 成功建置 | `successful_builds` | 成功完成嘅建置。 |
| 失敗嘅建構 | `failed_builds` | 失敗嘅建置。 |
| 已取消建置 | `cancelled_builds` | 記錄為已取消嘅建置。請參閱 [建置系統差異](#build-systems). |
| 建構成功率 | `success_rate` | 成功 ÷ (成功 + 失敗)，以百分比表示。 |
| 失敗或緩慢建置 | `builds_needing_attention` | 失敗或緩慢嘅建置，每次建置計算一次。 |

### 建置同測試耗時

| 指標 | 識別碼 | 量度內容 |
| --- | --- | --- |
| 平均耗時 | `average` | 所選執行嘅平均耗時。 |
| 中位數耗時 | `p50` | 執行耗時嘅第 50 個百分位數。 |
| 第 90 百分位數時長 | `p90` | 90% 嘅執行耗時低於或等於此數值。 |
| 第 99 個百分位數耗時 | `p99` | 99% 嘅執行耗時低於或等於此數值。 |
| 緩慢建置閾值 | `slow_build_threshold` | 第 90 個百分位數耗時，或你設定嘅毫秒固定限制。 |

測試耗時指標使用 Tuist 記錄嘅測試執行。緩慢建置閾值僅適用於建置：當建置耗時超過該閾值時即視為緩慢。已取消建置會單獨計算，並從建置成功率中排除。

### 快取節省

| 指標 | 識別碼 | 量度內容 |
| --- | --- | --- |
| 累計慳返嘅任務時間 (Gradle) | `cache_work_avoided` | 快取命中所避免嘅估計任務執行時間總和。 |
| 報告累計任務時間嘅建構 | `cache_work_avoided_samples` | 有完整估計嘅建構。 |
| 報告嘅快取慳返時間 | `cache_time_saved` | 報告嘅已耗用節省時間總和。 |
| 報告快取慳返時間嘅建構 | `cache_time_saved_samples` | 有有效節省數值嘅建構。 |

Gradle 插件會自動報告本機同遠端任務快取命中所避免嘅估計工作量。對於每個快取任務，佢會從 Gradle 儲存嘅原始執行時間中減去任務嘅還原時間，最低為零。建構估計會將呢啲數值加埋一齊。並行任務可能會重疊，所以呢個係累計任務時間，而唔係已耗用嘅建構節省時間。最新同跳過嘅任務會被排除。

冇任務快取命中嘅建構會報告零。如果任何快取任務缺少原始時間、遙測數據唔完整，或者自訂元數據映射冇空間，插件就會省略估計。較舊嘅插件版本同其他建構系統唔會報告呢個數值。比較報告數量同總建構數量以檢查覆蓋率。

報告嘅已耗用節省時間來自 `tuist.cache_time_saved_ms` 元數據。呢個指標同自動估計分開。

當冇建構報告時，快取節省數值冇意義。Struo 目前唔會記錄呢個測量。快取命中率同未命中率無法透過呢個數據源獲取。

### 表格

呢啲識別碼係查詢 `queryType` 欄位嘅數值。

| 表格 | 查詢類型 | 內容 |
| --- | --- | --- |
| 按工作負載劃分嘅健康狀況 | `buildWorkloads` | 建構數量、成功率、中位數同第 90 個百分位數持續時間。 |
| 失敗類別 | `buildFailureReasons` | 所有失敗同按失敗類別劃分嘅數量。 |
| 最近失敗嘅建構 | `buildRecentFailures` | 最近 100 次失敗，附有 Tuist 連結。 |

最近失敗包括開始時間、持續時間、用戶、分支同請求嘅任務。失敗類別包括 `verification`, `infrastructure_tooling` 同 `unknown`.

工作負載摘要同分支/工作負載數值列表最多返回 1000 個數值。建構健康變量查詢使用過去 90 日；舊版 Gradle 變量查詢保留現有嘅歷史窗口。Bazel 顯示工具報告嘅建構用戶。其他整合顯示同報告憑證相關聯嘅帳戶。歷史 Bazel 同 Struo 執行，以及使用項目憑證報告嘅 Struo 執行，喺冇記錄用戶時會顯示為未知。

使用 Build Runs 上嘅失敗類別過濾器搵出相符嘅失敗。類別會顯示喺建構詳情入面，並附有解釋其意思嘅提示；預設概覽同 Build Runs 表格保留現有欄位。成功、取消同未完成嘅建構冇失敗類別。Gradle 嘅快取分析卡片同建構詳情顯示累計任務時間節省；工具提示會解釋估計同並行任務嘅影響。快取小部件會用相同過濾器將所選範圍同緊接嘅等長時期比較。比較係中立嘅：較大嘅總數可能反映更多建構。缺少之前嘅估計會顯示冇比較；記錄嘅零基線會顯示絕對增加而唔係百分比。

## 標準儀表板 {#what-you-can-query}

匯入 [建構健康儀表板](https://github.com/tuist/tuist/blob/main/grafana-datasource/src/dashboards/build-health.json)，然後選擇你嘅數據源同項目。佢包括建構數量、成功率、中位數同第 90 個百分位數持續時間、慢建構閾值、中立嘅失敗或慢建構數量、分組快取節省同報告覆蓋率，以及三個失敗同工作負載表格。視需要新增其他可用指標嘅面板。自動慢閾值係所選時期本身嘅第 90 個百分位數；高於佢嘅建構唔一定表示退步。為持續時間目標警報設定固定閾值。快取面板會優先顯示 Gradle 嘅自動累計任務時間估計及其覆蓋率，其次係明確報告嘅已耗用節省時間及其自身覆蓋率。

## 建構系統 {#build-systems}

建構健康查詢同標準儀表板支援 Bazel、Cargo、Struo、Gradle 同 Xcode。Tuist 會從你嘅項目中選擇建構系統。建構健康查詢或標準儀表板目前唔支援混合項目。

| 建構系統 | 工作負載 | 取消報告 | 快取節省 |
| --- | --- | --- | --- |
| Bazel | 指令 | Exit code 8，除了 `run` 之外 | 需要自訂元數據 |
| Cargo | 指令 | 不作區分；計數為零 | 實際節省時間需要自訂元數據；避免的編譯工作不計入實際節省時間 |
| Struo | 指令類型 | 記錄的取消原因 | 未記錄 |
| Gradle | 工作群組 | 已報告的取消 | 自動估算避免的工作量；實際節省時間需要自訂元數據 |
| Xcode | Scheme | 不作區分；計數為零 | 需要自訂元數據 |

處理中的記錄和未完成的執行會被排除。Bazel 包括 build、test、run 和 coverage 指令。Struo 包括已完成的 build、test 和通用執行。Cargo 包括 `build` 等 build 指令, `check` 和 `test-build`；舊版測試執行報告不計入 build 健康狀況。Cargo 最近的失敗在可用時使用記錄的開始時間，否則回退到插入時間；缺失的持續時間保持為不可用而非零。

Gradle 將 tasks 分為插樁測試、單元測試、lint/檢查、組裝/打包或其他，按此優先順序排列。每個 build 屬於一個工作負載。自訂元數據可以覆蓋 Xcode、Bazel、Cargo 和 Gradle 的工作負載。

### 失敗類別

| 類別 | 含義 | 記錄的證據 |
| --- | --- | --- |
| `verification` | 程式碼編譯、連結、測試或檢查失敗。 | Gradle 驗證或編譯例外及已知失敗的 task 類型；Xcode 編譯器和連結器問題；Bazel 結構化的非零編譯/測試 action 結果；Cargo 記錄的失敗 rustc 編譯；Struo 測試失敗或明確聲明為編譯、連結、測試、lint 或檢查的失敗 action。 |
| `infrastructure_tooling` | 由於工具、依賴項或環境失敗，build 無法正常執行。 | Gradle 配置、依賴解析、輸入/輸出或記憶體失敗；Bazel 結構化的基礎設施失敗及 [已記錄的 exit code](https://bazel.build/run/scripts)；Struo 基礎設施 action 錯誤。 |
| `unknown` | 報告中沒有足夠的證據來對失敗進行分類。 | 任意指令、缺失的診斷資訊，以及缺乏結構化證據的舊報告。 |

Gradle 配置階段的失敗，包括 build 腳本中的錯誤，都被歸類為基礎設施/工具，因為 task 執行無法繼續。

沒有明確類別元數據或記錄的失敗 rustc 編譯的 Cargo 失敗保持為 `unknown`；單獨失敗的 `check` 或 `test-build` 指令不足以確立驗證失敗。Cargo task 重用計數器和估算避免的編譯器工作永遠不會提供實際快取節省時間或 Gradle 的累計 task 時間指標。

明確的 `tuist.failure_category` 元數據會覆蓋自動分類。否則，當 build 中同時出現基礎設施和驗證證據時，基礎設施證據優先。失敗的任意腳本不被假定為編譯器或測試失敗。歷史報告可以使用 Tuist 已存儲的證據，但新的 reporter 欄位不會回填缺失的資訊。自動 reporter 元數據使用現有 20 個條目自訂元數據限制內的可用空間。

`buildFailureReasons` 回應保留其 `all` 列以確保相容性。標準儀表板會從失敗類別圖表中過濾掉該總計，並單獨顯示總失敗數。舊版 `gradleFailureReasons` 查詢保留其原本的三個類別列。

## 查詢選項 {#query-options}

數值查詢使用以下 `queryType` 值：

| 查詢 | 查詢類型 |
| --- | --- |
| 建構健康度 | `buildHealth` |
| Xcode 建構耗時 | `buildDuration` |
| 測試耗時 | `testDuration` |

`resultMode` 欄位控制結果的返回方式：

| 結果 | 值 | 行為 |
| --- | --- | --- |
| 時間序列 | `series` | 每個間隔一個值。 |
| 整個期間 | `total` | 根據範圍內所有執行計算出的一個值。 |

篩選標籤對應至這些查詢欄位：

| 篩選 | 查詢欄位 | 適用於 |
| --- | --- | --- |
| 環境 | `environment` | 所有查詢 |
| 分支 | `gitBranch` | 建構健康度查詢與表格 |
| 工作負載 | `workload` | 建構健康度查詢與表格 |
| 狀態 | `status` | 建構健康度查詢、表格及 Xcode 時間 |
| Scheme | `scheme` | Xcode 建構與測試時間 |
| 設定 | `configuration` | Xcode 建構耗時 |
| 建構類型 | `category` | Xcode 建構耗時 |

環境值為 `any`, `ci`（自動建構）與 `local`。狀態值為 `success`, `failure`，以及針對建構健康度查詢的 `cancelled`；省略該值以包含所有狀態。建構類型值為 `clean` 與 `incremental`；省略該值以包含兩者。

空的建構健康度間隔計數為零，且沒有平均時間、時間百分位數或成功率值。慢建構閾值仍使用完整的選取範圍。獨立的測試時間查詢對空的時間序列間隔返回零。整個期間的百分位數是根據執行計算，而非根據間隔百分位數。建構健康度百分位數使用精確聚合；獨立的 Xcode 與測試時間查詢則使用近似百分位數。

建構健康度時間序列會在選取範圍的開頭放置一個不完整的第一個區間，使其保持可見。舊版 Gradle 查詢保留其原始的區間時間戳。

所有查詢接受最多 366 天的日期範圍。其邊界與時間戳有所不同：

| 查詢 | 使用的時間戳 | 範圍邊界 |
| --- | --- | --- |
| 建構健康狀況：Xcode、Bazel、Cargo、Gradle | 記錄插入時間 | 包含開始時間，不包含結束時間 |
| 建構健康狀況：Struo | 執行開始時間 | 包含開始時間，不包含結束時間 |
| Xcode 建構耗時 | 記錄插入時間 | 不包含開始和結束時間 |
| 測試耗時 | 記錄執行時間 | 包含開始和結束時間 |

### 儀表板變數

為專案同支援嘅篩選條件使用儀表板變數。分支同工作負載變數使用以下查詢：

| 變數 | 查詢 |
| --- | --- |
| 分支 | `buildBranches account/project` |
| 工作負載 | `buildWorkloads account/project` |

篩選條件只接受一個確切值。對於分支同工作負載變數，請將「全部」選項嘅自訂值設為 `__tuist_all__`。其他篩選條件使用內建嘅「任何」選項或留空。唔支援多重選取同正規表達式。

## 上報自訂元數據 {#custom-metadata}

Xcode、Bazel、Cargo 同 Gradle 建構接受以下可選元數據值：

| 鍵 | 接受嘅值 |
| --- | --- |
| `tuist.workload` | 取代預設分組嘅工作負載名稱。 |
| `tuist.failure_category` | `verification` 或 `infrastructure_tooling`. |
| `tuist.cache_work_avoided_ms` | 僅限 Gradle。自動上報嘅避開工作估計值，以整數毫秒計算，最長 365 日。 |
| `tuist.cache_time_saved_ms` | 0 至 31,536,000,000（365 日）嘅整數毫秒。 |

透過你嘅建構整合自訂元數據設定嚟提供呢啲值：

```json
{
  "custom_metadata": {
    "values": {
      "tuist.workload": "Release verification",
      "tuist.failure_category": "verification",
      "tuist.cache_time_saved_ms": "12000"
    }
  }
}
```

僅當你擁有該建構嘅經過時間測量或已記錄嘅估計值時，先上報快取節省量。當工作並行執行時，單靠快取命中同累計工作耗時無法確定節省嘅經過時間。缺失嘅快取節省量將保持未知。缺失嘅失敗類別元數據會回退到已記錄嘅證據，如下述 [建構系統](#build-systems)。資料保留政策不變。

## 警示同 Slack {#alerts-and-slack}

建立一個由 Grafana 管理嘅警示規則，使用數值指標。例如：

| 指標 | 識別碼 | 範例條件 |
| --- | --- | --- |
| 建構成功率 | `success_rate` | 低於 99% |
| 失敗嘅建構 | `failed_builds` | 大於零 |
| 第 90 百分位數時長 | `p90` | 超出團隊時長限制 |

使用 **整個期間** 以取得評估窗口內的單一數值，或將時間序列縮減為單一數值。在「整個期間」模式下進行時長查詢時，請選擇一個序列。

- 使用固定的專案和篩選器值。在背景警示評估期間，無法使用儀表板變數。
- 警示請使用數值查詢。若要監控工作負載，請將建置健康狀態查詢篩選至該工作負載。
- 設定規則在沒有建置或回報快取節省資料的間隔期間的無資料行為。

設定 [Slack 聯絡點](https://grafana.com/docs/grafana/latest/alerting/configure-notifications/manage-contact-points/integrations/configure-slack/) ，並透過 Grafana 的通知政策將規則路由至該聯絡點。Grafana 會傳送通知並儲存 Slack 憑證。

## 升級現有儀表板 {#upgrading}

現有的時長面板會保留其查詢、篩選器、序列名稱和單位。已儲存的 Gradle 健康狀態面板和變數也會繼續運作。

請另外匯入標準儀表板以使用共用的建置健康狀態查詢。現有儀表板不會自動移轉。共用查詢需要提供建置健康狀態端點的 Tuist 伺服器；現有的時長查詢仍可與較舊的伺服器搭配使用。

## 需求 {#requirements}

- Grafana 10.4 或更新版本。
- 具備讀取你想要繪製圖表之專案和指標權限的 Tuist 權杖。請參閱 [驗證](#authentication) 下方的

## 驗證 {#authentication}

儀表板和背景警示評估請使用<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。授予 `project:builds:read` 以讀取建置指標，授予 `project:tests:read` 以讀取測試時長，並限制只能存取你想要繪製圖表的專案。只需要你使用之指標的範圍即可。請按照<.localized_link href="/guides/server/authentication#creating-an-account-token">權杖建立說明</.localized_link>來產生權杖。

此整合也接受現有專案權杖用於其所屬專案，以及具備使用者讀取權限的<.localized_link href="/guides/server/authentication#as-a-user">使用者存取權杖</.localized_link>。使用者存取權杖的有效期限較短。Grafana 會儲存你提供的權杖，不會重新整理或重複使用你的本機 Tuist 登入；權杖過期時請予以更換。帳戶權杖可讓你獨立於使用者的登入工作階段來控制專案存取權限、權限和到期日。

## 設定 {#configuration}

新增資料來源並設定：

| 欄位 | 已儲存的設定 | 備註 |
| --- | --- | --- |
| 伺服器 URL | `jsonData.url` | 預設為 `https://tuist.dev`. |
| 權杖 | `secureJsonData.apiToken` | Tuist bearer 權杖，以加密方式儲存。 |

選取 **儲存並測試** 以檢查連線。Grafana 會列出可存取的專案，然後針對第一個專案檢查建置和測試的讀取權限。

## 安裝 {#installation}

### 從 Grafana 目錄 {#from-the-grafana-catalog}

發佈後，請像其他資料來源一樣從以下位置安裝： **連線 → 新增連線 → Tuist**, 或使用 `grafana-cli plugins install tuist-metrics-datasource`.

### 發佈前 (自架 Grafana) {#before-it-is-published-self-hosted-grafana}

插件喺獲批加入目錄前屬於未簽名狀態。喺自託管實例上，你可以選擇：

- **允許未簽名** — 將 `tuist-metrics-datasource` 加入 `allow_loading_unsigned_plugins`（或 `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS=tuist-metrics-datasource`），再將構建好嘅插件放入插件目錄。
- **私有簽名** 用於你嘅實例 — `npm run sign -- --rootUrls https://grafana.example.com`（URL 必須符合實例嘅 `root_url`），然後分發 zip 檔案。

[Grafana Cloud 要求使用目錄中嘅插件](https://grafana.com/docs/grafana-cloud/learn-and-build/get-started/learn/find-and-use-plugins/) 並唔支援未簽名或手動上傳嘅插件。
