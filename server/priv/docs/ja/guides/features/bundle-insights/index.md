---
{
  "title": "バンドルインサイト",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuist Bundle InsightsでiOSおよびAndroidのバンドルサイズを追跡し、リリース前にリグレッションを検出して、アプリを軽量に保ちましょう。"
}
---
# バンドルインサイト {#bundle-insights}

アプリに機能を追加するにつれて、バンドルサイズは増大し続けます。その増加には避けられないものもありますが、多くは避けられます。重複するアセット、未使用のシンボル、プラットフォーム固有の無駄などが積み重なるためです。Tuist Bundle Insightsは **Apple** と **Android** バンドルに対応し、アプリサイズを小さく保つためのツールとインサイトを提供するとともに、経時的なトレンドを追跡します。

<.localized_link href="/guides/features/automations#project-regressions">Automations</.localized_link>を使用して、リリースブランチでインストールサイズまたはダウンロードサイズが増加した際にチームへ通知します。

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
