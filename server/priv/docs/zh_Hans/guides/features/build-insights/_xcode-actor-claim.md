## 报告参与者声明 {#report-actor-claim}

创建报告的请求仅在显式设置 `x-tuist-actor-id` 可选标头时才会包含它，例如将其 `TUIST_ACTOR_ID` 设置为组织级标签，比如 `TUIST_ACTOR_ID=employee-123 tuist inspect build`。默认情况下不发送任何标签，且 Tuist 不会检测操作系统用户名。空的 `TUIST_ACTOR_ID` 会省略上报的标识符，但不会移除基于凭据的已验证身份。标识符必须是 1 至 128 字节的非空格可打印 ASCII 字符；无效的覆盖将被忽略且不会回退。如果自定义代理拒绝未知的标头，可通过空环境变量覆盖来禁用此功能。

已验证的个人凭据优先；否则，客户端上报的标识符将显示为 **未验证** ，且永远不会授予权限或自动链接到用户。标识符对任何可以查看项目报告的人都可见，包括项目公开时的公开查看者，并且会包含在数据导出中，因此请勿包含机密信息。这适用于构建、测试和命令事件报告。旧版服务器会忽略可选标头，而新版服务器可以接受不带该标头的旧版客户端。没有标识符的新版共享令牌报告会显示 **未知**, ，而不是发布组织；历史报告保留其先前的归属。构建和测试列表会区分已验证用户和未验证的上报标识符。除非自托管实例显式启用无凭据报告且客户端发现了该策略，否则仍然需要身份验证。

### Scheme 后置操作 {#actor-claim-post-actions}

参与者声明默认处于禁用状态。要为 Scheme 后置操作配置声明，请在 `TUIST_ACTOR_ID` 该脚本中设置它，而不是依赖 shell 导出。从 Dock 启动的 Xcode 不会继承自 `~/.zshrc`的变量。要使用 Homebrew 显式抑制已配置的声明，请使用：

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export TUIST_ACTOR_ID=""
tuist inspect build
```

使用 Mise 时，请在 Mise 加载其环境后覆盖该值：

```sh
$HOME/.local/bin/mise x -C "$SRCROOT" -- env TUIST_ACTOR_ID="" tuist inspect build
```

使用显式标签而不是空值来启用此功能。
