---
{
  "title": "Gemini",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Run Google's Gemini Managed Agents on Tuist Sandboxes, on Linux or macOS with Xcode and iOS Simulators."
}
---
# Gemini {#gemini}

Google runs Gemini Managed Agents' reasoning loop and model, and a [self-hosted environment](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) decides where the agent's shell and file tools execute. Connect a self-hosted environment to Tuist, and every interaction targeting it runs inside a persistent Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> on Linux or macOS, including Xcode and iOS Simulators.

Tuist runs the control-plane poller and the in-guest worker for you:

- **Auto-pause between interactions.** Tuist polls Google's `environments:leaseInteractions` endpoint from its control plane, resumes the environment's sandbox when an interaction arrives, and pauses it again once the turn ends. You don't pay for an idle VM just to keep a poller alive.
- **No long-lived keys inside the sandbox.** Tuist stores your `environment_key` encrypted in the control plane and hands the guest worker only a short-lived, interaction-scoped `lease_token`. Neither your `GEMINI_API_KEY` nor your `GEMINI_ENVIRONMENT_KEY` ever enters the VM.
- **Linux and macOS.** Run standard Linux workloads on Firecracker microVMs, or attach a macOS sandbox with Xcode and iOS Simulators for Apple-platform builds and tests.

## Connect an environment {#connect}

Connect from your account's **Settings → Integrations → Gemini**:

1. Click **Connect** to open the Gemini dialog.
2. Paste a [Gemini API key](https://aistudio.google.com/apikey), choose a **Sandbox shape** (Linux or macOS), and click **Connect**. Tuist uses the API key once to create a `self_hosted` environment on Google's API, stores only the returned `environment_key` encrypted, starts polling immediately, and never persists your API key.
3. Copy the **Environment ID** shown on the Gemini card.

If you prefer not to send your Gemini API key to Tuist, switch the dialog to **Existing environment**, create the environment yourself with Google (`POST https://generativelanguage.googleapis.com/v1beta/environments` with `{"mode": "self_hosted"}`), and paste its **Environment ID** and **Environment key**.

### With the API {#connect-api}

To connect from automation, authenticate as an account administrator (`export TUIST_TOKEN=$(tuist auth token)`) and call the agent-environments endpoint:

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

`vcpus`, `memory_mb`, and `workspace_gb` configure the sandbox shape, and `pause_grace_seconds` controls how long the sandbox stays awake after an interaction finishes before pausing. See <.localized_link href="/guides/features/sandboxes#platforms">Linux and macOS</.localized_link> for supported shapes and Xcode versions.

## Run interactions {#run-interactions}

Pass the environment ID as the `environment` parameter in the [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) or the `gemini-api` CLI.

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

The agent's workspace is `/workspace` on Linux and `/Users/runner/work` on macOS. Every built-in Gemini environment tool (`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search`, and `find_by_name`) runs inside the sandbox, with file tools confined to the workspace directory.

## Persistent state and lifecycle {#lifecycle}

All interactions targeting the same environment ID share one persistent sandbox:

1. **First interaction:** Tuist boots a sandbox with the environment's platform, Xcode version (on macOS), and resource shape, keeping the interaction lease alive with background heartbeats while the VM boots.
2. **Active turn:** The in-guest `sbx-worker` connects to Gemini over outbound HTTPS/WebSocket using only the short-lived `lease_token`, executes tool calls, and exits when the turn finishes.
3. **Idle pause:** After `pause_grace_seconds` (30 seconds by default), Tuist pauses the sandbox so it stops consuming compute.
4. **Subsequent interactions:** The next interaction resumes the paused sandbox with its disk, cloned repositories, installed packages, and DerivedData preserved.

## Disconnect an environment {#disconnect}

Click **Disconnect** next to the environment under **Settings → Integrations → Gemini** (or `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`) to stop polling and remove its stored key.
