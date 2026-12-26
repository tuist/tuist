---
{
  "title": "Test Sharding",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Distribuye tests en múltiples runners de CI para acelerar tu suite de tests con Test Sharding de Tuist."
}
---
# Test Sharding {#test-sharding}

Los hosts de CI modernos ofrecen entornos multinúcleo que permiten cierto grado de paralelización de tests. Sin embargo, hay escenarios en los que necesitas ir más allá de lo que un solo host puede ofrecer, por ejemplo, cuando estás limitado por la cantidad de simuladores que puedes ejecutar simultáneamente, o cuando tu suite de tests simplemente supera la capacidad de una sola máquina.

En esos casos, necesitas un sistema que distribuya los tests en múltiples runners de CI y agregue los resultados en una vista unificada. Eso es exactamente lo que hace el test sharding.

Tuist utiliza datos históricos de tiempo de tests para equilibrar inteligentemente la carga entre shards mediante un [algoritmo de empaquetado](https://en.wikipedia.org/wiki/Bin_packing_problem), para que cada runner termine aproximadamente al mismo tiempo. Los resultados de todos los shards se agregan automáticamente en <.localized_link href="/guides/features/test-insights">Análisis de tests</.localized_link>, lo que te ofrece una vista unificada de tu suite de tests en todos los shards. El sharding reduce el tiempo real de ejecución, pero puede aumentar el tiempo de máquina; [Tests lentos](https://tuist.dev/solutions/slow-tests) y [costes de CI](https://tuist.dev/solutions/ci-costs) explican cómo sopesar ambos.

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
