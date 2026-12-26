---
{
  "title": "模組快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 模組快取編譯二進位檔，並在團隊間共享。"
}
---

# 模組快取 {#module-cache}

> [!IMPORTANT]
> **必要條件**
>
> - 一個 <.localized_link href="/guides/features/projects">生成的專案</.localized_link>。模組快取會讀取 Tuist 在背後維護的專案圖 `Project.swift` 以對目標進行雜湊運算並替換其二進位檔。

Tuist 模組快取提供了一種強大的方法，透過將模組快取為二進位檔 (`.xcframework`) 並在不同環境間共享來最佳化建置時間。此功能讓你能够利用先前生成的二進位檔，減少重複編譯的需求並加快開發流程。如需了解快取移除了慢速建置的哪個部分，請參閱 [建置速度緩慢](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **與 Xcode 快取結合使用**
>
> 模組快取與 <.localized_link href="/guides/features/cache/xcode-cache">Xcode 快取</.localized_link> 互補，因為它們在不同粒度層級運作。模組快取在建置執行前，會將整個模組替換為預先建置的 `.xcframework`二進位檔，而 Xcode 快取則在建置期間重複使用編譯輸出。
>
> 編譯快取設定不屬於模組快取雜湊的一部分，因此開啟或關閉 Xcode 快取會保留你已預熱的二進位檔。在 Xcode 27 及更高版本中，隨附的前綴映射設定會進行雜湊運算。請參閱 <.localized_link href="/guides/features/cache/xcode-cache#module-cache-hashes">模組快取雜湊</.localized_link>.

## 預熱 {#warming}

Tuist 有效地 <.localized_link href="/guides/features/projects/hashing">利用雜湊</.localized_link> 來偵測相依性圖中每個目標的變更。利用這些資料，它會建置並為從這些目標衍生出的二進位檔指派唯一識別碼。在生成圖表時，Tuist 會無縫地將原始目標替換為其對應的二進位檔版本。

此操作稱為 *「預熱」，* 會產生供本機使用或透過 Tuist 與隊友及 CI 環境共享的二進位檔。預熱快取的過程非常簡單，只需執行一個命令即可啟動：

```bash
tuist cache
```

此命令會重複使用二進位檔以加快處理速度。

如果某個二進位檔上傳失敗，該命令仍會繼續上傳其餘部分，然後以非零狀態結束並列出未上傳的目標。請再次執行 `tuist cache` 進行重試：它會檢查在本機快取中找到的二進位檔，並上傳遠端快取中沒有的那些，因此你不需要先清理本機快取。傳遞 `--no-upload` 以僅將二進位檔儲存在本機快取中。

### 使用 xcodebuild 包裝器 {#xcodebuild-wrapper}

如果你的 App 建置使用包裝器來選擇自訂工具鏈，在預熱快取時，請將 `TUIST_XCODEBUILD_PATH` 設定為同一執行檔的絕對路徑：

```bash
TUIST_XCODEBUILD_PATH="$PWD/scripts/custom xcodebuild" tuist cache
```

Tuist 直接執行包裝器。透過 `"$@"` 將所有引數轉送給 `xcodebuild`。僅變更包裝器不會使現有的快取二進位檔失效。

### 目的地選擇 {#destination-selection}

使用 `--destination simulator` 或 `--destination device` 來為單一目的地進行快取、生成和測試：

```bash
tuist cache --destination simulator
tuist generate --destination simulator
tuist test --destination simulator

tuist cache --destination device
tuist generate --destination device
tuist test --destination device -- -destination 'platform=iOS,id=DEVICE_IDENTIFIER'
```

預設為 `all`，這會保留你的目標支援的每個目的地，包括 Mac Catalyst。後續的 `tuist cache` 會重複使用已快取的切片並僅建置缺少的 SDK。一般生成會在缺少任何必要切片時保留模組的原始碼。

受限生成會將原始碼目標限制為所選目的地，並保留原生 macOS 目標，包括巨集。兩種受限模式都不包含 Mac Catalyst。請使用 `--destination all` 重新生成以還原所有目的地。

`tuist test --destination` 僅會使用並下載所選目的地的切片，因此模擬器測試執行可以使用僅限模擬器或完整預熱的二進位檔。當傳遞給 `xcodebuild` 之後 `--` 不相符，且 `--destination device` 需要實體裝置 `-destination`. 選擇性測試的雜湊值不依賴目標平台，因此具有不同 `--destination` 值的執行會共用測試結果。

逐切片快取支援 iOS 和 macOS。建置架構少於 SDK 標準集合的切片（例如來自 `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`的僅 arm64 模擬器切片），會以其架構進行快取，並僅供設定中排除相同架構的建置使用。Tuist 會從專案和目標的建置設定、xcconfig 檔案以及 `XCODE_XCCONFIG_FILE`讀取這些設定。它無法評估的架構設定（例如參考其他建置設定的值）會保留完整產物快取，其他平台和不受支援的產品也是如此。舊版模組快取一律下載完整產物，並需要 `--destination all` 進行預熱。

### 遠端上傳准入 {#remote-upload-admission}

現代化模組快取使用 REAPI。當忙碌的快取暫時以 `RESOURCE_EXHAUSTED`拒絕上傳時，Tuist 會以抖動方式退避，並遵守標準 `google.rpc.RetryInfo` 最短延遲時間，並在有限的等待預算內重試。上傳准入每次呼叫最多允許重試六次。每個 blob 上傳作業在其存在性檢查、批次上傳和串流寫入之間共用一個 60 秒的累計退避預算；並行等待各自消耗預算，因此重複拒絕不會讓每個排隊的 blob 再獲得一分鐘的重試時間。成功的傳輸不會消耗此預算，且在預算耗盡時不會被取消。動作結果發布有其自身的有限預算。指數延遲從一秒開始，在比例抖動前增長至接近 30 秒。如果伺服器要求的延遲時間超過剩餘預算，Tuist 會失敗，而不會在指示時間之前重試。取消會中斷退避，快取讀取保留短暫重試，因此過載不會停滯生成作業。

這些預設值也有助於沒有重試提示的舊版 Kura。較長的重試可吸收暫時性競爭，而非持續性過載：請降低 [快取並行限制](#cache-concurrency-limit) （針對預熱作業），或在拒絕持續發生時增加伺服器容量。請參閱 [Kura 上傳大小調整](https://github.com/tuist/tuist/blob/main/kura/README.md#upload-admission-and-sizing) 以了解 Pod 記憶體估計值和准入指標。

### 組態選取 {#configuration-selection}

在未傳遞 `--configuration`的情況下預熱快取時，Tuist 會依下列順序選取要使用的建置組態：

1. 該 [`defaultConfiguration`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist/generationoptions/defaultconfiguration) manifest 中設定的 `Project.Options.generationOptions`（如果有的話）。
2. 否則，變體 `debug`的第一個建置組態，依名稱字母順序排序。

若要預熱特定組態的快取，請明確傳遞它：

```bash
tuist cache --configuration Release
```

## 使用方式 {#usage}

預設情況下，當 Tuist 指令需要生成專案時，如果快取中有可用的二進位等效檔，它們會自動將相依性替換為這些二進位等效檔。此外，如果您指定要專注的目標清單，Tuist 也會將任何相依目標替換為其快取的二進位檔（前提是它們可用）。對於偏好不同方法的人，可以使用特定旗標完全退出此行為：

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
> 二進位快取是專為開發工作流程設計的功能，例如在模擬器或實體裝置上執行應用程式，或執行測試。它不適用於發布建置。在封存應用程式時，請使用 `--cache-profile none`.

## 快取設定檔 {#cache-profiles}

Tuist 支援快取設定檔，以控制在生成專案時將目標替換為快取二進位檔的積極程度。

- 內建：
  - `only-external`：僅替換外部相依性（系統預設值）
  - `all-possible`：替換盡可能多的目標（包括內部目標）
  - `none`：永不替換為快取二進位檔

使用 `--cache-profile` 於 `tuist generate`:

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
> **已棄用的旗標**
>
> 該 `--no-binary-cache` 旗標已棄用。請改用 `--cache-profile none` 。已棄用的旗標仍可用於向下相容。

解析有效行為時的優先順序 (由高到低)：

1. `--cache-profile none`
2. 目標焦點 (將目標傳遞給 `generate`) → 設定檔 `all-possible`
3. `--cache-profile <value>`
4. 設定預設值 (若有設定)
5. 系統預設值 (`only-external`)

## 支援的產品 {#supported-products}

只有以下目標產品可被 Tuist 快取：

- Framework (靜態與動態)，包含依賴 [XCTest](https://developer.apple.com/documentation/xctest) 或 Swift Testing
- 程式庫 (靜態與動態)，包含依賴 XCTest 或 Swift Testing 的測試支援程式庫
- Bundle
- Swift 巨集

測試 Bundle 仍被排除在模組快取之外。這表示 `unitTests` 並 `uiTests` 目標不會以二進位檔快取，但測試所依賴的一般 Framework 與程式庫目標，即使連結了 XCTest 或 Swift Testing 仍可被快取。

已快取的程式庫 `.xcframework`保留了產生專案匯入時所需的元資料，包含 Swift 模組，以及當來源目標宣告公開標頭檔時的公開 C/Objective-C 標頭檔。

> [!NOTE]
> **上游相依性**
>
> 當目標無法快取時，也會使其上游目標無法快取。例如，如果你有以下相依性圖 `A > B`，其中 A 相依於 B，若 B 無法快取，則 A 也無法快取。

## 分析 {#analytics}

開啟 **模組快取 → 模組** 在你的專案儀表板中，找出頻繁未命中的模組。選擇你想改善的環境，例如 **CI**, 及日期範圍。概觀會顯示快取命中、未命中及未命中的模組；開啟模組會顯示其歷史記錄及指派給每次觀察的原因。

該 **未命中** 下拉式選單可選擇單一原因的計數與說明。圖表會顯示所有四種原因的分布。在模組頁面上，使用歷史記錄的 **原因** 篩選器來檢查個別事件。將游標暫留在原因標籤上，或使用鍵盤聚焦，即可查看其定義。

### 未命中原因 {#miss-reasons}

| 原因 | 意義 |
| --- | --- |
| **已變更** | 模組自身比較的輸入已變更。這些包括檔案雜湊值、建置設定、已解析的設定以及編譯器識別碼。原始碼編輯只是其中一個可能的原因。 |
| **上游** | 模組自身比較的輸入保持不變，但其相依性或外部套件雜湊值已變更。模組的原始碼檔案可能完全未動。 |
| **冷** | 沒有先前的模組觀察記錄可供比較，或者報告的輸入無法解釋未命中，且沒有符合條件的證據表明先前曾在遠端可用。冷未命中並不能證明該模組從未快取過。 |
| **已淘汰** | 確切的快取鍵先前在同一專案的同一記錄快取端點曾有過遠端命中，但現在未命中。 |

對於標記為 **已淘汰**, 的未命中，該建置產物先前已從遠端快取下載，但這次無法重複使用。淘汰是可能的原因，儘管存取或下載失敗也可能導致未命中。Tuist 只有在發現先前的遠端命中時才會指派此標籤；先前的未命中和本地命中不足以構成條件。

例如：

| 情境 | 分類 |
| --- | --- |
| 模組未命中，且沒有先前的觀察記錄或符合條件的遠端命中 | 冷 |
| A 變更；B 相依於 A，C 相依於 B；三個鍵皆變更 | A 為已變更；B 和 C 為上游 |
| 預熱後編譯器版本變更，而原始碼和設定保持不變 | 當兩次觀察都報告編譯器輸入時，受影響的未命中為已變更 |
| 確切的鍵已從遠端下載，然後在其產物被淘汰後未命中 | 已淘汰，當先前的命中符合證據條件時 |
| 鍵重複未命中且從未成功預熱 | 它可能保持為冷 |

原因描述的是觀察結果；它們不是附加到鍵上的永久標籤。例如，編譯器升級後的第一次未命中可能是已變更，而該新鍵的後續未命中可能是冷，如果它從未被觀察到在遠端可用的話。

### 提升快取命中率 {#improving-cache-hit-rate}

1. **選擇一致的基準。** 從 CI 和具代表性的日期範圍開始。依未命中次數對模組進行排序，然後考慮其命中率、相依模組和建置成本。修復經常未命中且成本高昂的相依性，比提升小型模組的命中率能節省更多時間。在進行變更後，比較相同的環境和類似的工作負載。
2. **調查已變更的未命中。** 開啟相關的執行並比較其完整鍵和報告的輸入。在預期的 Xcode/編譯器版本、設定和目標目的地對齊預熱和消耗作業。在刻意變更後再次預熱。如果易變的產生檔案或依賴環境的設定使原本穩定的模組失效，請調查這些輸入。將影響二進制相容性的輸入保留在雜湊中。
3. **追蹤上游未命中至變更的相依性。** 檢查其歷史記錄以找出直接變更。預熱產生的鍵可以恢復重複使用。如果頻繁變更的實作使許多成本高昂的相依模組失效，請考慮使用較小的模組或穩定的介面，如 [效率](#efficiency).
4. **檢查冷未命中的預熱覆蓋範圍。** 驗證預熱是否選擇了所需的模組、使用了消耗作業的設定和環境，並成功上傳了產物。檢查實際 CI 作業使用的完整鍵。如果預熱和消耗請求不同的鍵，請在假設快取被淘汰之前檢查雜湊輸入。即使模組的原始碼未變更，也可能出現沒有先前成功上傳的重複未命中。
5. **使用已淘汰未命中的證據。** 確認消耗執行時的鍵和端點，然後檢查消耗執行時的快取警告和預熱作業的上傳結果。在適用時檢查保留或淘汰。重新預熱所需的產物並驗證後續的命中。如果仍然未命中，請將相關的執行連結和日誌分享給支援團隊。

若要進行雜湊比較，請在每個相關環境中使用您打算預熱和消耗的設定執行此命令：

```bash
tuist hash cache --configuration Debug --verbose
```

比較模組的完整雜湊和元件區塊。在同一台未變更的機器上重複執行該命令通常應產生相同的結果；比較實際的預熱和消耗環境以調查不一致的情況。這兩個命令都不需要命中快取。請參閱 <.localized_link href="/guides/features/projects/hashing#debugging">雜湊診斷</.localized_link> 以進行進一步檢查。

## 效率 {#efficiency}

二進位快取所能達到的效率高度取決於相依圖結構。為了獲得最佳結果，我們建議採取以下做法：

1. 避免過於深層的巢狀相依圖。相依圖越淺，效果越好。
2. 使用協定或介面 target 來定義相依性，而非實作 target，並從最上層的 target 注入實作。
3. 將頻繁修改的 target 拆分為較小且變更機率較低的 target。

上述建議是 <.localized_link href="/guides/features/projects/tma-architecture">模組化架構</.localized_link>的一部分，我們提出此架構作為組織專案的方式，以最大化二進位快取以及 Xcode 功能的效益。

## 建議設定 {#recommended-setup}

我們建議設定一個 CI 作業， **在 main 分支的每次 commit 時執行** 以預熱快取。這將確保快取始終包含 `main` 的變更二進位檔案，以便本機與 CI 分支的建置能在此基礎上進行增量建置。

> [!TIP]
> **保持快取預熱獨立**
>
> 執行 `tuist cache` 於專用的 CI 步驟中，且後續不應有依賴所產生 workspace 的步驟。由於 `tuist cache` 會為了快取建置目的而修改 workspace，因此任何需要 workspace 的 CI 步驟都應先執行 `tuist generate` 以取得全新且可用的 workspace。

> [!TIP]
> **快取預熱使用二進位檔案**
>
> 該 `tuist cache` 指令也會利用二進位快取來加速預熱。

以下為常見工作流程的一些範例：

### 開發人員開始開發新功能 {#a-developer-starts-to-work-on-a-new-feature}

1. 他們從 `main`.
2. 他們執行 `tuist generate`.
3. Tuist 會從 `main` 提取最新的二進位檔案，並使用它們來產生專案。

### 開發人員將變更推送到上游 {#a-developer-pushes-changes-upstream}

1. CI 管線將執行 `xcodebuild build` 或 `tuist test` 來建置或測試專案。
2. 此工作流程將從 `main` 提取最新的二進位檔案，並使用它們來產生專案。
3. 接著，它將增量建置或測試專案。

## 設定 {#configuration}

### 快取並行限制 {#cache-concurrency-limit}

設定 `TUIST_CACHE_CONCURRENCY_LIMIT` 為正整數，以限制下載和上傳。例如，在預熱作業中減少對小型自建快取的負載：

```bash
TUIST_CACHE_CONCURRENCY_LIMIT=2 tuist cache
```

未設定時，REAPI 上傳使用八個傳輸任務。當任何 blob 需要 ByteStream 時，下載使用八個任務；對於僅批次計畫則使用 32 個。舊版 HTTP 快取路徑預設為 100；該預設值不適用於 REAPI。無效的值，包括先前記錄的 `none`，會保留預設值而非移除限制。使用 `unset TUIST_CACHE_CONCURRENCY_LIMIT` 來恢復預設值。

限制適用於每個傳輸作業，而非全域套用於所有作業或 CI 作業。三個同時進行的預熱作業若限制為二，則可對同一快取啟用六個上傳。消費者作業可以保持變數未設定，以保留預設的下載平行處理能力。

### 快取預熱暫存目錄 {#cache-warm-scratch-directory}

預設情況下， `tuist cache` 會為建置中繼檔案和組合的快取產物建立一個暫存目錄，然後在快取預熱完成時將其移除。若要將這些檔案保留在您管理的目錄下，請設定 `TUIST_CACHE_WARM_SCRATCH_DIRECTORY`.

路徑可以是絕對路徑或相對於目前工作目錄的相對路徑。Tuist 會在目錄不存在時建立它。如果目錄已存在，則必須是空目錄。

設定此環境變數後，Tuist 會在命令完成後保留該目錄及其內容。呼叫者負責在下次快取預熱前清理它。當變數未設定時，Tuist 會繼續使用並移除暫存目錄。

當需要預熱外部建置目標時，Tuist 會拒絕使用呼叫者擁有的暫存目錄。外部建置腳本會控制其自身的輸出位置，因此 Tuist 無法保證這些輸出會保留在暫存目錄內。

### 程式碼覆蓋率 {#code-coverage}

來自模組快取的目標是預先建置的二進位檔，只有當該二進位檔在建置時包含覆蓋率計數器時，測試執行才會測量其程式碼。本節說明快取如何處理覆蓋率；若要端到端設定覆蓋率，請參閱 <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">程式碼覆蓋率</.localized_link>。請在以下位置為您的專案開啟覆蓋率： `Tuist.swift`:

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

使用 `enabled`時，每個命令和每個環境都會讀取您專案自身目標的同一個檢測快取變體，因此在 CI 上進行一次預熱即可同時服務 CI 和本機：

| 命令 | 您專案的目標 | 外部套件 |
| --- | --- | --- |
| `tuist cache` (Debug 設定) | 預熱檢測二進位檔 | 預熱一般二進位檔 |
| `tuist cache` (Release 設定) | 預熱一般二進位檔 | 預熱一般二進位檔 |
| `tuist hash cache` | 列印檢測金鑰 | 列印一般金鑰 |
| `tuist generate` | 讀取檢測二進位檔 | 讀取一般二進位檔 |
| `tuist test` | 讀取檢測二進位檔 | 讀取一般二進位檔 |

此選項適用於 Xcode 視為 Debug 的每個設定。Release 建置永遠不會進行檢測。Tuist 也會在這些設定中連結 profile 執行階段 (`CLANG_COVERAGE_MAPPING_LINKER_ARGS`)，因此未收集覆蓋率的建置仍會連結檢測二進位檔，並在其自動產生的 scheme 以及您定義且保留 `coverage` 未設定的 scheme 測試動作中開啟覆蓋率。

您定義的 scheme 會遵循此選項，除非其自行設定覆蓋率： `.options(coverage: false)` 會將其關閉，而 `.options(coverage: true)` 會根據選項設定將其開啟。測試計畫自行決定覆蓋率，且 `-enableCodeCoverage` 仍會覆寫執行，如同在 Xcode 中一樣。讀取檢測二進位檔但未收集覆蓋率的執行會正常建置和測試。當執行收集覆蓋率，但您專案的目標是作為一般二進位檔從快取中讀取時，Tuist 會警告其覆蓋率未被測量。

該 `TUIST_COVERAGE_ENABLED` 環境變數 (`1` 或 `0`) 的優先級高於 `coverage: .coverage(enabled:)`。請為整個環境 (例如 CI 工作流程) 設定它，而不是為單一指令設定，以確保預熱快取與讀取快取的指令保持一致。

`prefixMapping` (請參閱 <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Xcode 快取</.localized_link>) 有其自身的覆寫：該 `TUIST_COVERAGE_PREFIX_MAPPING` 環境變數 (`1` 或 `0`) 的優先級高於 `coverage: .coverage(prefixMapping:)`.

覆寫為關閉時會讀取純淨變體，而開啟覆蓋率預熱的快取不會填入該變體，因此這些 target 會從原始碼建置。Release 預熱始終預熱純淨二進位檔。

> [!IMPORTANT] 請確保所有環境中的值保持一致
> `enabled` 並 `prefixMapping` 變更專案 target 的建置設定與快取金鑰，以及測試 target 的選擇性測試雜湊。在所有共用快取的機器上將它們設定為相同的值，且不要從環境 (例如從 `Environment.isCI`) 衍生它們：CI 與本機機器之間不同的值會導致它們擁有不同的金鑰。環境變數也是如此：使用 `TUIST_COVERAGE_ENABLED=0` 的執行不會重複使用二進位檔或開啟覆蓋率執行的選擇性測試結果。

請注意：

- 插樁二進位檔體積較大：靜態封存檔與動態函式庫約增加 20–30%。Debug 建置的執行速度相同。
- Xcode 的覆蓋率報告永遠不會顯示來自快取的程式碼，無論是否使用此選項。Tuist 的覆蓋率上傳會測量它。若要在 Xcode 中查看 target 的覆蓋率，請使用 `tuist generate <target>` 使其從原始碼建置。

## 疑難排解 {#troubleshooting}

### 未為我的 target 使用二進位檔 {#it-doesnt-use-binaries-for-my-targets}

請確保 <.localized_link href="/guides/features/projects/hashing#debugging">雜湊是確定性的</.localized_link> 跨環境與執行。如果專案包含對環境的參考 (例如透過絕對路徑)，可能會發生這種情況。您可以使用 `diff` 指令來比較連續兩次叫用 `tuist generate` 或跨環境與執行所生成的專案。

同時請確保 target 未直接或間接相依於 <.localized_link href="/guides/features/cache/module-cache#supported-products">不可快取的 target</.localized_link>.

### 缺少符號 {#missing-symbols}

使用原始碼時，Xcode 的建置系統可以透過 Derived Data 解析未明確宣告的相依性。然而，當您依賴二進位快取時，必須明確宣告相依性；否則在找不到符號時，您可能會看到編譯錯誤。為了偵錯，我們建議使用 <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">`tuist inspect dependencies --only implicit`</.localized_link> 指令，並在 CI 中設定它，以防止隱式連結的回歸問題。
