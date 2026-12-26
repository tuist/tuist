---
{
  "title": "Xcode 快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 嘅 Xcode 快取整合，加快本地同 CI 嘅 Xcode 建置速度。"
}
---
# Xcode 快取 {#xcode-cache}

Tuist 支援 Xcode 編譯快取，讓團隊可以善用建置系統嘅快取功能，共享編譯產物。

Xcode 快取喺 Xcode 26 引入。你可能會見到佢被稱為 Xcode 建置快取；佢會根據輸入內容作為索引重用編譯產物，而 Tuist 嘅遠端快取令呢啲產物可以跨機器共享。至於佢同 DerivedData 同 Clang 模組快取嘅關係，請參閱 <.localized_link href="/references/concepts/build-cache#xcode">咩係 Xcode 快取？</.localized_link>。想了解快取消除咗慢建置嘅邊個部分，以及項目入面應該優先修復咩，請參閱 [慢建置](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **配合模組快取使用**
>
> Xcode 快取同 <.localized_link href="/guides/features/cache/module-cache">module cache</.localized_link> 以唔同粒度運作並互相補足。模組快取會以預先建置嘅 `.xcframework`產物喺建置前取代整個模組，而 Xcode 快取則喺建置期間重用編譯輸出。

> [!TIP]
> **喺開發者機器上，請保留 `CompilationCache.noindex` 清理時嘅快取**
>
> 預設情況下，編譯快取儲存區位於 `DerivedData`，因此刪除 `DerivedData` 會連同建置產物一併刪除。喺開發者機器上，建議只刪除建置產物：重新建置時會從磁碟儲存區重放，無需重新下載任何內容。

## 設定 {#setup}

如果你仲未有 Tuist 帳戶同項目，可以執行以下指令建立：

```bash
tuist init
```

當你有咗 `Tuist.swift` 檔案並參考你嘅 `fullHandle`後，可以執行以下指令為項目設定快取：

```bash
tuist setup cache
```

呢個指令會建立 [LaunchAgent](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html) 喺啟動時執行本機快取服務，Swift [建置系統](https://github.com/swiftlang/swift-build) 會用佢嚟共享編譯產物。請先喺你嘅開發者機器上執行，並作為每個 CI 作業設定嘅一部分。

要喺 CI 上設定快取，請確保你已經 <.localized_link href="/guides/server/authentication#continuous-integration">完成驗證</.localized_link>.

### 更新快取組件 {#updating-the-cache-components}

快取 proxy 使用穩定嘅啟動器，而唔係固定到最後執行設定嘅 Tuist 安裝路徑。安裝完成後， `tuist setup cache` 並啟用快取 `tuist generate` 嘅可用目標會推進到較新嘅 Tuist 版本。因此，固定喺較舊 Tuist 嘅項目唔會降級共享 proxy。生成只會更新現有嘅啟動器目標：唔會安裝服務、驗證、取代外掛程式或重啟 proxy。自訂外掛程式、proxy、socket 或 registry 覆寫會跳過自動推進。

運行中嘅 proxy 只喺至少 30 秒內冇快取請求、冇進行中嘅請求或背景工作，且其發布佇列已清空後，先會採用新目標。然後佢會退出，launchd 會啟動所選嘅 CLI，保留服務嘅參數同憑證環境。只有實際採用目標嘅 proxy 先會原子化刷新磁碟上嘅外掛程式；設定唔會喺舊 proxy 仲清空緊時安裝較新嘅外掛程式。如果安裝嘅外掛程式遺失，明確嘅閒置設定會重啟所選 proxy 以重試刷新。仍然只有一個 proxy 擁有 registry 同佇列。不可用嘅目標或未清空嘅上傳會延遲切換，而唔會中斷活動請求。憑證刷新會跟隨所選 CLI，即使喺切換之前都係咁，因此移除較舊嘅 CLI 安裝唔會令等待清空嘅上傳孤立。

喺穩定啟動器之前建立嘅現有安裝需要一次明確遷移。請喺冇建置運行時執行以下指令：

```bash
tuist setup cache
```

遷移完成後，更新 Tuist 並執行你平時嘅 `tuist generate` 就足以推進 proxy 同已安裝嘅外掛程式；你唔需要為每個 CLI 版本重新執行設定。要選擇唔同嘅 Xcode（包括喺同一路徑更新嘅 Xcode），仍然需要明確設定。設定可以喺配置更改時取代共享服務，所以請先等機器上所有建置完成。Proxy 支援之前同當前嘅外掛程式協議，因此已經載入 Xcode 嘅兼容外掛程式喺 proxy 升級後會繼續運作。完全退出並重新開啟 Xcode 以載入最新外掛程式，但兼容嘅已載入外掛程式唔需要立即重啟。當版本更改生成嘅建置設定時，請重新生成項目。

保持所選嘅 Tuist 安裝可用：啟動器會用佢嚟啟動、配置同刷新憑證。啟動器推進後就可以移除較舊嘅安裝。如果所選嘅可執行檔被刪除或唔再可執行， `tuist setup cache` 可以使用現有嘅安裝（即使係較舊版本）嚟修復目標，而唔使先清除快取。穩定嘅可執行檔別名喺套件管理器升級時會保留；符號連結只係喺比較安裝身份時先會解析。啟動時，代理會記錄實際啟動嘅版本，包括就地更新或刻意降級，同時保留用過嘅最高版本，以防止不相關嘅舊 checkout 切換走可用嘅安裝。

無發佈版本且未明確 `TUIST_CAS_PLUGIN_PATH` 或 `TUIST_CAS_PROXY_PATH` 設定會使用明確嘅啟動設定，而唔係自動版本選擇。重建呢啲元件後請重新執行設定。設定會檢查佢哋嘅更新狀態，並只係喺替代品準備好之後先停用受管理嘅目標推進。

`tuist teardown cache` 喺移除啟動器目標之前停止服務，同時為現有項目保留穩定嘅插件。如果停止服務失敗，佢嘅啟動器仍然可用於重新啟動並再次嘗試拆除。成功拆除後，生成作業無法重新建立服務。

### 設定 Xcode 建置設定 {#configure-xcode-build-settings}

對於現有嘅 Xcode 項目，請複製由 `tuist setup cache` 列印嘅建置設定到你嘅項目建置設定或現有嘅 `.xcconfig` 檔案。該指令會列印你帳戶嘅設定；佢唔會生成設定檔或編輯你嘅 Xcode 項目。請保留 `$(inherited)` 喺擴展 `OTHER_SWIFT_FLAGS` 時，以便保留其他編譯器選項。

設定包括：

```
COMPILATION_CACHE_ENABLE_CACHING = YES
COMPILATION_CACHE_ENABLE_PLUGIN = YES
COMPILATION_CACHE_PLUGIN_PATH = $HOME/.local/state/tuist/libtuist_cas_plugin.dylib
COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock
COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES = YES
COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS = YES
OTHER_SWIFT_FLAGS = $(inherited) -cas-plugin-option tuist-instance=your-org/your-project
```

請注意， `COMPILATION_CACHE_ENABLE_PLUGIN`, `COMPILATION_CACHE_PLUGIN_PATH`, `COMPILATION_CACHE_REMOTE_SERVICE_PATH`，同 `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 需要加入為 **使用者自訂建置設定** 因為佢哋冇直接喺 Xcode 嘅建置設定 UI 中顯示。

> [!NOTE]
> **插件路徑**
>
> `libtuist_cas_plugin.dylib` 係 Tuist 附帶嘅編譯快取插件，位於 `tuist` 可執行檔旁邊。 `tuist setup cache` 會將佢複製到 `$HOME/.local/state/tuist/libtuist_cas_plugin.dylib`，同 `COMPILATION_CACHE_PLUGIN_PATH` 指向該副本。該路徑喺每部機器上都相同，並且喺更新 Tuist 時唔會改變，所以你可以將該設定同你嘅項目一齊提交。設定同新啟動嘅代理會從所選嘅 Tuist 套件刷新副本；從較舊嘅 checkout 執行設定唔會降級較新嘅插件。

> [!NOTE]
> **每個項目一個 socket**
>
> `tuist setup cache` 喺每部機器上安裝單個快取代理，所以每個項目都使用相同嘅 `COMPILATION_CACHE_REMOTE_SERVICE_PATH`。 `tuist-instance` 插件選項係識別項目嘅關鍵。
>
> Xcode 會將 `OTHER_SWIFT_FLAGS` 只傳遞畀 Swift 編譯器，而唔係傳遞畀佢嘅建置系統本身進行嘅快取查詢。呢啲查詢會從同一建置中 Swift 編譯器嘅選項了解項目。 `tuist build`, `tuist test` 同 `tuist xcodebuild` 亦會直接將項目傳遞畀佢哋。一個冇 Swift 代碼且以其他方式建置嘅項目，例如純 `xcodebuild` 或 Xcode 應用程式，可以喺 socket 路徑之後加入項目： `COMPILATION_CACHE_REMOTE_SERVICE_PATH = $HOME/.local/state/tuist/cas-proxy.sock?tuist-instance=your-org/your-project`。否則，喺快取代理仲未見過該項目嘅機器上（例如喺作業之間重置嘅 CI 機器）進行嘅第一次建置，可能會重新編譯已經快取嘅一啲檔案。

> [!IMPORTANT]
> **`COMPILATION_CACHE_REMOTE_SERVICE_PATH` 係共享 C 同 Objective-C**
>
> 好容易將呢個設定睇成「快取服務嘅位置」並將其視為可選。佢亦係決定 C、Objective-C、預編譯模組同預編譯標頭係咪會被共享嘅開關：建置系統只係喺設定咗遠端快取服務時先會為佢哋執行快取。如果省略佢，你仍然可以共享 Swift 編譯，但每個 C/Objective-C 檔案同每個模組都會喺任何以前未建置過該項目嘅機器上重新編譯。

> [!NOTE]
> **並發快取查詢**
>
> `COMPILATION_CACHE_ENABLE_DETACHED_KEY_QUERIES` 會將建置系統為每次編譯進行的遠端快取查詢，同其餘建置工作並行執行，而唔係喺建置的執行通道上每次只處理幾個。對於從遠端快取未命中或還原大量編譯的建置，完成速度會更快。

你亦可以喺執行時指定呢啲設定 `xcodebuild` 加入以下旗標，例如：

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
> **Xcode 27 及之後版本的前綴映射**
>
> 喺 Xcode 27 或之後版本， `tuist setup cache` 亦會列印 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`，同 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`。佢哋令編譯快取金鑰獨立於專案同 `DerivedData` 嘅存放位置。將佢哋加為使用者自訂建置設定。啟用佢哋會更改所有快取金鑰，所以下次建置會重新填充快取。 `tuist generate` 會喺 `enableCaching` 開啟時為你設定。
>
> 編譯器亦會將映射路徑寫入程式碼覆蓋率資料，而 Xcode 無法解析佢哋，所以覆蓋率報告會遺漏所有使用前綴映射編譯的原始碼。列印的設定，連同 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 設定，會喺收集程式碼覆蓋率的建置中關閉前綴映射。 `tuist generate` 會做同樣嘅事。嗰啲建置仍然使用編譯快取，但佢哋的快取金鑰取決於專案同 `DerivedData` 路徑。
>
> 當你將呢啲設定傳遞俾 `xcodebuild` 喺命令列時，請對包含 `$(...)`嘅值使用單引號，就好似 `OTHER_SWIFT_FLAGS` 上面咁。否則 shell 會將佢哋展開為空字串，並關閉前綴映射：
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
> **產生的專案**
>
> 如果你嘅專案係由 Tuist 生成，就唔需要手動設定呢啲設定。
>
> 喺呢種情況下，你只需要加入 `enableCaching: true` 到你嘅 `Tuist.swift` 檔案：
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

### 使用前綴映射的覆蓋率 {#coverage-with-prefix-mapping}

預設情況下，生成的專案會停用覆蓋率建置的前綴映射，以保持 Xcode 的覆蓋率報告同 `xccov` 正常運作。你可以啟用它，令覆蓋率編譯可以喺不同 checkout 之間共享：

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

該 `TUIST_COVERAGE_PREFIX_MAPPING` 環境變數（`1` 或 `0`）優先於 `prefixMapping`。呢個選項適用於 Xcode 27 及之後版本，並需要 `enableCaching`。覆蓋率 `tuist test` 上傳支援此功能：Tuist 使用 `llvm-cov`嚟量度執行，佢會讀取具有映射路徑的原始碼，並將佢哋綁定返你儲存庫的檔案。Xcode 自身的覆蓋率報告同 `xccov` 仍然可能會遺漏嗰啲原始碼，而回退到結果套件嘅 `xccov` 報告，因為 `llvm-cov` 匯出失敗。映射 `#filePath` 數值亦會影響相對於原始碼檔案定位 fixture 嘅測試；請改為透過明確嘅執行時 checkout 路徑來解析 fixture。如果你自行處理覆蓋率，請將每個已插樁嘅二進制檔案同其 target 嘅 `$(TARGET_TEMP_DIR)/compilation-prefix-map.json`，將虛擬前綴映射回本機目錄。啟用 per-project 映射時，請勿將一個 target 嘅映射重複用於每個二進制檔案。

coverage-prefix 設定會影響 binary-cache 同 selective-testing 嘅雜湊值，因為佢哋控制寫入覆蓋率產物嘅路徑。更改呢個選項，或將 `TUIST_COVERAGE_PREFIX_MAPPING` 設定為唔同嘅值，即使係一般建置都會使呢啲雜湊值失效。如果開發者同 CI 作業要共用 binary cache 同 selective-testing 結果，請保持數值一致。

### 除錯生成嘅專案 {#debugging-generated-projects}

還原嘅原生模組需要連結嘅除錯資訊，以及存取編譯快取嘅權限。Tuist 會使用 dSYM 同每個 slice 嘅原始碼識別元數據來預熱 Debug 同 Release 模組，即使係關閉除錯符號嘅設定都會產生除錯符號 (`GCC_GENERATE_DEBUGGING_SYMBOLS`)，然後喺替換 target 前，根據消費者宣告嘅原始碼驗證元數據。缺失或唔相容嘅元數據會保留該 target 嘅原始碼。腳本生成嘅 `.generated(...)` 原始碼具有宣告指紋而非可驗證嘅內容雜湊總和，因此呢啲 target 會保持原始碼建置狀態，並唔會發佈到原生模組快取。具有實際內容雜湊總和嘅生成資源存取器仍然符合資格。唔受支援嘅除錯資訊會跳過受影響 target 嘅發佈，而唔會阻擋唔相關嘅產品；原始碼變更同取消仍然會導致預熱失敗。快取格式已更改，因此由較舊版本預熱嘅產物需要重新預熱。

對於已驗證嘅替換，Tuist 會喺消費者擁有嘅 dSYM UUID plist 中準備原始碼重定位，並為靜態快取程式碼連結僅供除錯用嘅伴隨檔案。佢唔會重寫快取嘅二進制檔案，亦唔會喺 LLDB 嘅持久全域原始碼映射中安裝生產者原始碼路徑。明確嘅除錯器初始化器同模組載入器設定仍然具有權威性。喺 CI 上（當 `CI` 或 `JENKINS_URL` 設定時），執行此操作嘅 scheme pre-action 會唔作任何更改直接退出，因為冇除錯器會附加到嗰度嘅測試。除錯符號同原始碼重定位唔會修復相對於原始碼嘅執行時檔案存取或原生 Xcode 覆蓋率報告；覆蓋率變體選擇同 LLVM 匯出仍然係獨立嘅功能。

使用 `enableCaching: true`，Tuist 會為 Run 同 Test 動作設定 LLDB 原始碼映射。當動作具有自訂 LLDB 初始化器時，Tuist 會先寫入其解析後嘅原始碼映射，然後載入自訂初始化器，以便佢可以擴展或覆蓋該映射。否則佢會載入 `~/.lldbinit-Xcode` （如果檔案存在），並回退到 `~/.lldbinit`，然後先替換原始碼映射。佢只載入一個 home 檔案，恢復每個使用者嘅除錯器設定而唔會重複載入。替換會移除先前執行嘅過時映射，並優先於 home 檔案原始碼映射；將應該保留嘅原始碼映射條目放入動作嘅自訂初始化器中。其他 home 設定會被保留。Tuist 特定於快取嘅模組搜尋路徑、載入器設定同 Clang 旗標會隨後套用，並優先於使用者對呢啲設定嘅值。Home 檔案錯誤仍然可見，但唔會阻止後續命令載入，且命令唔會被回顯。呢種初始化器保留亦適用於 Tuist 為從模組快取還原嘅二進制檔案設定除錯時，即使冇 `enableCaching` 同喺較早嘅 Xcode 版本上。

喺 Xcode 27 同更新版本中，生成嘅專案會將 Xcode 嘅 per-project 前綴映射（`SWIFT_ENABLE_PROJECT_PREFIX_MAPPING` 同 `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`）保持關閉，除非專案有設定佢哋。佢哋嘅前綴，例如 `/^src`，喺每個專案中命名唔同嘅目錄，而 LLDB 只會針對被除錯 target 嘅專案來解析佢哋。相反，原始碼會喺 workspace 範圍嘅前綴下記錄： `/^root` 代表 Tuist 根目錄， `/^spm` 代表 Swift package scratch 目錄，以及 `/^intermediates` 同 `/^products` 代表建置產物。每個前綴喺每個專案中都命名同一個目錄，因此中斷點可以喺 workspace 中任何專案嘅原始碼中解析。

Tuist 根目錄外嘅路徑唔會被映射。根目錄外專案嘅快取金鑰取決於佢被 checkout 嘅位置，因此其他 checkout 同機器會快取未命中。要使其金鑰獨立於 checkout 位置，請喺該專案嘅 manifest 中開啟 per-project 映射：

```swift
let checkoutIndependentSettings = Settings.settings(base: [
    "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
    "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "YES",
])
```

將呢啲設定傳遞畀該 `Project`。當你除錯另一個專案嘅 target 時，LLDB 就搵唔到該專案嘅原始碼。Manifest 嘅 project-base 設定優先於專案級別嘅 xcconfig 值，因此請喺 manifest 本身中設定佢哋。

更改呢啲設定會更改 compilation-cache 金鑰、binary-cache 雜湊值同 selective-testing 雜湊值，因此呢啲快取需要重新預熱。請喺團隊中保持一致嘅選擇。

### 快取上傳政策 {#cache-upload-policy}

預設情況下，快取服務會同時下載同上傳產物到遠端快取。你可以透過 `xcodeCache` 選項嚟控制呢個行為，喺你嘅 `Tuist.swift` 檔案中啟用唯讀模式，喺該模式下產物會被下載但永遠唔會上傳：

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

常見嘅模式係只從 CI 推送產物，因為嗰度嘅建置係可重現嘅，同時保持本機環境為唯讀。你可以使用 `Environment.isCI`嚟實現呢一點，佢會檢查 `CI` 環境變數，呢個變數由大多數 CI 提供者設定：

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

透過呢個設定，本機建置可以受惠於快取產物而唔使上傳，而 CI 建置則會為團隊其他成員填充快取。

上傳政策會喺執行 `tuist setup cache`嘅機器上按專案記錄。要更改佢，請更新 `upload` 並執行 `tuist setup cache` 再次，然後 `tuist generate` 即使 Tuist 生成你嘅 project 都一樣。之後嘅上傳會跟隨新政策，唔需要喺嗰部機重新啟動 cache。同一個 project 喺同一部機同時運行嘅 jobs 會共用佢嘅政策，所以最新嘅 `tuist setup cache` 會為所有 job 作決定。

### Store 大小限制 {#store-size-limit}

Compilation cache store 會隨住每次 build 增長。為咗限制 project 嘅 stores 大小，請設定 `storeSizeLimit` 喺你嘅 `Tuist.swift` 檔案：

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

Tuist 會喺 cache proxy 啟動時、任何 build 使用佢哋之前，以及喺冇 build 運行時每 10 分鐘檢查 project 嘅每個 store。 `tuist setup cache` 會喺 proxy 未運行時啟動佢，所以一個運行 `tuist setup cache` 喺佢嘅 builds 之前同埋 `tuist teardown cache` 之後嘅 CI job 會喺每個 job 開始時限制長期運行 runner 嘅 stores。一旦較新嘅 builds 寫入咗大約一半嘅限制大小，佢就會刪除 store 入面最舊嘅 cached outputs，令 store 穩定喺大約限制大小。當 builds 運行時，store 可能會超過限制大小；而當你設定限制時已經超過限制嘅 store，會喺新 builds 寫入咗咁多資料後縮細。當幾個 project 共用同一個 store（例如使用預設位置時），會套用佢哋入面最小嘅限制。限制會套用喺你運行 `tuist setup cache`嘅每部機，所以更改限制後請再次運行。已經運行緊嘅 cache proxy 會繼續運行，並喺下次檢查時套用新限制。

### Module cache hashes {#module-cache-hashes}

Compilation cache 設定唔屬於 <.localized_link href="/guides/features/projects/hashing">module cache hashes</.localized_link>嘅一部分。Tuist 會將每個 `COMPILATION_CACHE_*` build 設定，以及每個 `-cas-plugin-option` flag 同佢嘅值，排除喺 hash 之外。開啟 `enableCaching` 或者關閉，或者更改上傳政策，都會保持你 targets 嘅 hashes，所以 <.localized_link href="/guides/features/cache/module-cache">module cache</.localized_link> 你已經 warm 咗嘅 binaries 仍然有效。你可以比較有同冇使用 Xcode cache 嘅 builds，對比同一個 module cache。

> [!NOTE]
> **Prefix mapping 設定會被 hash**
>
> 喺 Xcode 27 或之後版本， `enableCaching: true` 亦會設定 `SWIFT_ENABLE_PREFIX_MAPPING`, `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING`, `CLANG_ENABLE_PREFIX_MAPPING`, `CLANG_ENABLE_PROJECT_PREFIX_MAPPING`，同埋 `TUIST_PREFIX_MAPPING_FOR_COVERAGE_*` 設定。呢啲設定係 module cache hashes 嘅一部分，所以喺 Xcode 27 或之後版本，開啟 `enableCaching` 或者關閉會改變你 targets 嘅 hashes。

### 重用大型 outputs 嘅部分內容 {#reusing-parts-of-large-outputs}

當 server 支援時，Xcode cache 會分塊傳輸大型 outputs，並且只發送或獲取自較早版本以來更改咗嘅塊。啲塊會保存喺一個細嘅本地 cache 入面，同 `DerivedData`分開，所以清理 compilation cache 時佢哋會保留落嚟。細嘅 outputs、較舊嘅 servers 同較舊嘅 clients 會使用普通嘅完整 output 傳輸。

呢個做法減少咗下載同上傳嘅數據量，而唔係減少重新編譯嘅數據量。一部冇匹配塊嘅冷啟動機仍然會下載成個 output。

### 持續整合 {#continuous-integration}

要喺你嘅 CI 環境啟用 cache，你需要運行同本地環境一樣嘅指令： `tuist setup cache`.

如果任務使用 `xcode-select` 或 `DEVELOPER_DIR` 選擇 Xcode 版本，請喺 `tuist setup cache` 之前執行。Xcode 26 同 Xcode 27 儲存編譯產物嘅格式唔同，如果冇按照呢個順序，部分 Tuist 版本會無法命中遠端快取或上傳。

喺認證方面，你可以使用 <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 認證</.localized_link> （建議用於支援嘅 CI 提供商）或者 <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> 透過 `TUIST_TOKEN` 環境變數。

使用 OIDC 認證嘅 GitHub Actions 工作流程示例：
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

請參閱 <.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link> 以瞭解更多範例，包括基於權杖的驗證，以及 Xcode Cloud、CircleCI、Bitrise 和 Codemagic 等其他 CI 平台。

#### 保留任務之間狀態嘅 Runner {#persistent-runners}

當 job 使用 `TUIST_TOKEN`（或已棄用的 `TUIST_CONFIG_TOKEN`）驗證時，`tuist setup cache` 啟動的快取服務會將該 token 儲存喺 LaunchAgent 設定同環境變數入面。服務運行期間，任何以同一個 macOS 用戶身份運行的 job 都可以讀取佢。每次 job 完成後就會銷毀的 runner，例如 Tuist 同 GitHub 託管的 runner，就唔會受影響。

**喺自託管的 GitHub Actions runner 上**, 由 Tuist 4.222.0 開始，job 結束時服務會自動停止，即使 job 失敗或被取消都一樣。佢會喺幾秒內移除 LaunchAgent，用最多兩分鐘完成未完成的上傳，然後退出。喺佢退出之前，token 仍然喺環境變數入面。當多個 job 共用服務時，佢會喺最後一個執行 `tuist setup cache` 的 job 結束後先至停止。一個 macOS 用戶只有一個快取服務，所以用 token 設定快取的 job 會取代，然後停止你或另一個 job 早前為同一個用戶設定的服務。

> [!WARNING]
> **喺每個 job 執行 `tuist setup cache`**
>
> 如果你曾經喺某個 job 用 token 執行過一次 `tuist setup cache`，並依賴之後 job 嘅服務，嗰啲 job 而家只會用本地快取嚟編譯。請將 `tuist setup cache` 加入每個使用快取嘅 job。如果你想改為喺 job 結束後保持服務運行，請喺每個用 token 執行 `tuist setup cache` 嘅 job 傳入 `--keep-running` 或設定 `TUIST_SETUP_CACHE_KEEP_RUNNING=1`。咁樣 token 就會繼續俾之後嘅 job 讀取，直到你執行 `tuist teardown cache`.

**喺其他 CI 供應商，以及較早版本嘅 Tuist**, 服務會喺 job 結束後繼續運行。喺運行多個 job 嘅自託管 Mac 上，請喺每個設定 token 嘅 job 結束時停止佢，並加一個即使失敗都會執行嘅 step。例如，喺 GitHub Actions 入面：

```yaml
      - run: tuist setup cache
      - # Your build steps
      - if: always()
        run: tuist teardown cache
```

`tuist teardown cache` 會停止服務並移除佢嘅 LaunchAgent，而且唔需要 token。佢唔會等待仲進行緊嘅上傳，並會令同一個 macOS 用戶其他運行緊嘅 build 只剩返本地快取。如果機器喺 step 執行前停止，token 會留喺機器上，直到你喺嗰度執行 `tuist teardown cache`。同樣情況亦適用於已經執行過呢啲 job 但冇加呢個 step 嘅機器。

喺兩種情況下，未完成嘅上傳會留喺磁碟上，並喺該機器下一次執行 `tuist setup cache` 時發送，除非編譯快取儲存被刪除或已經過咗一個鐘。

如果 Mac 同時運行多個 job，請為每個 runner 分配獨立嘅 macOS 用戶。唔好將你唔信任嘅 job（例如嚟自 fork 嘅 pull request）同有 secrets 嘅 job 用同一個 macOS 用戶身份運行。為佢哋使用每次 job 完成後就會銷毀嘅 runner。如果唔信任嘅 job 已經喺呢類機器上運行過，請撤銷 token 並建立一個新嘅。

如果你嘅 CI 提供商支援，請優先使用<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC 驗證</.localized_link>。佢嘅 session 同樣會儲存喺機器上，但會喺一個鐘頭內過期。請只賦予帳戶 token 任務所需嘅 scope 同 project，並設定過期日期。

### CI 上的編譯快取儲存區 {#compilation-cache-store-on-ci}

編譯快取儲存區是 Xcode 存放編譯輸出的本機目錄。 `COMPILATION_CACHE_CAS_PATH` 建置設定會設定其位置，預設為 `CompilationCache.noindex` 內部 `DerivedData`.

#### 狀態儲存區 {#stateful-store}

若要在建置之間保留儲存區，請將 `COMPILATION_CACHE_CAS_PATH` (以及 `TUIST_COMPILATION_CACHE_CAS_PATH` 用於 `tuist cache`) 指向同一個持久路徑，並使用 [儲存區大小限制](#store-size-limit).

## 疑難排解 {#troubleshooting}

### 建置警告 Xcode 快取代理伺服器失敗 {#cas-proxy-failed}

如果建置顯示類似以下的警告，而 Xcode 會在前面加上 `CAS error:` 或 `CAS operation failed:` ，取決於哪個編譯先遇到失敗：

```
warning: CAS error: The Tuist Xcode cache proxy at /Users/you/.local/state/tuist/cas-proxy.sock failed (proxy connect: No such file or directory (os error 2)). Compilations that needed it used the local cache only, without remote cache hits. Their uploads are kept on disk and sent once the proxy is reachable again. Run `tuist setup cache` if the proxy is not running.
```

，表示編譯快取無法連線到 `tuist setup cache`  所安裝的本機快取代理伺服器。建置仍會成功，但受影響的編譯無法獲得遠端快取命中，因此執行起來就像快取為空一樣。其上傳內容會保留在磁碟上，並在代理伺服器再次處理請求時傳送：如果在同一建置中及時恢復，則在稍後傳送；否則在相同機器上的下一次建置期間傳送。任務結束後銷毀的 CI 機器會遺失這些內容。警告在每次建置時出現一次，顯示在 Xcode 的「問題」導覽器和 `xcodebuild`  輸出中。

若要檢查代理伺服器是否正在執行，請尋找接聽警告中指定之通訊端的處理序：

```bash
lsof ~/.local/state/tuist/cas-proxy.sock
```

如果命令沒有輸出任何內容，請執行 `tuist setup cache` 以重新啟動代理伺服器。在 CI 上，請在任何 `tuist setup cache`  之前執行 `xcodebuild`  呼叫。

### 建置極度緩慢並發出 `CAS error: deadlineExceeded`  警告 {#cas-deadline-exceeded}

如果你的建置花費的時間遠超預期，且 Xcode 建置日誌充滿類似以下的警告：

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): No such file or directory (errno: 2)))
note: cache key query failed
```

或：

```
Warning: CAS error: deadlineExceeded(connectionError: Optional(connect(descriptor:addr:size:): Connection refused (errno: 61)))
```

，則 `COMPILATION_CACHE_REMOTE_SERVICE_PATH`  指向沒有處理序接聽的通訊端，通常是每個專案的通訊端 (`~/.local/state/tuist/<org>_<project>.sock`)，這是早期版本的 Tuist 所設定的。Tuist 不再提供該通訊端。Xcode 會在每次編譯快取請求時重試連線，而不是快速失敗，這可能導致建置花費一小時或更長時間，而 Tuist 無法變更該行為。

若要修正此問題：

- **產生的專案**: 請執行 `tuist generate`  再次。
- **其他專案**: 請將 `COMPILATION_CACHE_*`  建置設定替換為 `tuist setup cache` 會列印，如 [設定 Xcode 建置設定](#configure-xcode-build-settings).

如果你冇使用 Xcode 快取，請移除 `COMPILATION_CACHE_*` 建置設定，改為執行 `tuist teardown cache`.

### `uploaded CAS output` 即使停用上傳，本機仍然會出現 {#uploaded-cas-output-with-upload-disabled}

當 `xcodeCache: .xcodeCache(upload: false)` (或 `upload: Environment.isCI` 非 CI 機器) 設定後，你仍然可能會見到 `note: uploaded CAS output ...` 喺建置日誌入面。 `xcodebuild` 冇辦法略過呢啲呼叫，所以 Tuist 仍然會收到，但唔會將任何內容發佈到 Tuist 伺服器。儀表板指標會將呢個情況計算在內，因此唔會報告虛假嘅上傳流量。

## 相關 {#related}

探索 [Tuist 嘅共享快取](https://tuist.dev/cache) 了解工程團隊同編碼代理點樣重用建置產物。
