---
{
  "title": "自定义镜像",
  "titleTemplate": ":title · 运行器 · 功能 · 指南 · Tuist",
  "description": "在你自己的镜像上运行 Linux 运行器作业、沙盒和代理会话：注册公共 OCI 镜像或 Dockerfile，构建它，并在配置文件和代理环境中选择它。"
}
---
# 自定义镜像 {#custom-images}

自定义镜像使用你自己的镜像替换 <.localized_link href="/guides/features/runners/images">Tuist Linux 镜像</.localized_link>，这样作业和代理会话启动时已预装你的工具链，无需在每次运行时重新安装。一个镜像可用于三个地方：

- **Linux 运行器配置文件。** 该配置文件运行的每个作业都会启动此镜像。
- **Linux 沙盒。** 沙盒可以启动此镜像，而不是默认模板。
- **Linux 代理环境。** Claude、Claude Code 或 Gemini 环境的新会话会启动此镜像。

> [!NOTE]
> 自定义镜像目前处于早期访问阶段。 [联系我们](mailto:contact@tuist.dev) 为你的账户启用此功能。管理它们需要账户管理员权限。

## 注册镜像 {#register}

镜像来源于以下两种来源之一：

- **公共 OCI 镜像** 位于 `docker.io` 或 `ghcr.io` 上，通过标签或 SHA-256 摘要指定，例如 `ghcr.io/acme/ci:2026-12`。该镜像必须无需凭据即可拉取，且为 `linux/amd64` 架构构建。Tuist 会在注册时将标签解析为镜像仓库提供的摘要，因此即使标签发生移动，镜像内容也不会发生变化。
- **Dockerfile** 大小不超过 64 KiB。Tuist 会在隔离的虚拟机中构建它，并将结果保存在自己的注册表中。构建没有上下文，因此 `COPY` 和 `ADD` 无法读取本地文件；请改用 `RUN` 获取所需内容。

### 要求 {#requirements}

无论哪种方式，最终镜像都需要包含 Tuist 运行作业和会话所需的组件：

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` 和 `resize2fs`
- ID 为 1000 的用户和用户组
- 包含 `/etc/sudoers.d` 的 `/etc/sudoers` 文件，与发行版默认提供的一致

精简基础镜像可能缺少其中部分组件。官方的 `ubuntu:24.04` 镜像包含该用户但不包含相关工具，因此以下 Dockerfile 是一个很好的起点：

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

如果基础镜像中没有 ID 为 1000 的用户，请使用 `RUN useradd --create-home --uid 1000 user` 添加一个。当缺少任何必需组件时，构建会失败并指出具体缺失的内容。

从以下位置注册 **镜像** 在你的账户仪表板中，或通过 CLI：

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

注册不会拉取或构建任何内容。一个账户最多可以拥有 20 个镜像。

## 构建镜像 {#build}

构建会将镜像转换为运行器和沙盒启动的磁盘。对于 Dockerfile，Tuist 会首先构建 Dockerfile，并复用你账户之前构建的缓存。然后，Tuist 会转换镜像，而不运行其中的任何代码。

```bash
tuist runner image build <image-id>
```

构建通常需要几分钟。镜像的 **构建** 选项卡会列出其最新的构建及其状态和持续时间，并且每个构建的 **日志** 选项卡会在运行时流式传输 Dockerfile 构建的输出，并在结束后保留它。通过 CLI：

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

当 Dockerfile 执行失败、无法匿名拉取源镜像、镜像缺少<.localized_link href="/guides/features/runners/custom-images#requirements">要求</.localized_link>中的某些组件，或者镜像大于 8 GiB 时，构建将会失败。构建概览页面会显示具体原因。

## 使用镜像 {#use}

在以下位置选择已转换的镜像：

- **在 Linux 运行器配置文件中**, 在配置文件的 **镜像** 字段中，或使用 `tuist runner profile update <profile> --image <image-id>`。针对该配置文件的作业会启动此镜像。`--clear-image` 会将配置文件恢复为 Tuist 镜像。
- **在 Linux 代理环境中**, 在 Claude 或 Gemini 集成页面的对应行中，或使用 `tuist sandbox environment update <environment-id> --image <image-id>`。新会话会启动此镜像，而已有沙盒的会话则保留其沙盒。`--clear-image` 会将环境恢复为默认模板。`tuist sandbox environment list` 会显示每个环境启动的镜像。

镜像的 **概览** 选项卡展示了随时间推移基于它启动的运行器作业与沙盒数量，以及引用它的配置和环境数量。

## 更新它 {#update}

要更改镜像，请直接更新它，而不是注册新镜像。配置和环境会继续通过名称和 ID 指向它：

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

在构建更新时，镜像会继续运行其当前版本。更新转换完成后，新的作业和会话将使用它。如果更新失败，则不会发生任何变化。“ **版本** ”选项卡，或 `tuist runner image versions <image-id>` 命令，会列出该镜像运行过的所有版本，并标记当前版本。

如果镜像从未成功转换（例如首次构建失败），则会在原地获取新源。在仪表盘中，使用 **编辑** 按钮修改镜像的 Dockerfile 并重新构建。

## 删除它 {#delete}

如果镜像正在构建中，或者正被运行器配置或代理环境使用，Tuist 会拒绝删除，并指出具体是哪些配置在使用该镜像。请先从这些配置中移除该镜像，然后再从控制台删除，或使用 `tuist runner image delete <image-id>` 命令删除。Tuist 会在几小时内从其镜像仓库中清除通过 Dockerfile 构建的内容。

## API 和 MCP {#api-and-mcp}

上述所有功能也可通过 [Tuist API](https://tuist.dev/api/docs) 的 `/api/accounts/{account_handle}/images` 端点，以及 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 服务器</.localized_link>的账户镜像工具来使用。镜像的 `used_by` 字段列出了选择它的配置和环境。要通过 API 清除配置或智能体环境中的镜像，请发送空的 `account_image_id`。.
