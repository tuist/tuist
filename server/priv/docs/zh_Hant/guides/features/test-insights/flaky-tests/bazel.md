---
{
  "title": "Bazel 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "偵測 Bazel 不穩定測試、靜音其失敗結果，並跳過隔離的 target。"
}
---
# Bazel 不穩定測試 {#bazel-flaky-tests}

> [!IMPORTANT]
> **前提條件**
>
> - <.localized_link href="/guides/features/test-insights/bazel">Bazel 測試洞察</.localized_link> 透過 `tuist bazel setup` 設定.

<!-- @snippet: ./_intro -->

## 不穩定偵測的運作方式 {#how-it-works}

Tuist 使用 Bazel `test.xml` 報告中的個別案例，來偵測在重試期間，以及在持續整合中相同 commit 和 target 選擇的多次執行之間的不一致結果。本機執行仍然可見，但不會自動將測試案例標記為不穩定。

### 測試重試 {#test-retries}

重試是選用功能，且獨立於隔離機制。`--flaky_test_attempts=3` 可啟用最多 **總共三次 Bazel 執行** 每個測試，而非三次額外的重試。請保留你在 `.bazelrc` 中現有的重試設定，或明確傳遞該設定：

```sh
tuist bazel test -- --flaky_test_attempts=3 //app:tests
```

重試必須實際執行，Tuist 才能觀察其結果。僅憑 Bazel target 的不穩定摘要，無法識別是哪一個個別案例不穩定。

### 跨執行偵測 {#cross-run-detection}

比較執行結果需要 commit 和 branch 中繼資料。當你的建置環境尚未發布這些資料時，請自行提供：

```sh
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

案例透過 target label、類別名稱（若無則回退至 suite 名稱）以及測試名稱來識別，如 <.localized_link href="/guides/features/test-insights/bazel">Bazel 測試洞察</.localized_link> 中所述.

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

`tuist bazel test` 會在每次呼叫前擷取隔離原則，並將其套用至底層的 `bazel test` 執行。一般的 `bazel test` 仍會回報測試結果，但不會套用隔離機制：

```sh
tuist bazel test -- //app:tests
```

`--` 之後的參數會轉發至 `bazel test`。使用 `--path` 來選擇專案和工作目錄，並使用 `--bazel` 來選擇不同的執行檔，例如 `bazelisk`。命名的 Bazel 設定（如 `--config=ci`）是選用的，且運作方式相同。

### 靜音 {#mute}

使用 **靜音** 作為主要的隔離工作流程。被靜音的案例會繼續執行，其失敗結果仍然可見，且健康的同級案例仍會影響結果。只有當報告將每個失敗 target 中的所有失敗都歸因於被靜音的案例時，Tuist 才會將 Bazel 的測試失敗結束狀態轉為成功。建置錯誤、逾時、中斷的執行、遺失或不完整的報告，以及靜音集合之外的失敗，都會保持 Bazel 的失敗狀態。

### 跳過 {#skip}

跳過是以 Bazel target 為單位運作：跳過一個案例會排除其整個 target，包括健康的案例，因為 Bazel 無法為每個測試框架過濾個別案例。建議優先使用 **靜音** ，除非你打算排除整個 target。該指令會列印每個被排除的 target label，以便建置日誌顯示隔離原則排除了哪些項目。

如果被跳過的 target 已不存在，Tuist 會在警告中提及該 target 並在不排除該項目的情況下執行。將過時的案例恢復為 **啟用** 以永久移除其原則。如果沒有剩餘的測試 target，Bazel 會保持其正常的「找不到測試」結束狀態。

<!-- @snippet: ./_quarantined-passing -->

### 重新執行隔離的測試 {#running-quarantined-tests-again}

若要調查或驗證修復，請略過隔離原則：

```sh
tuist bazel test --no-quarantine -- --nocache_test_results //app:tests
```

將案例恢復為 **啟用** 以在後續的一般執行中包含其 target。被跳過的案例在明確包含之前不會產生新的執行，因此基於成功新執行的自動化需要先進行驗證執行，才能恢復它們。

### 限制 {#limitations}

- 明確的 `--build_event_json_file` 或 `--target_pattern_file` 無法與啟用中的隔離機制結合。請直接傳遞 target 模式。
- 如果 Tuist 無法擷取隔離原則，指令會在執行測試前停止。它絕不會套用部分原則。當你刻意想在不使用隔離機制的情況下執行時，請使用 `--no-quarantine`。
- 如果失敗項目符合在舊版基於 suite 的身分下記錄的靜音，它仍會保持阻擋狀態，且指令會指出需要重新套用的原則。

請參閱 Bazel 的 [測試篩選器](https://bazel.build/docs/user-manual#test-filter), [指令選項](https://bazel.build/reference/command-line-reference)，以及 [建置事件描述](https://bazel.build/remote/bep-glossary) 以了解底層行為。

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
