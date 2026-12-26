---
{
  "title": "Rust 專案",
  "titleTemplate": ":title · 開始使用 · 指南 · Tuist",
  "description": "將你嘅 Rust 專案連接到 Tuist，追蹤編譯同測試（包括 doctest），並搵出不穩定測試。"
}
---
# Rust 專案 {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## 先決條件

- 使用 Cargo 建構嘅 Rust 專案。
- Tuist CLI 同 Tuist 帳戶。

Tuist 適用於你現有嘅 Cargo 專案。你唔需要加入 Rust 依賴項，或者改變專案嘅建構方式。

## 連接專案

安裝 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> 同 Rust。透過 <.localized_link href="/guides/get-started#account-and-project">MCP 帳戶同專案設定</.localized_link> 建立或重用專案，並設定 `build_system: "cargo"`；儀表板嘅 **Cargo (Rust)** 選項係另一個選擇。將返回嘅專案代號加入 workspace 根目錄嘅 `Cargo.toml`:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo 會忽略 `metadata` 表格，所以呢個唔會影響你個專案嘅建置方式。對於冇 `[workspace]` 表格嘅單一 crate，請改用 `[package.metadata.tuist]`。呢個表格接受同 `tuist.toml` 檔案一樣嘅設定，你亦可以改用呢個檔案，例如當 repository 入面仲有其他建置系統嘅專案時。當兩者同時存在時，`tuist.toml` 會優先採用。

提供已授權嘅 `TUIST_TOKEN` 或受支援嘅 workload identity，即可無需瀏覽器登入直接執行。MCP 驗證唔會驗證 Cargo 嘅 Tuist wrapper。如果係互動式使用且冇提供憑證，可以使用 `tuist auth login` 作為替代。請使用具範圍限制嘅 CI 憑證，而唔係個人登入；請參閱<.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>。你亦可以設定 `TUIST_PROJECT` 嚟代替加入設定檔，如果使用 self-hosted server 則設定 `TUIST_URL`。

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

使用你平時傳俾 Cargo 嘅相同參數，包括 features、toolchains 同 test filters。即使 Tuist 無法上傳報告，Cargo 都會保持平時嘅輸出同 exit code。

## 繼續照常輸入 Cargo

配合 [mise 嘅 command wrappers](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) 後，將以下內容加入 `mise.toml`:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

加入 wrapper 後執行 `mise reshim`。之後你就可以使用 `cargo build`, `cargo check` 同 `cargo test`，同平時一樣。Mise 會幫你透過 Tuist 執行佢哋。

> [!TIP] Coding agents
> 呢個功能喺使用 coding agents 時特別有用：佢哋可以繼續執行 `cargo build` 同 `cargo test`，而唔需要被提醒加入 `tuist` 前綴。

## 編譯快取

`tuist cargo build` 會自動快取符合條件嘅編譯、依賴項同 build-script 執行，包括本機快取同透過 Kura 嘅遠端快取。唔需要額外嘅工具或快取設定。呢個快取功能屬於實驗性質，已喺 Apple silicon Mac 上驗證，但尚未涵蓋所有編譯。請參閱 <.localized_link href="/guides/features/cache/rust">Rust 快取</.localized_link> 了解支援嘅編譯、驗證方法以及如何確認重用情況。

## 編譯洞察

開啟 **編譯** 儀表板中嘅頁面，查看你嘅編譯需時，並比較本機編譯同 CI 編譯。選擇一個編譯記錄，搵出編譯時間最長嘅 crate，並檢查佢嘅警告同錯誤。

編譯器計時係針對 crate，而唔係個別原始檔案。請參閱 <.localized_link href="/guides/features/build-insights/rust">Rust 編譯洞察</.localized_link> 了解更多關於閱讀編譯報告嘅資訊。

## 測試洞察

如常執行你嘅測試：

```sh
tuist cargo test --workspace
```

開啟 **測試** 儀表板中嘅頁面，查看通過、失敗同被忽略嘅測試（包括 doctest）。Cargo 會報告測試套件嘅執行時間，但穩定版 libtest 並唔會公開每個測試嘅計時。

如果只執行 doctest：

```sh
tuist cargo test --doc
```

請參閱 <.localized_link href="/guides/features/test-insights/rust">Rust 測試洞察</.localized_link> 同 <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust 不穩定測試</.localized_link> 了解更多。.

## 商標 {#trademarks}

Rust 同 Cargo 係 Rust Foundation 嘅商標。Tuist 與 Rust Project 或 Rust Foundation 並無關聯或獲得其認可。本指南中嘅 Rust logo 版權 © Rust Foundation 所有，並根據 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 並以配合頁面主題嘅單一顏色顯示。
