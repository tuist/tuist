---
{
  "title": "번들 인사이트",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist 번들 인사이트로 iOS 및 Android 번들 크기를 추적하고, 릴리스 전에 회귀를 파악하여 앱을 가볍게 유지하세요."
}
---
# 번들 인사이트 {#bundle-insights}

앱에 기능을 추가할수록 번들 크기는 계속 커집니다. 이러한 증가 중 일부는 피할 수 없지만, 상당 부분은 그렇지 않습니다. 중복된 에셋, 사용되지 않는 심볼, 플랫폼별 불필요한 요소가 모두 누적되기 때문입니다. Tuist 번들 인사이트는 **Apple** 및 **Android** 번들을 지원하며, 앱 크기를 작게 유지하는 데 도움이 되는 도구와 인사이트를 제공하고 시간에 따른 변화를 추적합니다.

릴리스 브랜치에서 설치 또는 다운로드 크기가 증가할 때 팀에 알리려면 <.localized_link href="/guides/features/automations#project-regressions">자동화</.localized_link>를 사용하세요.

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
