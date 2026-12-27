## CI 中的构建洞察 {#continuous-integration}

要在 CI 中跟踪构建洞察，请确保 CI 已 <.localized_link href="/guides/server/authentication#continuous-integration">通过身份验证</.localized_link>.

对于基于 xcodebuild 的 CI，你需要：
- 使用 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 调用 `xcodebuild` 操作时。
- 添加 `-resultBundlePath` 到你的 `xcodebuild` 命令中。

如果没有 `-resultBundlePath`，则不会生成所需的活动日志和结果包，并且 `tuist inspect build` 无法分析构建。
