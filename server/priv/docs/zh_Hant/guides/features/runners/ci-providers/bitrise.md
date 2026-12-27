---
{
  "title": "Bitrise",
  "titleTemplate": ":title · CI 供應商 · Runners · 功能 · 指南 · Tuist",
  "description": "在 Tuist Runners 上執行你的 Bitrise 建置：連接你的工作區，將自託管 Runner 集區與 Tuist 設定檔配對，並在工作流程中選取該集區。"
}
---
# Bitrise {#bitrise}

> [!WARNING]
> **僅限私人儲存庫**
>
> Tuist 信任每個 Bitrise 建置：建置會共用你帳戶的快取並可寫入其中。請勿將工作流程會建置公開儲存庫分叉之拉取請求的集區進行配對。

Tuist 為你的 Bitrise 工作區提供自託管 Runner 集區服務。選取這些集區之一的建置，將在與該集區配對之<.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>的 Tuist 機器上執行。你的工作流程、觸發條件和日誌會保留在 Bitrise 上；只有機器會改變。

1. **連接你的工作區。** 在 Bitrise 中，開啟 **工作區設定 → 安全性 → 工作區 API 權杖** 並建立具有 **檢視者** 工作區角色以及 **Tester/QA** 存取所有專案的 Bitrise CI 權限。在你的 Tuist 儀表板中，前往 **設定 → 整合**, 選擇 **連接** 在 Bitrise 卡片上，並貼上權杖。Tuist 會從權杖讀取工作區，將權杖加密儲存，且不再顯示。
2. **建立 Runner 集區。** 在 Bitrise 中，開啟 **工作區設定 → 基礎設施**, 選擇 **新增 Runner 集區**, 並以其代表的機器命名，例如 `tuist-macos`。複製集區權杖：Bitrise 僅顯示一次。
3. **將集區與 Tuist 設定檔配對。** 在 Tuist 的 Bitrise 卡片中，於 **Runner 集區**, 選擇集區、其建置應執行的 Tuist 設定檔、貼上集區權杖，然後選擇 **新增集區**. 每個啟用的帳戶預設都有兩個設定檔：`tuist-linux` 和 `tuist-macos`。請為每個你要使用的設定檔新增一個集區。
4. **在你的工作流程中選取集區。** 在 Bitrise 的 Workflow Editor 中，開啟 **堆疊與機器** 並選擇 **Self-Hosted Runner: tuist-macos**. 在 `bitrise.yml` 中，設定集區的堆疊，Tuist 會在集區名稱下方顯示：

   ```yaml
   meta:
     bitrise.io:
       stack: agent-pool-a0c641c0-142f-427d-a326-07f0f6c2a1be
   ```

5. **執行建置。** 幾秒鐘內，Tuist 機器會連接到集區、接手建置，並在完成時中斷連線。建置會出現在 **Runners** 你的 Tuist 儀表板區段，包含其機器指標及返回 Bitrise 的連結，其日誌會保留在該處。

## 專用集區 {#dedicated-pools}

請將與 Tuist 配對的集區專供 Tuist 使用。如果您自己的機器也連線到已配對的集區，它將與 Tuist 競爭該集區的建置任務。

## Runner 上限 {#runner-limit}

每台 Tuist 機器在執行建置時會計為一個 Bitrise Runner，並在斷線時停止計數。因此，您的 Bitrise 方案 Runner 上限會限制同時在 Tuist 上執行的建置數量，並與您的 Tuist 並行上限同時生效。

## 中斷連線 {#disconnecting}

從 Bitrise 卡片中移除集區，將停止 Tuist 接收該集區的建置任務。已在執行中的建置不受影響。

選擇 **中斷連線** 在 Bitrise 卡片上將移除工作區及其所有集區。
