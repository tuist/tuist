---
{
  "title": "文档",
  "titleTemplate": ":title · 代码 · 贡献者 · Tuist",
  "description": "为 Tuist 文档站点做贡献。"
}
---
# 文档 {#docs}

来源： [github.com/tuist/tuist/tree/main/server/priv/docs](https://github.com/tuist/tuist/tree/main/server/priv/docs)

## 用途 {#what-it-is-for}

文档站点托管了 Tuist 的产品与贡献者文档。它是 Tuist 服务器（一款 Phoenix 应用）的一部分，用于渲染位于 `server/priv/docs/en` 在 `/docs`.

## 如何贡献 {#how-to-contribute}

编辑位于 `server/priv/docs/en`。翻译由单独的流程管理，因此请勿编辑其他语言目录。侧边栏定义在 `server/lib/tuist/docs_sidebar.ex`；在此处添加新页面以便读者查找。

当多个页面共享相同文本时，例如不同构建系统中的相同章节，请将其放入文件名以 `_` 开头的文件中，并将该文件放在这些页面旁边，然后通过 `@snippet:` HTML 注释引入该文件，就像不稳定测试页面那样。以 `_` 开头的文件不会单独作为页面发布。

### 本地设置 {#set-up-locally}

从 `server` 目录运行服务器，并遵循其 [设置说明](https://github.com/tuist/tuist/blob/main/server/AGENTS.md):

```bash
cd server
mise install
mise run dev
```

然后打开 [http://localhost:8080/en/docs](http://localhost:8080/en/docs).

### 生成内容 {#generated-content}

CLI 参考文档根据最新 CLI 发布的命令规范生成，因此无需在本地构建。

ProjectDescription API 参考文档作为 DocC 站点单独托管在 [projectdescription.tuist.dev](https://projectdescription.tuist.dev)。要在本地构建，请运行 `mise run docs:project-description` ，从仓库根目录执行。
