---
{
  "title": "配置檔",
  "titleTemplate": ":title · 執行器 · 功能 · 指南 · Tuist",
  "description": "執行器配置檔是具名的機器規格，你可以透過 runs-on 來參考它們，以便為 Tuist 執行器選擇平台、大小、Ubuntu 版本或 Xcode 版本。"
}
---
# 配置檔 {#profiles}

一個 **配置檔** 是帳戶層級的具名機器規格。你可以透過 workflow 的 `runs-on` 來參考它，Tuist 會將工作路由到相符的執行器。配置檔將基礎設施選擇（平台、大小、Ubuntu 版本或 Xcode 版本）集中在一處，而不是分散在每個 workflow 檔案中，並為你提供一個穩定的標籤來指向 CI。

```yaml
jobs:
  build:
    runs-on: tuist-macos
```

標籤是帶有 `tuist-` 前綴的配置檔名稱。名為 `macos` 的配置檔對應 `runs-on: tuist-macos`；名為 `linux-large` 的配置檔對應 `runs-on: tuist-linux-large`。比對時不區分大小寫。

## 預設配置檔 {#default-profiles}

每個啟用執行器功能的帳戶預設都有兩個配置檔，讓你無需進行任何設定即可使用執行器叢集：

{{runner_default_profiles_table}}

兩者都指向其平台的預設<.localized_link href="/guides/features/runners/profiles#machine-shapes">規格</.localized_link>。它們是 **受保護的**, ，因此無法刪除，且你的 workflow 所依賴的標籤始終能正確解析。你仍然可以變更它們的規格或 Xcode 版本，也可以為其他大小或 Xcode 版本建立額外的配置檔。

## 機器規格 {#machine-shapes}

執行器可用於 macOS（Apple 矽晶，在 Mac 叢集上虛擬化）和 Linux。每個配置檔會固定下方目錄中的一種機器規格，即一組 `(vCPUs, memory)` 配對。

### Linux {#linux}

{{runner_linux_shapes_table}}

Linux 配置檔也會選擇一個 **Ubuntu 版本**, ，就像 macOS 配置檔選擇 Xcode 版本一樣：

- **Ubuntu 24.04** (`ubuntu-24.04`），新配置檔的預設值。
- **Ubuntu 22.04** (`ubuntu-22.04`），適用於仍需要它的 workflow。GitHub 已棄用其 22.04 託管映像檔，並將於 2027 年 4 月 17 日移除它；請計畫在此之前遷移。

配置檔會保持在你選擇的版本，直到你變更它為止，因此較新的預設值絕不會自動將你的工作移至其他作業系統。在 24.04 上建置的二進位檔需要較新的 glibc (2.39)，可能無法在較舊的系統上執行，且其系統 Python 會拒絕在虛擬環境外執行 `pip install` (PEP 668)。執行器會設定 `ImageOS` (`ubuntu24` 或 `ubuntu22`），如同 GitHub 託管的執行器一樣，因此設定動作會為正確的版本選擇建置。

所有 Linux 設定檔皆透過 `/dev/kvm` 支援<.localized_link href="/guides/features/runners/android-emulators">硬體加速的 Android 模擬器</.localized_link>，無需使用獨立的 KVM 設定檔。

### macOS {#macos}

{{runner_macos_shapes_table}}

8 vCPU / 24 GB 的 macOS 機器規格在 9 vCPU / 24 GB 的虛擬機器上執行，即 18 核心 M5 Pro 的一半。設定檔、Runner 名稱、並行限制與計費仍將其標示為 8 vCPU / 24 GB，且費用不變。

較大的 macOS 規格在叢集中運行的機器較少，因此要求使用該規格的工作可能比使用較小規格的相同工作等待更長時間才能啟動。當工作受 CPU 限制時，請選擇較大的規格，其他情況則保持預設規格。如果不確定，請在兩者上執行該工作，並在儀表板中比較執行時間。

macOS 配置檔也會固定一個 **Xcode 版本**. 該版本會選擇預先安裝該 Xcode 的執行器映像檔，因此工作啟動時工具鏈已就位。請參閱<.localized_link href="/guides/features/runners/images">映像檔</.localized_link>以了解每個映像檔包含的其他所有內容。目前支援的版本：

{{runner_macos_xcode_versions}}

> [!NOTE]
> 目錄會隨著我們新增硬體和 Xcode 版本而更新。 **新建設定檔** 儀表板中的表單和 `tuist runner profile catalog` 指令始終會顯示你的帳戶目前可用的規格、Xcode 版本和 Ubuntu 版本，因此請將它們視為真實來源。

macOS 執行器的名稱會顯示其運行的 macOS 版本、配置檔的 Xcode 版本及其規格，例如 `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-1a2b3c4d5e6f`。該名稱會出現在工作的 **設定工作** 步驟中，以及 Tuist 儀表板中工作的詳細資訊裡。

## 建立設定檔 {#creating-a-profile}

1. 開啟 **Runners → Profiles** 帳戶儀表板的區段。
2. 選擇 **新建設定檔**.
3. 為其命名、選擇平台並選取規格。若是 Linux，請同時選擇 Ubuntu 版本；若是 macOS，則選擇 Xcode 版本。
4. 儲存後，在工作流程中使用 `runs-on: tuist-<name>` 來參照。.

你也可以從命令列管理設定檔。建立、修改和刪除設定檔需要帳戶管理員權限（如同在儀表板中一樣），或是具備 `account:runners:write` 範圍的帳戶權杖：

```bash
tuist runner profile catalog
tuist runner profile create linux-large --platform linux --vcpus 8 --memory-gb 32
tuist runner profile update linux-large --vcpus 16 --memory-gb 32
tuist runner profile delete linux-large --yes
```

代理程式也可以透過 <.localized_link href="/guides/features/agentic-coding/mcp">MCP 伺服器</.localized_link> 執行相同操作。.

例如，在 8 vCPU / 32 GB 規格上名為 `linux-large` 的設定檔：

```yaml
jobs:
  integration-tests:
    runs-on: tuist-linux-large
```

或是名為 `xcode-26-4` 的 macOS 設定檔，鎖定使用 Xcode `26.4.1`，這樣作業就能在較舊的工具鏈上執行，同時你預設的 `macos` 設定檔會追蹤最新版本：

```yaml
jobs:
  build-legacy:
    runs-on: tuist-xcode-26-4
```
