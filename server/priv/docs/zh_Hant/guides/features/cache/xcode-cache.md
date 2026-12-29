---
{
  "title": "Xcode 快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 的 Xcode 快取整合，加速本機與 CI 上的 Xcode 建置。"
}
---
# Xcode 快取 {#xcode-cache}

Tuist 支援 Xcode 編譯快取，讓團隊能利用建置系統的快取功能來共用編譯產物。

Xcode 快取於 Xcode 26 中引入。你也可能看到它被稱為 Xcode 建置快取；它會根據輸入內容重複使用編譯產物，而 Tuist 的遠端快取則讓這些產物能在不同機器間共用。如需了解它與 DerivedData 及 Clang 模組快取的關係，請參閱 <.localized_link href="/references/concepts/build-cache#xcode">什麼是 Xcode 快取？</.localized_link>。若要了解快取消除了緩慢建置的哪個部分，以及專案中應優先修正的問題，請參閱 [緩慢的建置](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **與模組快取搭配使用**
>
> Xcode 快取與 <.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link> 在不同粒度層級運作並相輔相成。模組快取會在建置執行前，將整個模組替換為預先建置的 `.xcframework`，而 Xcode 快取則在建置期間重複使用編譯輸出。

> [!TIP]
> **在開發者機器上，請保留 `CompilationCache.noindex` ，當你在清除**
>
> 預設情況下，編譯快取儲存區位於 `DerivedData`，因此刪除 `DerivedData` 會將其與建置產物一起丟棄。在開發者機器上，建議僅刪除建置產物：重新建置時會從磁碟上的儲存區重放，而無需抓取任何內容。

## 設定 {#setup}

如果你還沒有 Tuist 帳號和專案，可以透過執行以下指令來建立：

```bash
tuist init
```

一旦你有了 `Tuist.swift` 檔案並參照你的 `fullHandle`，你就可以透過執行以下指令來為專案設定快取：

```bash
tuist setup cache
```

此指令會建立一個 [LaunchAgent](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) ，在啟動時執行本機快取服務，供 Swift [建置系統](https://github.com/swiftlang/swift-build) 用來共用編譯產物。請先在開發者機器上執行它，並將其作為每個 CI 作業設定的一部分。

若要在 CI 上設定快取，請確保你已 <.localized_link href="/guides/server/authentication#continuous-integration">通過驗證</.localized_link>.

### 更新快取元件 {#updating-the-cache-components}

快取代理伺服器使用穩定的啟動器，而非固定到上次執行設定的 Tuist 安裝路徑。安裝完成後， `tuist setup cache` 且啟用快取的 `tuist generate` 會將可用的目標推進到較新的 Tuist 版本。因此，固定到較舊 Tuist 的專案不會降級共用的代理伺服器。產生作業只會更新現有的啟動器目標：它不會安裝服務、進行驗證、替換外掛程式或重新啟動代理伺服器。自訂外掛程式、代理伺服器、socket 或 Registry 覆寫會略過自動推進。

執行中的代理伺服器只有在至少 30 秒沒有快取請求、沒有進行中的請求或背景工作，且其發布暫存區已清空的情況下，才會採用新目標。隨後它會結束，並由 launchd 啟動選取的 CLI，保留服務的參數與憑證環境。只有實際採用目標的代理伺服器會從其 bundle 原子性地重新整理磁碟上的外掛程式；設定作業不會在較舊的代理伺服器仍在清空時安裝較新的外掛程式。如果安裝的外掛程式遺失，明確的空閒設定會重新啟動選取的代理伺服器以重試重新整理。仍然只有一個代理伺服器擁有 Registry 和暫存區。不可用的目標或尚未清空的上传會延遲切換，而不是中斷活動中的請求。憑證重新整理會跟隨選取的 CLI，甚至在切換之前就會進行，因此移除較舊的 CLI 安裝不會讓等待清空的上传處於孤立狀態。

在穩定啟動器之前建立的現有安裝需要一次明確的移轉。請在沒有建置執行時執行以下指令：

```bash
tuist setup cache
```

在該移轉之後，更新 Tuist 並執行你平時的 `tuist generate` 就足以推進代理伺服器和已安裝的外掛程式；你不需要為每個 CLI 版本重新執行設定。明確的設定仍然需要用來選取不同的 Xcode，包括在同一路徑下更新的 Xcode。當設定變更時，設定作業可以取代共用服務，因此請先等待機器上的所有建置完成。代理伺服器支援先前的外掛程式協定以及目前的協定，因此已在 Xcode 中載入的相容外掛程式在代理伺服器升級後仍能繼續運作。完全結束並重新開啟 Xcode 以載入最新的外掛程式，但相容的已載入外掛程式不需要立即重新啟動。當版本變更產生的建置設定時，請重新產生專案。

請保持選取的 Tuist 安裝可用：啟動器會將其用於啟動、設定和憑證重新整理。啟動器推進後即可移除較舊的安裝。如果選取的執行檔已被刪除或不再可執行， `tuist setup cache` 可以使用可用的安裝來修復目標，即使是較舊的版本，也無需先清除快取。穩定的執行檔別名會在套件管理工具升級時保留；符號連結僅在比較安裝身分時才會解析。在啟動時，proxy 會記錄實際啟動的版本，包括就地更新或刻意降級，同時保留使用過的最高版本，以防止不相關的較舊檢出切換掉可用的安裝。

沒有發布版本且明確的原始碼建置 CLI `TUIST_CAS_PLUGIN_PATH` 或 `TUIST_CAS_PROXY_PATH` 設定程序會使用明確的啟動設定，而非自動版本選取。在重新建置這些元件後，請重新執行設定。設定會檢查其時效性，並僅在其取代項目準備就緒後，才停用受管理的目標推進。

`tuist teardown cache` 在移除啟動器目標前停止服務，同時為現有專案保留穩定的外掛程式。如果停止服務失敗，其啟動器仍可重新啟動並再次嘗試移除。成功移除後，產生作業無法重新建立服務。

### 設定 Xcode 建置設定 {#configure-xcode-build-settings}

對於現有的 Xcode 專案，請複製由 `tuist setup cache` 列印的建置設定到你的專案建置設定或現有的 `.xcconfig` 檔案中。此命令會列印你帳戶的設定；它不會產生設定檔或編輯你的 Xcode 專案。保留 `$(inherited)` 在擴充 `OTHER_SWIFT_FLAGS` 時，以便保留其他編譯器選項。

這些設定包括：

```
COMPILATION_CACHE_ENABLE_CACHING = YES
COMPILATION_CACHE_ENABLE_PLUGIN = YES
COMPILATION_CACHE_PLUGIN_PATH = $HOME/.local/state/tuist/libtuist_cas_plugin.dylib
COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock
COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES = YES
COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES
OTHER_SWIFT_FLAGS = $(inherited) -cas-plugin-option tuist-instance=your-org/your-project
```

請注意， `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH`，以及 `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 需要新增為 **使用者定義的建置設定** ，因為它們未直接在 Xcode 的建置設定 UI 中公開。

> [!NOTE]
> **外掛程式路徑**
>
> `libtuist_cas_plugin.dylib` 是隨 Tuist 附送的編譯快取外掛程式，位於 `tuist` 執行檔旁。 `tuist setup cache` 將其複製到 `$HOME/.local/state/tuist/libtuist_cas_plugin.dylib`，以及 `COMPILATION_CACHE_PLUGIN_PATH` 指向該副本。此路徑在每台機器上都相同，且在更新 Tuist 時不會變更，因此你可以將此設定與專案一起提交。設定程序和新啟動的 proxy 會從選取的 Tuist 套件更新副本；從較舊的檢出執行設定不會降級較新的外掛程式。

> [!NOTE]
> **每個專案一個 socket**
>
> `tuist setup cache` 會在每台機器上安裝單一快取 proxy，因此每個專案都使用相同的 `COMPILATION_CACHE_REMOTE_SERVICE_PATH`。 `tuist-instance` 外掛程式選項用來識別專案。
>
> Xcode 只會將 `OTHER_SWIFT_FLAGS` 傳遞給 Swift 編譯器，而不會傳遞給其建置系統本身進行的快取查詢。這些查詢會從同一建置中的 Swift 編譯器選項得知專案資訊。 `tuist build`, `tuist test` 與 `tuist xcodebuild` 也會直接將專案傳遞給它們。沒有 Swift 程式碼且以其他方式建置的專案，例如純 `xcodebuild` 或 Xcode 應用程式，可以在 socket 路徑後新增專案： `COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock?tuist-instance=your-org/your-project`。否則，在快取 proxy 尚未見過該專案的機器上進行的首次建置，例如在作業之間重設的 CI 機器，可能會重新編譯已快取的某些檔案。

> [!IMPORTANT]
> **`COMPILATION_CACHE_REMOTE_SERVICE_PATH` 是用於共用 C 和 Objective-C**
>
> 很容易將此設定解讀為「快取服務的位置」並將其視為選用。它也是決定是否完全共用 C、Objective-C、預先編譯模組和預先編譯標頭的開關：建置系統僅在設定遠端快取服務時才會為這些項目執行快取。如果省略它，你仍然可以共用 Swift 編譯，但在任何尚未建置過該專案的機器上，每個 C/Objective-C 檔案和每個模組都會重新編譯。

> [!NOTE]
> **並行快取查詢**
>
> `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 會在建置期間同時執行建置系統對每次編譯的遠端快取查詢，而不是在建置的執行通道上每次只執行幾個。從遠端快取未命中或還原大量編譯的建置會更快完成。

你也可以在執行時指定這些設定 `xcodebuild` ，方法是新增以下旗標，例如：

```
xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILATION_CACHE_ENABLE_PLUGIN=YES \
    COMPILATION_CACHE_PLUGIN_PATH=$HOME/.local/state/tuist/libtuist_cas_plugin.dylib \
    COMPILATION_CACHE_REMOTE_SERVICE_PATH=$HOME/.local/state/tuist/cas-proxy.sock \
    COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES=YES \
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
    'OTHER_SWIFT_FLAGS=$(inherited) -cas-plugin-option tuist-instance=your-org/your-project'
```

> [!NOTE]
> **Xcode 27 及更新版本上的前綴對應**
>
> 在 Xcode 27 及更新版本中， `tuist setup cache` 也會列印 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`，以及 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`。它們可讓編譯快取金鑰不受專案和 `DerivedData` 所在位置的影響。將它們新增為使用者定義的建置設定。啟用它們會變更所有快取金鑰，因此下一次建置會重新填充快取。 `tuist generate` 會在 `enableCaching` 開啟時自動為你設定。
>
> 編譯器也會將對應的路徑寫入程式碼覆蓋範圍資料中，而 Xcode 無法解析它們，因此覆蓋範圍報告會遺漏所有使用前綴對應編譯的原始檔。列印的設定以及 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 設定會在收集程式碼覆蓋範圍的建置中關閉前綴對應。 `tuist generate` 也會執行相同的操作。這些建置仍會使用編譯快取，但其快取金鑰取決於專案和 `DerivedData` 路徑。
>
> 當你在命令列將這些設定傳遞給 `xcodebuild` 時，請對包含 `$(...)`的值使用單引號，如同 `OTHER_SWIFT_FLAGS` 上方所示。否則 shell 會將它們展開為空字串，並關閉前綴對應：
>
> ```
> xcodebuild build -project YourProject.xcodeproj -scheme YourScheme \
>     'SWIFT_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     'CLANG_ENABLE_PREFIX_MAPPING=$(TUIST_PREFIX_MAPPING_FOR_COVERAGE_$(CLANG_COVERAGE_MAPPING))' \
>     CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_NO=YES \
>     TUIST_PREFIX_MAPPING_FOR_COVERAGE_YES=NO
> ```

> [!NOTE]
> **生成的專案**
>
> 如果你的專案是由 Tuist 生成，則不需要手動設定這些設定。
>
> 在這種情況下，你只需要將 `enableCaching: true` 新增至你的 `Tuist.swift` 檔案中：
> ```swift
> import ProjectDescription
>
> let tuist = Tuist(
>     fullHandle: "your-org/your-project",
>     project: .tuist(
>         generationOptions: .options(
>             enableCaching: true
>         )
>     )
> )
> ```

### 使用前綴對應的覆蓋範圍 {#coverage-with-prefix-mapping}

預設情況下，生成的專案會停用覆蓋範圍建置的前綴對應，以保持 Xcode 的覆蓋範圍報告和 `xccov` 正常運作。你可以啟用它，讓覆蓋範圍編譯在各種檢出之間共用：

```swift
let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            enableCaching: true,
            coverage: .coverage(prefixMapping: true)
        )
    )
)
```

此 `TUIST_COVERAGE_PREFIX_MAPPING` 環境變數 (`1` 或 `0`) 優先於 `prefixMapping`。此選項適用於 Xcode 27 及更新版本，且需要 `enableCaching`。覆蓋範圍 `tuist test` 上傳支援此功能：Tuist 會使用 `llvm-cov`來測量執行，它會讀取具有對應路徑的原始檔，並將它們繫結回你儲存庫的檔案。Xcode 本身的覆蓋範圍報告和 `xccov` 仍可能會遺漏這些原始檔，回退至結果套件 `xccov` 報告的上傳也是如此，因為 `llvm-cov` 匯出失敗。已對應 `#filePath` 值也可能影響相對於原始檔尋找測試固件的測試；請改為透過明確的執行時簽出路徑來解析固件。若你自行處理覆蓋率，請將每個插樁二進位檔與其目標的 `$(TARGET_TEMP_DIR)/compilation-prefix-map.json`，將虛擬前綴映射回本機目錄。啟用專案層級映射時，請勿將單一目標的映射重複用於所有二進位檔。

coverage-prefix 設定會參與 binary-cache 與 selective-testing 的雜湊計算，因為它們控制寫入覆蓋率產物的路徑。變更此選項或設定 `TUIST_COVERAGE_PREFIX_MAPPING` 為不同的值，即使是一般建置也會使這些雜湊失效。若開發人員與 CI 作業需要共用 binary-cache 與 selective-testing 結果，請確保該值保持一致。

### 除錯生成的專案 {#debugging-generated-projects}

還原的原生模組需要連結的除錯資訊以及存取編譯快取。Tuist 會使用 dSYMs 與各切片的來源身分中繼資料來預熱 Debug 與 Release 模組，即使設定中關閉了此功能，也會產生除錯符號（`GCC_GENERATE_DEBUGGING_SYMBOLS`），接著在替換目標前，根據消費端宣告的來源驗證中繼資料。若中繼資料遺失或不相容，則保留該目標的原始來源。由腳本生成的 `.generated(...)` 來源具有宣告指紋而非可驗證的內容校驗碼，因此這些目標維持為來源建置狀態，且不會發布至原生模組快取。具有實際內容校驗碼的生成資源存取器仍符合發布資格。不支援的除錯資訊會跳過受影響目標的發布，但不會阻斷不相關的產品；來源變更與取消仍會導致預熱失敗。快取格式已變更，因此由舊版本預熱的產物需要重新預熱。

針對已驗證的替換，Tuist 會在消費端擁有的 dSYM UUID plists 中準備來源重新定位，並為靜態快取程式碼連結僅供除錯使用的伴隨檔。它不會重寫快取的二進位檔，也不會在 LLDB 的持續性全域來源映射中安裝生產端來源路徑。明確的除錯器初始化設定與模組載入器設定仍具最高優先權。在 CI 環境中（當 `CI` 或 `JENKINS_URL` 設定時），執行此作業的 scheme pre-action 會直接結束而不做任何變更，因為 CI 上沒有除錯器附加至測試。除錯符號與來源重新定位無法修復相對於來源的執行時檔案存取或原生 Xcode 覆蓋率報告；覆蓋率變體選擇與 LLVM 匯出仍為獨立功能。

搭配 `enableCaching: true`，Tuist 會為 Run 與 Test 動作設定 LLDB 來源映射。當動作包含自訂 LLDB 初始化設定時，Tuist 會先寫入解析後的來源映射，接著載入自訂初始化設定，使其得以擴充或覆寫該映射。否則它會載入 `~/.lldbinit-Xcode` （若檔案存在），並退回至 `~/.lldbinit`，然後再替換來源映射。它僅載入一個 home 檔案，恢復各使用者的除錯器設定而不會重複載入。替換動作會清除先前執行留下的過時映射，且優先於 home 檔案的來源映射；若需保留來源映射項目，請將其放入動作的自訂初始化設定中。其他 home 設定則予以保留。Tuist 專屬快取的模組搜尋路徑、載入器設定與 Clang 旗標會在隨後套用，並優先於使用者的對應設定值。Home 檔案的錯誤仍會顯示，但不會阻斷後續指令的載入，且指令不會被回顯。當 Tuist 為從模組快取還原的二進位檔設定除錯時，此初始化設定保留機制同樣適用，即使沒有 `enableCaching` 以及在較早的 Xcode 版本上。

在 Xcode 27 及更新版本中，生成的專案會將 Xcode 的專案層級前綴映射（`SWIFT_ENABLE_PROJECT_PREFIX_MAPPING` 與 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`）保持關閉，除非專案主動設定。其前綴（例如 `/^src`）在每個專案中指向不同的目錄，且 LLDB 僅針對正在除錯的目標專案進行解析。相反地，來源會記錄在整個工作區通用的前綴下： `/^root` 代表 Tuist 根目錄， `/^spm` 代表 Swift 套件暫存目錄，而 `/^intermediates` 與 `/^products` 代表建置輸出。每個前綴在所有專案中都指向相同的目錄，因此中斷點可在工作區內任何專案的來源中正確解析。

Tuist 根目錄之外的路徑不會被映射。位於根目錄外的專案，其快取鍵取決於簽出位置，因此其他簽出位置與機器將無法命中其快取。若要保持快取鍵獨立於簽出位置，請在該專案的資訊清單中啟用專案層級映射：

```swift
let checkoutIndependentSettings = Settings.settings(base: [
    "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
    "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
])
```

將這些設定傳遞給該 `Project`。當你除錯來自其他專案的目標時，LLDB 將無法找到該專案的來源。資訊清單中的 project-base 設定優先於專案層級的 xcconfig 值，因此請直接在資訊清單中設定。

變更這些設定會改變 compilation-cache 鍵、binary-cache 雜湊與 selective-testing 雜湊，因此這些快取需要重新預熱。請確保團隊內部的選擇保持一致。

### 快取上傳政策 {#cache-upload-policy}

預設情況下，快取服務會同時下載與上傳產物至遠端快取。你可以透過 `xcodeCache` 選項來控制此行為，在你的 `Tuist.swift` 檔案中啟用唯讀模式，在此模式下產物僅會被下載而不會上傳：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: false
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

常見的做法是僅從建置可重現的 CI 推送產物，同時將本機環境保持為唯讀。你可以使用 `Environment.isCI`，它會檢查 `CI` 環境變數，該變數由大多數 CI 提供者設定：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        upload: Environment.isCI
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

透過此設定，本機建置無需上傳即可受惠於快取產物，而 CI 建置則會為團隊其他成員填充快取。

上傳政策會記錄在執行 `tuist setup cache`的機器上，以專案為單位。若要變更此政策，請更新 `upload` 並執行 `tuist setup cache` 再次，並 `tuist generate` 即使 Tuist 生成了你的專案也是如此。之後的上傳將遵循新政策，無需重新啟動該機器上的快取。在同一台機器上同時執行的同一專案的任務會共用其政策，因此最近的 `tuist setup cache` 政策會決定所有任務的行為。

### 儲存區大小限制 {#store-size-limit}

編譯快取儲存區會隨著每次建置而成長。為了限制專案的儲存區大小，請設定 `storeSizeLimit` 於你的 `Tuist.swift` 檔案中：

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "your-org/your-project",
    xcodeCache: .xcodeCache(
        storeSizeLimit: .gigabytes(20)
    ),
    project: .tuist(
        generationOptions: .options(
            enableCaching: true
        )
    )
)
```

Tuist 會在其快取代理伺服器啟動時、任何建置使用這些儲存區之前，以及在沒有建置執行的期間每 10 分鐘檢查專案的每個儲存區。 `tuist setup cache` 會在代理伺服器未執行時啟動它，因此執行 `tuist setup cache` 在建置前以及 `tuist teardown cache` 在建置後執行的 CI 任務，會在每個任務開始時限制長期使用的執行器的儲存區。當較新的建置寫入約一半的限制大小時，它會刪除儲存區中最舊的快取輸出，使儲存區大小穩定在限制值附近。在建置執行期間，儲存區可能會大於限制值；如果在設定限制時儲存區已經超過限制值，則在新建置寫入相應大小後會縮小。當多個專案使用同一個儲存區時（如預設位置的情況），將套用其中最小的限制。此限制適用於你執行 `tuist setup cache`的每台機器，因此在變更限制後請重新執行。已在執行的快取代理伺服器會繼續執行，並在下次檢查時套用新限制。

### 模組快取雜湊值 {#module-cache-hashes}

編譯快取設定不屬於 <.localized_link href="/guides/features/projects/hashing">模組快取雜湊值</.localized_link>。Tuist 會將每個 `COMPILATION_CACHE_*` 建置設定以及每個 `-cas-plugin-option` 旗標及其值排除在雜湊計算之外。開啟或關閉 `enableCaching` ，或變更上傳政策，都會保留你 target 的雜湊值，因此已預熱的 <.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link> 二進位檔案仍然有效。你可以針對相同的模組快取，比較使用和不使用 Xcode 快取的建置結果。

> [!NOTE]
> **前綴對應設定會計算雜湊值**
>
> 在 Xcode 27 及更新版本中， `enableCaching: true` 也會設定 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`以及 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 設定。這些設定屬於模組快取雜湊值的一部分，因此在 Xcode 27 及更新版本中，開啟或關閉 `enableCaching` 會變更你 target 的雜湊值。

### 重複使用大型輸出的部分內容 {#reusing-parts-of-large-outputs}

當伺服器支援時，Xcode 快取會以區塊傳輸大型輸出，並且只傳送或提取自先前版本以來變更的區塊。區塊會保留在小型本機快取中，與 `DerivedData`分開，因此清除編譯快取時它們仍會保留。小型輸出、較舊的伺服器和較舊的用戶端則使用一般完整輸出傳輸。

這會減少下載和上傳的資料量，而不是減少重新編譯的資料量。沒有相符區塊的全新機器仍會下載完整輸出。

### 持續整合 {#continuous-integration}

若要在 CI 環境中啟用快取，你需要執行與本機環境相同的指令： `tuist setup cache`.

若作業透過 `xcode-select` 或 `DEVELOPER_DIR` 指定 Xcode 版本，請務必在執行 `tuist setup cache` 之前完成此設定。由於 Xcode 26 與 Xcode 27 儲存編譯輸出的格式不同，若未遵循此順序，部分 Tuist 版本將無法命中遠端快取或進行上傳。

在驗證方面，你可以使用 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link> （建議用於支援的 CI 提供者）或 <.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link> 透過 `TUIST_TOKEN` 環境變數。

使用 OIDC 驗證的 GitHub Actions 範例工作流程：
```yaml
name: Build

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist auth login
      - run: tuist setup cache
      - # Your build steps
```

請參閱 <.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link> 以了解更多範例，包括基於權杖的驗證以及 Xcode Cloud、CircleCI、Bitrise 和 Codemagic 等其他 CI 平台。

#### 在作業間保留狀態的執行器 {#persistent-runners}

當作業使用 `TUIST_TOKEN` (或已棄用的 `TUIST_CONFIG_TOKEN`) 進行驗證時，`tuist setup cache` 啟動的快取服務會將該權杖保留在其 LaunchAgent 設定與環境中。在服務執行期間，任何以相同 macOS 使用者身分執行的作業都能讀取該權杖。在每次作業後即捨棄的 Runner (例如 Tuist 和 GitHub 託管的 Runner) 則不受影響。

**在自託管的 GitHub Actions Runner 上**, 從 Tuist 4.222.0 開始，服務會在作業結束時自動停止，即使作業失敗或遭取消亦然。它會在數秒內移除其 LaunchAgent，花費最多兩分鐘完成待處理的上傳，然後結束。在結束之前，權杖仍保留在其環境中。當多個作業共用該服務時，它會在最後一個執行 `tuist setup cache` 的作業完成後停止。每個 macOS 使用者只有一個快取服務，因此使用權杖設定快取的作業也會取代並隨後停止你或另一個作業先前為同一使用者設定的服務。

> [!WARNING]
> **在每個作業中執行 `tuist setup cache`**
>
> 如果你曾在某個作業中使用權杖執行過一次 `tuist setup cache`，並依賴後續作業中的服務，那麼這些作業現在將僅使用本機快取進行建置。請將 `tuist setup cache` 新增至每個使用快取的作業。若改為希望在作業結束後保持服務執行，請在每個使用權杖執行 `tuist setup cache` 的作業中傳入 `--keep-running` 或設定 `TUIST_SETUP_CACHE_KEEP_RUNNING=1`。如此一來，權杖將持續可供後續作業讀取，直到你執行 `tuist teardown cache`.

**在其他 CI 提供者及較早版本的 Tuist 中**, 服務會在作業結束後繼續執行。在執行多個作業的自託管 Mac 上，請在每個設定權杖的作業結束時停止服務，並使用一個在失敗後也會執行的步驟。例如，在 GitHub Actions 中：

```yaml
      - run: tuist setup cache
      - # Your build steps
      - if: always()
        run: tuist teardown cache
```

`tuist teardown cache` 會停止服務並移除其 LaunchAgent，且不需要權杖。它不會等待仍在進行中的上傳，並會讓同一 macOS 使用者的其他執行中建置僅剩本機快取。如果機器在步驟執行前停止，權杖會保留在機器上，直到你在那裡執行 `tuist teardown cache`。這同樣適用於已經執行過此類作業但未執行此步驟的機器。

在這兩種情況下，未完成的上傳會保留在磁碟上，並在該機器下次執行 `tuist setup cache` 後傳送，除非編譯快取儲存區已遭刪除或已超過一小時。

如果 Mac 同時執行多個作業，請為每個 Runner 指派專屬的 macOS 使用者。切勿將你不信任的作業 (例如來自 fork 的 Pull Request) 與包含機密的作業以相同的 macOS 使用者身分執行。請為它們使用在每次作業後即捨棄的 Runner。如果不受信任的作業已經在此類機器上執行過，請撤銷該權杖並建立新的權杖。

如果你的 CI 提供者支援，請優先使用<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link>。其工作階段也會儲存在機器上，但會在一小時內過期。請僅授予帳號權杖該作業所需的範圍與專案權限，並設定到期日。

### CI 上的編譯快取儲存區 {#compilation-cache-store-on-ci}

編譯快取儲存區是 Xcode 儲存編譯輸出的本機目錄。 `COMPILATION_CACHE_CAS_PATH` 建置設定會設定其位置，預設為 `CompilationCache.noindex` 內部 `DerivedData`.

#### 具狀態儲存區 {#stateful-store}

若要在建置之間保留儲存區，請將 `COMPILATION_CACHE_CAS_PATH` (以及 `TUIST_COMPILATION_CACHE_CAS_PATH` 用於 `tuist cache`) 指向同一個持久化路徑，並使用 [儲存區大小限制](#store-size-limit).

## 疑難排解 {#troubleshooting}

### 建置警告 Xcode 快取 proxy 失敗 {#cas-proxy-failed}

如果建置顯示如下警告，且 Xcode 在其前面加上 `CAS error:` 或 `CAS operation failed:` ，取決於哪個編譯首先遇到失敗：

```
warning: CAS error: The Tuist Xcode cache proxy at /Users/you/.local/state/tuist/cas-proxy.sock failed (proxy connect: No such file or directory (os error 2)). Compilations that needed it used the local cache only, without remote cache hits. Their uploads are kept on disk and sent once the proxy is reachable again. Run `tuist setup cache` if the proxy is not running.
```

則表示編譯快取無法連線到由 `tuist setup cache` 所安裝的本機快取 proxy。建置仍會成功，但受影響的編譯無法獲得任何遠端快取命中，因此其執行方式如同空快取的建置。其上傳內容會保留在磁碟上，並在 proxy 再次處理請求時傳送：如果在同一個建置中及時恢復，則在稍後傳送；否則在同一台機器的下一次建置期間傳送。在作業結束後被捨棄的 CI 機器會遺失這些內容。此警告在每次建置時顯示一次，出現在 Xcode 的 Issue 導覽器和 `xcodebuild` 輸出中。

若要檢查 proxy 是否正在執行，請尋找正在監聽警告中指定之 socket 的處理程序：

```bash
lsof ~/.local/state/tuist/cas-proxy.sock
```

如果指令沒有輸出任何內容，請執行 `tuist setup cache` 以再次啟動 proxy。在 CI 上，請在每次作業中 `tuist setup cache` 於任何 `xcodebuild` 呼叫之前執行。

### 建置速度極慢並發出 `CAS error: deadlineExceeded` 警告 {#cas-deadline-exceeded}

如果你的建置花費的時間遠超預期，且 Xcode 建置日誌充滿了如下警告：

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): No such file or directory (errno: 2)))
note: cache key query failed
```

或：

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): Connection refused (errno: 61)))
```

則表示 `COMPILATION_CACHE_REMOTE_SERVICE_PATH` 指向了沒有處理程序監聽的 socket，通常是每個專案的 socket (`~/.local/state/tuist/<org>_<project>.sock`)，這是早期版本的 Tuist 所設定的。Tuist 不再提供該 socket。Xcode 會在每次編譯快取請求時重試連線，而不是快速失敗，這可能導致建置花費一小時或更長時間，且 Tuist 無法變更此行為。

若要修正此問題：

- **生成的專案**: 請再次 `tuist generate` 執行。
- **其他專案**: 請將 `COMPILATION_CACHE_*` 建置設定替換為 `tuist setup cache` 會輸出，如 [設定 Xcode 建置設定](#configure-xcode-build-settings).

如果你未使用 Xcode 快取，請移除 `COMPILATION_CACHE_*` 建置設定，並改為執行 `tuist teardown cache`.

### `uploaded CAS output` 即使停用上傳，本機仍會出現 {#uploaded-cas-output-with-upload-disabled}

當 `xcodeCache: .xcodeCache(upload: false)` （或 `upload: Environment.isCI` 在非 CI 機器上）設定時，你仍可能會看到 `note: uploaded CAS output ...` 在建置日誌中。 `xcodebuild` 無法略過這些呼叫，因此 Tuist 仍會接收它們，但不會將任何內容發布至 Tuist 伺服器。儀表板指標會將此納入考量，因此不會回報任何虛假的上傳流量。

## 相關內容 {#related}

探索 [Tuist 的共用快取](https://tuist.dev/cache) 以了解工程團隊與程式碼代理如何重複使用建置產物。
