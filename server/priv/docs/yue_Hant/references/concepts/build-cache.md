---
{
  "title": "咩係建構快取？本機同遠端建構快取詳解",
  "titleTemplate": ":title · Tuist",
  "description": "建構快取會重用之前建構嘅輸出。說明本機同遠端建構快取喺 Xcode、Gradle 同 Bazel 入面點運作、Xcode 快取係咩，以及幾時使用快取最著數。"
}
---
# 咩係建構快取？ {#what-is-a-build-cache}

建構快取會將各個建構步驟嘅輸出（例如編譯後嘅物件檔、模組、函式庫或測試結果）儲存喺一個由所有輸入內容計算出嚟嘅金鑰下：原始碼、編譯器參數、相依性、環境同工具鏈版本。當之後嘅建構需要某個步驟，而佢嘅輸入產生相同嘅金鑰時，建構系統就會直接攞用儲存咗嘅輸出，而唔會再執行一次該步驟。一個 **本機建構快取** 存在於單一機器上，可以加快該機器之後嘅建構速度。一個 **遠端建構快取** 係一個共用伺服器，俾多部機器讀寫，所以 CI 任務、團隊成員或者 AI 編程代理都可以重用其他人已經建構好嘅輸出。

## 建構快取、增量建構同 CI 快取 {#build-cache-incremental-build-and-ci-cache}

有三個概念通常都被稱為「快取」，但佢哋嘅運作方式各有不同：

- **增量建構** 重用已經存在於你自己建構目錄入面嘅輸出，並且只重新建構自上次喺該目錄建構以嚟有所變更嘅部分。佢哋通常依賴檔案時間戳或者同建構產物一齊儲存嘅相依性圖譜。切換分支、移動 checkout 或者喺全新機器上開始，都會令呢個狀態流失。
- **建構快取** 根據輸入內容嚟查找輸出，而唔係根據上次喺同一目錄建構咗啲咩。只要輸入相同，輸出就可以喺唔同分支、checkout 同機器之間重用。
- **CI 目錄快取** （例如 GitHub Actions 上嘅 `actions/cache`）會喺任務結束時儲存一個目錄，並喺下一個任務開始時，根據你選擇嘅金鑰（例如 lockfile 嘅 hash）還原佢。呢個係檔案傳輸，唔係建構快取：建構系統仍然會決定要重新建構啲咩，而且還原嘅目錄可能部分或完全過時。

相依性快取（例如下載咗嘅套件或者 Gradle 同 Swift 套件快取）又係另一回事：佢哋節省嘅係網絡下載，而唔係編譯時間。

## 建構快取嘅運作原理 {#how-a-build-cache-works}

支援快取嘅建構系統會將建構拆分為多個步驟（Bazel 稱為 actions，Gradle 稱為 tasks），並對每個步驟執行相同嘅操作：

1. **計算快取金鑰。** 建構系統會對所有可能影響輸出嘅輸入進行 hash 處理：輸入檔案內容、指令列或任務設定、相關環境變數同工具鏈。
2. **查找金鑰。** 佢會先檢查本機快取，如果有設定嘅話，再檢查遠端快取。
3. **命中或未命中。** 如果命中，佢會下載或複製儲存咗嘅輸出並跳過該步驟。如果未命中，佢會執行該步驟，並喺允許嘅情況下，將輸出上傳到該金鑰下。

大部分快取會將輸出儲存喺 **內容可尋址儲存** （CAS）入面，每個 blob 都以其自身內容嘅 hash 儲存，另外仲有一個獨立嘅索引，將快取金鑰對應到佢哋產生嘅輸出。相同嘅檔案只會儲存一次，客戶端可以驗證佢下載咗嘅內容。

呢個模型有一個嚴格要求：金鑰必須包含所有會改變輸出嘅輸入。如果一個步驟讀取咗建構系統唔知道嘅輸入，例如未宣告嘅檔案、環境變數、當前時間或者機器上安裝嘅工具，快取就可能返回與當前輸入唔匹配嘅輸出。建構系統將只依賴已宣告輸入嘅步驟稱為 **hermetic**. 相反嘅問題更常見亦都冇咁危險：如果金鑰包含唔相關嘅內容，例如絕對路徑或時間戳，就會喺每部機器上產生唔同嘅金鑰，導致快取永遠唔會命中。

## 各建構系統嘅快取運作方式 {#how-it-works-per-build-system}

### Gradle 建構快取 {#gradle}

呢個 [Gradle 建構快取](https://docs.gradle.org/current/userguide/build_cache.html) 會儲存可快取任務嘅輸出，例如 Java 同 Kotlin 編譯以及測試執行，並以任務類型、實作、輸入屬性同標準化輸入檔案作為金鑰。佢預設係關閉嘅。可以喺 `gradle.properties` 入面設定 `org.gradle.caching=true`，或者喺單次建構時使用 `--build-cache` 嚟啟用它。

- **本機。** 內建嘅本機快取係 Gradle 使用者主目錄下嘅一個目錄（預設為 `~/.gradle`）。一旦啟用建構快取，佢就會生效，並且 Gradle 會定期移除最近冇使用過嘅項目。
- **遠端。** 遠端快取喺 `settings.gradle(.kts)` 入面設定，例如使用 `HttpBuildCache`。當本機快取未命中時，Gradle 會從遠端快取下載輸出並儲存喺本機以供下次使用。遠端快取預設唔接受上傳；常見嘅設定係允許 CI 推送（喺 CI 環境運行時設定 `isPush = true`），而開發者機器只讀取。

Gradle 會將從快取還原嘅任務報告為 `FROM-CACHE`，呢個同 `UP-TO-DATE` 唔同：up-to-date 表示 Gradle 嘅增量建構發現任務嘅輸出已經就位，而唔係查詢快取。設定快取係第三個獨立功能，佢快取嘅係設定階段嘅結果，而唔係任務輸出。

### Bazel 遠端快取 {#bazel}

Bazel 會快取每個動作。其動作快取將動作的鍵（命令列、環境和輸入檔案的摘要）對應到動作的輸出，而輸出本身則存放在內容可定址的儲存庫中。

- **本機。** Bazel 將動作快取和建置輸出保留在其輸出基底中，讓你在單一工作區內獲得快速的增量建置。`--disk_cache=<path>` 新增了磁碟快取，可在同一台機器上的不同工作區和分支之間共用。
- **遠端。** `--remote_cache=grpcs://…`（或 `https://…`）將 Bazel 指向實作以下功能的遠端快取： [Remote Execution API](https://github.com/bazelbuild/remote-apis) 或純 HTTP 快取。`--remote_upload_local_results=false` 可將機器設為唯讀，這是許多團隊防止開發者機器寫入共用快取的方式。`--remote_download_minimal` 或 `--remote_download_toplevel`（「build without the bytes」）可避免下載本機建置永遠不需要的中繼輸出。

Bazel 也會快取測試結果：輸入未變更的測試會直接回報為 `(cached) PASSED` 而無需執行。遠端快取不同於遠端執行，後者的動作也會在遠端機器上執行；快取僅儲存結果。

### 什麼是 Xcode 快取？ {#xcode}

Xcode 使用多個容易混淆的快取和目錄。影響建置時間的包括：

- **DerivedData** (`~/Library/Developer/Xcode/DerivedData/<Project>-<hash>/`）儲存每個專案的建置產品、中繼檔案、索引、日誌和已解析的 Swift 套件。它是增量建置重複使用的狀態。刪除它是安全的，但該專案的下一次建置將是完整重建，且索引和套件解析會再次執行。
- **Clang 模組快取** (`~/Library/Developer/Xcode/DerivedData/ModuleCache.noindex/`）儲存已匯入的 C 和 Objective-C 模組及 SDK 框架的預先編譯 Clang 模組（`.pcm` 檔案），並在專案之間共用。啟用明確建置模組後，Xcode 會改為將模組作為一般建置任務來建置，並將它們保留在每個專案的中繼檔案中。刪除它是安全的；模組會依需求重新建置。
- **編譯快取** （Xcode 26 及更新版本，預設位於 DerivedData 內的 `CompilationCache.noindex`，可透過 `COMPILATION_CACHE_CAS_PATH` 設定）在 `COMPILATION_CACHE_ENABLE_CACHING = YES` 時，儲存 Swift、C 和 Objective-C 的內容定址編譯輸出。刪除它是安全的；原本可以重播的編譯會再次執行。
- **Swift Package Manager 快取** (`~/Library/Caches/org.swift.swiftpm/`）儲存已下載的套件儲存庫和跨專案共用的資訊清單。刪除它是安全的；套件會重新擷取。

`~/Library/Developer` 下的其他大型目錄不是建置快取，但在清理磁碟空間時經常會出現：`Xcode/Archives` 儲存已封存的 App 建置及其除錯符號（保留你可能需要用來符號化當機記錄的符號），`Xcode/iOS DeviceSupport` 儲存已連接裝置作業系統版本的符號，而 `CoreSimulator/Devices` 儲存模擬器及其資料（`xcrun simctl delete unavailable` 會移除不再安裝的執行階段模擬器）。

DerivedData 係 Xcode 嘅增量建構狀態，唔係以內容尋址嘅快取：佢同項目喺磁碟上嘅路徑同檔案時間戳記綁定。如果喺唔同路徑從 CI 快取還原 DerivedData，或者喺全新 checkout 後每個檔案嘅修改時間都改變咗，通常都會導致全面重新建構。

呢個 **編譯快取**, 係 Xcode 26 引入嘅 Xcode 建構快取，亦即本頁面所講嘅概念。佢根據輸入內容儲存編譯結果，並喺快取命中時重放，所以輸出可以喺分支切換同清理建構產物後保留。佢快取嘅係編譯，而唔係每個建構步驟：連結、資源處理同腳本階段仍然會執行。預設情況下，儲存區係本機專屬並位於 DerivedData 內，所以刪除成個 DerivedData 會將佢丟棄；只刪除項目嘅建構產物就會保留佢。Xcode 亦可以透過外掛程式（`COMPILATION_CACHE_ENABLE_PLUGIN` 同 `COMPILATION_CACHE_REMOTE_SERVICE_PATH`）將編譯快取連接到遠端快取服務，將佢變成共享遠端快取。

喺編譯快取出現之前，Xcode 項目跨機器重用工作主要係透過 **二進制快取** 成個模組：將依賴項建構為預先建構嘅框架或 XCFrameworks，並連結佢哋而唔係編譯原始碼。呢個做法係喺模組粒度而唔係編譯粒度運作，並會改變項目嘅建構方式。

## 延遲、blob 大小同 blob 數量 {#latency-blob-size-and-blob-count}

遠端快取命中並唔係免費。提取輸出時，每個請求都要等待前一個請求完成，產生固定延遲，加上傳輸位元組所需嘅時間：

**time ≈ R × L + S / B**

其中 *R* 係無法重疊嘅往返次數， *L* 係快取嘅往返延遲， *S* 係傳輸嘅位元組數量，而 *B* 係頻寬。邊個項主導取決於建構系統點樣將工作切割成區塊：

- **少量大型區塊會受頻寬限制。** 儲存粗粒度輸出嘅快取，例如 Gradle task 嘅打包輸出或二進制模組快取中嘅預編譯框架，會發出較少請求，每次傳輸幾 MB。200 MB 嘅輸出集喺 100 Mbit/s 下大約需要 16 秒，喺 1 Gbit/s 下則唔夠 2 秒，而多幾毫秒嘅延遲幾乎冇影響。
- **好多細小 blob 受限於延遲。** 細粒度快取，例如 Bazel 嘅 per-action cache 同 Xcode 嘅 compilation cache，會發出數千個請求去獲取幾 KB 嘅 blob，其中好多只係查詢 key 是否存在。喺 2,000 次查找、每次 8 個並發、40 ms 延遲嘅情況下，構建單係往返就要等大約 10 秒，無論 blob 有幾細。如果延遲係 2 ms，同樣嘅查找只需大約半秒。呢度增加頻寬幫唔到手；拉近快取距離先至有用。
- **快取未命中同樣要付出往返成本。** 每次未命中嘅查找都會增加延遲，而冇慳返任何工作。一個距離遠且命中率低嘅快取，可能會令構建比完全冇遠端快取仲慢。
- **數量會放大兩者嘅影響。** Blob 嘅數量隨住項目結構增長：由好多細模組或 target 組成嘅圖，會產生比少數大型模組更多、更細嘅輸出。拆分項目可以改善並行同失效處理，但會令構建對快取延遲更敏感。

只有當獲取輸出快過重新計算時，快取命中先至有價值，而呢個比較會隨距離改變。本地需要 50 ms 嘅編譯，喺同網絡嘅快取命中係好事，但喺另一個大陸嘅快取命中就係差事。呢個就係點解遠端快取嘅調整手段主要集中喺延遲同請求數量，而唔係純粹嘅頻寬：

- **將快取放喺靠近構建運行嘅地方**, 即係同 CI runner 喺同一個區域或網絡，並盡可能靠近開發者。
- **重疊請求。** Bazel 嘅 Remote Execution API 會批量處理存在性檢查（`FindMissingBlobs`）同細小讀取，而 `--remote_max_connections` 會限制並發數。Xcode 嘅 `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 會將 compilation cache 查找同構建嘅其餘部分一齊運行，而唔係喺佢嘅執行線程上。HTTP/2 可以喺一個連接上多工傳輸多個請求。
- **減少下載。** Bazel 嘅 `--remote_download_minimal` 會跳過中間輸出，而本地快取層，例如 Bazel 嘅 `--disk_cache` 或 Gradle 嘅本地構建快取，可以喺冇網絡請求嘅情況下處理重複命中。
- **壓縮大型 blob。** 當快取支援時，Bazel 嘅 `--remote_cache_compression` 會使用 zstd，呢個對受限於頻寬嘅傳輸有幫助，但對受限於延遲嘅傳輸幫助唔大。

## 常見陷阱 {#common-pitfalls}

- **未聲明嘅輸入。** 某個 step 讀取咗唔屬於其 key 嘅檔案、環境變數或工具。咁快取就可能返回由唔同輸入構建嘅輸出。喺 Gradle 中，聲明自訂 task 嘅每個輸入；喺 Bazel 中，保持 action 嘅封閉性，並考慮使用 `--incompatible_strict_action_env`，以免主機 `PATH` 洩漏入去。
- **機器特定嘅 key。** 嵌入喺輸入或輸出中嘅絕對路徑、用户名稱同構建時間戳會令 key 喺唔同機器之間唔同，導致遠端快取永遠無法命中。Gradle 嘅 path sensitivity、Bazel 嘅 relative execution paths，同 Xcode 中嘅 Clang 同 Swift prefix-mapping 設定，就係為咗消除呢啲差異。
- **靠近圖根節點嘅易變輸入。** 將構建編號、commit hash 或日期印記喺所有嘢都依賴嘅模組中，會令每次構建時其上層嘅所有嘢都失效。盡可能遲啲注入易變值，理想情況下只係注入到 release 構建中。
- **工具鏈不匹配。** 唔同嘅 compiler、JDK 或 Xcode 版本會產生唔同嘅 key。呢個係正確嘅行為，但混合版本嘅機羣實際上會分割快取。
- **受污染或唔受信任嘅寫入。** 帶有未提交更改或非封閉設定嘅開發者機器，可能會上傳俾其他人重用嘅輸出。好多團隊只允許受信任分支上嘅 CI 寫入遠端快取，並令其他所有機器設為唯讀。唔受信任嘅 pull request 嘅構建唔應該寫入受信任構建所讀取嘅快取。
- **忽略傳輸成本。** 一個運行只需 50 毫秒嘅 step，從遠端快取獲取可能需時更長。請參閱 [延遲、blob 大小同 blob 數量](#latency-blob-size-and-blob-count).
- **隱藏嘅測試執行。** 當測試係確定性時，快取測試結果係正確嘅，但亦都意味着一旦通過嘅不穩定測試會喺唔運行嘅情況下繼續顯示為通過。請參閱 <.localized_link href="/references/concepts/flaky-test">什麼係不穩定測試？</.localized_link>.

## 如何衡量構建快取 {#how-to-measure-a-build-cache}

快取嘅價值在於佢端到端慳返幾多，而唔單止係命中率：

- **按工作量加權嘅命中率。** 計算每個 step 嘅命中同未命中，但按每個 step 嘅運行時間加權。喺低成本 step 上 95% 嘅命中率，可能比喺最慢編譯上 50% 嘅命中率慳得少。
- **冷、暖同典型構建。** 比較空快取嘅構建、完全暖快取嘅構建，同人們實際運行嘅構建，例如細微更改後 pull request 嘅 CI。最後一個先係最重要嘅數字。
- **快取本身花費嘅時間。** 測量請求數量、延遲、字節數，同下載同上傳花費嘅時間。如果大部分時間都係等待好多細小請求，拉近快取距離比增加頻寬更有幫助；如果係傳輸少數大型 blob，頻寬同壓縮就更重要。
- **點解會快取未命中** 比較兩部機器上同一個步驟嘅快取鍵。Gradle 可以用 `-Dorg.gradle.caching.debug=true` 印出每個鍵背後嘅輸入，Bazel 可以寫入執行日誌 (`--execution_log_compact_file`) 俾你比較兩次 build 嘅差異，而 Xcode 喺 `COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES` 時會喺 build log 入面報告編譯快取命中同未命中嘅情況.

## 唔值得用嘅情況 {#when-it-isnt-worth-it}

Build cache 會增加基礎設施、安全邊界同一類新嘅 bug。佢唔一定係最適合嘅工具：

- **細或者快嘅 build** 如果 clean build 只需要一分鐘，remote cache 幫唔到幾多，而且網絡來回傳輸反而可能令佢變慢。
- **設計上注定會 miss 嘅 build** 如果大部分 build 都改咗 graph 根部附近嘅輸入，喺修正呢個問題之前 cache 都幫唔到手。先修正 invalidation；cache 只會跳過輸入完全匹配嘅工作。
- **持久化嘅 build 機器** 如果 CI 機器喺同一個 branch 嘅唔同 job 之間保留 build 目錄，佢本身已經可以進行增量 build。Shared cache 喺機器係短暫存在、有好多 branch，或者開發者同 CI 需要重用彼此工作嘅時候先會幫到手。
- **暫時仲未修得好嘅非 hermetic build** 偶爾會返回錯誤輸出嘅 cache 會消耗更多信任，多過佢節省嘅時間。先確保你 cache 嘅步驟係可重現嘅，或者將有問題嘅步驟設為唔 cache（例如用 Bazel 嘅 `no-remote-cache` tag）。
- **慢或者距離遠嘅網絡** 如果 cache 離 build 運行嘅地方好遠，喺全面推廣之前請先量度傳輸時間。

## 用 Tuist 實現 Build caching {#build-caching-with-tuist}

[Tuist](https://tuist.dev) 提供一個 remote cache，可以接入每個 build system 自己嘅 caching，令開發者機器、CI 同 coding agents 可以重用彼此嘅輸出，同時佢會記錄命中、未命中同傳輸時間，等你可以評估效果：

- <.localized_link href="/guides/features/cache/xcode-cache">Xcode cache</.localized_link> 將 Xcode 嘅編譯 cache 連接至 shared remote cache，適用於 Xcode 26 或以上版本嘅任何 Xcode project。
- <.localized_link href="/guides/features/cache/module-cache">Module cache</.localized_link> 喺用 Tuist 生成嘅 project 入面，用預先編譯好嘅 binary 取代成個 module。
- <.localized_link href="/guides/features/cache/gradle-cache">Gradle cache</.localized_link> 同 <.localized_link href="/guides/features/cache/bazel-cache">Bazel cache</.localized_link> 分別作為 Gradle remote build cache 同 Bazel 嘅 Remote Execution API cache。
- <.localized_link href="/guides/features/cache">Cache</.localized_link> 列出所有支援嘅 build system，包括 Elixir 同 Struo。
- [慢嘅 build](https://tuist.dev/solutions/slow-builds) 係一個實用指南，教你喺選擇 cache 之前搵出值得移除嘅工作。
- [Build systems 嘅物理學](https://tuist.dev/blog/2026/08/25/the-physics-of-build-systems) 同 [Kura](https://tuist.dev/blog/2026/09/14/kura) 透過 Tuist cache 嘅量度數據，解釋 module cache、Xcode 嘅編譯 cache、Bazel 同 Gradle 之間 artifact 大小同請求數量嘅差異。
