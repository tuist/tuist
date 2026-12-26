---
{
  "title": "Gemini",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 沙盒上執行 Google 的 Gemini 受管理代理程式，支援 Linux 或 macOS 以及 Xcode 和 iOS 模擬器。"
}
---
# Gemini {#gemini}

Google 負責執行 Gemini 受管理代理程式的推理迴圈與模型，而 [自行託管環境](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) 決定代理程式的 Shell 與檔案工具的執行位置。將自行託管環境連線至 Tuist 後，所有針對該環境的互動都會在 Linux 或 macOS 上持續運作的 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 內執行，並支援 Xcode 與 iOS 模擬器。

Tuist 會為你執行控制平面輪詢器與 Guest 內的工作程式：

- **互動間自動暫停** Tuist 從其控制平面輪詢 Google 的 `environments:leaseInteractions` 端點，在收到互動時恢復環境的沙盒，並在回合結束後再次暫停。你無需為了維持輪詢器運作而為閒置的 VM 付費。
- **沙盒內無長期金鑰** Tuist 將你的 `environment_key` 加密儲存在控制平面中，並僅將短期且限於單一互動範圍的 `lease_token` 交給 Guest 內的工作程式。你的 `GEMINI_API_KEY` 和 `GEMINI_ENVIRONMENT_KEY` 都不會進入 VM。
- **Linux 與 macOS** 在 Firecracker microVM 上執行標準 Linux 工作負載，或掛接包含 Xcode 與 iOS 模擬器的 macOS 沙盒，以進行 Apple 平台的建置與測試。

## 連線環境 {#connect}

從你的帳戶 **設定 → 整合 → Gemini**:

1. 點選 **連線** 以開啟 Gemini 對話框。
2. 貼上 [Gemini API 金鑰](https://aistudio.google.com/apikey)，選擇 **沙盒規格** （Linux 或 macOS），然後點擊 **連線**. Tuist 會使用一次 API 金鑰在 Google 的 API 上建立 `self_hosted` 環境，僅加密儲存回傳的 `environment_key`，立即開始輪詢，且絕不永久儲存你的 API 金鑰。
3. 複製 **環境 ID** 顯示在 Gemini 卡片上。

如果你不想將 Gemini API 金鑰傳送至 Tuist，請將對話框切換為 **現有環境**, ，自行透過 Google 建立環境（使用 `POST https://generativelanguage.googleapis.com/v1beta/environments` 並帶入 `{"mode": "self_hosted"}`），然後貼上其 **環境 ID** 與 **環境金鑰**.

### 使用 API {#connect-api}

若要從自動化流程連線，請以帳戶管理員身分進行驗證（`export TUIST_TOKEN=$(tuist auth token)`），並呼叫 agent-environments 端點：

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

`vcpus`, `memory_mb` 與 `workspace_gb` 用於設定沙盒規格，而 `pause_grace_seconds` 則控制互動結束後沙盒保持喚醒多久才暫停。請參閱 <.localized_link href="/guides/features/sandboxes#platforms">Linux 與 macOS</.localized_link> 以了解支援的規格與 Xcode 版本。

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

代理程式的工作區在 Linux 上為 `/workspace`，在 macOS 上為 `/Users/runner/work`。所有內建的 Gemini 環境工具 (`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search` 和 `find_by_name`) 都在沙箱內執行，且檔案工具僅限於工作區目錄。

## 持續狀態與生命週期 {#lifecycle}

所有針對相同環境 ID 的互動皆共用同一個持續沙箱：

1. **首次互動：** Tuist 會啟動具備該環境平台、Xcode 版本 (macOS) 及資源規格的沙箱，並在 VM 啟動期間透過背景心跳維持互動租約有效。
2. **活躍回合：** 客戶機內的 `sbx-worker` 會僅使用短暫的 `lease_token` 透過出站 HTTPS/WebSocket 連線至 Gemini、執行工具呼叫，並在回合結束時退出。
3. **閒置暫停：** 在 `pause_grace_seconds` (預設為 30 秒) 後，Tuist 會暫停沙箱以停止消耗運算資源。
4. **後續互動：** 下一次互動會恢復暫停的沙箱，並保留其磁碟、複製的儲存庫、已安裝的套件及 DerivedData。

## 中斷環境連線 {#disconnect}

點選 **中斷連線** 下方環境旁的 **設定 → 整合 → Gemini** (或 `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`) 以停止輪詢並移除其儲存的金鑰。
