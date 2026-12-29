---
{
  "title": "Gemini",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 沙盒上執行 Google 嘅 Gemini Managed Agents，支援 Linux 或 macOS，並配備 Xcode 同 iOS 模擬器。"
}
---
# Gemini {#gemini}

Google 負責運行 Gemini Managed Agents 嘅推理迴圈同模型，而 [自託管環境](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) 決定代理嘅 shell 同檔案工具喺邊度執行。將自託管環境連接至 Tuist，所有針對佢嘅互動都會喺持久嘅 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 入面運行，適用於 Linux 或 macOS，包括 Xcode 同 iOS 模擬器。

Tuist 幫你運行控制平面 poller 同 guest 入面嘅 worker：

- **互動之間自動暫停。** Tuist 從控制平面輪詢 Google 嘅 `environments:leaseInteractions` 端點，當收到互動時恢復環境嘅沙盒，並喺回合結束後再次暫停。你唔需要為閒置嘅 VM 付費嚟保持 poller 運行。
- **沙盒入面冇長期有效嘅密鑰。** Tuist 將你嘅 `environment_key` 加密儲存喺控制平面，並只向 guest worker 提供一個短期、限於互動範圍嘅 `lease_token`。你嘅 `GEMINI_API_KEY` 同 `GEMINI_ENVIRONMENT_KEY` 都絕對唔會進入 VM。
- **Linux 同 macOS。** 喺 Firecracker microVM 上運行標準 Linux 工作負載，或者掛接配備 Xcode 同 iOS 模擬器嘅 macOS 沙盒，用於 Apple 平台嘅構建同測試。

## 連接環境 {#connect}

從你帳戶嘅 **設定 → 整合 → Gemini**:

1. 點擊 **連接** 開啟 Gemini 對話框。
2. 貼上 [Gemini API 密鑰](https://aistudio.google.com/apikey)，選擇 **沙盒規格** (Linux 或 macOS)，然後點擊 **連接**. Tuist 會使用 API 密鑰一次，喺 Google API 上建立 `self_hosted` 環境，只加密儲存返回嘅 `environment_key`，立即開始輪詢，並且永遠唔會持久儲存你嘅 API 密鑰。
3. 複製 **環境 ID** 顯示喺 Gemini 卡片上。

如果你唔想將 Gemini API 密鑰發送畀 Tuist，請將對話框切換至 **現有環境**, 自己用 Google 建立環境（`POST https://generativelanguage.googleapis.com/v1beta/environments` 並帶上 `{"mode": "self_hosted"}`），然後貼上佢嘅 **環境 ID** 同 **環境密鑰**.

### 使用 API {#connect-api}

要從自動化程序連接，請以帳戶管理員身份驗證（`export TUIST_TOKEN=$(tuist auth token)`）並調用 agent-environments 端點：

```bash
curl -fsSL -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" \
  -H "Content-Type: application/json" \
  -d "{
    \"kind\": \"gemini_managed_agents\",
    \"gemini_api_key\": \"$GEMINI_API_KEY\",
    \"name\": \"Gemini macOS\",
    \"platform\": \"darwin\",
    \"xcode_version\": \"26.1.1\"
  }"
```

`vcpus`, `memory_mb` 同 `workspace_gb` 配置沙盒規格，而 `pause_grace_seconds` 控制互動結束後沙盒保持唤醒幾耐先至暫停。請參閱 <.localized_link href="/guides/features/sandboxes#platforms">Linux 同 macOS</.localized_link> 了解支援嘅規格同 Xcode 版本。

## 執行互動 {#run-interactions}

將環境 ID 作為 `environment` 參數傳入 [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) 或 `gemini-api` CLI。

### Python SDK {#python-sdk}

```python
from google import genai

client = genai.Client(http_options={"api_version": "v1beta"})

# First interaction boots the sandbox and runs tools inside it
interaction = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Clone https://github.com/my-org/my-app into the workspace and run the test suite.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
)
print(interaction.output_text)

# Follow-up interaction resumes the same sandbox with all files and build caches intact
follow_up = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Fix the failing test and re-run it.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
    previous_interaction_id=interaction.id,
)
print(follow_up.output_text)
```

### Gemini API CLI {#gemini-cli}

```bash
gemini-api agent run \
  "Create hello.txt and run uname -a in bash." \
  --agent antigravity-preview-09-2026 \
  --body "{\"environment\": \"$GEMINI_ENVIRONMENT_ID\"}"
```

Agent 嘅工作區喺 Linux 上係 `/workspace`，喺 macOS 上係 `/Users/runner/work`。每個內建 Gemini 環境工具（`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search` 同 `find_by_name`）都喺沙盒入面運行，檔案工具只限於工作區目錄。

## 持續狀態同生命週期 {#lifecycle}

所有針對同一個環境 ID 嘅互動都會共用同一個持續沙盒：

1. **首次互動：** Tuist 會根據環境嘅平台、Xcode 版本（macOS）同資源配置啟動沙盒，並喺 VM 啟動期間透過背景心跳保持互動租約生效。
2. **活躍回合：** Guest 入面嘅 `sbx-worker` 會透過外發 HTTPS/WebSocket 連線到 Gemini，僅使用短期有效嘅 `lease_token` 執行工具呼叫，並喺回合結束時退出。
3. **閒置暫停：** 喺 `pause_grace_seconds`（預設 30 秒）之後，Tuist 會暫停沙盒以停止消耗運算資源。
4. **後續互動：** 下一次互動會恢復暫停嘅沙盒，並保留其磁碟、複製嘅 repository、已安裝嘅套件同 DerivedData。

## 中斷環境連線 {#disconnect}

點擊 **中斷連線** 喺環境旁邊，位於 **設定 → 整合 → Gemini** （或 `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`）以停止輪詢並移除其儲存嘅金鑰。
