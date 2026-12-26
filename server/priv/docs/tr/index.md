---
{
  "title": "Tuist nedir?",
  "description": "Tuist, mühendislik ekipleri ve kodlama ajanları için bir derleme platformudur. Xcode, Gradle, Bazel, Elixir ve Rust için derleme ve test iş akışlarını destekler; Struo desteği canary aşamasındadır. Özellikler araç zincirine göre değişiklik gösterir ve Rust derleme önbelleğe alma özelliği deneyseldir."
}
---

# Ekipler ve kodlama ajanları için bir derleme platformu

**Tuist, mühendislik ekipleri ve kodlama ajanları için bir derleme platformudur.** Xcode, Gradle, Bazel, Elixir ve Rust için derleme ve test iş akışlarını destekler; Struo desteği canary aşamasındadır. Halihazırda kullandığınız derleme sistemlerinin yerini almak yerine onlarla birlikte çalışır. Kullanılabilir özellikler araç zincirinize bağlıdır: Rust projeleri, doctest'ler, kararsız test algılama ve deneysel derleme önbelleğe alma dahil olmak üzere Cargo derleme ve test içgörülerine erişir. Struo; paylaşılan önbelleğe alma, derleme ve test içgörüleri, parçalama ve desteklenen uygulama önizlemeleri için doğrudan bağlanır.

Derleme sisteminiz için <.localized_link href="/guides/get-started">Başlarken yollarından</.localized_link> birini izleyin. Struo, Tuist CLI olmadan doğrudan bağlanır; diğer yollar hangi Tuist araçlarının kurulacağını açıklar.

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

## Büyük ölçekte yazılım yayınlayan ekiplerin güvenini kazanmıştır

Okuyun [müşteri hikayelerini](https://tuist.dev/customers) ekiplerin benimsediği iş akışları ve bildirdikleri sonuçlar için.
