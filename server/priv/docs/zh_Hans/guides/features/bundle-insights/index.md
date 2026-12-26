---
{
  "title": "Bundle 洞察",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "借助 Tuist Bundle 洞察，追踪 iOS 和 Android 包体积，在发布前发现体积回退问题，并保持应用精简。"
}
---
# Bundle 洞察 {#bundle-insights}

随着应用功能的增加，包体积会不断增长。部分增长不可避免，但很多增长完全可以避免：重复的资源、未使用的符号以及平台特定的冗余都会导致体积膨胀。Tuist Bundle 洞察同时支持 **Apple** 和 **Android** 平台包，提供丰富的工具与洞察，助你保持应用体积精简，并追踪体积随时间的变化趋势。

使用 <.localized_link href="/guides/features/automations#project-regressions">Automations</.localized_link>，当发布分支上的安装或下载体积增加时通知团队。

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
