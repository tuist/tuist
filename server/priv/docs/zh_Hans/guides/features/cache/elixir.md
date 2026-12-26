---
title: Elixir 缓存
titleTemplate: ":title · 缓存 · 指南 · Tuist"
description: 为你的 Elixir 项目启用依赖缓存，并继续使用 Mix。
---

# Elixir 缓存

Tuist 可在本地和 CI 构建之间复用已编译的依赖。只需启用一次，
然后继续使用 `mix compile` 和 `mix test`.

## 设置

按照 <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">开始使用 Elixir</.localized_link> 。共享设置可在提供构建和测试洞察的同时启用依赖缓存；无需额外的缓存设置。

`cache: true` 会自动选择受支持的 Hex 和 Git 依赖；你无需
列出它们。原生/自定义编译和本地依赖继续
通过 Mix 正常进行。你的应用程序源文件不会被缓存。

## 照常构建

```sh
mix compile
mix test
```

当依赖需要编译时，Tuist 会先检查本地缓存，然后检查共享的
远程缓存。未命中时会正常编译，并将结果存储以供后续构建使用。
Mix 认为是最新的受支持的已选依赖，在其编译输出存在且有效时算作本地
命中；无需进行缓存查找
。如果身份验证或缓存不可用，Mix 仍会正常编译。

## 查看缓存命中情况

打开 **Mix 缓存** 项目仪表板中的“Mix 缓存”，查看命中率、传输量和最近的
构建。选择某个构建的 **Mix 缓存** 选项卡，查看哪些任务命中或未命中。
**CAS 输出** 显示实际的远程下载和上传；本地命中不会创建
远程传输记录。复用已是最新的输出会计入命中率，
但不会产生传输字节数、恢复延迟或节省的预估时间。

要尝试恢复，请清理受支持依赖的编译输出并重新构建：

```sh
mix deps.clean nimble_options --build
mix compile
```

将 `nimble_options` 替换为你的项目使用的已
填充缓存的依赖。保持相同的 Mix 环境和编译器设置。

## 仅在需要时自定义

大多数项目可以保留 `cache: true`。对例外情况使用关键字列表：

```elixir
tuist: [
  project: "your-account/your-project",
  cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
]
```

- **额外的编译时输入：** 使用 `inputs: ["schemas"]`
  和环境变量使用 `env: ["COMPILER_OPTION"]`.
- **仅限本地：** set `remote: false`.
- **无远程上传：** set `upload: false`。服务器权限仍控制访问。
- **禁用缓存：** set `cache: false`.

> [!IMPORTANT]
> 编译过程可执行任意 Elixir 代码。请声明额外的输入并
> 排除那些包含依赖时间或网络的代码，或其副作用必须
> 在每次构建时运行。缓存产物可能包含机密信息，且缓存写入方是
> 受信任的代码生产者：请勿向不受信任的作业授予缓存写入凭据。

关于依赖选择、跨不同检出路径复用、问题排查
及实现细节，请参阅
<.localized_link href="/guides/features/cache/elixir-advanced">高级 Elixir 缓存配置</.localized_link>.
