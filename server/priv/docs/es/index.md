---
{
  "title": "¿Qué es Tuist?",
  "description": "Tuist es una plataforma de compilación para equipos de ingeniería y sus agentes de programación. Admite flujos de trabajo de compilación y tests en Xcode, Gradle, Bazel, Elixir y Rust; el soporte para Struo está en fase canary. Las funcionalidades varían según la toolchain y la caché de compilación de Rust es experimental."
}
---

# Una plataforma de compilación para equipos y sus agentes de programación

**Tuist es una plataforma de compilación para equipos de ingeniería y sus agentes de programación.** Admite flujos de trabajo de compilación y tests en Xcode, Gradle, Bazel, Elixir y Rust; el soporte para Struo está en fase canary. Funciona con los sistemas de compilación que ya usas, sin reemplazarlos. Las funcionalidades disponibles dependen de tu toolchain: los proyectos de Rust obtienen análisis de compilación y tests de Cargo, incluidos doctests, detección de tests inestables y caché de compilación experimental. Struo se conecta de forma nativa para compartir caché, análisis de compilación y tests, sharding y previsualizaciones de aplicaciones compatibles.

Sigue una de las <.localized_link href="/guides/get-started">rutas de primer contacto</.localized_link> para tu sistema de compilación. Struo se conecta directamente sin la CLI de Tuist; las otras rutas explican qué herramientas de Tuist instalar.

<br/>

<.home_cards>
  <.home_card
    title="Cache"
    details="Share build outputs across your team and CI. Works with Xcode's compilation cache, Tuist's module cache, Gradle's build cache, Bazel's remote cache, Elixir's dependency cache, Rust's experimental compilation cache, and Struo's shared action cache."
    supported_for="apple,gradle,bazel,elixir,rust,struo"
    link="/guides/features/cache"
/>
  <.home_card
    title="Build & test insights"
    details="Track build and test duration, failures, flakiness, and regressions across Xcode, Gradle, Bazel, Elixir, Rust, and Struo projects."
    supported_for="apple,gradle,bazel,elixir,rust,struo"
    link="/guides/features/build-insights"
/>
  <.home_card
    title="Selective testing"
    details="Skip unchanged test targets in generated Xcode projects, with an early-access coverage strategy for individual XCTest/XCUITest selection."
    link="/guides/features/selective-testing"
/>
  <.home_card
    title="Runners"
    details="Run CI on managed macOS and Linux runners, close to the same cache your developer machines use."
    link="/guides/features/runners"
/>
  <.home_card
    title="Previews"
    details="Share supported mobile apps, macOS apps, and macOS/Linux command-line tools through a URL. Build, signing, and recipient compatibility requirements apply."
    link="/guides/features/previews"
/>
  <.home_card
    title="Generated projects"
    details="Describe Xcode projects in Swift and generate them consistently. Reduce project-file conflicts and unlock the module cache."
    link="/guides/features/projects"
/>
  <.home_card
    title="Package Registry"
    details="Retrieve supported Swift packages through the registry protocol instead of cloning their Git repositories."
    link="/guides/features/package-registries/swift"
/>
  <.home_card
    title="Bundle size"
    details="Track supported Apple and Android bundle sizes over time and investigate size regressions."
    link="/guides/features/bundle-insights"
/>
</.home_cards>

## Con la confianza de equipos que entregan software a gran escala

Lee [casos de éxito](https://tuist.dev/customers) sobre los flujos de trabajo que adoptaron los equipos y los resultados que obtuvieron.
