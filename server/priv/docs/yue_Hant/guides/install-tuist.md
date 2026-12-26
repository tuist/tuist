---
{
  "title": "安裝 Tuist",
  "titleTemplate": ":title · 指南 · Tuist",
  "description": "喺 macOS 或 Linux 上用 mise 或 Homebrew 安裝 Tuist 命令列介面，並為團隊同持續整合鎖定版本。"
}
---
# 安裝 Tuist {#install-tuist}

Tuist 命令列介面運行於 **macOS** 同 **Linux** ，並將你嘅 Xcode、生成嘅、Gradle、Bazel 同 Rust 專案連接到 Tuist 嘅快取、洞察同 runner 基礎設施。雖然你可以從 [原始碼](https://github.com/tuist/tuist) 構建 Tuist，但我哋建議使用以下其中一種安裝方法，以確保安裝有效同可驗證。Elixir 專案改用 `tuist_ex` Hex 套件，唔需要 CLI。

## Mise {#recommended-mise}

> [!NOTE]
> 如果你未安裝 Mise，請先參考 [入門指南](https://mise.jdx.dev/getting-started.html) 。如果你係需要確保唔同環境中工具版本確定嘅團隊或組織，Mise 係 [Homebrew](https://brew.sh)  嘅推薦替代方案。


唔似 Homebrew 呢類全域安裝同啟用單一版本工具嘅工具， **Mise 可以鎖定版本** ，無論係全域定係限定喺某個專案。運行 `mise use` 嚟安裝同啟用 Tuist：

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

如果你 clone 咗一個已經喺 `mise.toml` 鎖定咗 Tuist 版本嘅專案，運行 `mise install` 嚟安裝佢。

> [!TIP]
> `tuist@latest` 會解析為最新嘅 **穩定** 版本。Tuist 亦會發布預發布 canary 同 release candidate 構建；呢啲係可選嘅，唔會俾 `latest` 解析。請參閱 <.localized_link href="/cli/release/channels">Release channels</.localized_link> 了解如何鎖定你可以信任嘅穩定版本線，以及如何選擇加入預發布版本。

<details>
<summary>Linux support</summary>

喺 Linux 上，Tuist 只能透過 Mise 使用。依賴 Xcode 嘅命令（例如 `tuist generate`）喺 Linux 上唔可用，但跨平台命令如 `tuist inspect bundle` 可以如常運作。

</details>


## Homebrew（僅限 macOS） {#recommended-homebrew}

你可以使用 [Homebrew](https://brew.sh) 同 [我哋嘅 formulas 安裝 Tuist](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **驗證二進位檔嘅真實性**
>
> 你可以運行以下命令嚟驗證安裝嘅二進位檔係由我哋構建，該命令會檢查憑證嘅團隊係咪 `U6LC622NKF`:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTP proxy {#http-proxy}

如果你嘅網絡透過 HTTP proxy 路由出站流量，請參閱 <.localized_link href="/guides/integrations/http-proxy">HTTP proxy 指南</.localized_link>.

## 下一步 {#next-steps}

- 請按照 <.localized_link href="/guides/get-started">入門指南</.localized_link> 將你嘅專案連接到 Tuist。
- 探索 [Tuist 為工程團隊同編碼代理提供嘅構建基礎設施](https://tuist.dev) ，了解更廣泛嘅產品背景。
