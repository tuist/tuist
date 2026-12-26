---
{
  "title": "Bazel 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "偵測不穩定嘅 Bazel 測試，將失敗設為靜音，並跳過隔離目標。"
}
---
# Bazel 不穩定測試 {#bazel-flaky-tests}

> [!IMPORTANT]
> **要求**
>
> - 透過 `tuist bazel setup` 設定<.localized_link href="/guides/features/test-insights/bazel">Bazel 測試洞察</.localized_link>.

<!-- @snippet: ./_intro -->

## 不穩定偵測嘅運作方式 {#how-it-works}

Tuist 會利用 Bazel `test.xml` 報告中嘅個別測試案例，偵測連續整合中重試以及相同 commit 和目標選擇嘅多次執行之間嘅不一致結果。本機執行仍然可見，但不會自動將測試案例標記為不穩定。

### 測試重試 {#test-retries}

重試係可選嘅，並且獨立於隔離。`--flaky_test_attempts=3` 最多可啟用 **總共三次 Bazel 執行** 每個測試，而非額外三次重試。請保留你喺 `.bazelrc` 中現有嘅重試設定，或者明確傳遞：

```sh
tuist bazel test -- --flaky_test_attempts=3 //app:tests
```

重試必須實際執行，Tuist 先可以觀察其結果。單靠 Bazel 目標嘅不穩定摘要，無法識別邊個個別案例不穩定。

### 跨執行偵測 {#cross-run-detection}

比較執行需要 commit 和 branch 元數據。如果你嘅建置環境尚未發佈呢啲資料，請自行提供：

```sh
tuist bazel test -- \
  --build_metadata=CI=true \
  --build_metadata=GIT_COMMIT="$GIT_COMMIT" \
  --build_metadata=GIT_BRANCH="$GIT_BRANCH" //app:tests
```

案例會透過目標標籤、類別名稱（若無則退回使用套件名稱）同測試名稱來識別，詳情請參閱<.localized_link href="/guides/features/test-insights/bazel">Bazel 測試洞察</.localized_link>.

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

`tuist bazel test` 會在每次呼叫前擷取隔離政策，並套用到底層嘅 `bazel test` 執行。一般嘅 `bazel test` 仍然會報告測試結果，但不會套用隔離：

```sh
tuist bazel test -- //app:tests
```

`--` 之後嘅參數會轉發至 `bazel test`。使用 `--path` 選擇專案同工作目錄，使用 `--bazel` 選擇其他可執行檔（例如 `bazelisk`）。具名嘅 Bazel 設定（例如 `--config=ci`）係選用的，運作方式相同。

### 靜音 {#mute}

使用 **靜音** 作為主要嘅隔離工作流程。被靜音嘅案例會繼續執行，其失敗仍然可見，而健康嘅同級案例仍會影響結果。只有當報告將每個失敗目標中嘅所有失敗都歸因於被靜音嘅案例時，Tuist 先會將 Bazel 嘅測試失敗結束狀態轉為成功。建置錯誤、逾時、中斷嘅執行、遺失或不完整嘅報告，以及靜音集合之外嘅失敗，都會保持 Bazel 嘅失敗狀態。

### 跳過 {#skip}

跳過係以 Bazel 目標為單位：跳過一個案例會排除其整個目標，包括健康嘅案例，因為 Bazel 無法為每個測試框架過濾個別案例。建議優先使用 **靜音** ，除非你打算排除整個目標。該指令會列印每個被排除嘅目標標籤，令建置日誌顯示隔離政策排除了啲咩。

如果被跳過嘅目標已不存在，Tuist 會在警告中提及佢，並喺唔排除該目標嘅情況下執行。將過時嘅案例恢復為 **已啟用** 以永久移除其政策。如果冇剩餘嘅測試目標，Bazel 會保持正常嘅「找不到測試」結束狀態。

<!-- @snippet: ./_quarantined-passing -->

### 重新執行隔離測試 {#running-quarantined-tests-again}

若要調查或驗證修復，請略過隔離政策：

```sh
tuist bazel test --no-quarantine -- --nocache_test_results //app:tests
```

將案例恢復為 **已啟用** 以將其目標包含喺後續嘅一般執行中。被跳過嘅案例喺明確包含之前唔會產生新嘅執行，因此基於成功新執行嘅自動化需要先進行驗證執行，先可以恢復佢哋。

### 限制 {#limitations}

- 明確嘅 `--build_event_json_file` 或 `--target_pattern_file` 無法與啟用中嘅隔離結合。請直接傳遞目標模式。
- 如果 Tuist 無法擷取隔離政策，指令會喺執行測試前停止。佢永遠唔會套用部分政策。當你有意喺冇隔離嘅情況下執行時，請使用 `--no-quarantine`。
- 如果失敗符合喺較舊嘅套件型身分下記錄嘅靜音，則仍會保持阻擋狀態，並且指令會指出要重新套用嘅政策。

請參閱 Bazel 嘅 [測試過濾器](https://bazel.build/docs/user-manual#test-filter), [指令選項](https://bazel.build/reference/command-line-reference)，以及 [建置事件描述](https://bazel.build/remote/bep-glossary) 以了解底層行為。

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
