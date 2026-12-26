## CI 建置洞察 {#continuous-integration}

若要在 CI 追蹤建置洞察，請確保 CI 已 <.localized_link href="/guides/server/authentication#continuous-integration">完成驗證</.localized_link>.

針對 Xcodebuild 驅動的 CI，你需要：
- 使用 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 叫用 `xcodebuild` 動作。
- 新增 `-resultBundlePath` 至你的 `xcodebuild` 指令。

若沒有 `-resultBundlePath`，將不會產生必要的活動紀錄與結果套件，且 `tuist inspect build` 無法分析建置。
