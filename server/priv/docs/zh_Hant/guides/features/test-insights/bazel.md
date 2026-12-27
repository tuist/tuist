---
{
  "title": "Bazel 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中追蹤 Bazel 測試分析，以監控測試效能與可靠性。"
}
---
# Bazel 測試洞察 {#bazel-test-insights}

> [!IMPORTANT]
> **前提條件**
>
> - 透過 `tuist bazel setup` 連線的 Bazel 工作區，如 <.localized_link href="/guides/get-started/bazel-project">Bazel 專案入門</.localized_link> 中所述.

`tuist bazel setup` 會在 `.bazelrc.tuist` 中設定逐案例回報，因此一般的 `bazel test` 會將個別測試案例回報至與其他所有建置系統相同的儀表板：

```bash
bazel test //app:tests
```

若要同時套用<.localized_link href="/guides/features/test-insights/flaky-tests/bazel">隔離</.localized_link>，請改用 Tuist 包裝程式來執行測試。`--` 之後的參數會轉送至 `bazel test`:

```bash
tuist bazel test -- //app:tests
```

## 追蹤內容 {#what-is-tracked}

Tuist 會剖析 `test.xml` 報告並擷取 Bazel 為每個測試目標產生的 `test.log` 輸出，然後將其彙總至共用的測試執行模型中。每次執行會記錄：

- 個別測試案例的通過、失敗與略過狀態，以及執行時間。
- 測試目標、類別與套件結構。
- 重試次數（當 Bazel 設定為重試不穩定測試時）。
- 失敗輸出，擷取自目標的 `test.log`.

這些 **測試執行**, **測試案例**, 與個別測試頁面的運作方式，在 Bazel 中與其他建置系統相同。

## 產生逐案例 JUnit 報告 {#per-case-junit-reports}

逐案例列取決於測試目標是否在 Bazel 提供的 `$XML_OUTPUT_FILE` 路徑寫入 JUnit `test.xml`。當執行器未寫入時，Bazel 會退回至以目標命名的合成單案例報告，而 Tuist 會為每個目標顯示單一列（標記為 **Bazel 目標** ，於「測試案例」清單中），且原始 `test.log` 仍可在執行頁面中檢視。

大多數 Bazel 測試規則已能產生真正的 `test.xml`:

- `java_test` 與 `kt_jvm_test`：內建 JUnit。
- `cc_test` 搭配 GoogleTest：當針對較新的 gtest 編譯時，執行器會寫入 JUnit；較舊的設定需要 `--gtest_output=xml:$XML_OUTPUT_FILE`.
- `py_test`：使用帶有 `--junitxml=$XML_OUTPUT_FILE` 的 pytest，或使用 `rules_python` pytest 執行器。
- `go_test`：將 `go test -json` 透過管道傳送至 `gotestsum --junitfile=$XML_OUTPUT_FILE`，或使用發出 JUnit 的協助程式進行包裝。

來自 `rules_rust` 和 `rules_rs` 的 `rust_test` 會執行標準 `libtest` 測試框架，該框架在穩定版 Rust 上不會寫入 JUnit。請使用剖析 `libtest` 輸出並將 JUnit 寫入 `$XML_OUTPUT_FILE` 的指令碼來包裝測試目標；這樣你可以在 Tuist 中保留逐案例列，且同一次執行仍維持為單一 Bazel 測試目標。

## 測試識別 {#test-identity}

案例透過目標標籤、類別名稱（若無則退回至套件名稱）與測試名稱來識別。這可確保不同類別中同名的方法保持獨立。使用不同外部套件名稱的舊報告會在其舊識別下保留其歷史記錄；套用至舊識別的狀態變更需要重新套用至新識別，且當失敗符合舊識別時，指令會發出警告，讓你知道應該移轉哪些策略。

## 提供 CI 脈絡 {#providing-ci-context}

Tuist 會從 Bazel 的建置中繼資料讀取 Git 提交與分支資訊，以便跨環境比較相同提交的執行結果。大多數持續整合系統已預設這些資訊；若你的系統未設定，請明確傳入：

```bash
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

相同的 `--build_metadata` 旗標也是 <.localized_link href="/guides/features/build-insights/bazel#custom-metadata">Bazel 建置洞察</.localized_link> 頁面中用於標記調用的說明，因此單一旗標組即可涵蓋這兩個介面。

## 不穩定測試與隔離 {#flaky-tests-and-quarantine}

重試、跨執行不穩定性偵測，以及逐案例隔離（靜音與略過）皆透過 `tuist bazel test` 運作。請參閱 <.localized_link href="/guides/features/test-insights/flaky-tests/bazel">Bazel 不穩定測試</.localized_link> 以了解完整工作流程。

## 資料保留 {#data-retention}

Tuist 會保留產生測試執行的 Bazel 調用、其記錄檔，以及待處理的測試擷取記錄 90 天。測試案例及其執行歷史記錄使用與其他所有建置系統相同的模型，且不受該時間視窗限制。請參閱<.localized_link href="/guides/server/data-retention">資料保留</.localized_link>以了解完整原則。
