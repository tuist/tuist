---
{
  "title": "Gemini",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 沙盒中运行 Google 的 Gemini 托管代理，支持 Linux 或 macOS 以及 Xcode 和 iOS 模拟器。"
}
---
# Gemini {#gemini}

Google 运行 Gemini 托管代理的推理循环和模型，而 [自托管环境](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) 决定代理的 shell 和文件工具在哪里执行。将自托管环境连接到 Tuist 后，所有针对该环境的交互都会在 Linux 或 macOS 上的持久化 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link> 中运行，包括 Xcode 和 iOS 模拟器。

Tuist 为你运行控制平面轮询器和客户机内工作进程：

- **交互之间自动暂停。** Tuist 从其控制平面轮询 Google 的 `environments:leaseInteractions` 端点，在收到交互时恢复环境的沙盒，并在回合结束后再次暂停。你无需为保持轮询器存活而支付空闲虚拟机的费用。
- **沙盒内无长期密钥。** Tuist 将你的 `environment_key` 加密存储在控制平面中，并仅向客户机工作进程传递一个短期、作用域限于交互的 `lease_token`。你的 `GEMINI_API_KEY` 和 `GEMINI_ENVIRONMENT_KEY` 都不会进入虚拟机。
- **Linux 和 macOS。** 在 Firecracker 微型虚拟机上运行标准 Linux 工作负载，或附加带有 Xcode 和 iOS 模拟器的 macOS 沙盒，用于 Apple 平台的构建和测试。

## 连接环境 {#connect}

从你的账户的 **设置 → 集成 → Gemini**:

1. 点击 **连接** 打开 Gemini 对话框。
2. 粘贴 [Gemini API 密钥](https://aistudio.google.com/apikey)，选择 **沙盒规格** （Linux 或 macOS），然后点击 **连接**. Tuist 仅使用一次 API 密钥在 Google API 上创建 `self_hosted` 环境，仅加密存储返回的 `environment_key`，立即开始轮询，且从不持久化你的 API 密钥。
3. 复制 **环境 ID** 在 Gemini 卡片上显示的。

如果你不想将 Gemini API 密钥发送给 Tuist，请将对话框切换到 **现有环境**, 使用 Google 自行创建环境（`POST https://generativelanguage.googleapis.com/v1beta/environments`，请求体为 `{"mode": "self_hosted"}`），然后粘贴其 **环境 ID** 和 **环境密钥**.

### 使用 API {#connect-api}

要从自动化脚本连接，请以账户管理员身份进行身份验证（`export TUIST_TOKEN=$(tuist auth token)`）并调用 agent-environments 端点：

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

`vcpus`, `memory_mb` 和 `workspace_gb` 配置沙盒规格，`pause_grace_seconds` 控制交互结束后沙盒在暂停前保持唤醒的时间。有关支持的规格和 Xcode 版本，请参阅 <.localized_link href="/guides/features/sandboxes#platforms">Linux 和 macOS</.localized_link>。

## 运行交互 {#run-interactions}

将环境 ID 作为 `environment` 参数传入 [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) 或使用 `gemini-api` CLI。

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

智能体的工作区在 Linux 上为 `/workspace`，在 macOS 上为 `/Users/runner/work`。每个内置 Gemini 环境工具（`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search` 和 `find_by_name`）均在沙盒内运行，且文件工具被限制在工作区目录内。

## 持久状态与生命周期 {#lifecycle}

所有针对同一环境 ID 的交互共享一个持久沙盒：

1. **首次交互：** Tuist 会启动一个包含环境平台、Xcode 版本（macOS）和资源规格的沙盒，并在虚拟机启动期间通过后台心跳保持交互租约有效。
2. **活跃轮次：** 客户机内的 `sbx-worker` 仅使用短期有效的 `lease_token` 通过出站 HTTPS/WebSocket 连接到 Gemini，执行工具调用，并在轮次结束时退出。
3. **空闲暂停：** 在 `pause_grace_seconds`（默认 30 秒）后，Tuist 会暂停沙盒以停止消耗计算资源。
4. **后续交互：** 下一次交互会恢复暂停的沙盒，并保留其磁盘、克隆的仓库、已安装的包以及 DerivedData。

## 断开环境连接 {#disconnect}

点击 **断开连接** 环境旁的 **设置 → 集成 → Gemini** （或调用 `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`）以停止轮询并移除其存储的密钥。
