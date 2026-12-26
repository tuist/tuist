---
{
  "title": "API",
  "titleTemplate": ":title · CI 提供商 · Runners · 功能 · 指南 · Tuist",
  "description": "在你自己的 Git 代码托管平台或编排器上通过 Tuist Runners 运行作业：通过一个 API 请求创建作业，并通过 Webhook 跟踪进度。"
}
---
# API {#api}

没有自带 Runner 协议的 Git 代码托管平台、合并队列和智能体编排器可以直接在 Tuist Runners 上运行作业。你只需发送一个请求即可创建作业，所选<.localized_link href="/guides/features/runners/profiles">配置</.localized_link>的 Tuist 机器会拉取提交并运行你的脚本，然后 Tuist 会将结果报告给你的 Webhook 端点。

## 运行作业 {#run-a-job}

1. **创建账户令牌** 使用 `account:runners:write` 权限：

   ```bash
   tuist account tokens create my-org --scopes account:runners:write --name forge
   ```

2. **创建作业。** 典型的调用方会在其 push hook 中执行此操作，并使用一个短期令牌让机器克隆仓库：

   ```bash
   curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs \
     -H "Authorization: Bearer $TUIST_TOKEN" \
     -H "Content-Type: application/json" \
     -d '{
       "profile": "tuist-macos",
       "repository_url": "https://git.example.com/acme/app.git",
       "clone_token": "<short-lived token>",
       "commit_sha": "4f1c2d0e9b8a7c6d5e4f3a2b1c0d9e8f7a6b5c4d",
       "ref": "refs/heads/main",
       "default_branch": "main",
       "name": "test",
       "script": "mise install\nmise run test",
       "secrets": { "SIGNING_KEY": "..." },
       "timeout_minutes": 30,
       "idempotency_key": "acme/app:4f1c2d0e:test"
     }'
   ```

   响应即为作业及其 `workflow_job_id`。它会立即出现在 Tuist 控制台的 **Runners** 部分，并在所选配置的机器空闲时立即开始运行。预热机器通常会在几秒钟内启动。

3. **跟踪作业。** 订阅 <.localized_link href="/guides/integrations/webhooks">Webhook 端点</.localized_link>以接收 `runner_job.started` 和 `runner_job.completed` 事件。完成事件会携带作业的 `conclusion`: `success`, `failure` 或 `cancelled`。你还可以轮询 `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}` 并从 `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}/logs` 读取日志.

## 集成 Git 代码托管平台 {#integrate-a-git-forge}

没有 Runner 协议的代码托管平台可以通过一个小型桥接服务进行连接，该桥接服务可以是平台本身的服务，也可以是其 hook 调用的函数：

1. **在推送时**, 代码托管平台的 push hook 会到达桥接服务。桥接服务会验证 hook，决定该提交需要哪些检查，并为仓库生成一个只读克隆令牌，该令牌在作业超时后失效。
2. **对于每项检查**, ，桥接服务会创建一个作业，并将 `idempotency_key` 设置为 `<repository>:<commit>:<check>`，这样重新传递的 hook 不会创建新作业。它会存储返回的 `workflow_job_id`，并可以在代码托管平台中将检查标记为待处理。
3. **在收到 `runner_job.started` 和 `runner_job.completed` 时**, ，桥接服务会使用端点密钥验证 `Tuist-Signature` 请求头，通过 `workflow_job_id` 或 `idempotency_key` 找到对应的检查，并使用 `conclusion` 更新代码托管平台的提交状态。它还可以将状态链接到 Tuist 控制台中的作业页面。
4. **当推送取代某个提交时**, ，桥接服务会取消它为旧提交创建的作业。

## 作业的运行方式 {#how-the-job-runs}

机器通过 HTTPS 从 `repository_url` 获取 `commit_sha`。当服务器未按 SHA 提供提交时，它会改为获取 `ref`，其中必须包含该提交。如果你提供了 `clone_token`，它只会作为 `Authorization: Bearer <token>` 发送至仓库主机。它绝不会出现在你的脚本或作业日志中。

你的脚本在登录 shell 中使用 Bash 运行，并启用 `set -eo pipefail`，从检出目录的根目录开始执行。当脚本以非零状态退出或运行时间超过 `timeout_minutes` 时，作业将失败，该值默认为 60，最大可设为 360。除了你的 `env` 和 `secrets` 外，脚本还能看到 `CI=true`, `TUIST_JOB_ID`, `TUIST_JOB_NAME`, `TUIST_JOB_REPOSITORY_URL`, `TUIST_JOB_REF`, `TUIST_JOB_COMMIT_SHA` 和 `TUIST_JOB_CHECKOUT`（即签出路径）。`secrets` 的值在作业日志中会被掩码处理。

如果你的脚本自行检出仓库，例如运行 `actions/checkout` 的 forge runner，请将 `checkout` 设置为 `false`。此时机器完全不运行 git：你的脚本在一个空的 `TUIST_JOB_CHECKOUT` 目录中启动，并且该作业不使用 [缓存检出](#trust)，无论 `cached_checkout` 如何设置。`repository_url` 和 `commit_sha` 仍是必填项，你的脚本依然可以访问它们。

## 重试与幂等性 {#idempotency}

为每个作业指定一个 `idempotency_key` 以说明其用途，例如 `<repository>:<commit>:<check>`。如果请求使用的 key 在你的账户中已被使用，则会返回现有作业，状态码为 200 而非 201，且不会创建任何新内容。这允许你的 push hook 将请求交给重试队列，而无需担心产生重复作业。

Webhook 交付会一直重试，直到你的端点返回 2xx 状态码，因此一个事件可能会到达多次。请使用信封的 `id`，或作业的 `workflow_job_id` 结合事件类型来进行去重。

## 取消作业 {#cancel-a-job}

```bash
curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs/{workflow_job_id}/cancel \
  -H "Authorization: Bearer $TUIST_TOKEN"
```

没有机器启动的作业会立即被取消。正在运行的作业会在几秒钟内停止，其完成事件会报告 `cancelled`。如果作业在 24 小时内没有被任何机器启动，则会被自动取消。

## 缓存与信任 {#trust}

任何能够向仓库推送代码的人都可以更改作业的运行内容，因此 API 作业被视为不受信任：它们无法使用你账户共享的<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>及其缓存签名授权。

在 Linux runner 上，作业从 runner 机器保留的 `repository_url` 副本中进行检出，因此它只获取自该副本以来的变更，而不是拉取整个提交。同一仓库的作业共享该副本，并且只有 `ref` 为 `refs/heads/<default_branch>` 的作业才会更新它，因此请在每个作业中传入仓库的 `default_branch`。未指定 `default_branch` 的作业仍会从现有副本中检出，但不会创建或更新副本。机器始终自行获取并检出 `commit_sha`，因此作业绝不会运行未请求的代码。将 `cached_checkout` 设置为 `false` 可从头开始克隆。如果你的脚本对仓库进行另一次检出，它可以借用此副本中的对象，例如使用 `git clone --reference "$TUIST_JOB_CHECKOUT"`。这仅在机器执行检出时有效：当 `checkout` 设置为 `false` 时，目录为空，作业将在没有缓存检出的情况下运行。作业的密钥、脚本和克隆令牌会加密存储，并在作业完成后删除。
