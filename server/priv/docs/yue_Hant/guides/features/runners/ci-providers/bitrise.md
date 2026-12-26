---
{
  "title": "Bitrise",
  "titleTemplate": ":title · CI 供應商 · Runners · 功能 · 指南 · Tuist",
  "description": "喺 Tuist Runners 上執行你嘅 Bitrise 構建：連接你嘅工作區，將自託管 runner pool 同 Tuist profile 配對，然後喺你嘅 workflow 入面選擇該 pool。"
}
---
# Bitrise {#bitrise}

> [!WARNING]
> **僅限私人儲存庫**
>
> Tuist 信任每個 Bitrise 構建：構建會共用你帳戶嘅快取並可以寫入其中。唔好配對任何 workflow 會構建來自公開儲存庫 fork 嘅 pull request 嘅 pool。

Tuist 為你嘅 Bitrise 工作區提供自託管 runner pool。選擇其中一個 pool 嘅構建，會喺你同該 pool 配對嘅 <.localized_link href="/guides/features/runners/profiles">profile</.localized_link> 所對應嘅 Tuist 機器上執行。你嘅 workflow、觸發條件同日誌會保留喺 Bitrise 上；只有機器會改變。

1. **連接你嘅工作區** 喺 Bitrise 入面，開啟 **工作區設定 → 安全性 → 工作區 API 權杖** 並建立具有 **Viewer** 工作區角色及 **Tester/QA** 存取所有項目嘅 Bitrise CI 權限。喺你嘅 Tuist 儀表板中，前往 **設定 → 整合**, 選擇 **連接** 喺 Bitrise 卡片上，並貼上權杖。Tuist 會從權杖讀取工作區，加密儲存權杖，並且之後唔會再顯示。
2. **建立 runner pool** 喺 Bitrise 入面，開啟 **工作區設定 → 基礎設施**, 選擇 **新增 Runner pool**, 並以其代表嘅機器命名，例如 `tuist-macos`。複製 pool 權杖：Bitrise 只會顯示一次。
3. **將 pool 同 Tuist profile 配對** 喺 Tuist 嘅 Bitrise 卡片中，喺 **Runner pools**, 下選擇該 pool、其構建應運行嘅 Tuist profile、貼上 pool 權杖，然後選擇 **新增 pool**. 每個啟用嘅帳戶都會有兩個預設 profile：`tuist-linux` 同 `tuist-macos`。為你想要使用嘅每個 profile 新增一個 pool。
4. **喺你嘅 workflow 中選擇 pool** 喺 Bitrise 嘅 Workflow Editor 中，開啟 **Stacks & Machines** 並選擇 **Self-Hosted Runner: tuist-macos**. 喺 `bitrise.yml` 中，設定 pool 嘅 stack，Tuist 會喺 pool 名稱下方顯示：

   ```yaml
   meta:
     bitrise.io:
       stack: agent-pool-a0c641c0-142f-427d-a326-07f0f6c2a1be
   ```

5. **執行構建** 幾秒鐘內，Tuist 機器會連接到 pool、接管構建，並在完成後斷開連接。構建會顯示喺 **Runners** 你嘅 Tuist 儀表板分頁中，附帶機器指標同返回 Bitrise 嘅連結，日誌會保留喺該處。

## 專用池 {#dedicated-pools}

請將同 Tuist 配對嘅池專門用於 Tuist。如果你自己嘅機器亦連接咗配對池，就會同 Tuist 爭奪該池嘅 build。

## Runner 上限 {#runner-limit}

每部 Tuist 機器喺執行 build 時都會計為一個 Bitrise runner，斷線時就會停止計算。因此，你嘅 Bitrise 計劃 runner 上限，連同 Tuist 並發上限，會限制同時喺 Tuist 上執行嘅 build 數量。

## 斷開連接 {#disconnecting}

從 Bitrise 卡片移除池會令 Tuist 停止接收該池嘅 build。已經執行緊嘅 build 唔會受影響。

選擇 **中斷連接** 喺 Bitrise 卡片上會移除 workspace 同所有池。
