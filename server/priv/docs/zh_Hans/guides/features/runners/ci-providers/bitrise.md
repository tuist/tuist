---
{
  "title": "Bitrise",
  "titleTemplate": ":title · CI 提供商 · 运行器 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 运行器上运行 Bitrise 构建：连接你的工作区，将自托管运行器池与 Tuist 配置文件配对，并在工作流中选择该池。"
}
---
# Bitrise {#bitrise}

> [!WARNING]
> **仅限私有仓库**
>
> Tuist 信任所有 Bitrise 构建：构建会共享你账户的缓存并可以对其进行写入。不要将工作流会构建公共仓库分叉拉取请求的运行器池进行配对。

Tuist 为你的 Bitrise 工作区提供自托管运行器池。选择其中一个池的构建将在与池配对的 <.localized_link href="/guides/features/runners/profiles">配置文件</.localized_link> 对应的 Tuist 机器上运行。你的工作流、触发器和日志保留在 Bitrise 上；只有机器会发生变化。

1. **连接你的工作区。** 在 Bitrise 中，打开 **工作区设置 → 安全 → 工作区 API 令牌** 并创建一个具有 **查看者** 工作区角色和 **Tester/QA** 对所有项目的 Bitrise CI 的访问权限。在你的 Tuist 仪表板中，前往 **设置 → 集成**, 选择 **连接** 在 Bitrise 卡片上，并粘贴令牌。Tuist 会从令牌中读取工作区，加密存储该令牌，且不再显示它。
2. **创建运行器池。** 在 Bitrise 中，打开 **工作区设置 → 基础设施**, 选择 **添加运行器池**, 并以它所代表的机器命名，例如 `tuist-macos`。复制池令牌：Bitrise 仅显示一次。
3. **将池与 Tuist 配置文件配对。** 在 Tuist 的 Bitrise 卡片中，在 **运行器池**, 下选择该池、其构建应运行的 Tuist 配置文件，粘贴池令牌，然后选择 **添加池**. 每个启用的账户都有两个初始配置文件：`tuist-linux` 和 `tuist-macos`。为你想使用的每个配置文件添加一个池。
4. **在工作流中选择池。** 在 Bitrise 的工作流编辑器中，打开 **栈与机器** 并选择 **自托管运行器：tuist-macos**. 在 `bitrise.yml` 中，设置池的栈，Tuist 会在池名称下方显示该栈：

   ```yaml
   meta:
     bitrise.io:
       stack: agent-pool-a0c641c0-142f-427d-a326-07f0f6c2a1be
   ```

5. **运行构建。** 几秒钟内，一台 Tuist 机器会连接到该池，接管构建，并在完成后断开连接。该构建会出现在 Tuist 仪表板的 **运行器** 部分，并附带机器指标和返回 Bitrise 的链接，其日志仍保留在 Bitrise 中。

## 专属池 {#dedicated-pools}

与 Tuist 配对的池应仅供 Tuist 使用。如果你自己的机器也连接到已配对的池，它会与 Tuist 竞争该池的构建任务。

## Runner 限制 {#runner-limit}

每台 Tuist 机器在运行构建时计为一个 Bitrise runner，断开连接后停止计数。因此，你的 Bitrise 套餐的 runner 限制以及 Tuist 的并发限制，共同决定了同时能在 Tuist 上运行的构建数量。

## 断开连接 {#disconnecting}

从 Bitrise 卡片中移除池后，Tuist 将不再接收该池的构建任务。已在运行的构建不受影响。

选择 **断开连接** 将移除工作区及其所有池。
