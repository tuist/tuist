---
{
  "title": "Rust 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "利用 CI 歷史記錄偵測並調查不穩定的 Cargo 測試。"
}
---
# Rust 不穩定測試 {#rust-flaky-tests}

Tuist 能夠偵測不一致嘅 Cargo 測試結果，並協助你喺以下位置調查： **測試 → 不穩定測試**.

> [!IMPORTANT]
> **先決條件**
>
> - 設定 <.localized_link href="/guides/features/test-insights/rust">Rust 測試洞察</.localized_link>.

## 不穩定偵測嘅運作方式 {#how-it-works}

Tuist 會比較同一個 commit 上嘅 CI 執行。如果一個測試喺某次執行中通過，卻喺另一次執行中失敗，就可以被標記為不穩定。對於 Tuist 無法識別嘅 CI 系統，請設定 `CI=true`，令其執行被計入 CI 執行：請參閱<.localized_link href="/guides/features/test-insights/rust#continuous-integration">持續整合</.localized_link>.

透過一般指令回報每次執行：

```sh
tuist cargo test --workspace
```

Cargo 唔會自動重試失敗嘅測試。喺同一個 commit 上重新執行 CI 任務，可以為跨執行偵測提供另一個結果。

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

喺測試嘅詳細資訊頁面靜音或跳過測試，或者喺以下位置設定隔離： **自動化**. 下一次 `tuist cargo test` 會抓取專案目前嘅隔離狀態：

- **已靜音** 測試仍會執行並回報實際結果，但佢哋嘅失敗唔會導致指令失敗。其他測試失敗、編譯錯誤、當機同不完整結果仍會正常導致失敗。
- **已跳過** 測試會被排除喺執行之外，並回報為已隔離嘅跳過。配對包括套件、目標、Rust 模組路徑同測試名稱，因此名稱相似嘅測試會保持獨立。

靜音會保留所選嘅工作區套件同功能，並且即使已靜音嘅目標失敗，仍會執行所有選定嘅目標。跳過隔離需要選擇一個套件：請使用 `tuist cargo test -p store` 而唔係多套件工作區指令。Tuist 會拒絕多套件跳過，因為縮窄指令範圍可能會改變 Cargo 統一嘅相依功能。

隔離亦適用於<.localized_link href="/guides/features/test-sharding/rust">分片 Cargo 執行</.localized_link>。如果 Tuist 無法抓取狀態，系統會發出警告並喺無隔離嘅情況下執行；失敗唔會被抑制。若要刻意喺無隔離嘅情況下執行：

```sh
TUIST_TEST_SKIP_QUARANTINE=1 tuist cargo test --workspace
```

### 限制 {#limitations}

- 執行需要標準 libtest 測試框架同捕獲嘅預設輸出。當需要套用隔離時，具有靜音、詳細、替代格式或未捕獲輸出嘅指令會失敗。
- 如果目標歸屬不明確，請使用 `-p <package>` 選擇確切嘅工作區套件。唔支援自訂測試框架、套件/目標名稱萬用字元同未解析嘅套件選擇。
- Doctests 都可以被靜音或跳過，但 Rustdoc 嘅測試過濾無法區分每一對可能嘅範例名稱。如果跳過某個範例會同時跳過已啟用嘅範例，或者部分 doctest 排除使用了 `--exact`，Tuist 會以診斷資訊失敗，而唔係執行被跳過嘅範例或靜默省略已啟用嘅測試。調查時請使用上方嘅覆寫。

## 壓力測試新測試 {#stress-testing-new-tests}

Tuist 唔會對新嘅 Cargo 測試進行壓力測試。調查失敗嘅測試時，請使用 Cargo 測試過濾器重複執行：

```sh
tuist cargo test -p store rejects_invalid_token
```

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
