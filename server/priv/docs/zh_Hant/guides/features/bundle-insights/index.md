---
{
  "title": "Bundle 洞察",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "追蹤 iOS 和 Android 的 Bundle 大小，在發布前發現退化問題，並使用 Tuist Bundle 洞察保持應用程式輕量。"
}
---
# Bundle 洞察 {#bundle-insights}

隨著應用程式新增更多功能，Bundle 大小也會持續增加。其中有些增長不可避免，但也有許多可以避免：重複的資源、未使用的符號以及特定平台的冗餘都會不斷累積。Tuist Bundle 洞察同時支援 **Apple** 和 **Android** Bundle，提供工具與洞察以協助保持應用程式輕量，並持續追蹤其大小趨勢。

使用 <.localized_link href="/guides/features/automations#project-regressions">自動化</.localized_link> 功能，當發布分支的安裝或下載大小增加時通知團隊。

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
