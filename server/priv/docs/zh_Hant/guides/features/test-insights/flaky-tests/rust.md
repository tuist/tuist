---
{
  "title": "Rust 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "使用 CI 歷史記錄偵測並調查不穩定的 Cargo 測試。"
}
---
# Rust 不穩定測試 {#rust-flaky-tests}

Tuist 能夠偵測不一致的 Cargo 測試結果，並協助你在 **測試 → 不穩定測試**.

> [!IMPORTANT]
> **必要條件**
>
> - 設定 <.localized_link href="/guides/features/test-insights/rust">Rust 測試洞察</.localized_link>.

## 不穩定測試偵測的運作方式 {#how-it-works}

Tuist 會比較相同 commit 的 CI 測試執行。在某次執行中通過但在另一次執行中失敗的測試，可被標記為不穩定測試。若 Tuist 無法辨識你的 CI 系統，請設定 `CI=true`，使其執行被計入 CI 執行：請參閱<.localized_link href="/guides/features/test-insights/rust#continuous-integration">持續整合</.localized_link>.

透過一般指令回報每次執行：

```sh
tuist cargo test --workspace
```

Cargo 不會自動重試失敗的測試。在相同 commit 上重新執行 CI 作業可提供另一個結果，用於跨執行偵測。

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

從測試的詳細資訊頁面靜音或略過測試，或在 **自動化**. 下一次 `tuist cargo test` 會抓取專案目前的隔離狀態：

- **已靜音** 測試仍會執行並回報實際結果，但其失敗不會導致指令失敗。其他測試失敗、編譯錯誤、當機及不完整的結果仍會正常導致失敗。
- **已略過** 測試會被排除在執行之外，並回報為已隔離的略過項目。比對範圍包含套件、目標、Rust 模組路徑及測試名稱，因此名稱相似的測試仍保持獨立。

靜音會保留選取的 workspace 套件與功能，並在已靜音的目標失敗後，繼續執行所有選取的目標。略過隔離需要選取單一套件：請使用 `tuist cargo test -p store`，而非多套件 workspace 指令。Tuist 會拒絕多套件略過，因為縮小指令範圍可能會改變 Cargo 的統一相依性功能。

隔離也適用於<.localized_link href="/guides/features/test-sharding/rust">分片 Cargo 執行</.localized_link>。如果 Tuist 無法抓取狀態，它會發出警告並在沒有隔離的情況下執行；失敗不會被抑制。若要刻意在沒有隔離的情況下執行：

```sh
TUIST_TEST_SKIP_QUARANTINE=1 tuist cargo test --workspace
```

### 限制 {#limitations}

- 執行隔離需要標準的 libtest harness 以及擷取的預設輸出。當需要套用隔離時，具有 quiet、verbose、替代格式或未擷取輸出的指令將會失敗。
- 如果目標歸屬不明確，請使用 `-p <package>` 選取確切的 workspace 套件。不支援自訂 harness、套件/目標名稱的 glob 模式，以及未解析的套件選取。
- Doctest 也可以被靜音或略過，但 Rustdoc 的測試篩選無法區分所有可能的範例名稱組合。如果略過某個範例會同時略過已啟用的範例，或者部分 doctest 排除使用了 `--exact`，Tuist 會以診斷資訊失敗，而不會執行被略過的範例或靜默省略已啟用的測試。在調查期間，請使用上述的覆寫方式。

## 壓力測試新測試 {#stress-testing-new-tests}

Tuist 不會對新的 Cargo 測試進行壓力測試。在調查失敗的測試時，請使用 Cargo 測試篩選器來重複執行該測試：

```sh
tuist cargo test -p store rejects_invalid_token
```

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
