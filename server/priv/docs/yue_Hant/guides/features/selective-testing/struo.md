---
{
  "title": "Struo",
  "titleTemplate": ":title · 選擇性測試 · 功能 · 指南 · Tuist",
  "description": "利用之前執行嘅每個測試程式碼覆蓋率，略過你嘅改動無法影響嘅 Struo 測試。"
}
---
# Struo 嘅選擇性測試 {#selective-testing-for-struo}

Struo 已經會根據建構圖表選取測試：改動會執行依賴佢嘅測試目標。配合 Tuist，`struo test --coverage-selection` 可以進一步縮減範圍。佢會根據每個測試記錄嘅程式碼覆蓋率，詢問 Tuist 自上次完整執行以嚟嘅改動可以影響每個選取目標入面邊啲測試，然後只係執行嗰啲測試。

## 要求 {#requirements}

- Struo 4.4.0 或以上版本
- 為需要縮窄範圍嘅測試目標開啟<.localized_link href="/guides/features/test-code-coverage/struo">程式碼覆蓋率</.localized_link>（`coverage_per_test = True`)
- 執行器每次只接受一個確切測試嘅測試目標，所有支援每個測試覆蓋率嘅目標類型都支援呢點
- 你嘅工作區需位於設有 `origin` 遠端嘅 Git 儲存庫中，並喺乾淨嘅 checkout 狀態下從工作區根目錄執行 Struo。工作區可以係儲存庫嘅子目錄，例如 monorepo 入面嘅其中一個產品。
- **足夠頻密嘅完整測試執行。** 每次完整測試執行都會成為基準，而選擇性測試執行會與其 commit 歷史中最接近嘅基準進行比較，並執行所有依賴圖選中但缺少基準嘅測試。你專案嘅<.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link>會決定邊啲 CI 執行屬於此類：預設情況下，即 default branch 上嘅每次執行。

## 設定 {#setup}

喺每個分支執行同一個指令：

```sh
struo test --all --coverage-selection
```

你專案嘅 <.localized_link href="/guides/features/selective-testing#branch-rules">分支規則</.localized_link> 會決定每次執行係縮減目標範圍定係完整執行每個目標，同埋會唔會記錄每個測試嘅執行情況，令該次執行成為基準。

> [!WARNING]
> **`--coverage-report` 會覆蓋分支規則**
>
> 帶有 `--coverage-report` 嘅執行永遠會執行所有測試並記錄基準，無論你專案嘅分支規則如何設定。你可以用佢嚟刻意改變某個 job 嘅行為。

使用 `--all` 時，改動係自基準以嚟嘅所有變更：Struo 會從其圖表中選取目標，然後詢問 Tuist 關於每個目標嘅測試。使用 `--changed-path` 時，你傳遞嘅路徑必須係整個改動，因為 Struo 會將佢哋同自己嘅 diff 進行核對：

```sh
struo test --changed-path crates/core/src/palette.rs --coverage-selection
```

冇 `coverage_per_test` 嘅目標唔會被縮減範圍：當圖表選取佢時，佢會完整執行，同以往一樣。

### 可攜式計劃 {#portable-plans}

如果要在一個機器上決定並喺其他地方執行，請改為匯出計劃。可攜式計劃只會移除整個目標，因為其範圍必須涵蓋每個目標嘅完整探索：

```sh
struo query test-plan --changed-path lib/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json
```

將計劃檔案放喺受追蹤輸入之外或 gitignore 嘅目錄中。加入 `--shards <count>` 以計劃僅針對仲有嘢要執行嘅目標進行<.localized_link href="/guides/features/test-sharding/struo">託管分片執行</.localized_link>。

## 運作方式 {#how-it-works}

喺做出決定之前，Struo 會上傳 Tuist 仲未有嘅提交、檢出分支嘅 head 同提交嘅檔案，作為 Tuist 已知提交嘅 Git 原始 diff。然後 Tuist 會喺提交歷史中搵到最接近嘅基準，自己對兩個提交進行 diff 並決定每個目標。因為 diff 發生喺 Tuist 上，所以只要 Tuist 見過該歷史，淺層複製就有效。Struo 會將佢嘅決定打印到標準錯誤：

```text
Struo: coverage-based test selection: 5 of 231 tests selected, 226 skipped
```

- **確切批次。** Struo 每個批次執行目標剩餘測試中嘅一個確切測試，並丟棄每個測試都被略過嘅目標。其圖表選取仍然決定邊啲目標係候選者。
- **必定執行嘅項目。** 新測試、上次失敗嘅測試，以及冇記錄 coverage 嘅測試（例如啟動咗 Struo 無法追蹤嘅進程嘅測試），永遠都會執行。修改咗嘅測試檔案會執行曾經執行過佢嘅 suite，而唔係成個 target。Rust 測試嘅 suite 即係其 module path，例如 `tuist cargo test`: `theme::tests::palette` 係套件 `theme::tests` 中嘅測試 `palette`.
- **範圍。** 每個目標都係針對相同範圍嘅執行來決定：其收集器、工具鏈同測試設定。對其中任何一項嘅更改都會由零開始，但編輯原始碼或新增測試則唔會。
- **報告。** 每個決定咗嘅目標都會作為獨立嘅測試執行進行報告，並連結至其決定，因此執行嘅 **選擇性測試** 分頁會顯示每個測試嘅決定同原因，而專案嘅 **測試選取** 頁面會顯示隨時間變化嘅略過率。被完全略過嘅目標會報告為冇測試嘅執行。

有時覆蓋率唔會被套用：目標嘅圖表選取測試會全部執行，Struo 會說明原因。喺冇最近基準、追蹤檔案發生更改，或者 Tuist 冇檢出提交或基準嘅檔案來進行比較時（`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Struo: coverage-based test selection not applied to cargo_core_unit_tests: tracked_file_changed (Cargo.lock)
```

選取永遠唔會令你的執行失敗：如果無法連線到 Tuist 或檢出有未提交嘅更改，每個圖表選取嘅測試都會執行，並附有警告。

### 追蹤檔案 {#tracked-files}

有啲檔案會影響測試但唔會顯示喺覆蓋率中。對其中一個檔案嘅更改會執行其涉及目標嘅每個測試：

- **工作區範圍**: Struo 讀取以載入圖表嘅檔案，例如 `struo.star`、佢載入嘅 Starlark 檔案同目標類型讀取嘅 manifest（對於 Cargo workspace，即係 `Cargo.toml` 同 `Cargo.lock`），以及目標類型聲明嘅 workspace 檔案，例如 `rust-toolchain.toml` 同 `.cargo/config.toml`.
- **每個目標**: 目標喺 `coverage_sources` 之外嘅輸入，例如 manifest、數據檔案同埋冇函數嘅 Rust 檔案，覆蓋率工具唔會記錄呢啲檔案。目標嘅測試檔案唔會被追蹤：每個測試嘅覆蓋率會列出佢執行過嘅測試檔案。

為咗避免某個檔案觸發所有測試執行，可以將佢移出目標嘅輸入，或者移入 `coverage_sources`，又或者喺 `struo.star` 入面用 `test_selection` 排除佢。同一個呼叫亦可以加入你自己嘅檔案：

```python
# Changing these runs every test, on top of the files Struo tracks.
# A leading "!" excludes files, Struo's included.
test_selection(tracked_files = ["crates/core/migrations/**", "!docs/**"])
```

匹配模式相對於 workspace root，並使用 `*`, `**`, `?` 同 `[...]`。當工作区位於儲存庫根目錄下方時，Struo 會喺前面加上工作區嘅目錄路徑，等 Tuist 可以將佢哋同儲存庫嘅路徑進行配對。

### 覆蓋率路徑 {#coverage-paths}

喺包含多過一個產品嘅 repository 入面，`struo.star` 入面嘅 `coverage(paths = ...)` 會將選擇範圍限制喺同呢個 workspace 相關嘅檔案。喺呢啲範圍之外更改嘅檔案唔會選擇任何測試，亦永遠唔會配對到被追蹤嘅檔案，所以編輯另一個產品嘅 `mise.toml` 唔會觸發你嘅測試執行：

```python
coverage(paths = ["crates/**", "Cargo.toml", "Cargo.lock", "!crates/*/tests/fixtures/**"])
```

開頭嘅 `!` 表示排除，而且排除規則優先。如果冇設定 `paths`，repository 入面嘅每個檔案都會計算。同樣嘅模式亦會限制儲存喺你<.localized_link href="/guides/features/test-code-coverage/struo">程式碼覆蓋率</.localized_link>入面嘅檔案.

Tuist 喺每次執行時，每個列表最多接受 1,000 個模式。對於被追蹤嘅檔案，呢個數目包括 Struo 加入嘅目標輸入。當列表達到 1,000 個時，Struo 會印出警告，優先保留你設定嘅模式，並捨棄其餘嘅；而執行嘅 **設定** 分頁會顯示同樣嘅警告。被捨棄模式所匹配嘅檔案如果有改動，將唔再觸發每次測試都執行。

> [!NOTE]
> **限制**
>
> - 選擇係近似嘅。覆蓋率工具只能睇到測試執行嘅程式碼：如果一個測試嘅實際輸入係 fixtures、資源、網絡或環境，即使冇任何被覆蓋嘅程式碼改動，佢都可能會失敗，呢個就係點解喺你嘅 default branch 進行完整執行好重要。
> - Rust 測試檔案只有透過測試執行過嘅程式碼先會影響測試嘅證據。如果測試檔案只包含常數或者 `mod` 聲明，就唔會產生任何證據，所以對佢嘅更改唔會選擇任何嘢；如果呢個檔案好重要，可以用 `test_selection(tracked_files = ...)` 嚟追蹤佢。
> - 每個測試都喺自己獨立嘅進程入面執行，就好似為每個測試套用咗精確嘅過濾器咁。如果一個測試依賴另一個測試喺其進程中留下嘅狀態，佢嘅表現會同單獨執行時一樣。
> - 選擇性執行永遠唔會成為 baseline，亦唔會報告自己嘅覆蓋率。Tuist 嘅<.localized_link href="/guides/features/test-code-coverage/struo">程式碼覆蓋率</.localized_link>會將跳過測試嘅覆蓋率從 baseline 延續落嚟，所以 commit 嘅數值會保持完整。
> - **預計節省時間** 喺 Test Selection 頁面會將跳過嘅測試執行時間加埋一齊。Rust 測試會報告佢哋嘅時間，除非佢哋嘅目標設定咗 `report_time = False`；如果測試無報告任何時間，就唔會增加任何時長。
