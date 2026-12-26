---
{
  "title": "Bundle 分析",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "追蹤 iOS 同 Android Bundle 大小，喺發佈前發現回歸問題，並利用 Tuist Bundle Insights 保持 App 輕量化。"
}
---
# Bundle 分析 {#bundle-insights}

當你為 App 加入更多功能，Bundle 就會不斷增大。部分增長無可避免，但好多時其實可以避免：重複嘅資源、未使用嘅符號，同埋特定平台嘅冗餘都會積少成多。Tuist Bundle Insights 支援 **Apple** 同 **Android** Bundle，提供各種工具同分析幫你控制 App 體積，並追蹤其隨時間變化嘅趨勢。

使用 <.localized_link href="/guides/features/automations#project-regressions">Automations</.localized_link>，當 release branch 嘅安裝或下載大小增加時通知團隊。

<.home_cards>
  <.home_card
    title="Apple"
    details="Analyze .ipa, .xcarchive, and .app bundles for iOS, macOS, watchOS, and tvOS apps."
    link="/guides/features/bundle-insights/apple"
    supported_for="apple"
/>
  <.home_card
    title="Android"
    details="Analyze .aab and .apk bundles for Android apps."
    link="/guides/features/bundle-insights/android"
    supported_for="android"
/>
</.home_cards>
