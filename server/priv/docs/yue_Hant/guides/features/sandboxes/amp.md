---
{
  "title": "Amp",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 沙盒（Linux 或 macOS）上運行你 Amp workspace 嘅 orbs，或者用 Tuist Mac 插件為任何 Amp thread 配備 Mac 嚟進行 Xcode 構建。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) 會將每個 thread 嘅工具運行喺 [orb](https://ampcode.com/docs/orbs)，即係一部已 checkout 該 thread repository 嘅機器。Tuist 可以作為你 Amp workspace 嘅 [自託管 orb 提供者](https://ampcode.com/docs/orbs/self-hosted)：每個選用佢嘅 thread 都會喺自己嘅 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>（Linux 或 macOS）中運行。你唔使自己運行或託管任何嘢。

如果想保持 thread 使用現有嘅 orbs，並只喺 Mac 上構建、測試同運行 Apple 平台代碼，請改用 [Tuist Mac 插件](#remote-mac) 。

## 連接 Amp {#connect}

你必須同時係 Amp workspace 同 Tuist 帳戶嘅管理員。

1. 喺 Amp 入面，開啟你 workspace 嘅 **Settings → Orbs**, 點擊 **Add Orb Provider**, 並命名，例如 `tuist`。成員會透過呢個名稱選擇提供者。複製 `aop_live_…` token；Amp 只會顯示一次。
2. 喺提供者嘅 **Edit** 對話框入面，新增你想要提供嘅 **Orb types** 並選擇預設值。Linux 類型嘅記憶體配額與 [Amp 自身嘅 orbs](https://ampcode.com/docs/orbs/sizes-and-costs)相同。每個類型保證每 GiB 記憶體有四分之一個 vCPU，並喺機器有空閒核心時突增至 16 個 vCPU（請參閱 <.localized_link href="/guides/features/sandboxes#guaranteed-cpu">Guaranteed CPU</.localized_link>):

   | Type | Shape |
   | --- | --- |
   | `linux` | Linux、8 GiB RAM、2 個保證 vCPU |
   | `linux-tiny` | Linux、2 GiB RAM、0.5 個保證 vCPU |
   | `linux-small` | Linux、4 GiB RAM、1 個保證 vCPU |
   | `linux-medium` | 同 `linux` 一樣 |
   | `linux-large` | Linux、16 GiB RAM、4 個保證 vCPU |
   | `linux-xxlarge` | Linux、32 GiB RAM、8 個保證 vCPU |
   | `linux-3xlarge` | Linux、44 GiB RAM、11 個保證 vCPU |
   | `macos` | 預設 Xcode 嘅 macOS、8 個 vCPU、8 GiB RAM |
   | `macos-xcode-<version>` | 配備嗰個 Xcode 嘅 macOS [Xcode](#xcode)、8 個 vCPU、8 GiB RAM |

   Linux 類型有 10 GB 工作區，macOS 類型就有 30 GB。

3. 喺 Tuist 入面，打開 **Sandboxes** 喺你帳戶嘅儀表板入面，撳 **連接** Amp 卡片上嘅，然後貼上 token。

卡片會顯示 **已連接** 當 Tuist 開始提供該 provider 時。一個 Tuist 帳戶只能提供一個 provider。任何可以喺 Amp 使用該 provider 嘅人，都會喺已連接嘅 Tuist 帳戶上執行 orb 並由該帳戶扣費。要停止嘅話，請撳 **中斷連接** 卡片上嘅，或者喺 Amp 入面關閉 provider。

## 開始 thread {#start-a-thread}

喺 Amp 嘅新 thread 編輯器入面，撳 **Orb**, 喺 **Self-Hosted**, 然後選擇類型，例如需要少於 `linux` 的儲存庫可選 `linux-small`，或需要更多資源的則選 `linux-large`。透過 Amp CLI：

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos
```

Thread 會終生保留其 orb 類型。如果冇指定類型，就會使用 provider 嘅預設值。要為每個新 thread 使用同一類型，請喺 **Default Orb** 入面關閉，位置係 Amp 嘅 **Settings → Orbs**.

### 選擇 Xcode {#xcode}

`macos` 會執行預設嘅 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>。如果要執行其他版本，請新增一個以該版本命名嘅 orb 類型，並將點替換為橫線：`macos-xcode-26-1-1` 會執行 Xcode 26.1.1，`macos-xcode-27-0` 會執行 Xcode 27.0。為每個 repo 固定嘅 Xcode 版本新增一個類型，並喺每個 thread 入面好似其他類型咁選擇：

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos-xcode-26-1-1
```

如果 Tuist 冇提供某個 Xcode 版本嘅類型，喺新 orb 啟動時會失敗。但如果 Tuist 已經喺該類型上啟動咗 orb，即使 Tuist 停止提供該 Xcode 版本，該 orb 仍會繼續恢復執行。

Amp 會複製 repo，執行你嘅 `.agents/setup` 腳本並設定 Git 憑證，同每個 orb 嘅做法一樣。每個 orb 都可以讀取你帳戶嘅 Tuist <.localized_link href="/guides/features/cache">快取</.localized_link>.

## 暫停同保留 {#retention}

當 thread 閒置時，Amp 會暫停其 orb。下一則訊息會恢復它，並保留所有檔案。

- **Linux：** 運行中嘅程序喺暫停後仍然存續。暫停咗好耐嘅 orb 會移至封存儲存，並喺收到下一則訊息時還原，通常會連同其記憶體同運行中嘅程序一併恢復。還原過程會先下載已儲存嘅記憶體，因此可能要花數十秒。Linux orb 會保留其檔案，直至 Amp 刪除該對話串嘅 orb。
- **macOS：** 暫停或處於錯誤狀態達 7 日嘅 orb 會被刪除。該 thread 嘅下一則訊息會啟動一個全新嘅 orb，Amp 會再次執行 `.agents/setup`。機器上首個 macOS orb 會安裝 Amp CLI，因此啟動可能需要最多兩分鐘。

如果 orb 保持閒置而 Amp 冇暫停它（例如因為暫停指令從未送達），喺十分鐘後會以幾乎唔使用 CPU 嘅方式暫停。

## 從任何 Amp thread 使用 Mac sidecar {#remote-mac}

Tuist Mac 插件會為 Amp thread 提供一個配備 Xcode、iOS 模擬器同 Homebrew 嘅 macOS 沙盒，同時 thread 會繼續喺原位執行，例如喺 Amp 自己嘅其中一個 Linux orb 上。你只需要向 Amp 提出工作需求，它就會喺需要時啟動 Mac：

> 喺設定畫面加入深色模式切換，喺 iOS 模擬器入面執行 app，然後顯示截圖畀我睇。

Amp 會喺運行環境入面持續編輯代碼。每次喺 Mac 執行指令前，外掛程式會執行 `tuist sandbox sync`，複製 Git 冇忽略嘅檔案（無論有冇 commit），之後就只複製有改動嘅檔案。Mac 產生嘅構建產物同其他被忽略嘅檔案會留喺度，令構建保持增量。外掛程式加入咗呢啲工具，仲有個 `remote-mac` 技能，教 Amp 幾時同點樣使用佢哋：

| 工具 | 功能 |
| --- | --- |
| `tuist_mac_start` | 建立或重用對話嘅 Mac，並同步 |
| `tuist_mac_shell` | 同步後喺 Mac 執行指令 |
| `tuist_mac_screenshot` | 喺對話入面顯示模擬器或畫面 |
| `tuist_mac_download` | 複製檔案返嚟，例如構建好嘅 `.app` |
| `tuist_mac_stop` | 刪除對話嘅 Mac |

Mac 裝有 Tuist CLI，如果專案透過 mise 固定咗版本，就會運行該版本；`tuist_mac_shell` 會將 mise 嘅 shims 放喺 `PATH` 最前。喺 Tuist 4.218.0 或更新版本，Mac 上嘅每個指令都會<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">獨立登入你帳戶嘅快取</.localized_link>；如果用 4.215.0 至 4.217.x 版本，Amp 會先執行 `tuist auth login`。

每個線程使用一部 Mac。Amp 會將儲存庫固定的 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> 版本（例如 `.xcode-version` 中的設定）或你指定的版本（如「使用 Xcode 26.1.1」）傳給 `tuist_mac_start`；若無指定，Mac 會執行儲存庫在 <.localized_link href="/guides/features/sandboxes#repository-toolchain">`tuist.toml` 中固定的 Xcode 與 macOS 版本</.localized_link>，否則使用預設值。Mac 會保留其 Xcode，因此切換版本代表要停止當前 Mac 並啟動另一部。Mac 閒置時 Tuist 會將其暫停，下一個指令會將其恢復。任務完成後 Amp 會將其刪除；遺留的 Mac 在暫停 30 天後也會被刪除。Mac 會同其他沙盒一樣，計入你的 Tuist 帳戶配額。

### 設定 {#remote-mac-setup}

1. **安裝外掛程式。** 佢只係一個檔案， [`tuist-mac.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-mac.ts)。要令你 Amp workspace 嘅所有人都用到，workspace 管理員可以喺對話入面叫 Amp：

   > 將 https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-mac.ts 加入我哋嘅 workspace 外掛程式。

   Amp 會將佢 commit 到 workspace 嘅 [外掛程式 repo](https://ampcode.com/docs/customize/global-plugins-and-skills) 並喺 push 之前詢問。如果只想自己用，可以改叫「my personal plugins」，或者將檔案儲存為 repo 入面嘅 `.amp/plugins/tuist-mac.ts` 以便只喺該處使用。外掛程式係一份副本：要更新嘅話，叫 Amp 用同一個 URL 嘅最新版本取代佢。
2. **安裝 Tuist CLI** 喺 Amp 運行嘅地方。喺 orbs 上，將佢加入 repo 嘅 [`.agents/setup`](https://ampcode.com/docs/orbs/customizing) script，例如 `mise use -g tuist@latest`，或 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. **讓 CLI 使用你帳戶嘅 sandbox。** 喺 orbs 上，按照<.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link>嘅說明，將你嘅 Amp workspace 連接到你嘅 Tuist 帳戶。Orbs 之後會自動登入並存取 sandbox。喺其他地方（例如 Linux 機器上嘅 Amp CLI），以帳戶成員身份執行 `tuist auth login`，或將 `TUIST_MAC_TOKEN` 設為具有 `account:sandboxes:write` 權限嘅<.localized_link href="/guides/server/authentication#account-tokens">帳戶 token</.localized_link>，並加上 `ci` 讓 Mac 使用快取。外掛程式會將 `TUIST_MAC_TOKEN` 傳俾 CLI 代替 `TUIST_TOKEN`，所以如果你嘅 orbs 已經有冇該權限嘅 `TUIST_TOKEN`，都要設定呢個。
4. **指定使用邊個帳戶**, 如果 repo 冇包含 `project = "<account>/<project>"` 嘅 `tuist.toml`。喺 Linux 上，CLI 無法從 `Tuist.swift` 讀取帳戶。喺你 Amp 專案嘅環境變數中，將 `TUIST_MAC_ACCOUNT` 設為你嘅帳戶 handle。如果冇設定，Amp 會將 `Tuist.swift` 嘅 `fullHandle` 中嘅帳戶傳俾 `tuist_mac_start`.

CLI 只能透過 `tuist.dev` 連接 Mac，所以限制網絡存取嘅環境只需允許該域名。要使用唔喺 `PATH` 入面嘅 CLI，請將 `TUIST_MAC_CLI` 設為佢嘅路徑。

唔支援 Amp plugins 嘅 agents，例如 Claude Code 或 Cursor，都可以透過 Tuist MCP server 同 CLI 實現同樣功能，詳情請參閱<.localized_link href="/guides/features/sandboxes#coding-agents">Coding agents 嘅 Mac sidecar</.localized_link>.

### 使用 Tuist Mac 代替 Amp 嘅 macOS Satellites {#remote-mac-satellites}

Amp 都有自己嘅雲端 Mac， [macOS Satellites](https://ampcode.com/docs/orbs/mac)，目前喺加入候補名單嘅 workspace 進行 beta 測試。當對話可以同時啟動兩者時，Amp 嘅內置指令會將 macOS 工作發送到佢嘅 satellites，所以好少會揀外掛程式。要讓對話使用 Tuist Mac，請執行以下其中一項：

- **為自己關閉 macOS Satellites。** 每個成員可以喺 **Mac Satellites** 入面關閉，位置係 Amp 嘅 [Settings → Experimental Features](https://ampcode.com/settings/experimental-features).
- **為 workspace 關閉。** 當你 workspace 嘅 orbs [喺 Tuist 上運行](#connect)，workspace 管理員可以設定 **Orbs 運行位置** 到 **僅限自託管** 喺 Amp 工作區設定入面，位於 **Orbs**. Agents 就無法啟動 Amp 託管嘅 Satellites，但成員亦無法使用 Amp 內建嘅 Orbs，所以只有當所有 threads 都喺你自己嘅 orb providers 運行時先好咁做。
- **要求使用 Tuist Macs** 喺 prompt 或 Amp 工作區設定嘅 agent guidance 加入「使用 `tuist_mac_*` 工具處理 macOS 工作，而唔係 macOS Satellites。」，確保每個 thread 都遵循。
