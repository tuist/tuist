---
{
  "title": "Шардирование тестов",
  "titleTemplate": ":title · Возможности · Руководства · Tuist",
  "description": "Распределяйте тесты между несколькими раннерами CI, чтобы ускорить выполнение набора тестов с помощью шардирования тестов в Tuist."
}
---
# Шардирование тестов {#test-sharding}

Современные хосты CI предоставляют многоядерные среды, позволяющие в определенной степени параллелизовать тесты. Однако бывают ситуации, когда возможностей одного хоста недостаточно, например, когда вы ограничены количеством одновременно запускаемых симуляторов или когда ваш набор тестов просто перерастает одну машину.

В таких случаях нужна система, которая распределяет тесты между несколькими раннерами CI и агрегирует результаты в единое представление. Именно это и делает шардирование тестов.

Tuist использует исторические данные о времени выполнения тестов для интеллектуальной балансировки нагрузки между шардами с помощью [алгоритма bin-packing](https://en.wikipedia.org/wiki/Bin_packing_problem), чтобы каждый раннер завершал работу примерно в одно и то же время. Результаты со всех шардов автоматически агрегируются в <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>, предоставляя единое представление о наборе тестов по всем шардам. Шардирование сокращает реальное время выполнения, но может увеличить машинное время; [Медленные тесты](https://tuist.dev/solutions/slow-tests) и [расходы на CI](https://tuist.dev/solutions/ci-costs) рассказывают, как найти баланс между ними.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Shard Xcode tests across parallel CI runners."
    link="/guides/features/test-sharding/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Shard tests in Tuist generated projects across parallel CI runners."
    link="/guides/features/test-sharding/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Shard Gradle tests across parallel CI runners."
    link="/guides/features/test-sharding/gradle"
/>
  <.home_card
    title="Elixir"
    details="Shard the tests of your Elixir project across parallel CI runners."
    link="/guides/features/test-sharding/elixir"
/>
  <.home_card
    title="Rust"
    details="Distribute Cargo test targets across parallel CI workers."
    link="/guides/features/test-sharding/rust"
/>
  <.home_card
    title="Struo"
    details="Distribute discovered Struo test batches across CI workers with a hosted plan and combined results."
    link="/guides/features/test-sharding/struo"
/>
</.home_cards>
