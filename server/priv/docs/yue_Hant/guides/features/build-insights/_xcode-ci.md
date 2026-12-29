## CI 中嘅 Build Insights {#continuous-integration}

要喺 CI 追蹤 Build Insights，請確保 CI 已 <.localized_link href="/guides/server/authentication#continuous-integration">完成驗證</.localized_link>.

對於由 Xcodebuild 驅動嘅 CI，你需要：
- 使用 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 喺執行 `xcodebuild` 動作。
- 加入 `-resultBundlePath` 到你嘅 `xcodebuild` 指令。

如果冇 `-resultBundlePath`，就唔會產生所需嘅活動記錄同結果套件，而且 `tuist inspect build` 無法分析建構。
