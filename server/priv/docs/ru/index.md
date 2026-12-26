---
{
  "title": "Что такое Tuist?",
  "description": "Tuist — это платформа сборки, созданная для инженерных команд и их агентов для написания кода. Она поддерживает процессы сборки и тестирования в Xcode, Gradle, Bazel, Elixir и Rust; поддержка Struo находится на стадии canary. Набор функций зависит от используемого инструментария, а кэширование компиляции для Rust носит экспериментальный характер."
}
---

# Платформа сборки для команд и их агентов для написания кода

**Tuist — это платформа сборки для инженерных команд и их агентов для написания кода.** Она поддерживает процессы сборки и тестирования в Xcode, Gradle, Bazel, Elixir и Rust; поддержка Struo находится на стадии canary. Она работает с уже используемыми вами системами сборки, а не заменяет их. Доступные функции зависят от инструментария: проекты на Rust получают аналитику сборки и тестирования Cargo, включая doctests, обнаружение нестабильных тестов и экспериментальное кэширование компиляции. Struo подключается нативно для общего кэширования, аналитики сборки и тестирования, шардирования и предварительного просмотра поддерживаемых приложений.

Выберите один из <.localized_link href="/guides/get-started">путей начала работы</.localized_link> для вашей системы сборки. Struo подключается напрямую без использования CLI Tuist; другие пути объясняют, какие инструменты Tuist необходимо установить.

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

## Нам доверяют команды, выпускающие продукты в промышленных масштабах

Читайте [истории клиентов](https://tuist.dev/customers) о рабочих процессах, которые внедрили команды, и о результатах, которых они достигли.
