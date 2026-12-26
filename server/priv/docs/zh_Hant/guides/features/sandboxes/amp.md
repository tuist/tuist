---
{
  "title": "Amp",
  "titleTemplate": ":title · Sandboxes · 功能 · 指南 · Tuist",
  "description": "在 Tuist Sandboxes（Linux 或 macOS）上執行 Amp 工作區的 orb，或透過 Tuist Mac 外掛程式為任何 Amp 執行緒提供 Mac 以進行 Xcode 建置。"
}
---
# Amp {#amp}

[Amp](https://ampcode.com) 會將每個執行緒的工具執行於 [orb](https://ampcode.com/docs/orbs)，即簽出該執行緒儲存庫的機器。Tuist 可作為您 Amp 工作區的 [自行託管的 orb 提供者](https://ampcode.com/docs/orbs/self-hosted)：選擇它的每個執行緒都會在自己的 Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> 中執行，支援 Linux 或 macOS。您無需自行執行或託管任何內容。

若要讓執行緒保留在目前的 orb 上，且僅在 Mac 上建置、測試與執行 Apple 平台程式碼，請使用 [Tuist Mac 外掛程式](#remote-mac) 來替代。

## 連接 Amp {#connect}

您必須同時是 Amp 工作區與 Tuist 帳號的管理員。

1. 在 Amp 中，開啟您工作區的 **設定 → Orbs**, ，點擊 **新增 Orb 提供者**, 並命名，例如 `tuist`。成員會透過此名稱選擇提供者。請複製 `aop_live_…` 權杖；Amp 只會顯示一次。
2. 在提供者的 **編輯** 對話框中，新增您想提供的 **Orb 類型** 並選擇預設值。Linux 類型符合 [Amp 自身 orb](https://ampcode.com/docs/orbs/sizes-and-costs)的記憶體。每個執行個體保證每 GiB 記憶體擁有四分之一個 vCPU，並在機器有空閒核心時突增至 16 個 vCPU（請參閱<.localized_link href="/guides/features/sandboxes#guaranteed-cpu">Guaranteed CPU</.localized_link>):

   | 類型 | 規格 |
   | --- | --- |
   | `linux` | Linux、8 GiB RAM、2 個保證 vCPU |
   | `linux-tiny` | Linux、2 GiB RAM、0.5 個保證 vCPU |
   | `linux-small` | Linux、4 GiB RAM、1 個保證 vCPU |
   | `linux-medium` | 與 `linux` 相同 |
   | `linux-large` | Linux、16 GiB RAM、4 個保證 vCPU |
   | `linux-xxlarge` | Linux、32 GiB RAM、8 個保證 vCPU |
   | `linux-3xlarge` | Linux, 44 GiB RAM, 11 個保證 vCPU |
   | `macos` | 搭載預設 Xcode 的 macOS, 8 vCPU, 8 GiB RAM |
   | `macos-xcode-<version>` | 搭載該 Xcode 的 macOS [Xcode](#xcode), 8 vCPU, 8 GiB RAM |

   Linux 類型的工作區為 10 GB,macOS 類型則為 30 GB。

3. 在 Tuist 中,開啟 **沙盒** 在帳戶儀表板中,點擊 **連線** Amp 卡片上的按鈕,並貼上權杖。

卡片會顯示 **已連線** ,表示 Tuist 正在提供該提供者服務。一個 Tuist 帳戶只能提供一個提供者服務。任何能在 Amp 中使用該提供者的人,其執行的 orb 都會在已連線的 Tuist 帳戶上執行並計費。若要停止,請點擊 **中斷連線** 卡片上的按鈕,或在 Amp 中關閉該提供者。

## 啟動對話串 {#start-a-thread}

在 Amp 的新對話串編輯器中,點擊 **Orb**, 選擇位於 **自託管**, 下的提供者並選擇類型,例如需要少於 `linux` 資源的儲存庫可選擇 `linux-small`,需要更多資源則選擇 `linux-large`。從 Amp CLI:

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos
```

對話串會永久保留其 orb 類型。若未指定類型,則會使用提供者的預設值。若要為每個新對話串使用同一類型,請在下列選項中選擇提供者及其類型: **預設 Orb** 於 Amp 的 **設定 → Orbs**.

### 選擇 Xcode {#xcode}

`macos` 會執行預設的 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>。若要使用其他版本,請新增以該版本命名的 orb 類型,並將點替換為連字號:`macos-xcode-26-1-1` 會執行 Xcode 26.1.1,`macos-xcode-27-0` 會執行 Xcode 27.0。為儲存庫固定的每個 Xcode 版本新增一個類型,並像其他類型一樣在每個對話串中選擇:

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos-xcode-26-1-1
```

若 orb 類型對應的 Xcode 版本 Tuist 已不再提供,則在新 orb 啟動時會失敗。但若 Tuist 已在該類型上啟動了 orb,即使 Tuist 停止提供該 Xcode 版本,該 orb 仍會繼續恢復執行。

Amp 會複製儲存庫、執行你的 `.agents/setup` 指令碼並設定 Git 憑證,這與每個 orb 的處理方式相同。每個 orb 也可以讀取你帳戶的 Tuist <.localized_link href="/guides/features/cache">快取</.localized_link>.

## 暫停與保留 {#retention}

當對話串閒置時,Amp 會暫停其 orb。下一則訊息會將其恢復,且檔案完整無缺。

- **Linux:** 執行中的程序在暫停後仍會保留。暫停時間過長的 orb 會移至封存儲存空間，並在下一則訊息時恢復，通常會連同其記憶體與執行中的程序一併恢復。恢復時會先下載儲存的記憶體，因此可能需要數十秒。Linux orb 會保留其檔案，直到 Amp 刪除該執行緒的 orb。
- **macOS:** 暫停或處於錯誤狀態達 7 天的 orb 會被刪除。對話串的下一則訊息會啟動全新的 orb,並由 Amp 再次執行 `.agents/setup`。機器上的第一個 macOS orb 會安裝 Amp CLI,因此啟動時間可能長達兩分鐘。

若 orb 保持閒置且未被 Amp 暫停(例如未收到暫停指令),則在十分鐘後會被暫停,且幾乎不使用 CPU。

## 從任何 Amp 執行緒使用 Mac sidecar {#remote-mac}

Tuist Mac 外掛程式可為 Amp 對話串提供包含 Xcode、iOS 模擬器和 Homebrew 的 macOS 沙盒,同時對話串會繼續在原處執行,例如在 Amp 自身的 Linux orb 上執行。向 Amp 指派工作,它會在需要時啟動 Mac:

> 在設定畫面新增深色模式切換按鈕,在 iOS 模擬器中執行應用程式,並顯示螢幕截圖。

Amp 會在其執行的位置持續編輯程式碼。在 Mac 上執行每個指令前，外掛程式會執行 `tuist sandbox sync`，複製 Git 未忽略的檔案（無論是否已提交），之後則僅複製變更的檔案。建置產物與 Mac 建立的其他被忽略檔案會保留在原處，確保建置保持增量更新。此外掛程式新增了這些工具，以及一個 `remote-mac` 技能，用來指示 Amp 何時及如何使用它們：

| 工具 | 功能說明 |
| --- | --- |
| `tuist_mac_start` | 建立或重複使用該執行緒的 Mac，並進行同步 |
| `tuist_mac_shell` | 同步後，在 Mac 上執行指令 |
| `tuist_mac_screenshot` | 在執行緒中顯示模擬器或畫面 |
| `tuist_mac_download` | 將檔案複製回來，例如建置完成的 `.app` |
| `tuist_mac_stop` | 刪除該執行緒的 Mac |

Mac 內建 Tuist CLI，當專案透過 mise 鎖定特定版本時，會執行該專案的版本；`tuist_mac_shell` 會將 mise 的 shims 置於 `PATH` 最前端。在 Tuist 4.218.0 或更新版本中，Mac 上的每個指令都會<.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">獨立登入你帳戶的快取</.localized_link>；若使用 4.215.0 至 4.217.x 版本，Amp 會先執行 `tuist auth login`。

一個執行緒使用一台 Mac。Amp 會將儲存庫鎖定的 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> 版本（如 `.xcode-version` 中所指定）傳遞給 `tuist_mac_start`，或者你也可以直接要求使用特定版本（「使用 Xcode 26.1.1」）；若未指定，Mac 將執行儲存庫<.localized_link href="/guides/features/sandboxes#repository-toolchain">在 `tuist.toml` 中鎖定的</.localized_link> Xcode 與 macOS 版本，若無則使用預設版本。Mac 會保留其 Xcode 環境，因此切換版本意味著停止當前 Mac 並啟動另一台。當 Mac 處於閒置狀態時，Tuist 會將其暫停，後續指令則會將其恢復執行。任務完成後，Amp 會將其刪除；若 Mac 被遺留，在暫停 30 天後也會被刪除。Mac 會像其他沙箱一樣計入你的 Tuist 帳戶。

### 設定步驟 {#remote-mac-setup}

1. **安裝外掛程式。** 它只是一個檔案， [`tuist-mac.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-mac.ts)。若要讓 Amp 工作區中的所有成員都能使用，工作區管理員可以在執行緒中向 Amp 提出請求：

   > 將 https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-mac.ts 新增到我們的工作區外掛程式。

   Amp 會將其提交至工作區的 [外掛程式儲存庫](https://ampcode.com/docs/customize/global-plugins-and-skills) ，並在推送前詢問確認。若只想為自己安裝，可改為請求「my personal plugins」，或將檔案儲存為儲存庫中的 `.amp/plugins/tuist-mac.ts` 以僅在該處使用。此外掛程式是一份副本：若要更新，請要求 Amp 以相同 URL 的最新版本取代它。
2. **安裝 Tuist CLI** 於 Amp 執行處。在 orbs 上，將其新增至儲存庫的 [`.agents/setup`](https://ampcode.com/docs/orbs/customizing) 腳本中，例如 `mise use -g tuist@latest`，或 `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. **讓 CLI 使用你帳戶的沙箱。** 在 orbs 上，請按照<.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link>中的說明，將你的 Amp 工作區連線至 Tuist 帳戶。Orbs 隨後會自動登入並取得沙箱存取權。在其他環境（例如 Linux 機器上的 Amp CLI），請以帳戶成員身分執行 `tuist auth login`，或將 `TUIST_MAC_TOKEN` 設定為具有 `account:sandboxes:write` 權限範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳戶權杖</.localized_link>，並加上 `ci` 以便 Mac 使用快取。外掛程式會將 `TUIST_MAC_TOKEN` 傳遞給 CLI 以取代 `TUIST_TOKEN`，因此若你的 orbs 已有不具該權限範圍的 `TUIST_TOKEN`，也請一併設定。
4. **指定要使用的帳戶**, 如果儲存庫沒有包含 `project = "<account>/<project>"` 的 `tuist.toml`。在 Linux 上，CLI 無法從 `Tuist.swift` 讀取帳戶。請在 Amp 專案的環境變數中，將 `TUIST_MAC_ACCOUNT` 設定為你的帳戶代號。若未設定，Amp 會將 `Tuist.swift` 的 `fullHandle` 中的帳戶傳遞給 `tuist_mac_start`.

CLI 僅透過 `tuist.dev` 連線至 Mac，因此限制網路存取的環境只需允許該網域。若要使用不在 `PATH` 中的 CLI，請將 `TUIST_MAC_CLI` 設定為其路徑。

不支援 Amp 外掛程式的代理程式，例如 Claude Code 或 Cursor，可以透過 Tuist MCP 伺服器和 CLI 執行相同操作，詳情請參閱<.localized_link href="/guides/features/sandboxes#coding-agents">程式碼代理程式的 Mac sidecar</.localized_link>.

### 使用 Tuist Mac 取代 Amp 的 macOS Satellites {#remote-mac-satellites}

Amp 也有自己的雲端 Mac， [macOS Satellites](https://ampcode.com/docs/orbs/mac)，目前為加入等候名單的工作區提供 Beta 版。當執行緒可以同時啟動兩者時，Amp 的內建指令會將 macOS 工作傳送至其 satellites，因此極少會選擇使用此外掛程式。若要讓執行緒使用 Tuist Mac，請執行以下其中一項操作：

- **為自己關閉 macOS Satellites。** 每位成員可在以下位置關閉： **Mac Satellites** 於 Amp 的 [設定 → 實驗性功能](https://ampcode.com/settings/experimental-features).
- **為工作區關閉。** 當工作區的 orbs [在 Tuist 上執行時](#connect)，工作區管理員可以設定 **Orb 執行位置** 至 **僅限自架** 在 Amp 的工作區設定中，位於 **Orbs**. 這樣一來，Agent 將無法啟動 Amp 託管的 Satellite，但成員也無法使用 Amp 內建的 Orb，因此請僅在所有執行緒都於您自己的 Orb 提供者上執行時才這麼做。
- **要求使用 Tuist Mac。** 在提示詞或 Amp 工作區設定中的工作區 Agent 指引中新增「請使用 `tuist_mac_*` 工具處理 macOS 工作，而非使用 macOS Satellite。」，以確保每個執行緒都遵循此設定。
