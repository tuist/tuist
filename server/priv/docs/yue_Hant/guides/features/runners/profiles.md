---
{
  "title": "配置",
  "titleTemplate": ":title · Runners · 功能 · 指南 · Tuist",
  "description": "Runner 配置係帶有名稱嘅機器規格，你可以透過 runs-on 引用，為 Tuist Runners 選擇平台、規格大小、Ubuntu 版本或 Xcode 版本。"
}
---
# 設定檔 {#profiles}

一個 **設定檔** 係帳戶層級、預先命名嘅機器規格。你可以喺 workflow 嘅 `runs-on` 入面引用佢，Tuist 會將工作路由到相符嘅 runner。設定檔將基礎設施選擇（平台、大小、Ubuntu 版本或 Xcode 版本）集中管理，而唔係分散喺每個 workflow 檔案入面，並為你提供一個穩定嘅標籤俾 CI 使用。

```yaml
jobs:
  build:
    runs-on: tuist-macos
```

標籤係設定檔名稱加上 `tuist-` 前綴。名為 `macos` 嘅設定檔對應 `runs-on: tuist-macos`；名為 `linux-large` 嘅設定檔對應 `runs-on: tuist-linux-large`。配對時唔區分大小寫。

## 預設設定檔 {#default-profiles}

每個啟用 Runners 嘅帳戶都會預設兩個設定檔，等你唔使任何配置就可以使用 fleet：

{{runner_default_profiles_table}}

兩者都指向各自平台嘅預設<.localized_link href="/guides/features/runners/profiles#machine-shapes">規格</.localized_link>。佢哋係 **受保護**, ，所以無法刪除，而且你 workflow 依賴嘅標籤永遠會正確解析。你仍然可以更改佢哋嘅規格或 Xcode 版本，亦可以為其他大小或 Xcode 版本建立額外嘅設定檔。

## 機器規格 {#machine-shapes}

Runners 可用於 macOS（Apple 矽晶，喺 Mac fleet 上虛擬化）同 Linux。每個設定檔會固定下方目錄中嘅一個機器規格，即一對 `(vCPUs, memory)`。

### Linux {#linux}

{{runner_linux_shapes_table}}

Linux 設定檔亦會選擇 **Ubuntu 版本**, ，就好似 macOS 設定檔選擇 Xcode 版本咁：

- **Ubuntu 24.04** (`ubuntu-24.04`），新設定檔嘅預設值。
- **Ubuntu 22.04** (`ubuntu-22.04`），適用於仲需要佢嘅 workflow。GitHub 已經淘汰咗 22.04 hosted image，並會喺 2027 年 4 月 17 日移除佢；請計劃喺嗰時之前遷移。

設定檔會保持喺你選擇嘅版本，直到你更改佢，所以更新嘅預設值永遠唔會自動將你嘅工作移到另一個 OS。喺 24.04 建構嘅二進制檔需要較新嘅 glibc (2.39)，可能無法喺較舊嘅系統上執行，而且佢嘅系統 Python 會拒絕喺虛擬環境外進行 `pip install` (PEP 668)。Runner 會設定 `ImageOS` (`ubuntu24` 或 `ubuntu22`），同 GitHub-hosted runners 一樣，等 setup actions 可以為正確嘅版本選擇建構。

每個 Linux 設定檔都支援透過 `/dev/kvm` 使用<.localized_link href="/guides/features/runners/android-emulators">硬件加速嘅 Android 模擬器</.localized_link>。無需獨立嘅 KVM 設定檔。

### macOS {#macos}

{{runner_macos_shapes_table}}

8 vCPU / 24 GB macOS 規格運行喺 9 vCPU / 24 GB 虛擬機上，相當於 18 核心 M5 Pro 嘅一半。Profile、runner 名稱、並行限制同計費依然標示為 8 vCPU / 24 GB，收費亦維持不變。

較大嘅 macOS 規格喺 fleet 中只有較少機器運行，所以要求使用佢嘅工作可能要比使用較小規格嘅相同工作等待更耐先可以開始。當工作受 CPU 限制時，請選擇較大嘅規格，其他情況則保持預設規格。如果你唔確定，可以喺兩者上運行工作，然後喺 dashboard 比較所需時間。

macOS 設定檔亦會固定 **Xcode 版本**. 該版本會選擇預先安裝咗該 Xcode 嘅 runner image，所以工作開始時 toolchain 已經就位。請參閱<.localized_link href="/guides/features/runners/images">Images</.localized_link>了解每個 image 包含嘅其他內容。目前支援嘅版本：

{{runner_macos_xcode_versions}}

> [!NOTE]
> 目錄會隨住我哋新增硬件同 Xcode 版本而更新。「 **新增設定檔** 」dashboard 入面嘅表單同 `tuist runner profile catalog` 永遠會顯示你帳戶目前可用嘅規格、Xcode 版本同 Ubuntu 版本，所以請以佢哋為準。

macOS runner 嘅名稱會顯示佢運行嘅 macOS 版本、設定檔嘅 Xcode 版本同規格，例如 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-1a2b3c4d5e6f`。該名稱會出現喺工作嘅 **設定工作** 步驟（喺 GitHub 上）同 Tuist dashboard 嘅工作詳情入面。

## 建立設定檔 {#creating-a-profile}

1. 開啟 **Runners → 設定檔** 帳戶儀表板中的部分。
2. 選擇 **新增設定檔**.
3. 為其命名、選擇平台並選取規格。若使用 Linux，請同時選擇 Ubuntu 版本；若使用 macOS，請選擇 Xcode 版本。
4. 儲存後，即可於 workflow 中使用 `runs-on: tuist-<name>` 來引用。.

你亦可透過命令列管理設定檔。建立、修改及刪除設定檔需要帳戶管理權限（如同在儀表板中操作），或具備 `account:runners:write` 權限範圍的帳戶 token：

```bash
tuist runner profile catalog
tuist runner profile create linux-large --platform linux --vcpus 8 --memory-gb 32
tuist runner profile update linux-large --vcpus 16 --memory-gb 32
tuist runner profile delete linux-large --yes
```

Agents 亦可透過 <.localized_link href="/guides/features/agentic-coding/mcp">MCP server</.localized_link> 執行相同操作。.

例如，名為 `linux-large` 且採用 8 vCPU / 32 GB 規格的設定檔：

```yaml
jobs:
  integration-tests:
    runs-on: tuist-linux-large
```

或是名為 `xcode-26-4` 並鎖定至 Xcode `26.4.1` 的 macOS 設定檔，讓 job 可在較舊的 toolchain 上執行，同時你預設的 `macos` 設定檔則追蹤最新版本：

```yaml
jobs:
  build-legacy:
    runs-on: tuist-xcode-26-4
```
