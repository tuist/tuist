---
{
  "title": "Test Insights",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Test Insights ile Xcode, Gradle, Bazel, Elixir, Rust ve Struo projelerindeki kararsız ve yavaş testleri belirleyin."
}
---
# Test Insights {#test-insights}

Test Insights ile test paketinizin sağlığını izleyebilir, yavaş testleri belirleyebilir, kararsız testleri takip edebilir ve başarısız CI çalıştırmalarını hızlıca anlayabilirsiniz. Şu anda Xcode, Gradle, Bazel, Elixir, Rust ve Struo desteklenmektedir. Mevcut sonuçlar ve süreler çalıştırıcınıza bağlıdır. Testlerinizin desteklenen derleme sistemlerinde hangi kodu çalıştırdığını görmek için bkz. <.localized_link href="/guides/features/test-code-coverage">Kod Kapsamı</.localized_link>. Şu konularla ilgili rehberlik için [yavaş testler](https://tuist.dev/solutions/slow-tests) ve [kararsız testler](https://tuist.dev/solutions/flaky-tests), çözüm kılavuzlarına bakın.

Ekibinizi başarısız test çalıştırmaları konusunda bilgilendirmek, yavaş testleri işaretlemek veya kararsız testleri karantinaya almak için <.localized_link href="/guides/features/automations">Otomasyonlar</.localized_link>'ı kullanın.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode test analytics using scheme post-actions and the Tuist CLI."
    link="/guides/features/test-insights/xcode"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle test analytics with the Tuist Gradle plugin."
    link="/guides/features/test-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel test analytics by running tests through tuist bazel test."
    link="/guides/features/test-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track the tests of your Elixir project with the Tuist Hex package."
    link="/guides/features/test-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo test outcomes, suite durations, and doctests with your usual test command."
    link="/guides/features/test-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Track reported test targets, suites, cases, failures, and retry attempts through Struo's native integration."
    link="/guides/features/test-insights/struo"
/>
</.home_cards>
