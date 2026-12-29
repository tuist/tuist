## 私有网络下的免凭证上报 {#network-trusted-publishing}

自托管部署允许开发者在免登录状态下发布已完成的报告。运维人员必须配置 `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` 实例，并按照 <.localized_link href="/guides/server/self-host/server#network-trusted-access">自托管指南</.localized_link>。此设置适用于所有受支持的项目，且无法通过控制台进行配置。请在 scheme post-action 或终端所使用的环境中配置自托管 URL 和项目。当缺少凭证时，CLI 会自动发现实例策略：

```sh
export TUIST_URL="https://tuist.internal.example"
tuist inspect build
# To publish local test results:
tuist inspect test
```

在确实缺少凭证的情况下，活动日志和 XCResult 包将在本地解析并作为结构化报告发送。系统不会提交任何原始归档、附件、覆盖率或历史记录上传、远程处理器、分片引用或选择性执行证据。报告依然可见，但无法更新已认证测试用例的状态，也无法触发隔离或失败自动化。控制台及其他特权命令仍需登录。除非实例单独启用了网络信任的缓存访问权限或已配置凭证，否则请保持缓存集成处于禁用状态。

现有凭证将保持认证状态。无效、损坏、为空或刷新被拒绝的凭证会直接失效并保留在磁盘上，因此后续命令不会悄然变为未认证状态。请重新登录或主动注销以进行恢复。在升级免凭证客户端之前，请将所有服务器副本升级至支持自动发现的版本，并配置最终的服务器 URL，且不使用重定向。不支持自动发现的旧版服务器、已禁用的实例以及自动发现失败的情况仍需进行身份验证。无需在客户端进行额外配置。请设置 `TUIST_ACTOR_ID=""` 以独立省略已配置的操作者声明；已验证的凭证身份不受影响。
