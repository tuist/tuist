---
{
  "title": "Grafana",
  "titleTemplate": ":title | 整合 | 指南 | Tuist",
  "description": "在 Grafana 中監控 Tuist 建置健康狀況、執行時間與快取節省量，並為團隊設定警示。"
}
---

# Grafana 整合 {#grafana}

Tuist 資料來源可讓你在 Grafana 中使用建置、測試與快取指標，包括執行時間、失敗次數以及快取所節省的時間。你可以圍繞團隊關注的專案與指標建置儀表板，或將 Tuist 指標與公司現有儀表板中的其他資料來源結合。使用 Grafana 的警示規則與通知管道，在建置變慢或失敗增加時通知團隊。

## 可用指標 {#metric-definitions}

表格列出可讀標籤及其查詢識別碼。建置健康狀況查詢使用 `metric` 欄位中的識別碼；建置與測試執行時間查詢則選擇 `average`, `p50`, 、`p90` 或 `series` 欄位中的 `p99`。

### 建置次數與可靠性

| 指標 | 識別碼 | 衡量指標 |
| --- | --- | --- |
| 建置次數 | `builds` | 已記錄的建置次數。 |
| 成功建置 | `successful_builds` | 成功完成的建置。 |
| 失敗的建置 | `failed_builds` | 失敗的建置。 |
| 已取消建置 | `cancelled_builds` | 記錄為已取消的建置。請參閱 [建置系統差異](#build-systems). |
| 建置成功率 | `success_rate` | 成功 ÷ (成功 + 失敗)，以百分比表示。 |
| 失敗或緩慢的建置 | `builds_needing_attention` | 失敗或緩慢的建置，每次建置計算一次。 |

### 建置與測試執行時間

| 指標 | 識別碼 | 衡量指標 |
| --- | --- | --- |
| 平均執行時間 | `average` | 所選執行的平均執行時間。 |
| 中位數執行時間 | `p50` | 執行時間的第 50 百分位數。 |
| 第 90 百分位數耗時 | `p90` | 90% 的執行落於此時間或以下。 |
| 第 99 百分位數執行時間 | `p99` | 99% 的執行落於此時間或以下。 |
| 緩慢建置閾值 | `slow_build_threshold` | 第 90 百分位數執行時間，或以毫秒為單位的固定限制。 |

測試執行時間指標使用 Tuist 中記錄的測試執行。緩慢建置閾值僅適用於建置：當建置執行時間超過該閾值時，即視為緩慢建置。已取消的建置會單獨計算，並從建置成功率中排除。

### 快取節省

| 指標 | 識別碼 | 衡量指標 |
| --- | --- | --- |
| 累計儲存的任務時間 (Gradle) | `cache_work_avoided` | 快取命中所避免的預估任務執行時間總和。 |
| 回報累計任務時間的建置 | `cache_work_avoided_samples` | 具有完整預估值的建置。 |
| 回報的快取節省時間 | `cache_time_saved` | 回報的經過時間節省總和。 |
| 回報快取節省時間的建置 | `cache_time_saved_samples` | 具有有效節省數值的建置。 |

Gradle 外掛程式會自動回報本機與遠端任務快取命中所避免的預估工作量。針對每個快取任務，它會從 Gradle 儲存的原始執行時間中減去任務的還原時間，最小值為零。建置預估會將這些值加總。平行任務可能會重疊，因此這是累計任務時間，而非儲存的建置經過時間。已是最新與跳過的任務會被排除。

沒有任務快取命中的建置會回報零。如果任何快取任務缺少其原始時間、遙測不完整，或自訂中繼資料映射沒有空間，外掛程式會省略該預估。較舊的外掛程式版本與其他建置系統不會回報此資訊。請將回報數量與總建置數進行比較以檢查涵蓋範圍。

回報的經過時間節省來自 `tuist.cache_time_saved_ms` 中繼資料。此指標與自動預估保持獨立。

當沒有建置回報時，快取節省沒有數值。Struo 目前不記錄此測量值。快取命中率與未命中率無法透過此資料來源取得。

### 資料表

這些識別碼是查詢 `queryType` 欄位的值。

| 資料表 | 查詢類型 | 內容 |
| --- | --- | --- |
| 依工作負載劃分的健康狀態 | `buildWorkloads` | 建置數量、成功率、中位數與第 90 百分位數時間。 |
| 失敗類別 | `buildFailureReasons` | 所有失敗項目及依失敗類別劃分的數量。 |
| 近期失敗的建置 | `buildRecentFailures` | 最新 100 次失敗，附有 Tuist 的連結。 |

近期失敗包含開始時間、時間長度、使用者、分支與要求的任務。失敗類別為 `verification`, `infrastructure_tooling` 與 `unknown`.

工作負載摘要與分支/工作負載值清單最多會傳回 1000 個值。建置健康狀態變數查詢使用過去 90 天；舊版 Gradle 變數查詢保留其現有的歷史時間範圍。Bazel 會顯示工具回報的建置使用者。其他整合會顯示與回報憑證相關的帳戶。當沒有記錄使用者時，歷史 Bazel 和 Struo 執行，以及使用專案憑證回報的 Struo 執行，會顯示為未知。

使用「建置執行」上的「失敗類別」篩選器來尋找相符的失敗。該類別會顯示在建置詳細資料中，並附有說明其含義的資訊提示；預設概觀和「建置執行」資料表保留其現有欄位。成功、已取消和未完成的建置沒有失敗類別。Gradle 的「快取分析」卡片和建置詳細資料會顯示「累計儲存的任務時間」；工具提示會說明預估和平行任務的影響。快取小工具會使用相同的篩選器，將選取的範圍與緊接在前的等長期間進行比較。比較是中性的：較大的總數可能反映更多的建置。缺少先前的預估會顯示無比較；記錄的零基準會顯示絕對增加量而非百分比。

## 標準儀表板 {#what-you-can-query}

匯入 [建置健康狀態儀表板](https://github.com/tuist/tuist/blob/main/grafana-datasource/src/dashboards/build-health.json)，然後選取您的資料來源和專案。它包含建置數量、成功率、中位數與第 90 百分位數時間、建置過慢閾值、中性的失敗或過慢建置數量、分組的快取節省與回報涵蓋範圍，以及三個失敗與工作負載資料表。視需要新增其他可用指標的面板。自動過慢閾值是所選期間本身的第 90 百分位數；高於此閾值的建置不一定表示發生衰退。為時間目標警示設定固定閾值。快取面板會優先顯示 Gradle 的自動累計任務時間預估及其涵蓋範圍，接著是明確回報的經過時間節省及其涵蓋範圍。

## 建置系統 {#build-systems}

建置健康狀態查詢和標準儀表板支援 Bazel、Cargo、Struo、Gradle 和 Xcode。Tuist 會從您的專案中選取建置系統。建置健康狀態查詢或標準儀表板目前不支援混合專案。

| 建置系統 | 工作負載 | 取消回報 | 快取節省 |
| --- | --- | --- | --- |
| Bazel | 指令 | 結束代碼 8，`run` 除外 | 需要自訂中繼資料 |
| Cargo | 指令 | 未區分；計數為零 | 耗時節省需要自訂中繼資料；避免的編譯器工作不計入耗時節省 |
| Struo | 指令種類 | 記錄的取消原因 | 未記錄 |
| Gradle | 任務群組 | 回報的取消 | 自動估算避免的工作量；耗時節省需要自訂中繼資料 |
| Xcode | Scheme | 未區分；計數為零 | 需要自訂中繼資料 |

處理中的記錄和未完成的執行會被排除。Bazel 包含 build、test、run 和 coverage 指令。Struo 包含已完成的 build、test 和一般執行。Cargo 包含 `build` 等建置指令, `check` 和 `test-build`；舊版測試執行報告不包含在建置健康狀況中。Cargo 最近的失敗會優先使用記錄的開始時間，若無則使用插入時間；遺失的持續時間將保持為不可用，而非零。

Gradle 將任務分為插樁測試、單元測試、lint/檢查、assemble/package 或其他，並依此優先順序排列。每個建置屬於一個工作負載。自訂中繼資料可以覆寫 Xcode、Bazel、Cargo 和 Gradle 的工作負載。

### 失敗類別

| 類別 | 意義 | 記錄的證據 |
| --- | --- | --- |
| `verification` | 程式碼編譯、連結、測試或檢查失敗。 | Gradle 驗證或編譯例外狀況及已知失敗的任務類型；Xcode 編譯器與連結器問題；Bazel 結構化的非零編譯器/測試動作結果；Cargo 記錄的 rustc 編譯失敗；Struo 測試失敗或明確宣告為編譯、連結、測試、lint 或檢查的失敗動作。 |
| `infrastructure_tooling` | 由於工具、相依性或環境失敗，建置無法正常執行。 | Gradle 設定、相依性解析、輸入/輸出或記憶體失敗；Bazel 結構化的基礎設施失敗及 [記錄的結束代碼](https://bazel.build/run/scripts)；Struo 基礎設施動作錯誤。 |
| `unknown` | 報告中沒有足夠的證據來分類此失敗。 | 任意指令、缺少診斷資訊，以及沒有結構化證據的舊版報告。 |

Gradle 設定階段的失敗（包含建置腳本中的錯誤）會被歸類在基礎設施/工具下，因為任務執行無法繼續。

沒有明確類別中繼資料或記錄的 rustc 編譯失敗的 Cargo 失敗會保持為 `unknown`；單獨失敗的 `check` 或 `test-build` 指令不足以確立驗證失敗。Cargo 任務重用計數器和估算避免的編譯器工作，永遠不會提供耗時的快取節省或 Gradle 的累計任務時間指標。

明確的 `tuist.failure_category` 中繼資料會覆寫自動分類。否則，當建置中同時發生基礎設施和驗證證據時，基礎設施證據優先。失敗的任意腳本不會被假定為編譯器或測試失敗。歷史報告可以使用 Tuist 已儲存的證據，但新的報告器欄位不會回填遺失的資訊。自動報告器中繼資料會使用現有 20 筆自訂中繼資料限制內的可用空間。

`buildFailureReasons` 回應會保留其 `all` 列以確保相容性。標準儀表板會將該總數從「失敗類別」圖表中篩選掉，並單獨顯示總失敗次數。舊版 `gradleFailureReasons` 查詢會保留其原本的三個類別列。

## 查詢選項 {#query-options}

數值查詢使用以下 `queryType` 值：

| 查詢 | 查詢類型 |
| --- | --- |
| 建置健康度 | `buildHealth` |
| Xcode 建置時間 | `buildDuration` |
| 測試時間 | `testDuration` |

`resultMode` 欄位控制結果的返回方式：

| 結果 | 數值 | 行為 |
| --- | --- | --- |
| 時間序列 | `series` | 每個區間一個數值。 |
| 整個期間 | `total` | 根據範圍內所有執行計算出的一個數值。 |

篩選器標籤對應至這些查詢欄位：

| 篩選器 | 查詢欄位 | 可用於 |
| --- | --- | --- |
| 環境 | `environment` | 所有查詢 |
| 分支 | `gitBranch` | 建置健康度查詢與表格 |
| 工作負載 | `workload` | 建置健康度查詢與表格 |
| 狀態 | `status` | 建置健康度查詢、表格與 Xcode 時間 |
| Scheme | `scheme` | Xcode 建置與測試時間 |
| 設定 | `configuration` | Xcode 建置時間 |
| 建置類型 | `category` | Xcode 建置時間 |

環境數值為 `any`, `ci` (自動建置) 和 `local`。狀態數值為 `success`, `failure`，以及建置健康度查詢的 `cancelled`；省略數值則包含所有狀態。建置類型數值為 `clean` 和 `incremental`；省略數值則包含兩者。

空的建置健康度區間計數為零，且沒有平均時間、時間百分位數或成功率數值。慢建置閾值仍使用完整的選取範圍。獨立的測試時間查詢對空的時間序列區間返回零。整個期間的百分位數是根據執行計算，而非區間百分位數。建置健康度百分位數使用精確聚合；獨立的 Xcode 和測試時間查詢使用近似百分位數。

建置健康度時間序列會在選取範圍的開頭放置一個不完整的第一個資料桶，使其保持可見。舊版 Gradle 查詢會保留其原始資料桶的時間戳記。

所有查詢接受最多 366 天的日期範圍。其邊界和時間戳記有所不同：

| 查詢 | 使用的時間戳記 | 範圍邊界 |
| --- | --- | --- |
| 建置健康度：Xcode、Bazel、Cargo、Gradle | 記錄插入時間 | 包含開始，排除結束 |
| 建置健康度：Struo | 執行開始時間 | 包含開始，排除結束 |
| Xcode 建置時間 | 記錄插入時間 | 排除開始與結束 |
| 測試時間 | 記錄的執行時間 | 包含開始與結束 |

### 儀表板變數

為專案和支援的篩選器使用儀表板變數。分支和工作負載變數使用以下查詢：

| 變數 | 查詢 |
| --- | --- |
| 分支 | `buildBranches account/project` |
| 工作負載 | `buildWorkloads account/project` |

篩選器接受一個精確值。對於分支和工作負載變數，請將「全部」選項的自訂值設定為 `__tuist_all__`。其他篩選器使用其內建的「任何」選項或空值。不支援多重選取和正規表示式。

## 回報自訂中繼資料 {#custom-metadata}

Xcode、Bazel、Cargo 和 Gradle 建置接受以下選用的中繼資料值：

| 鍵 | 接受的值 |
| --- | --- |
| `tuist.workload` | 取代預設分組的工作負載名稱。 |
| `tuist.failure_category` | `verification` 或 `infrastructure_tooling`. |
| `tuist.cache_work_avoided_ms` | 僅限 Gradle。自動回報的避免執行工作估計值，以整數毫秒為單位，最多 365 天。 |
| `tuist.cache_time_saved_ms` | 從 0 到 31,536,000,000（365 天）的整數毫秒。 |

透過建置整合的自訂中繼資料組態來提供它們：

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

僅當您有該建置的耗時測量或記錄的估計值時，才回報快取節省。當任務並行執行時，僅靠快取命中和累積任務持續時間無法確定節省的耗時。缺少的快取節省仍為未知。缺少的失敗類別中繼資料會改用記錄的證據，如下列 [建置系統](#build-systems)。資料保留不變。

## 警示與 Slack {#alerts-and-slack}

使用數值指標建立由 Grafana 管理的警示規則。例如：

| 指標 | 識別碼 | 範例條件 |
| --- | --- | --- |
| 建置成功率 | `success_rate` | 低於 99% |
| 失敗的建置 | `failed_builds` | 高於零 |
| 第 90 百分位數耗時 | `p90` | 超出團隊的耗時限制 |

使用 **整個期間** 以取得評估視窗內的單一數值，或將時間序列縮減為單一數值。在「整個期間」模式下的耗時查詢中，請選擇一個序列。

- 使用固定的專案和篩選器值。在背景警示評估期間，儀表板變數無法使用。
- 為警示使用數值查詢。若要監控工作負載，請將建置健全度查詢篩選至該工作負載。
- 設定規則在沒有建置或回報快取節省量的區間內的無資料行為。

設定一個 [Slack 聯絡點](https://grafana.com/docs/grafana/latest/alerting/configure-notifications/manage-contact-points/integrations/configure-slack/) 並透過 Grafana 的通知政策將規則路由至該聯絡點。Grafana 會傳送通知並儲存 Slack 憑證。

## 升級現有儀表板 {#upgrading}

現有的耗時面板會保留其查詢、篩選器、序列名稱和單位。已儲存的 Gradle 健全度面板和變數也會繼續運作。

請另外匯入標準儀表板以使用共用的建置健全度查詢。現有儀表板不會自動移轉。共用查詢需要提供建置健全度端點的 Tuist 伺服器；現有的耗時查詢仍可在較舊的伺服器上運作。

## 需求 {#requirements}

- Grafana 10.4 或更新版本。
- 具有讀取你要繪製圖表之專案和指標權限的 Tuist 權杖。請參閱 [驗證](#authentication) 以下。

## 驗證 {#authentication}

為儀表板和背景警示評估使用<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>。授予 `project:builds:read` 以取得建置指標權限，授予 `project:tests:read` 以取得測試耗時權限，並將存取權限限制為你要繪製圖表的專案。僅需使用你所使用指標的範圍。請遵循<.localized_link href="/guides/server/authentication#creating-an-account-token">權杖建立說明</.localized_link>來產生一個。

此整合也接受現有專案權杖用於其自身的專案，以及具有使用者讀取權限的<.localized_link href="/guides/server/authentication#as-a-user">使用者存取權杖</.localized_link>。使用者存取權杖的有效期限較短。Grafana 會儲存你提供的權杖，且不會重新整理它或重複使用你的本機 Tuist 登入；請在權杖過期時予以替換。帳戶權杖可讓你獨立於使用者的登入工作階段來控制專案存取權限、權限和過期時間。

## 設定 {#configuration}

新增資料來源並設定：

| 欄位 | 已儲存的設定 | 備註 |
| --- | --- | --- |
| 伺服器 URL | `jsonData.url` | 預設為 `https://tuist.dev`. |
| 權杖 | `secureJsonData.apiToken` | Tuist bearer 權杖，以加密方式儲存。 |

選取 **儲存並測試** 以檢查連線。Grafana 會列出可存取的專案，然後針對第一個專案檢查建置和測試的讀取權限。

## 安裝 {#installation}

### 從 Grafana 目錄 {#from-the-grafana-catalog}

發布後，請像其他資料來源一樣從以下位置安裝： **Connections → Add new connection → Tuist**, 或使用 `grafana-cli plugins install tuist-metrics-datasource`.

### 在發布之前 (自行託管的 Grafana) {#before-it-is-published-self-hosted-grafana}

外掛程式在獲准上架目錄前皆為未簽署狀態。在自行託管的執行個體上，您可以選擇：

- **允許未簽署** - 將 `tuist-metrics-datasource` 加入 `allow_loading_unsigned_plugins`（或 `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS=tuist-metrics-datasource`），並將建置完成的外掛程式放入外掛程式目錄中。
- **自行簽署** 為您的執行個體進行簽署 - 執行 `npm run sign -- --rootUrls https://grafana.example.com`（URL 必須符合執行個體的 `root_url`），然後分發 zip 檔。

[Grafana Cloud 要求使用目錄中的外掛程式](https://grafana.com/docs/grafana-cloud/learn-and-build/get-started/learn/find-and-use-plugins/) 且不支援未簽署或手動上傳的外掛程式。
