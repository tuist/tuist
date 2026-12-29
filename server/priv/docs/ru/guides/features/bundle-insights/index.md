---
{
  "title": "Аналитика бандлов",
  "titleTemplate": ":title · Возможности · Руководства · Tuist",
  "description": "Отслеживайте размер бандлов iOS и Android, выявляйте регрессии до релиза и поддерживайте компактность приложения с помощью Tuist Bundle Insights."
}
---
# Аналитика бандлов {#bundle-insights}

По мере добавления новых возможностей в приложение размер бандла постоянно растет. Часть этого роста неизбежна, но значительную её часть можно предотвратить: дублирующиеся ресурсы, неиспользуемые символы и платформенно-специфичные излишки, и всё это накапливается. Tuist Bundle Insights поддерживает как **Apple** и **Android** бандлы, предоставляя инструменты и аналитику для поддержания компактности приложения, а также отслеживает динамику изменения размера со временем.

Используйте <.localized_link href="/guides/features/automations#project-regressions">Автоматизации</.localized_link>, чтобы уведомить команду об увеличении размера установки или скачивания в релизной ветке.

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
