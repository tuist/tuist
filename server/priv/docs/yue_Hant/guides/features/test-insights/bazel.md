---
{
  "title": "Bazel 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 儀表板追蹤 Bazel 測試分析，監控測試表現同穩定性。"
}
---
# Bazel 測試洞察 {#bazel-test-insights}

> [!IMPORTANT]
> **要求**
>
> - 透過 `tuist bazel setup` 連接嘅 Bazel workspace，詳情見 <.localized_link href="/guides/get-started/bazel-project">Bazel 項目入門</.localized_link>.

`tuist bazel setup` 會喺 `.bazelrc.tuist` 設定逐案例報告，所以一般嘅 `bazel test` 會將獨立測試案例報告到同其他建構系統一樣嘅儀表板：

```bash
bazel test //app:tests
```

若要同時套用<.localized_link href="/guides/features/test-insights/flaky-tests/bazel">隔離</.localized_link>，請改用 Tuist wrapper 執行測試。`--` 之後嘅參數會轉發到 `bazel test`:

```bash
tuist bazel test -- //app:tests
```

## 追蹤內容 {#what-is-tracked}

Tuist 會解析 `test.xml` 報告並擷取 Bazel 為每個測試目標產生嘅 `test.log` 輸出，然後將佢哋匯入共用嘅測試執行模型。每次執行會記錄：

- 獨立測試案例嘅通過、失敗同跳過狀態，以及所需時間。
- 測試目標、類別同套件結構。
- 重試次數（當 Bazel 設定為重試不穩定測試時）。
- 失敗輸出，從目標嘅 `test.log` 擷取.

「 **測試執行」、**, **測試案例」**, 同獨立測試頁面嘅運作方式，喺 Bazel 同其他建構系統都一樣。

## 產生逐案例 JUnit 報告 {#per-case-junit-reports}

逐案例列取決於測試目標喺 Bazel 提供嘅 `$XML_OUTPUT_FILE` 路徑寫入 JUnit `test.xml`。當 runner 無寫入時，Bazel 會改為以目標命名嘅合成單案例報告，而 Tuist 會為每個目標顯示單列（標示為 **Bazel 目標** 喺測試案例列表中），並且原始 `test.log` 仍可喺執行頁面查看。

大部分 Bazel 測試規則已經會產生真實嘅 `test.xml`:

- `java_test` 同 `kt_jvm_test`：內建 JUnit。
- `cc_test` 配合 GoogleTest：當使用較新嘅 gtest 編譯時，runner 會寫入 JUnit；較舊嘅設定需要 `--gtest_output=xml:$XML_OUTPUT_FILE`.
- `py_test`：使用 pytest 並加上 `--junitxml=$XML_OUTPUT_FILE`，或使用 `rules_python` pytest runner。
- `go_test`：將 `go test -json` 透過管道傳送至 `gotestsum --junitfile=$XML_OUTPUT_FILE`，或者用發出 JUnit 嘅 helper 包裝。

來自 `rules_rust` 同 `rules_rs` 嘅 `rust_test` 會執行標準 `libtest` harness，佢喺 stable Rust 唔會寫入 JUnit。請用解析 `libtest` 輸出並將 JUnit 寫入 `$XML_OUTPUT_FILE` 嘅腳本包裝測試目標；咁你就可以喺 Tuist 保留逐案例列，而同一個執行依然保持為單一 Bazel 測試目標。

## 測試識別 {#test-identity}

案例透過目標標籤、類別名稱（退回到套件名稱）同測試名稱來識別。呢個做法可以將不同類別中同名嘅方法分開。使用過不同外部套件名稱嘅舊報告會喺舊識別下保留其歷史記錄；套用於舊識別嘅狀態變更需要重新套用到新識別，當失敗符合舊識別時，指令會發出警告，等你知道要轉移邊個政策。

## 提供 CI 上下文 {#providing-ci-context}

Tuist 會從 Bazel 嘅建構元數據讀取 git commit 同分支資訊，等同一個 commit 嘅執行可以跨環境比較。大部分持續整合系統已經會設定呢啲資料；如果你嘅系統無，請明確傳遞：

```bash
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

同一個 `--build_metadata` 標誌就係 <.localized_link href="/guides/features/build-insights/bazel#custom-metadata">Bazel 建構洞察</.localized_link> 頁面描述用於標記調用嘅方式，因此一組標誌就可以涵蓋兩個介面。

## 不穩定測試同隔離 {#flaky-tests-and-quarantine}

重試、跨執行不穩定性偵測同逐案例隔離（靜音同跳過）全部透過 `tuist bazel test` 運作。詳情請參閱 <.localized_link href="/guides/features/test-insights/flaky-tests/bazel">Bazel 不穩定測試</.localized_link> 了解完整工作流程。

## 數據保留 {#data-retention}

Tuist 會保留產生測試執行嘅 Bazel 調用、其日誌同待處理嘅測試匯入記錄 90 日。測試案例及其執行歷史使用同其他建構系統一樣嘅模型，並唔受該時間窗口限制。請參閱 <.localized_link href="/guides/server/data-retention">數據保留</.localized_link> 了解完整政策。
