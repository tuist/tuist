## Аналитика сборок в CI {#continuous-integration}

Чтобы отслеживать аналитику сборок в CI, убедитесь, что CI <.localized_link href="/guides/server/authentication#continuous-integration">аутентифицирован</.localized_link>.

Для CI на основе xcodebuild необходимо:
- Используйте <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> при вызове `xcodebuild` действий.
- Добавьте `-resultBundlePath` к вашей `xcodebuild` команде.

Без `-resultBundlePath`, необходимые журналы активности и бандлы результатов не создаются, и `tuist inspect build` проанализировать сборку не удастся.
