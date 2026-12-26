---
{
  "title": "Bazel 快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 在團隊與 CI 之間共享 Bazel 遠端快取條目。"
}
---
# Bazel 快取 {#bazel-cache}

Tuist 提供了一個 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 快取，Bazel 會將其作為遠端快取進行連線。當 action 的輸出已存在於快取中時，Bazel 會跳過該 action 並從 Tuist 的快取中讀取結果，從而節省團隊與 CI 環境的編譯時間。如需 GitHub Actions 的設定，請參閱 [GitHub Actions 上的 Bazel](https://tuist.dev/solutions/bazel-github-actions)。如需了解遠端快取的運作方式以及自建與託管快取的比較，請參閱 [Bazel 遠端快取](https://tuist.dev/solutions/bazel-remote-cache).

## 設定 {#setup}

在 Bazel workspace 的根目錄，執行：

```bash
tuist bazel setup
```

這會寫入一個 `.bazelrc.tuist` 檔案在你的 `.bazelrc`，連線至最近的 Tuist 快取區域，並透過每個 workspace 的憑證輔助程式進行驗證。它還會在你的儲存庫的 `try-import` 中新增一行 `.bazelrc`:

```text
try-import %workspace%/.bazelrc.tuist
```

傳入 `--no-add-bazelrc-import` 如果你想自行管理匯入。

新增 `.bazelrc.tuist` 到你的 `.gitignore` ，並在每台機器上執行設定，而不是將其提交。產生的檔案會指向目前使用者 Tuist 設定目錄下的絕對憑證輔助程式路徑，以及最接近產生該檔案的機器的快取區域，因此這兩個值都不會轉移給團隊成員或持續整合執行器。請提交 `try-import` 行，位於 `.bazelrc`行，這在每台機器上都是相同的。

設定會保留現有的 `.bazelrc` ，當找不到 Bazel workspace 標記、檔案是符號連結，或已經設定遠端快取或 Build Event Service 時。這樣一來，再次執行它會是冪等的。

執行一般的 Bazel 指令以驗證整合：

```bash
bazel build //...
```

快取活動隨後會顯示在專案的 **Bazel 快取** 頁面中，該頁面顯示快取傳輸、下載與上傳、讀寫延遲、吞吐量以及 action 快取命中率。專案的 **概覽** 會顯示相同 action 快取命中率的摘要以及建置時間。

若要查看單一指令如何使用快取，請從 **Invocations**. 調用頁面會將 action 快取查詢與內容物件請求分開，因此你可以區分冷 action 快取與緩慢的產物下載。

## 遠端執行 {#remote-execution}

Tuist 也可以在其 Linux 執行器上執行你的 Bazel 動作，因此快取未命中時會在遠端執行，而不是在本機或 CI 執行器上執行。每個帳戶都可以使用此功能；在 setup 時傳入 `--remote-execution`：

```bash
tuist bazel setup --remote-execution
```

設定隨後會將 Bazel 指向 Tuist 的執行器，位於 `.bazelrc.tuist`, 與遠端快取並列。它每次執行時都會查詢目前的執行器與映像檔，因此請重新執行 setup，而不是複製產生的值。Action 會使用執行器的 Linux 工具鏈執行，而不是你機器上安裝的工具，因此請在 workspace 中宣告你的 action 所需的工具鏈。

Setup 同時將 `--jobs` 設為你的帳戶可同時執行的遠端 action 數量的兩倍，讓每個 action 都有下一個 action 在等待。若沒有此設定，Bazel 會根據機器的核心數平行執行盡可能多的 action，而 2 核心的 CI runner 最多只能同時處理兩個遠端 action。

若要使用不同的值，請傳入 `--jobs` 於命令列，或在 `.bazelrc` 之後的 `try-import` 行。Bazel 會使用它讀取的最後一個值，因此 `--jobs` 在該行之前的值會被產生的值取代。

### 工具鏈 {#remote-execution-toolchains}

遠端動作在配備 Ubuntu 24.04、`/usr/bin` 中的 GCC 與 Clang、CMake 及 Python 3 的 Linux x86_64 執行器上執行。它們沒有 JDK 也沒有 Rust 工具鏈。動作可以存取公開的 HTTPS。當動作執行的每個工具都存在於執行器的相同路徑，或來自 Bazel 本身時，遠端建置才能正常運作。由 Bazel 下載的工具鏈（獨立工具鏈）是可靠的選擇：它們不依賴執行器或本機安裝的內容，因此建置在筆電、CI 和 Tuist 的執行器上都能產出相同的結果，且它們的快取項目可在这三者之間共享。

最常見的失敗原因是偵測到執行 Bazel 的機器上的工具鏈。Bazel 隨後會傳送指向 `/Library/Java/...` 等路徑的命令, `/opt/homebrew/...` 或 `~/.cargo/bin/rustc`，導致動作在遠端失敗並顯示 "No such file or directory"。失敗動作的 **日誌** 和 **指令** 卡片會顯示該路徑。

#### 從 Linux 執行 Bazel，或宣告執行平台 {#remote-execution-platform}

Bazel 會為執行平台選擇工具鏈，預設為執行 Bazel 的機器。如果使用的是 Linux x86_64 機器（例如 Tuist Linux runner），則已與執行器相符。如果使用的是 macOS 或 arm64 機器，請宣告 Linux x86_64 平台並註冊它：

```starlark
# BUILD.bazel at the workspace root
platform(
    name = "tuist_linux_x86_64",
    constraint_values = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
)
```

```bash
# .bazelrc
build --extra_execution_platforms=//:tuist_linux_x86_64
```

請勿在此平台上設定 `exec_properties`。設定會透過 `--remote_default_exec_properties` 傳遞執行器的屬性（包括其映像檔），而 Bazel 僅會將這些屬性用於未設定屬性的平台。

#### C 與 C++ {#remote-execution-cc}

Bazel 自動設定的 C++ 工具鏈會使用在執行 Bazel 的機器上找到的編譯器。在 `/usr/bin` 中具有 GCC 的 Linux x86_64 機器上，這在遠端也能運作，但本機和遠端使用不同的編譯器版本會產出不同的結果，導致快取命中率下降。使用獨立 LLVM 工具鏈可以同時解決這兩個問題：

```starlark
# MODULE.bazel
bazel_dep(name = "toolchains_llvm", version = "1.14.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(llvm_version = "19.1.7")
use_repo(llvm, "llvm_toolchain")

register_toolchains("@llvm_toolchain//:all")
```

#### Rust {#remote-execution-rust}

執行器沒有 `rustc`. `rules_rust` 會為其註冊的每個執行平台下載 Rust 工具鏈，因此請固定版本並註冊其工具鏈：

```starlark
# MODULE.bazel
bazel_dep(name = "rules_rust", version = "0.76.1")

rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(
    edition = "2021",
    versions = ["1.90.0"],
)
use_repo(rust, "rust_toolchains")

register_toolchains("@rust_toolchains//:all")
```

大型 crate 的 Rust 編譯可能需要超過預設執行器的記憶體。如果動作因記憶體不足錯誤而失敗，請為該目標配置更大的執行器；請參閱 [執行器大小](#executor-sizes).

#### Java 與 Kotlin {#remote-execution-java}

執行器沒有 JDK。預設情況下，Bazel 會使用安裝在執行 Bazel 的機器上的 JDK (`local_jdk`) 來編譯和執行 Java，但這在遠端不存在。請改用 Bazel 下載的其中一個 JDK：

```bash
# .bazelrc
build --java_language_version=21
build --java_runtime_version=remotejdk_21
build --tool_java_language_version=21
build --tool_java_runtime_version=remotejdk_21
```

#### 在為所有人啟用前檢查建置 {#remote-execution-check}

先執行一次完整的遠端執行建置，然後再次執行相同的建置。第一次建置會顯示每個動作是否都能在遠端執行；失敗動作的頁面會顯示該命令和遺失的路徑。第二次建置應該幾乎全是快取命中。如果第二次建置有很多未命中，表示動作的輸入或環境在建置之間發生了變化，例如在執行 Bazel 的機器上找到的工具，或透過 `--action_env` 傳遞的環境變數.

### 限制與計費 {#limits-and-billing}

帳戶的限制會設定其遠端動作同時佔用的 vCPU 和記憶體上限：

| 方案 | vCPU | 記憶體 |
| --- | --- | --- |
| Air | 8 | 16 GB |
| Pro 與 Enterprise | 初始 16，最高可成長至 64 | 初始 32 GB，最高可成長至 128 GB |

在 Pro 與 Enterprise 方案中，當動作等待資源超過幾秒鐘時，限制會自動提升，每小時最多一次，因此團隊無需主動申請。如果你的建置在 64 個 vCPU 時持續排隊， [聯絡我們](mailto:contact@tuist.dev) 並提供你的帳戶代號以及建置同時執行的動作數量。

遠端執行時間的計費方式與 Linux 執行器時間相同，依據執行器的大小計費，並共享相同的每月免費分鐘數。Air 帳戶的免費分鐘數用完後，其遠端動作將會失敗，直到下個月或升級方案為止；在此期間，執行 setup 時請不要傳入 `--remote-execution`，以在本機進行建置。

### 執行器大小 {#executor-sizes}

Action 預設使用 4 GB 記憶體和 2 個 vCPU。請設定 `tuist-memory-gb` 執行屬性以要求更小或更大的 VM：

| `tuist-memory-gb` | 記憶體 | vCPU | Workspace 磁碟 |
| --- | --- | --- | --- |
| `2` | 2 GB | 1 | 30 GB |
| `4` (預設) | 4 GB | 2 | 30 GB |
| `8` | 8 GB | 4 | 30 GB |
| `16` | 16 GB | 8 | 30 GB |

例如，新增此 **在** 該 `try-import` 行，位於 `.bazelrc` 以預設要求 8 GB：

```text
build --remote_default_exec_properties=tuist-memory-gb=8
```

對於單一 target，請改用 `exec_properties = {"tuist-memory-gb": "8"}` 於其 Bazel 規則中。僅支援 `2`, `4`, `8` 和 `16` 。 `2` 在相同限制下可同時執行的 action 數量翻倍，但大型編譯器與連結器步驟可能會在其中耗盡記憶體；請將這些 target 改回 `4` 或更大。較大的 action 會按比例消耗更多帳戶分配的 vCPU 和記憶體限制，從而減少可同時執行的數量。shape 必須符合這兩項限制。產生的 `--jobs` 使用預設 shape；在要求較大的 shape 時，請視需要覆寫它。

執行器目前使用 Tuist 的 Linux amd64 映像檔。無法透過設定來配置任意容器映像檔、其他執行作業系統與架構、持久化動作工作器及自帶執行器。重新執行設定以取得目前的映像檔與端點。當執行器的建置環境變更時，遠端動作將會失敗，並顯示訊息要求你重新執行 `tuist bazel setup --remote-execution`；若 CI 在每個作業中執行設定，則會自動採用新的映像檔。

### 執行中的動作與使用量 {#running-actions-and-usage}

專案的 **遠端執行** 頁面顯示目前正在執行與已完成的項目：

- **Invocations** 優先列出正在執行的 Bazel 調用，每五秒重新整理一次，顯示各自的執行時長，以及正在執行和排隊的遠端動作數量。一旦 Kura 取得目標模式，調用就會顯示，並保留至其完成報告送達為止。開啟後會顯示其 **執行**: 首先是正在 VM 中執行或等待 VM 的遠端動作，接著是最近完成的 50 個動作及其結果（通過、已快取、失敗或錯誤），每個動作皆附有助記碼、目標、機器規格與目前執行時長。剛完成的動作會顯示為 **完成中** 最多一分鐘，直到其記錄送達為止。每一列都會開啟該動作的頁面；當動作仍在執行時，頁面會顯示其狀態、機器與 digest，並在完成後載入完整記錄。執行閘道在預先準備的 VM 上執行的動作在執行期間不會列出；它們會出現在已完成的項目中。搜尋或篩選清單時，不會顯示正在執行的調用。
- **分析** 首先顯示 **執行** 和 **總執行時間** 所選期間的數據，包含與前一週期相比的變化及時間趨勢圖。總執行時間是指每個動作的執行器在其 VM 中執行的時長，包含擷取輸入與上傳輸出，但不包含排隊或準備 VM 的時間。這也是 **使用量** 頁面計費的時間。從快取提供的結果不計入執行。

相同的資料也可透過 `GET /api/projects/{account_handle}/{project_handle}/remote-execution/activity` 和 `GET /api/projects/{account_handle}/{project_handle}/remote-execution/usage` (選用 `from` 和 `to`，預設為過去 30 天，最多涵蓋 366 天），以及 `get_remote_execution_activity` 和 `get_remote_execution_usage` MCP 工具取得。

### 遠端動作計時 {#remote-action-timings}

其餘的 **分析** 以及 **Invocations** 資料表涵蓋具有已記錄遠端階段的動作：包含與前一週期相比變化的平均及 p50/p90/p99 排隊與執行時間、趨勢圖，以及各調用階段計時的連結。可依日期篩選（最多 90 天）。調用資料表顯示每次調用的平均、p50 及 p90 執行時間。可透過指令、目標或調用 ID 進行搜尋，依狀態、指令、目標或遠端動作數量篩選，並可依除調用外的任何欄位排序。搜尋與資料表篩選僅適用於調用資料表，不適用於分析。

開啟調用的 **遠端執行** 分頁以檢視其 **執行**, ，其遠端動作依執行時間（最長優先）或開始時間排序：每個遠端動作佔一列，顯示相對於 profile 的開始時間、執行時長，以及一個分為排隊、輸入擷取、執行與輸出上傳時間的長條圖，比例以頁面上最長的動作為基準。將游標懸停在長條圖上可查看各階段時長。此資料表使用已上傳的 Bazel profile，並僅將伺服器階段與同一 profile 執行緒中明確無誤的動作關聯。

缺少的計時代表 **未記錄**, ，而非零。較舊的 profile、遺失的動作區間以及 Bazel 省略的短暫階段可能會使資料表為空，即使確實發生了遠端工作。已記錄的重試會在每個動作內加總。伺服器中繼資料可能描述快取結果，因此這些計時既不是全新執行的證明，也不是可計費的使用量。客戶端輸入上傳與本機執行輸出的上傳不包含在輸出上傳時間中。

相同的資料也可透過 build-step REST 端點取得，使用 `remote_execution=true` 以及 `list_bazel_build_steps` / `get_bazel_build_step` MCP 工具。時間記錄會與 profile 步驟一起保留 90 天。

### 檢查遠端動作 {#inspect-a-remote-action}

當 Tuist 的執行器記錄一項動作時，其在 invocation 的 **遠端執行** 分頁會連結至該動作的頁面。 **概覽** 顯示狀態與結束代碼、佇列、輸入擷取、執行與輸出上傳時間、該動作是已排程還是在為該 invocation 租用的 worker 上執行、worker、記憶體、逾時與動作摘要。失敗的動作還會獲得一個 **錯誤** 卡片：依檔案分組的標準錯誤中識別出的編譯器錯誤（Clang、GCC、Swift、javac、Go 和 rustc 格式），或在未識別出任何錯誤時顯示其結束代碼與標準錯誤的結尾。 **日誌** 在單一日誌中顯示標準輸出，接著是帶有行號的標準錯誤，並反白錯誤行。如同 CI 作業日誌，它會在結尾處開啟，並且 **載入較早的行** 向前翻頁。一筆記錄會保留每個串流的前 16 KiB；執行器也會將較長的串流完整儲存為執行產物，因此日誌與 **錯誤** 卡片涵蓋所有輸出。超過 16 MiB 的串流僅保留前 16 KiB 和最後 16 MiB。日誌中的標記會顯示遺失位元組的位置與原因：例如從非常長的串流中跳過，或未儲存（例如副本已過期）。 **指令** 卡片位於 **概覽** 顯示指令列， **複製** 可複製該指令列、工作目錄與輸出路徑，以及折疊區段中的環境與平台屬性。

名稱包含 `TOKEN`, `SECRET`, `PASSWORD` 或 `KEY`的環境變數，以及以此方式命名的旗標值，會顯示為 `****`。記錄為盡力而為：沒有連結的列表示沒有記錄明確比對其輸出，而不是該動作在本地執行。記錄會保留 90 天。REST 端點 `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations/{invocation_id}/remote-actions` 和 `.../remote-actions/{operation_id}` 以及 `list_bazel_remote_actions` / `get_bazel_remote_action` MCP 工具會傳回相同的記錄； `.../remote-actions/{operation_id}/logs/{stdout|stderr}` 和 `get_bazel_remote_action_log` 會依位元組範圍讀取日誌。儲存的日誌副本為執行產物，並隨方案的執行產物視窗過期。

## 建置洞察 {#build-insights}

預設情況下， `tuist bazel setup` 也會設定 Bazel 的 Build Event Service，使完成的指令顯示在 **Invocations** 儀表板。請參閱 <.localized_link href="/guides/features/build-insights/bazel">Bazel 建置洞察</.localized_link> 以了解儀表板顯示的內容以及如何附加自訂中繼資料。

如果你只想要遠端快取而不想傳送建置事件串流，請使用以下方式退出：

```bash
tuist bazel setup --no-build-insights
```

## 持續整合 {#continuous-integration}

使用下列其中一種方法為 CI 進行身分驗證 <.localized_link href="/guides/server/authentication#continuous-integration">身分驗證指南</.localized_link>，然後 `tuist bazel setup` 在 checkout 步驟中執行一次，以便 `.bazelrc.tuist` 反映 runner 的正確區域。請參閱 <.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link> 以取得特定供應商的範例。

## 資料保留 {#data-retention}

Tuist 會將遠端快取觀察結果保留 90 天。請參閱 <.localized_link href="/guides/server/data-retention">資料保留</.localized_link> 以了解完整政策。
