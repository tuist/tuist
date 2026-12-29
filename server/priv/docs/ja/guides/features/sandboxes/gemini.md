---
{
  "title": "Gemini",
  "titleTemplate": ":title · サンドボックス · 機能 · ガイド · Tuist",
  "description": "Google の Gemini Managed Agents を、Xcode と iOS シミュレーターを搭載した Linux または macOS 上の Tuist サンドボックスで実行します。"
}
---
# Gemini {#gemini}

Google は Gemini Managed Agents の推論ループとモデルを実行し、 [セルフホスト環境](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) が、エージェントのシェルおよびファイルツールの実行場所を決定します。セルフホスト環境を Tuist に接続すると、それを対象とするすべてのインタラクションは、Xcode と iOS シミュレーターを含む、Linux または macOS 上の永続的な Tuist <.localized_link href="/guides/features/sandboxes">サンドボックス</.localized_link> 内で実行されます。

Tuist がコントロールプレーンのポーラーとゲスト内ワーカーを代行します。

- **インタラクション間の自動一時停止** Tuist はコントロールプレーンから Google の `environments:leaseInteractions` エンドポイントをポーリングし、インタラクションが届いたら環境のサンドボックスを再開し、ターンが終了したら再び一時停止します。ポーラーを稼働させ続けるために、アイドル状態の VM に課金されることはありません。
- **サンドボックス内に長寿命なキーを保存しない** Tuist は `environment_key` を暗号化してコントロールプレーンに保存し、ゲストワーカーには短寿命でインタラクションスコープの `lease_token` のみを渡します。`GEMINI_API_KEY` も `GEMINI_ENVIRONMENT_KEY` も VM 内に入ることは一切ありません。
- **Linux と macOS** Firecracker マイクロ VM で標準的な Linux ワークロードを実行するか、Apple プラットフォームのビルドとテスト用に、Xcode と iOS シミュレーターを備えた macOS サンドボックスを接続します。

## 環境を接続 {#connect}

アカウントの **設定 → インテグレーション → Gemini**:

1. クリック **接続** して Gemini ダイアログを開きます。
2. を貼り付け、 [Gemini API キー](https://aistudio.google.com/apikey)を選択し、 **サンドボックスシェイプ** （Linux または macOS）を選択し、 **接続**. Tuist は API キーを 1 回だけ使用して Google の API 上に `self_hosted` 環境を作成し、返された `environment_key` のみを暗号化して保存し、すぐにポーリングを開始します。API キーが永続化されることはありません。
3. をコピー **Environment ID** Gemini カードに表示されている

Gemini API キーを Tuist に送信したくない場合は、ダイアログを **既存の環境**, に切り替え、Google で環境を自分で作成し（`POST https://generativelanguage.googleapis.com/v1beta/environments` に `{"mode": "self_hosted"}` を指定）、その **Environment ID** と **Environment key**.

### API で {#connect-api}

自動化スクリプトから接続するには、アカウント管理者として認証し（`export TUIST_TOKEN=$(tuist auth token)`）、agent-environments エンドポイントを呼び出します。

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

`vcpus`, `memory_mb` と `workspace_gb` はサンドボックスシェイプを設定し、`pause_grace_seconds` はインタラクション終了後にサンドボックスが一時停止するまで起動し続ける時間を制御します。サポートされているシェイプと Xcode のバージョンについては、<.localized_link href="/guides/features/sandboxes#platforms">Linux と macOS</.localized_link> を参照してください。

## インタラクションを実行 {#run-interactions}

環境IDを`environment`パラメータとして [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) または `gemini-api` CLI。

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

エージェントのワークスペースは、Linuxでは `/workspace`、macOSでは `/Users/runner/work` になります。Gemini環境の組み込みツール（`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search`、および `find_by_name`）はサンドボックス内で実行され、ファイル関連ツールはワークスペースディレクトリ内に制限されます。

## 永続的な状態とライフサイクル {#lifecycle}

同じ環境IDを対象とするすべてのインタラクションは、1つの永続的なサンドボックスを共有します。

1. **最初のインタラクション:** Tuistは環境のプラットフォーム、Xcodeのバージョン（macOSの場合）、リソースシェイプでサンドボックスを起動し、VMの起動中はバックグラウンドのハートビートでインタラクションのリースを維持します。
2. **アクティブなターン:** ゲスト内の `sbx-worker` は、有効期限の短い `lease_token` のみを使用してアウトバウンドHTTPS/WebSocket経由でGeminiに接続し、ツール呼び出しを実行し、ターンの終了時に終了します。
3. **アイドル時の一時停止:** `pause_grace_seconds`（デフォルトでは30秒）が経過すると、Tuistはサンドボックスを一時停止し、コンピュートリソースの消費を停止します。
4. **後続のインタラクション:** 次のインタラクションでは、ディスク、クローンされたリポジトリ、インストールされたパッケージ、およびDerivedDataが保持された状態で、一時停止されたサンドボックスを再開します。

## 環境の接続を解除 {#disconnect}

クリック **接続解除** の下にある環境の横の **設定 → インテグレーション → Gemini** （または `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`）を実行して、ポーリングを停止し、保存されたキーを削除します。
