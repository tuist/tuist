---
{
  "title": "模組快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 模組快取嚟快取編譯好嘅二進制檔案，並喺團隊之間共享。"
}
---

# 模組快取 {#module-cache}

> [!IMPORTANT]
> **先決條件**
>
> - 一個 <.localized_link href="/guides/features/projects">已生成嘅專案</.localized_link>。模組快取會讀取 Tuist 喺幕後維護嘅專案圖 `Project.swift` 嚟對 target 進行雜湊運算，並替換佢哋嘅二進制檔案。

Tuist 模組快取提供咗一個強大嘅方法，透過將模組快取為二進制檔案（`.xcframework`）並喺唔同環境之間共享。呢個功能等你可以利用之前生成嘅二進制檔案，減少重複編譯嘅需要，從而加快開發過程。想了解快取移除咗慢速 build 嘅邊部分，請參閱 [緩慢嘅 build](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **配合 Xcode 快取使用**
>
> 模組快取同 <.localized_link href="/guides/features/cache/xcode-cache">Xcode 快取</.localized_link> 互補，因為佢哋喺唔同嘅粒度級別運作。模組快取會喺 build 運行前，用預先構建嘅 `.xcframework`替換成個模組，而 Xcode 快取則喺 build 期間重用編譯輸出。
>
> 編譯快取設定唔屬於模組快取雜湊嘅一部分，所以開啟或關閉 Xcode 快取都會保留你已經預熱好嘅二進制檔案。喺 Xcode 27 及之後版本，附帶嘅前綴映射設定會被雜湊。請參閱 <.localized_link href="/guides/features/cache/xcode-cache#module-cache-hashes">模組快取雜湊</.localized_link>.

## 預熱 {#warming}

Tuist 有效地 <.localized_link href="/guides/features/projects/hashing">利用雜湊</.localized_link> 嚟偵測依賴圖中每個 target 嘅變化。利用呢啲數據，佢會構建並為源自呢啲 target 嘅二進制檔案分配唯一識別碼。喺生成圖嘅時候，Tuist 然後會無縫將原始 target 替換為對應嘅二進制版本。

呢個操作稱為 *「預熱」，* 產生二進制檔案供本地使用，或透過 Tuist 同隊友同 CI 環境共享。快取預熱過程好簡單，可以用一個簡單嘅命令啟動：

```bash
tuist cache
```

呢個命令會重用二進制檔案嚟加快過程。

如果某個二進制檔案上傳失敗，命令仍然會上傳其餘部分，然後以非零狀態退出並列出未上傳嘅 target。運行 `tuist cache` 再試一次：佢會檢查喺本地快取中搵到嘅二進制檔案，並上傳遠端快取冇嘅嗰啲，所以你唔需要先清理本地快取。傳遞 `--no-upload` 嚟只將二進制檔案儲存喺本地快取中。

### 使用 xcodebuild 包裝器 {#xcodebuild-wrapper}

如果你嘅 app 建置用包裝器嚟揀選自訂工具鏈，喺預熱快取時，請將 `TUIST_XCODEBUILD_PATH` 設定為同一個可執行檔嘅絕對路徑：

```bash
TUIST_XCODEBUILD_PATH="$PWD/scripts/custom xcodebuild" tuist cache
```

Tuist 會直接執行 wrapper。請使用 `"$@"` 將所有參數轉發至 `xcodebuild`。只修改 wrapper 並唔會令現有嘅快取 binary 失效。

### 目的地選擇 {#destination-selection}

使用 `--destination simulator` 或 `--destination device` 嚟快取、生成同測試一個目的地：

```bash
tuist cache --destination simulator
tuist generate --destination simulator
tuist test --destination simulator

tuist cache --destination device
tuist generate --destination device
tuist test --destination device -- -destination 'platform=iOS,id=DEVICE_IDENTIFIER'
```

預設為 `all`，佢會保留你嘅 target 支援嘅每個目的地，包括 Mac Catalyst。之後嘅 `tuist cache` 會重用已快取嘅 slices 並只構建缺少嘅 SDK。正常生成會喺缺少任何所需 slices 時保留模組嘅源碼。

受限生成會將源 target 限制為所選目的地，並保留原生 macOS target，包括 macros。兩種受限模式都唔包括 Mac Catalyst。使用 `--destination all` 重新生成以恢復所有目的地。

`tuist test --destination` 會使用同下載僅限所選目的地嘅 slices，所以模擬器測試執行可以使用僅限模擬器或完整預熱嘅二進制檔案。當傳遞畀 `xcodebuild` 之後 `--` 唔匹配，而且 `--destination device` 需要裝置 `-destination`。選擇性測試嘅雜湊值唔依賴目標，所以使用唔同 `--destination` 值嘅執行會共用測試結果。

逐個切片快取支援 iOS 同 macOS。如果某個切片編譯嘅架構少於 SDK 標準集合，例如來自 `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`嘅僅 arm64 模擬器切片，就會按其架構進行快取，並且只供設定排除相同架構嘅編譯使用。Tuist 會從專案同目標嘅編譯設定、xcconfig 檔案以及 `XCODE_XCCONFIG_FILE`讀取呢啲設定。佢無法評估嘅架構設定，例如引用其他編譯設定嘅值，會保留完整產物快取，其他平台同唔支援嘅產品亦係咁。舊版模組快取永遠會下載完整產物，並且需要 `--destination all` 預熱時。

### 遠端上傳准入 {#remote-upload-admission}

現代模組快取使用 REAPI。當繁忙嘅快取暫時拒絕上傳並返回 `RESOURCE_EXHAUSTED`時，Tuist 會加入隨機抖動進行退避，遵守標準 `google.rpc.RetryInfo` 最細延遲，並喺有界等待預算內重試。上傳准入每次呼叫最多允許重試六次。每個 blob 上傳操作喺其存在檢查、批次上傳同串流寫入之間共用一個 60 秒嘅累計退避預算；並發等待會各自消耗預算，因此重複拒絕唔會為每個排隊嘅 blob 額外提供一分鐘嘅重試時間。成功嘅傳輸唔會消耗呢個預算，亦唔會喺預算耗盡時被取消。Action-result 發佈有自己嘅有界預算。指數延遲由一秒開始，喺按比例抖動前增長至接近 30 秒。如果伺服器要求嘅延遲超過剩餘預算，Tuist 會直接失敗，而唔會早於指示時間重試。取消會中斷退避，快取讀取會保留短暫重試，以免過載導致生成停滯。

呢啲預設值亦有助於冇重試提示嘅舊版 Kura。較長嘅重試可以吸收暫時嘅競爭，而唔係持續嘅過載：請減少 [快取並發限制](#cache-concurrency-limit) 喺預熱作業上嘅值，或者喺持續拒絕時增加伺服器容量。請參閱 [Kura 上傳容量規劃](https://github.com/tuist/tuist/blob/main/kura/README.md#upload-admission-and-sizing) 以了解 pod 記憶體估算同准入指標。

### 設定選擇 {#configuration-selection}

喺唔傳遞 `--configuration`嘅情況下預熱快取時，Tuist 會按以下順序選擇要使用嘅編譯設定：

1. 呢個 [`defaultConfiguration`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist/generationoptions/defaultconfiguration) 設定喺你 manifest 嘅 `Project.Options.generationOptions`（如果有嘅話）。
2. 否則，變體 `debug`嘅第一個編譯設定，按名稱字母順序排列。

要為特定設定預熱快取，請明確傳遞：

```bash
tuist cache --configuration Release
```

## 用法 {#usage}

預設情況下，當 Tuist 指令需要生成專案時，如果快取中有可用嘅二進位等效項，佢哋會自動用嚟替換依賴項。此外，如果你指定要專注嘅目標列表，Tuist 亦會將任何依賴目標替換為快取嘅二進位（前提係可用）。對於偏好唔同做法嘅用戶，可以透過使用特定標誌嚟完全退出呢個行為：

::: code-group
```bash [Project generation]
tuist generate # Only dependencies
tuist generate Search # Dependencies + Search dependencies
tuist generate Search Settings # Dependencies, and Search and Settings dependencies
tuist generate --cache-profile none # No cache at all
```

```bash [Testing]
tuist test
```
<!-- -->
:::

> [!WARNING]
> 二進位快取係專為開發工作流程設計嘅功能，例如喺模擬器或裝置上執行應用程式，或執行測試。佢唔係用於發佈編譯。歸檔應用程式時，請使用 `--cache-profile none`.

## 快取設定檔 {#cache-profiles}

Tuist 支援快取設定檔，以控制生成專案時替換目標為快取二進位嘅積極程度。

- 內建：
  - `only-external`：僅替換外部依賴（系統預設）
  - `all-possible`：替換盡可能多嘅目標（包括內部目標）
  - `none`：永遠唔使用快取二進位替換

使用 `--cache-profile` 喺 `tuist generate`:

```bash
# Built-in profiles
tuist generate --cache-profile all-possible

# Custom profiles (defined in Tuist Config)
tuist generate --cache-profile development

# Use config default (no flag)
tuist generate

# Focus on specific targets (implies all-possible)
tuist generate MyModule AnotherTarget

# Disable binary replacement entirely
tuist generate --cache-profile none
```

> [!NOTE]
> **已棄用旗標**
>
> 呢個 `--no-binary-cache` 旗標已棄用。請改用 `--cache-profile none` 。已棄用嘅旗標仍然有效，以確保向後相容。

解析有效行為時嘅優先順序（由高到低）：

1. `--cache-profile none`
2. Target 焦點（將 target 傳入 `generate`) → profile `all-possible`
3. `--cache-profile <value>`
4. 設定檔預設值（如有設定）
5. 系統預設值（`only-external`)

## 支援嘅產品 {#supported-products}

只有以下 target 產品可被 Tuist 快取：

- 框架（靜態同動態），包括依賴 [XCTest](https://developer.apple.com/documentation/xctest) 或 Swift Testing
- 程式庫（靜態同動態），包括依賴 XCTest 或 Swift Testing 嘅測試支援程式庫
- Bundle
- Swift Macros

Test bundle 仍然排除喺模組快取之外。呢個意思係 `unitTests` 並 `uiTests` target 唔會以二進制快取，但測試所依賴嘅一般框架同程式庫 target 即使連結咗 XCTest 或 Swift Testing 都可以被快取。

已快取嘅程式庫 `.xcframework`會保留生成專案匯入時所需嘅元數據，包括 Swift 模組，以及當來源 target 宣告公開標頭時嘅公開 C/Objective-C 標頭。

> [!NOTE]
> **上游依賴**
>
> 當一個 target 無法快取時，上游 target 都會變得無法快取。例如，如果你有以下依賴圖 `A > B`，其中 A 依賴 B，如果 B 無法快取，A 都會無法快取。

## 分析 {#analytics}

開啟 **模組快取 → 模組** 喺你專案嘅儀表板中，搵出經常快取未命中嘅模組。選擇你想改善嘅環境，例如 **CI**, 同日期範圍。概覽會顯示快取命中、未命中，以及有未命中嘅模組；開啟模組會顯示其歷史記錄同每次觀察所指派嘅原因。

呢個 **未命中** 下拉式選單可選擇單一原因嘅計數同解釋。圖表會顯示所有四種原因嘅分佈。喺模組頁面上，使用歷史記錄嘅 **原因** 篩選器來檢查個別發生情況。將游標懸停喺原因徽章上，或者用鍵盤聚焦佢，就可以睇到佢嘅定義。

### 未命中原因 {#miss-reasons}

| 原因 | 意思 |
| --- | --- |
| **已變更** | 模組自身嘅比較輸入已變更。呢啲包括檔案雜湊值、建置設定、解析後嘅設定，同埋編譯器識別碼。原始碼編輯只係其中一個可能原因。 |
| **上游** | 模組自身嘅比較輸入保持不變，但其依賴項或外部套件嘅雜湊值已變更。模組嘅原始碼檔案可以完全冇被改動。 |
| **冷** | 冇早期嘅模組觀察記錄可以比較，或者報告嘅輸入無法解釋未命中，而且冇符合資格嘅證據顯示之前喺遠端可用。冷未命中並唔代表模組從未快取過。 |
| **已逐出** | 完全相同嘅快取鍵之前喺同一個項目、同一個記錄嘅快取端點有過遠端命中，但而家未命中。 |

對於標記為 **已逐出**, 嘅未命中，該產物之前已從遠端快取下載，但今次無法重用。逐出係最可能嘅原因，不過存取或下載失敗亦可以解釋未命中。Tuist 只有在發現早期遠端命中時先會分配呢個標籤；之前嘅未命中同本地命中並不足夠。

例如：

| 情境 | 分類 |
| --- | --- |
| 模組未命中，且冇早期觀察記錄或符合資格嘅遠端命中 | 冷 |
| A 變更；B 依賴 A，C 依賴 B；三個鍵都變更 | A 係已變更；B 同 C 係上游 |
| 預熱後編譯器版本變更，原始碼同設定保持不變 | 當兩次觀察都報告編譯器輸入時，受影響嘅未命中會被歸類為已變更 |
| 完全相同嘅鍵已從遠端下載，然後其產物被逐出後未命中 | 已逐出，當早期命中符合證據資格時 |
| 鍵反覆未命中，且從未成功預熱 | 可以保持為冷 |

原因描述嘅係觀察結果；佢哋唔係附加到鍵上嘅永久標籤。例如，編譯器升級後嘅第一次未命中可能係已變更，而該新鍵其後嘅未命中如果從未觀察到遠端可用，則可能係冷。

### 提升快取命中率 {#improving-cache-hit-rate}

1. **選擇一致嘅基準。** 從 CI 同具代表性嘅日期範圍開始。按未命中次數對模組排序，然後考慮佢哋嘅命中率、依賴項同建置成本。修復一個經常未命中且成本高嘅依賴項，可以比提升一個細微模組嘅命中率節省更多時間。作出變更後，請比較相同環境同相似工作負載。
2. **調查已變更嘅未命中。** 開啟相關執行並比較佢哋嘅完整鍵同報告嘅輸入。確保預熱同消耗作業喺預期嘅 Xcode/編譯器版本、設定同目標目的地保持一致。喺故意變更後重新預熱。如果易變嘅生成檔案或依賴環境嘅設定令原本穩定嘅模組失效，請調查呢啲輸入。將影響二進制相容性嘅輸入保留喺雜湊值中。
3. **跟蹤上游未命中至已變更嘅依賴項。** 檢查其歷史記錄以找出直接變更。預熱產生嘅鍵可以恢復重用。如果一個經常變更嘅實作令許多成本高嘅依賴項失效，請考慮使用較小嘅模組或穩定嘅介面，如 [效率](#efficiency).
4. **檢查冷未命中嘅預熱覆蓋範圍。** 驗證預熱是否選擇咗所需嘅模組、使用消耗作業嘅設定同環境，並成功上傳產物。檢查實際 CI 作業使用嘅完整鍵。如果預熱同消耗請求唔同嘅鍵，請喺假設快取被逐出之前檢查雜湊輸入。即使模組嘅原始碼冇變更，亦可能出現反覆未命中且之前冇成功上傳嘅情況。
5. **使用已逐出未命中嘅證據。** 確認消耗執行嘅鍵同端點，然後檢查消耗執行嘅快取警告同預熱作業嘅上傳結果。適用時檢查保留或逐出情況。重新預熱所需嘅產物並驗證後續命中。如果仍然未命中，請將相關執行連結同日誌分享畀支援團隊。

要進行雜湊比較，請喺每個相關環境中執行此命令，使用你打算預熱同消耗嘅設定：

```bash
tuist hash cache --configuration Debug --verbose
```

比較模組嘅完整雜湊值同組件區塊。喺同一台未變更嘅機器上重複執行該命令通常應該產生相同嘅結果；比較實際嘅預熱同消耗環境以調查不匹配情況。兩個命令都唔需要命中快取。請參閱 <.localized_link href="/guides/features/projects/hashing#debugging">雜湊診斷</.localized_link> 以作進一步檢查。

## 效率 {#efficiency}

Binary Caching 所能達致的效率高度依賴於依賴圖結構。為達致最佳效果，我哋建議以下做法：

1. 避免過於嵌套的依賴圖。圖結構越淺越好。
2. 使用協定或介面 target 來定義依賴，而非實作 target，並從最上層的 target 進行依賴注入實作。
3. 將經常修改的 target 拆分為較小且修改機率較低的 target。

以上建議屬於 <.localized_link href="/guides/features/projects/tma-architecture">模組化架構</.localized_link>，我哋建議以此方式建構專案，以最大化 Binary Caching 及 Xcode 功能的優勢。

## 建議設定 {#recommended-setup}

我哋建議設定一個 CI job， **喺 main branch 嘅每次 commit 時執行** 以預熱快取。這將確保快取始終包含 `main` 中變更嘅二元檔，令本地同 CI branch 嘅 build 可以基於佢哋進行增量建構。

> [!TIP]
> **保持快取預熱獨立**
>
> 執行 `tuist cache` 喺專屬嘅 CI 步驟中執行，且後續步驟不得依賴產生嘅 workspace。由於 `tuist cache` 會為快取建構目的修改 workspace，任何需要 workspace 嘅 CI 步驟都應該先執行 `tuist generate` 以取得全新可用嘅 workspace。

> [!TIP]
> **快取預熱使用二元檔**
>
> 呢個 `tuist cache` 指令亦會利用二元快取嚟加速預熱過程。

以下係一啲常見工作流程嘅例子：

### 開發人員開始開發新功能 {#a-developer-starts-to-work-on-a-new-feature}

1. 佢哋從 `main`.
2. 建立新 branch 並執行 `tuist generate`.
3. 。Tuist 會從 `main` 提取最新嘅二元檔，並用佢哋產生專案。

### 開發人員將變更推送至 upstream {#a-developer-pushes-changes-upstream}

1. 。CI pipeline 會執行 `xcodebuild build` 或 `tuist test` 嚟建構或測試專案。
2. 此工作流程會從 `main` 提取最新嘅二元檔，並用佢哋產生專案。
3. 然後增量建構或測試專案。

## 設定 {#configuration}

### 快取並行限制 {#cache-concurrency-limit}

設定 `TUIST_CACHE_CONCURRENCY_LIMIT` 為正整數，以同時限制下載和上傳。例如，在預熱工作中減輕小型自行託管快取的負載：

```bash
TUIST_CACHE_CONCURRENCY_LIMIT=2 tuist cache
```

若未設定，REAPI 上傳會使用八個傳輸任務。當任何 blob 需要 ByteStream 時，下載會使用八個任務，而僅限批次計劃則使用 32 個。舊版 HTTP 快取路徑預設為 100；該預設值不適用於 REAPI。無效的值，包括之前文件記錄的 `none`，會保留預設值而非移除限制。使用 `unset TUIST_CACHE_CONCURRENCY_LIMIT` 以恢復預設值。

限制適用於每次傳輸操作，而非跨操作或 CI 作業的全域限制。三個同時進行的預熱若限制為二，可對同一快取產生六個活躍上傳。消費者作業可保持變數未設定，以保留預設的下載並行度。

### 快取預熱暫存目錄 {#cache-warm-scratch-directory}

預設情況下， `tuist cache` 會為建置中介檔案和組合的快取產物建立一個暫存目錄，然後在快取預熱完成時將其移除。若要將這些檔案保留在你管理的目錄下，請設定 `TUIST_CACHE_WARM_SCRATCH_DIRECTORY`.

路徑可以是絕對路徑或相對於目前工作目錄。Tuist 會在目錄不存在時建立它。如果已存在，則必須是空目錄。

設定此環境變數後，Tuist 會在命令完成後保留目錄及其內容。呼叫者負責在下次快取預熱前清理它。當變數未設定時，Tuist 會繼續使用並移除暫存目錄。

當外部建置目標需要預熱時，Tuist 會拒絕使用呼叫者擁有的暫存目錄。外部建置腳本會控制自己的輸出位置，因此 Tuist 無法保證這些輸出會保留在暫存目錄內。

### 程式碼覆蓋率 {#code-coverage}

來自模組快取的目標是預先建置的二進位檔，測試執行僅在該二進位檔使用覆蓋率計數器建置時才會測量其程式碼。本節說明快取如何處理覆蓋率；若要端到端設定覆蓋率，請參閱 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">程式碼覆蓋率</.localized_link>。在以下位置為你的專案開啟覆蓋率： `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

使用 `enabled`，每個命令和每個環境都會為你的專案自身目標讀取一個已插樁的快取變體，因此在 CI 上進行一次預熱即可同時服務 CI 和本機：

| 命令 | 你專案的目標 | 外部套件 |
| --- | --- | --- |
| `tuist cache` (Debug 組態) | 預熱已插樁二進位檔 | 預熱一般二進位檔 |
| `tuist cache` (Release 組態) | 預熱一般二進位檔 | 預熱一般二進位檔 |
| `tuist hash cache` | 列印已插樁鍵值 | 列印一般鍵值 |
| `tuist generate` | 讀取已插樁二進位檔 | 讀取一般二進位檔 |
| `tuist test` | 讀取已插樁二進位檔 | 讀取一般二進位檔 |

此選項適用於 Xcode 視為 Debug 的每個組態。Release 建置永遠不會被插樁。Tuist 也會在這些組態中連結 profile runtime (`CLANG_COVERAGE_MAPPING_LINKER_ARGS`)，因此未收集覆蓋率的建置仍會連結已插樁二進位檔，並在其自動產生的 scheme 測試動作中開啟覆蓋率，以及在你定義且保留 `coverage` 未設定。

你定義的 scheme 會遵循此選項，除非它自行設定覆蓋率： `.options(coverage: false)` 會將其關閉，而 `.options(coverage: true)` 無論選項如何設定都會將其開啟。測試計劃自行決定覆蓋率，而 `-enableCodeCoverage` 仍會覆寫執行，如同在 Xcode 中一樣。讀取已插樁二進位檔但未收集覆蓋率的執行會正常建置和測試。當執行收集覆蓋率，但你的專案目標來自快取的一般二進位檔時，Tuist 會警告其覆蓋率未被測量。

呢個 `TUIST_COVERAGE_ENABLED` 環境變數 (`1` 或 `0`) 會優先於 `coverage: .coverage(enabled:)`. 請為整個環境 (例如 CI 工作流程) 設定，而唔係單一指令，咁樣預熱快取同讀取快取嘅指令先會一致。

`prefixMapping` (請參閱 <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Xcode 快取</.localized_link>) 有自己嘅覆寫設定： `TUIST_COVERAGE_PREFIX_MAPPING` 環境變數 (`1` 或 `0`) 會優先於 `coverage: .coverage(prefixMapping:)`.

覆寫為關閉時會讀取普通版本，而開啟覆蓋率預熱嘅快取並唔會包含呢個版本，所以呢啲 target 會從原始碼編譯。Release 預熱永遠只會預熱普通二進制檔。

> [!IMPORTANT] 確保所有地方嘅數值都一樣
> `enabled` 並 `prefixMapping` 更改你專案 target 嘅建置設定同快取金鑰，以及測試 target 嘅選擇性測試雜湊值。喺所有共用快取嘅機器上將佢哋設定為相同嘅數值，並唔好從環境 (例如從 `Environment.isCI`) 推導出嚟：CI 同本機機器之間唔同嘅數值會令佢哋有唔同嘅金鑰。環境變數都係一樣：使用 `TUIST_COVERAGE_ENABLED=0` 嘅執行唔會重用二進制檔或開啟覆蓋率執行嘅選擇性測試結果。

請注意：

- 插樁二進制檔會比較大：靜態封存檔同動態函式庫大約大 20–30%。Debug 建置嘅執行速度一樣。
- Xcode 嘅覆蓋率報告永遠唔會顯示來自快取嘅程式碼，無論有冇開啟呢個選項。Tuist 嘅覆蓋率上傳會測量佢。要喺 Xcode 入面睇到 target 嘅覆蓋率，請用 `tuist generate <target>` 等佢從原始碼編譯。

## 疑難排解 {#troubleshooting}

### 我嘅 target 冇使用二進制檔 {#it-doesnt-use-binaries-for-my-targets}

確保 <.localized_link href="/guides/features/projects/hashing#debugging">雜湊值係確定性嘅</.localized_link> 跨環境同執行。如果專案有參考環境，例如透過絕對路徑，就可能發生呢個情況。你可以使用 `diff` 指令比較連續兩次呼叫 `tuist generate` 所產生嘅專案，或者跨環境或執行嘅差異。

同時確保 target 冇直接或間接依賴 <.localized_link href="/guides/features/cache/module-cache#supported-products">不可快取嘅 target</.localized_link>.

### 缺少符號 {#missing-symbols}

使用原始碼時，Xcode 嘅建置系統可以透過 Derived Data 解析未明確宣告嘅相依性。不過，當你依賴二進制快取時，必須明確宣告相依性；否則你可能會喺搵唔到符號時遇到編譯錯誤。要除錯呢個問題，我哋建議使用 <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">`tuist inspect dependencies --only implicit`</.localized_link> 指令，並喺 CI 入面設定佢，以防止隱式連結出現倒退問題。
