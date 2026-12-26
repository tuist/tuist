---
{
  "title": "Rust 專案",
  "titleTemplate": ":title · 開始使用 · 指南 · Tuist",
  "description": "將你的 Rust 專案連線至 Tuist，以追蹤建置和測試（包含 doctests），並找出不穩定測試。"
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

- 使用 Cargo 建置的 Rust 專案。
- Tuist CLI 與 Tuist 帳號。

Tuist 可與你現有的 Cargo 專案搭配使用。你不需要新增 Rust 相依性或變更專案的建置方式。

## 連線專案

安裝 <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> 和 Rust。透過 <.localized_link href="/guides/get-started#account-and-project">MCP 帳號與專案設定</.localized_link> 建立或重複使用專案，並設定 `build_system: "cargo"`；儀表板的 **Cargo (Rust)** 選項是另一種替代方案。將回傳的專案 handle 新增至工作區根目錄的 `Cargo.toml`:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo 會忽略 `metadata` 表格，因此這不會改變專案的建置方式。對於沒有 `[workspace]` 表格的單一 crate，請改用 `[package.metadata.tuist]`。此表格接受與 `tuist.toml` 檔案相同的設定，你也可以改用該檔案，例如當儲存庫中也包含其他建置系統的專案時。當兩者同時存在時，`tuist.toml` 會優先採用。

提供已授權的 `TUIST_TOKEN` 或支援的工作負載身分，以便在無需瀏覽器登入的情況下執行。MCP 驗證不會驗證 Cargo 的 Tuist 封裝程式。對於未提供憑證的互動式使用，`tuist auth login` 是另一種替代方案。請使用範圍受限的 CI 憑證，而非個人登入；請參閱<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>。你也可以設定 `TUIST_PROJECT` 來取代新增設定檔，如果使用自建伺服器，則可設定 `TUIST_URL`。

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

使用你通常傳遞給 Cargo 的相同引數，包含 features、toolchains 和 test filters。即使 Tuist 無法上傳報告，Cargo 仍會保持其慣用的輸出和結束代碼。

## 照常輸入 Cargo

啟用 [mise 的指令封裝程式](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) 後，將以下內容新增至 `mise.toml`:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

新增封裝程式後執行 `mise reshim`。接著你就可以使用 `cargo build`, `cargo check` 和 `cargo test`，如同往常一樣。Mise 會替你透過 Tuist 執行它們。

> [!TIP] 程式碼代理程式
> 這在使用程式碼代理程式時非常有用：它們可以繼續執行 `cargo build` 和 `cargo test`，而無需被提醒新增 `tuist` 前綴。

## 編譯快取

`tuist cargo build` 會自動快取符合條件的編譯、相依性和建置指令碼執行，支援本機快取以及透過 Kura 的遠端快取。無需額外的工具或快取設定。此快取功能屬於實驗性質，已通過 Apple Silicon Mac 的驗證，但尚未涵蓋所有編譯。請參閱 <.localized_link href="/guides/features/cache/rust">Rust 快取</.localized_link> 以了解支援的編譯、驗證方式以及如何確認重複使用。

## 建置洞察

開啟 **建置** 儀表板中的頁面，以查看建置耗時並比較本機建置與 CI 建置。選取一個建置以找出編譯耗時最長的 crate，並檢查其警告與錯誤。

編譯器計時是針對 crate，而非個別原始檔。請參閱 <.localized_link href="/guides/features/build-insights/rust">Rust 建置洞察</.localized_link> 以了解如何閱讀建置報告的更多資訊。

## 測試洞察

照常執行測試：

```sh
tuist cargo test --workspace
```

開啟 **測試** 儀表板中的頁面，以查看通過、失敗和忽略的測試，包含 doctests。Cargo 會報告測試套件耗時，但穩定的 libtest 不會公開個別測試的計時。

若僅執行 doctests：

```sh
tuist cargo test --doc
```

閱讀 <.localized_link href="/guides/features/test-insights/rust">Rust 測試洞察</.localized_link> 與 <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust 不穩定測試</.localized_link> 了解更多.

## 商標 {#trademarks}

Rust 和 Cargo 是 Rust Foundation 的商標。Tuist 與 Rust Project 或 Rust Foundation 沒有關聯，也未獲得其認可。本指南中的 Rust 標誌 © Rust Foundation，使用依據為 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 並以符合頁面主題的單一色彩顯示。
