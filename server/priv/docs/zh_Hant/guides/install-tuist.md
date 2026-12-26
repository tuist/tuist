---
{
  "title": "安裝 Tuist",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "在 macOS 或 Linux 上使用 mise 或 Homebrew 安裝 Tuist 命令列介面，並為團隊和持續整合固定版本。"
}
---
# 安裝 Tuist {#install-tuist}

Tuist 命令列介面可執行於 **macOS** 和 **Linux** ，並將你的 Xcode、產生的、Gradle、Bazel 和 Rust 專案連線至 Tuist 的快取、洞察與 Runner 基礎設施。雖然你可以從 [原始碼](https://github.com/tuist/tuist)建置，但我們建議使用以下其中一種安裝方法，以確保安裝有效且可驗證。Elixir 專案改用 `tuist_ex` Hex 套件，不需要 CLI。

## Mise {#recommended-mise}

> [!NOTE]
> 如果你尚未安裝 Mise，請先參閱 [入門指南](https://mise.jdx.dev/getting-started.html) 。Mise 是 [Homebrew](https://brew.sh) 的推薦替代方案，適合需要確保在不同環境中工具版本確定性的團隊或組織。


與 Homebrew 等全域安裝並啟用單一工具版本的工具不同， **Mise 會固定版本** ，可全域設定或限定於專案範圍。執行 `mise use` 來安裝並啟用 Tuist：

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

如果你複製的專案已在 `mise.toml` 中固定 Tuist 版本，請執行 `mise install` 來安裝它。

> [!TIP]
> `tuist@latest` 會解析為最新的 **穩定** 版本。Tuist 也會發布預發布的 canary 和發行候選版本；這些僅供選擇性加入，且永遠不會被 `latest` 解析。請參閱 <.localized_link href="/cli/release/channels">發布管道</.localized_link>，了解如何固定你可信賴的穩定版本線，以及如何選擇性加入預發布版本。

<details>
<summary>Linux support</summary>

在 Linux 上，Tuist 僅能透過 Mise 取得。依賴 Xcode 的命令（如 `tuist generate`）在 Linux 上無法使用，但與平台無關的命令（如 `tuist inspect bundle`）可如預期運作。

</details>


## Homebrew (僅限 macOS) {#recommended-homebrew}

你可以使用 [Homebrew](https://brew.sh) 和 [我們的 formula](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **驗證二進位檔案的真實性**
>
> 你可以執行以下命令來驗證安裝的二進位檔案是否由我們建置，該命令會檢查憑證的團隊是否為 `U6LC622NKF`:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTP 代理伺服器 {#http-proxy}

如果你的網路透過 HTTP 代理伺服器路由出站流量，請參閱 <.localized_link href="/guides/integrations/http-proxy">HTTP 代理伺服器指南</.localized_link>.

## 後續步驟 {#next-steps}

- 請依照 <.localized_link href="/guides/get-started">入門指南</.localized_link> 將你的專案連線至 Tuist。
- 探索 [Tuist 為工程團隊與 AI 編碼代理提供的建置基礎設施](https://tuist.dev) ，以了解更廣泛的產品背景。
