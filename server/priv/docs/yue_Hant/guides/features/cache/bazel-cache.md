---
{
  "title": "Bazel 快取",
  "titleTemplate": ":title · 快取 · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 喺你嘅團隊同 CI 之間共享 Bazel 遠端快取項目。"
}
---
# Bazel 快取 {#bazel-cache}

Tuist 提供咗一個 [Remote Execution API](https://github.com/bazelbuild/remote-apis) 快取，Bazel 會將佢連接為遠端快取。當一個 action 嘅輸出已經喺快取入面時，Bazel 會跳過該 action 並從 Tuist 嘅快取中提取結果，從而節省你嘅團隊同 CI 環境嘅編譯時間。關於 GitHub Actions 嘅設定，請參閱 [Bazel on GitHub Actions](https://tuist.dev/solutions/bazel-github-actions)。想了解遠端快取嘅運作方式，以及自託管同託管快取嘅比較，請參閱 [Bazel 遠端快取](https://tuist.dev/solutions/bazel-remote-cache).

## 設定 {#setup}

喺 Bazel workspace 嘅根目錄，執行：

```bash
tuist bazel setup
```

呢個會寫入一個 `.bazelrc.tuist` 檔案，位於你嘅 `.bazelrc`，連接至最近嘅 Tuist 快取區域，並透過每個 workspace 嘅憑證助手進行驗證。佢亦會加入一行 `try-import` 到你 repository 嘅 `.bazelrc`:

```text
try-import %workspace%/.bazelrc.tuist
```

傳入 `--no-add-bazelrc-import` 如果你想自己管理匯入。

新增 `.bazelrc.tuist` 到你嘅 `.gitignore` ，並喺每部機器上執行 setup，而唔係將佢 commit。產生嘅檔案會指向目前使用者 Tuist 設定目錄下嘅絕對憑證助手路徑，以及最接近產生該檔案機器嘅快取區域，所以呢兩個值都唔會轉移畀隊友或持續整合 runner。請 commit `try-import` 行入面 `.bazelrc`，呢個喺每部機器上都係一樣。

Setup 會保留現有嘅 `.bazelrc` 不變，如果佢搵唔到 Bazel workspace 標記、檔案係符號連結，或者已經設定咗遠端快取或 Build Event Service。咁樣，再次執行佢就係冪等嘅。

執行一般嘅 Bazel 指令嚟驗證整合：

```bash
bazel build //...
```

快取活動隨後會顯示喺專案嘅 **Bazel 快取** 頁面，顯示快取傳輸、下載同上傳、讀寫延遲、吞吐量，以及 action 快取命中率。專案 **概覽** 會顯示相同 action 快取命中率同建置時間嘅摘要。

要查看單一指令如何使用快取，請從 **Invocations**. 調用頁面會將 action 快取查找同內容物件請求分開，咁你就可以分辨係 action 快取冷啟動定係 artifact 下載緩慢。

## 遠端執行 {#remote-execution}

Tuist 亦可以喺佢嘅 Linux 執行器上執行你嘅 Bazel 動作，令快取未命中嘅任務改喺遠端執行，而唔係本機或 CI runner。每個帳戶都可以使用；喺 setup 時加上 `--remote-execution`：

```bash
tuist bazel setup --remote-execution
```

Setup 隨後會將 Bazel 指向 Tuist 嘅執行器，位於 `.bazelrc.tuist`”，與遠端快取並列。它每次執行時都會查詢目前的執行器與映像檔，因此請重新執行 setup，而唔好複製產生嘅數值。Action 會使用執行器嘅 Linux 工具鏈，而唔係你機器上安裝嘅工具，所以請喺 workspace 入面宣告 action 需要嘅工具鏈。

Setup 亦會將 `--jobs` 設定為你帳戶可以同時執行嘅遠端 action 數量嘅兩倍，確保每個 action 都有下一個 action 等候。如果冇呢個設定，Bazel 會根據機器嘅核心數平行執行盡可能多嘅 action，而 2 核心嘅 CI runner 只會同時保持兩個遠端 action 運行。

要使用其他數值，請傳入 `--jobs` 喺命令列，或者喺 `.bazelrc` 喺 `try-import` 行。Bazel 會使用佢讀取到嘅最後一個數值，所以 `--jobs` 喺嗰行之前嘅設定會被產生嘅數值取代。

### 工具鏈 {#remote-execution-toolchains}

遠端 action 會喺 Linux x86_64 執行器上運行，配備 Ubuntu 24.04、`/usr/bin` 入面嘅 GCC 同 Clang，以及 CMake 同 Python 3。執行器無 JDK 亦無 Rust 工具鏈。Action 可以存取公開 HTTPS。當 action 用到嘅每個工具都喺執行器嘅相同路徑存在，或者由 Bazel 本身提供時，遠端 build 先可以正常運作。Bazel 下載嘅工具鏈（hermetic 工具鏈）係最可靠嘅選擇：佢哋唔依賴執行器或你部機安裝咗啲咩，所以 build 喺 laptop、CI 同 Tuist 執行器上都會產出相同結果，而且快取記錄會喺呢三個環境共享。

最常見嘅錯誤係偵測到運行 Bazel 部機上嘅工具鏈。Bazel 之後會發送指向 `/Library/Java/...` 等路徑嘅指令, `/opt/homebrew/...` 或 `~/.cargo/bin/rustc`，然後 action 會喺遠端因為 "No such file or directory" 而失敗。該 **日誌** 同 **指令** 失敗 action 嘅卡片會顯示該路徑。

#### 喺 Linux 上運行 Bazel，或者宣告執行平台 {#remote-execution-platform}

Bazel 會為執行平台選擇工具鏈，預設為運行 Bazel 嘅部機。如果係 Linux x86_64 機器（例如 Tuist Linux runner），已經同執行器匹配。如果係 macOS 或 arm64 機器，請宣告 Linux x86_64 平台並註冊佢：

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

唔好喺呢個平台設定 `exec_properties`。Setup 會透過 `--remote_default_exec_properties` 傳遞執行器嘅屬性（包括其 image），而 Bazel 只會在無設定屬性嘅平台使用呢啲屬性。

#### C 同 C++ {#remote-execution-cc}

Bazel 自動設定嘅 C++ 工具鏈會使用佢喺運行 Bazel 部機上搵到嘅編譯器。喺 `/usr/bin` 有 GCC 嘅 Linux x86_64 機器上，遠端運行都冇問題，但如果本機同遠端使用唔同版本嘅編譯器，產出就會唔同，導致快取命中率下降。使用 hermetic LLVM 工具鏈可以解決這兩個問題：

```starlark
# MODULE.bazel
bazel_dep(name = "toolchains_llvm", version = "1.14.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(llvm_version = "19.1.7")
use_repo(llvm, "llvm_toolchain")

register_toolchains("@llvm_toolchain//:all")
```

#### Rust {#remote-execution-rust}

執行器無 `rustc`. `rules_rust` 會為佢註冊嘅每個執行平台下載 Rust 工具鏈，所以請固定版本並註冊其工具鏈：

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

編譯大型 crate 可能需要超過預設執行器嘅記憶體。如果 action 因為 out-of-memory 錯誤而失敗，請為該 target 分配更大嘅執行器；請參閱 [執行器大小](#executor-sizes).

#### Java 同 Kotlin {#remote-execution-java}

執行器無 JDK。預設情況下，Bazel 會使用安裝喺運行 Bazel 部機上嘅 JDK (`local_jdk`) 嚟編譯同運行 Java，但遠端並唔存在呢個 JDK。請改用 Bazel 下載嘅其中一個 JDK：

```bash
# .bazelrc
build --java_language_version=21
build --java_runtime_version=remotejdk_21
build --tool_java_language_version=21
build --tool_java_runtime_version=remotejdk_21
```

#### 喺全面啟用前檢查 build {#remote-execution-check}

先使用遠端執行進行一次完整 build，然後再進行一次相同嘅 build。第一次 build 會顯示每個 action 係咪都可以遠端運行；失敗 action 嘅頁面會顯示指令同缺失嘅路徑。第二次 build 應該幾乎全部係快取命中。如果第二次 build 出現大量快取未命中，代表 action 嘅輸入或環境喺兩次 build 之間發生咗變化，例如喺運行 Bazel 嘅部機上搵到某個工具，或者透過 `--action_env` 傳遞咗環境變數.

### 限制同計費 {#limits-and-billing}

帳戶限制會規定遠端動作同時可用嘅 vCPU 同記憶體上限：

| 方案 | vCPU | 記憶體 |
| --- | --- | --- |
| Air | 8 | 16 GB |
| Pro 同 Enterprise | 初始 16，最高增至 64 | 初始 32 GB，最高增至 128 GB |

Pro 同 Enterprise 方案嘅限制會自動提升，當動作輪候超過幾秒時就會觸發，每小時最多一次，團隊擴張時就唔使特別申請。如果你嘅 build 持續喺 64 vCPUs 排隊， [聯絡我哋](mailto:contact@tuist.dev) 並提供你嘅帳戶代號同埋 build 同時執行嘅動作數量。

遠端執行時間嘅計費方式同 Linux runner 一樣，按執行器大小計算，並共享相同嘅每月免費分鐘數。Air 帳戶用完免費額度後，遠端動作就會失敗，直到下個月或升級帳戶為止；期間可以喺 setup 時唔加 `--remote-execution`，改為喺本機執行 build。

### 執行器大小 {#executor-sizes}

Action 預設使用 4 GB 記憶體同 2 個 vCPU。請設定 `tuist-memory-gb` 執行屬性以要求更小或更大嘅 VM：

| `tuist-memory-gb` | 記憶體 | vCPU | Workspace 磁碟 |
| --- | --- | --- | --- |
| `2` | 2 GB | 1 | 30 GB |
| `4` （預設） | 4 GB | 2 | 30 GB |
| `8` | 8 GB | 4 | 30 GB |
| `16` | 16 GB | 8 | 30 GB |

例如，加入呢個 **喺** 該 `try-import` 行入面 `.bazelrc` 以預設要求 8 GB：

```text
build --remote_default_exec_properties=tuist-memory-gb=8
```

對於單一 target，請使用 `exec_properties = {"tuist-memory-gb": "8"}` 喺佢嘅 Bazel rule 入面。只有 `2`, `4`, `8` 同 `16` 受支援。 `2` 喺相同限制下同時執行兩倍數量嘅 action，但大型編譯器同連結器步驟可能會喺入面耗盡記憶體；請將嗰啲 target 改回 `4` 或更高。較大嘅 action 會按比例消耗帳戶分配嘅 vCPU 同記憶體限制嘅更多份額，減少可以同時執行嘅數量。shape 必須符合兩種限制。產生嘅 `--jobs` 使用預設 shape；如果需要要求更大嘅 shape，請覆寫佢。

執行器目前使用 Tuist 嘅 Linux amd64 映像檔。自選容器映像檔、其他執行作業系統同架構、持久化 action workers 同自備執行器，都無法透過 setup 進行設定。請重新執行 setup 以取得目前嘅映像檔同端點。當執行器嘅建構環境發生變更時，遠端動作會失敗，並提示你重新執行 `tuist bazel setup --remote-execution`；而喺每個 job 都會執行 setup 嘅 CI 會自動套用新映像檔。

### 執行中的動作與使用量 {#running-actions-and-usage}

專案的 **遠端執行** 頁面顯示目前執行中及已完成的項目：

- **Invocations** 首先列出執行中的 Bazel 調用，每五秒重新整理一次，顯示每個調用的執行時長，以及其遠端動作中正在執行和排隊的數量。當 Kura 取得目標模式後，調用便會出現，並一直顯示直到完成報告送達。開啟其中一個調用會顯示其 **執行**: ，首先是正在 VM 中執行或等待 VM 的遠端動作，然後是最近完成的 50 個動作及其結果（通過、已快取、失敗或錯誤），每個動作都附有助記符、目標、機器大小及目前為止的執行時間。剛完成的動作會顯示為 **完成中** 最多一分鐘，直到其記錄送達。每一列都會開啟該動作的頁面；當動作仍在執行時，頁面會顯示其狀態、機器和摘要，並在完成後載入完整記錄。執行閘道在預先準備的 VM 上執行的動作在執行期間不會列出；它們會出現在已完成的項目中。搜尋或篩選列表時，不會顯示執行中的調用。
- **分析** 以 **執行** 同 **總執行時間** 開始，顯示所選期間的資料，包含與上一期間的變化及時間趨勢圖。總執行時間是指每個動作的執行器在其 VM 中執行的時間，包括提取輸入和上傳輸出，但不包括排隊或準備 VM 的時間。這就是 **使用量** 頁面計費的時間。從快取提供的結果不計入執行。

同樣的資料可從 `GET /api/projects/{account_handle}/{project_handle}/remote-execution/activity` 同 `GET /api/projects/{account_handle}/{project_handle}/remote-execution/usage` （選用 `from` 同 `to`，預設為過去 30 天，最多跨越 366 天），以及 `get_remote_execution_activity` 同 `get_remote_execution_usage` MCP 工具取得。

### 遠端動作時間 {#remote-action-timings}

其餘的 **分析** 以及 **Invocations** 表格涵蓋具有已記錄遠端階段的動作：平均及 p50/p90/p99 佇列與執行時間，以及與上一期間的變化、趨勢圖，和每個調用階段時間的連結。可按日期篩選（最多 90 天）。調用表格顯示每個調用的平均、p50 和 p90 執行時間。可透過指令、目標或調用 ID 進行搜尋，按狀態、指令、目標或遠端動作數量篩選，並可按除調用外的任何欄位排序。搜尋和表格篩選僅適用於調用表格，不適用於分析。

開啟調用的 **遠端執行** 分頁以查看其 **執行**, ，其遠端動作按執行時間（最長優先）或開始時間排序：每個遠端動作佔一列，顯示其相對於效能分析檔的開始時間、執行時間，以及一個分為佇列、輸入提取、執行和輸出上傳時間的長條圖，比例根據頁面上最長的動作調整。將游標懸停在長條圖上可查看每個階段的時間。該表格使用上傳的 Bazel 效能分析檔，並僅將伺服器階段與同一分析檔執行緒中明確的動作關聯。

缺少時間表示 **未記錄**, ，而非零。較舊的效能分析檔、缺少的動作間隔以及 Bazel 省略的短階段可能會使表格為空，即使有遠端工作發生。記錄的重試會在每個動作中累加。伺服器中繼資料可以描述快取結果，因此這些時間既不是全新執行的證明，也不是可計費的使用量。客戶端輸入上傳和本地執行輸出的上傳不包含在輸出上傳時間中。

同樣的資料可從 build-step REST 端點取得，包含 `remote_execution=true` 以及 `list_bazel_build_steps` / `get_bazel_build_step` MCP 工具。計時資料會同 profile 步驟一齊保留 90 日。

### 檢查遠端動作 {#inspect-a-remote-action}

當 Tuist 嘅 executor 記錄咗一個動作，佢喺 invocation 嘅 **遠端執行** 分頁會連結到該動作嘅頁面。 **概覽** 會顯示狀態同退出代碼、排隊、輸入讀取、執行同輸出上傳時間、該動作係排程定喺為該 invocation 租用嘅 worker 上執行、worker、記憶體、逾時同動作 digest。失敗嘅動作仲會有個 **錯誤** 卡片：標準錯誤中識別到嘅編譯器錯誤（Clang、GCC、Swift、javac、Go 同 rustc 格式）按檔案分組，或者喺冇識別到任何錯誤時顯示其退出代碼同標準錯誤嘅結尾。 **日誌** 會喺同一個日誌入面顯示標準輸出，隨後係標準錯誤，並附有行號同高亮錯誤行。好似 CI job 日誌咁，佢會喺最底打開，並且 **載入較早嘅行** 向前翻頁。記錄會保留每個串流嘅首 16 KiB；executor 亦會將較長嘅串流完整儲存為 run artifact，所以日誌同 **錯誤** 卡片涵蓋所有輸出。超過 16 MiB 嘅串流只會保留首 16 KiB 同最後 16 MiB。日誌中嘅標記會顯示邊度缺少咗 byte 同原因：例如因為串流太長而跳過，或者冇儲存，例如副本過期。而 **指令** 卡片喺 **概覽** 會顯示指令行，而 **複製** 可以複製，仲有工作目錄同輸出路徑，以及摺疊部分中嘅環境同平台屬性。

名稱包含 `TOKEN`, `SECRET`, `PASSWORD` 或 `KEY`，以及以該方式命名嘅 flag 值，會顯示為 `****`。記錄係盡力而為：冇連結嘅列代表冇記錄明確匹配其輸出，並唔代表動作係本地執行。記錄會保留 90 日。REST endpoints `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations/{invocation_id}/remote-actions` 同 `.../remote-actions/{operation_id}` 以及 `list_bazel_remote_actions` / `get_bazel_remote_action` MCP 工具會返回相同嘅記錄； `.../remote-actions/{operation_id}/logs/{stdout|stderr}` 同 `get_bazel_remote_action_log` 會按 byte 範圍讀取日誌。儲存嘅日誌副本係 run artifacts，並會隨 plan 嘅 run-artifact 視窗過期。

## Build 洞察 {#build-insights}

預設情況下， `tuist bazel setup` 亦會設定 Bazel 嘅 Build Event Service，令已完成嘅指令顯示喺 **Invocations** 儀表板。請參閱 <.localized_link href="/guides/features/build-insights/bazel">Bazel Build 洞察</.localized_link> 了解儀表板顯示嘅內容同如何附加自訂 metadata。

如果你只想要遠端快取而唔想發送 build-event 串流，可以用以下方式退出：

```bash
tuist bazel setup --no-build-insights
```

## 持續整合 {#continuous-integration}

使用下列其中一種方法為 CI 驗證， <.localized_link href="/guides/server/authentication#continuous-integration">驗證指南</.localized_link>，然後執行 `tuist bazel setup` 一次，作為 checkout 步驟嘅一部分，令其 `.bazelrc.tuist` 反映 runner 嘅正確區域。請參閱 <.localized_link href="/guides/integrations/continuous-integration">持續整合指南</.localized_link> 以獲取特定供應商嘅範例。

## 數據保留 {#data-retention}

Tuist 會將遠端快取記錄保留 90 日。請參閱 <.localized_link href="/guides/server/data-retention">數據保留</.localized_link> 以了解完整政策。
