---
{
  "title": "T3 Code",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 的 Linux 和 macOS 沙盒上运行 T3 Code，它们在 T3 Code 中显示为 Tuist Linux 和 Tuist macOS。"
}
---
# T3 Code {#t3-code}

运行 [T3 Code](https://t3.codes) 在 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>上运行，让代理及其线程驻留在你托管的机器上，而非个人电脑。在 T3 Code 中，它们显示为 **Tuist Linux** 和 **Tuist macOS**, 与你的本地计算机并列，你可以在启动线程时选择其一。Linux 沙盒是<.localized_link href="/guides/features/sandboxes#persistent">持久化的</.localized_link>：当没有 T3 Code 窗口连接时它会休眠，再次打开 T3 Code 时唤醒。Mac 沙盒适用于需要 Xcode 的工作。

## 前提条件 {#requirements}

- 你的电脑上需安装 Node.js 22.19 或更高版本。
- T3 Code 桌面应用或任何浏览器。
- 一个具有沙盒权限的 Tuist 账号。使用 `tuist auth login` 登录，或将 `TUIST_TOKEN` 设置为具有 `account:sandboxes:write` 作用域的<.localized_link href="/guides/server/authentication#account-tokens">账号令牌</.localized_link>。

## 在桌面应用添加沙盒 {#ssh}

桌面应用通过 SSH 连接到其他机器，而 Tuist 沙盒正是作为这样的机器运行。只需运行一次以下命令：

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

该命令会创建一个名为 `t3-code` 的持久化 Linux 沙盒和一个名为 `t3-code-macos` 的 Mac 沙盒，将 `tuist-linux` 和 `tuist-macos` 主机添加到你的 `~/.ssh/config` 中，并分别连接它们以验证是否正常工作。首次运行时，`ssh` 会要求你接受主机密钥，如果你的 SSH 密钥尚未添加到 Tuist 配置中，还会显示一个添加链接；<.localized_link href="/guides/features/sandboxes#ssh">通过 SSH 连接</.localized_link> 页面提供了用于比对的指纹。

然后，在 T3 Code 中打开 **设置 > 环境**, 选择 **添加环境 > SSH** 并选择 `tuist-linux` 或 `tuist-macos`。T3 Code 会在沙盒中安装并启动其服务，并通过 SSH 连接进行访问，因此没有任何公开内容，也无需配对链接。

- **T3 Code 连接期间沙盒保持唤醒状态**, 并产生计费。断开连接后，它会在空闲时暂停。
- **T3 Code 连接时会将其唤醒**, ，适用于 Linux 和 macOS。如果 Mac 已休眠一段时间，可能需要几分钟才能恢复。
- **退出 T3 Code 会停止沙盒中的服务**, 以及在其中运行的代理。线程和文件会保留。如果希望在退出后让代理继续工作，请改用链接打开 T3 Code，如下所示。

`--platform`, `--name`, `--retention-days` 和 `--account` 的用法与 `open` 相同。使用其他名称的沙盒会生成类似 `tuist-linux-my-app` 的主机名.

## 通过链接打开 T3 Code {#open}

若要在浏览器、手机中访问，或让代理在退出 T3 Code 后继续工作，请在沙盒中运行服务并与其配对：

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

首次运行时，会创建一个名为 `t3-code` 的持久化 Linux 沙盒和一个名为 `t3-code-macos` 的 Mac 沙盒，在两者中安装 T3 Code 并启动服务器，耗时约半分钟。随后打开与两者配对的 T3 Code 应用，并输出用于配对浏览器的链接。每个配对链接仅限使用一次。使用默认的 `--platform linux` 或 `--platform macos` 仅打开其中一个。

在另一台设备上再次运行，或在移除配对后重新运行以再次配对。它会复用相同的沙盒和服务器，耗时仅一两秒。

如果你属于多个 Tuist 账号，请添加 `--account <handle>` 或设置 `TUIST_ACCOUNT_HANDLE`。其他选项：

- `--name <name>` 使用另一个沙盒，例如每个项目一个。使用 `--platform all` 时，Mac 的名称会加上 `-macos` 后缀。
- `--retention-days <days>` 在 Linux 沙盒休眠达到指定天数且未被唤醒时将其删除。
- `--restart` 重启正在运行的 T3 Code 服务器，例如为其提供新的代理凭证。已配对的客户端保持配对状态。
- `--no-open` 仅打印链接，`--json` 则以 JSON 格式打印。

## 登录代理 {#agents}

新沙盒没有登录任何代理，因此 T3 Code 会要求你设置一个。选择 **设置** 在 T3 Code 设置中 Claude、Codex 或其他代理旁边的选项进行设置并登录；在沙盒上的操作与在个人电脑上完全一致。

若要在通过 `open` 启动 Claude 时跳过此步骤，请在运行 `open` 前设置 `ANTHROPIC_API_KEY`，或设置 `claude setup-token` 为 Claude 订阅打印的 `CLAUDE_CODE_OAUTH_TOKEN`。Tuist 会将其传递给启动的 T3 Code 服务，且不会存储该密钥。添加 `--restart` 可将其传递给已运行的服务。T3 Code 运行自己的 Codex 副本，该副本会忽略 `OPENAI_API_KEY`，因此请在 T3 Code 中登录 Codex。

## 通过链接休眠与唤醒 {#sleep}

在 Linux 上：

- **关闭 T3 Code 会让沙盒休眠。** 只要有任何 T3 Code 窗口处于连接状态，沙盒就会保持唤醒并计费。当所有窗口都关闭后，它会暂停，几个小时后其内存和文件会转移到存储中。
- **打开 T3 Code 会将其唤醒。** 暂停的沙盒响应时间不到一秒；处于存储中的沙盒大约需要 15 秒。T3 Code 服务器在这两种状态下都会保持运行，其线程和代理会保留在你离开时的状态。
- **它每次最多运行 24 小时。** 如果连续 24 小时没有暂停，即使 T3 Code 处于打开状态，沙盒也会暂停，下一次请求会将其唤醒。

在 macOS 上：

- **Mac 运行 T3 Code 6 小时** 从 `open` 启动服务器时开始计算，期间无论 T3 Code 是否处于打开状态，均会计费。
- **然后它会连同文件一起休眠。** 其代码仓库和 T3 Code 线程保留 30 天；Mac 与 CI 共享主机，因此运行中的进程不予保留。
- **运行 `open --platform macos` 将其唤醒。** 此过程耗时约一两分钟，并重新启动 T3 Code 服务器。T3 Code 保持配对状态，因此应用无需新链接即可重连。在此之前，T3 Code 会将 Tuist macOS 显示为离线：直接打开 T3 Code 无法唤醒 Mac。

## 安全性 {#security}

通过 [SSH](#ssh)，只有能够访问沙盒的成员才能连接，且 T3 Code 没有 URL。

使用 `open` 时，每个沙盒的 T3 Code URL 是公开的，因为 T3 Code 应用无法登录 Tuist，并且它接受来自其他源的请求，因为 T3 Code 应用从其自身的窗口进行连接。任何拥有 Linux URL 的人都可以唤醒你付费的沙盒，但 T3 Code 仅允许通过一次性链接配对的客户端接入。请妥善保管配对链接，并在 T3 Code 设置中移除不再使用的配对。T3 Code 会将每个配对客户端的地址显示为 `127.0.0.1`，因为 Tuist 是从沙盒内部连接到它的。

## 删除沙盒 {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

这将删除沙盒，包括 T3 Code 的线程以及你克隆到其中的所有内容，以及它们在 `~/.ssh/config` 中的主机配置. `--platform` 和 `--name` 的选择方式与 `open` 相同.
