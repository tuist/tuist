---
{
  "title": "Build Insights",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Build Insights ile Xcode, Gradle, Bazel, Elixir, Rust ve Struo projeleri için derleme performansını takip edin."
}
---
# Build Insights {#build-insights}

Yerel ve CI derleme performansını takip etmek için Build Insights'ı kullanın. Şu anda Xcode, Gradle, Bazel, Elixir, Rust ve Struo'yu desteklemektedir. Yavaş derlemelerin ve artan CI maliyetlerinin adım adım incelenmesi için bkz. [Yavaş derlemeler](https://tuist.dev/solutions/slow-builds) ve [CI maliyetleri](https://tuist.dev/solutions/ci-costs).

Bir derleme başarısız olduğunda veya derleme süreleri arttığında ekibinizi bilgilendirmek için <.localized_link href="/guides/features/automations">Automations</.localized_link> kullanın.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode scheme post-action timings, build settings, and build metadata in the Tuist dashboard."
    link="/guides/features/build-insights/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Track build insights in Tuist generated projects with custom schemes."
    link="/guides/features/build-insights/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle task timing and cache effectiveness with the Tuist Gradle plugin."
    link="/guides/features/build-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel command duration, cache totals, and critical-path diagnostics through the Build Event Protocol."
    link="/guides/features/build-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track how long your Elixir project takes to compile, its warnings, and the files that hold a build back."
    link="/guides/features/build-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo command duration, observed rustc invocations, and compiler diagnostics with the Tuist CLI."
    link="/guides/features/build-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Follow runs live and inspect graph actions, durations, failures, and cache decisions."
    link="/guides/features/build-insights/struo"
/>
</.home_cards>

## Bir sürüm kaydet {#record-a-release}

Dağıtım hizmetiniz bir derlemeyi kullanıcılara sunduktan sonra, pipeline'ınızda sürümü kaydedin. Bu komut yalnızca dağıtılanı kaydeder. Derlemeyi yayınlamaz.

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

Build Insights'tan derleme kimliğini, `bazel build` için çağrı kimliğini veya bir Struo derlemesi için çalıştırma kimliğini kullanın. Tuist, derlemeyi projenin yapılandırılmış derleme sisteminde arar. Bir sürümü kaydetmeden önce derleme raporunun görünmesini bekleyin.

Tuist'i kendiniz barındırıyorsanız, bu komutu CI'a eklemeden önce tüm sunucu kopyalarını yükseltin. Eski istemciler derlemeleri bildirmeye devam edebilir. Yalnızca `tuist build release` yeni uç noktaya ihtiyaç duyar. Sunucu bunu desteklemiyorsa, komut bir sürüm kaydetmeden başarısız olur.

Kanal varsayılan olarak `production` olur. Aynı derlemeyi `beta` ve `production` için ayrı ayrı bildirebilirsiniz. Tuist, `--released-at 2026-12-16T10:00:00Z` geçmediğiniz sürece ilk bildirim zamanını kaydeder. Yeniden deneme orijinal zamanı korur. Aynı derleme ve kanal için farklı bir sürüm veya açık bir zaman bir çakışma döndürür. Tuist, zaman damgalarını UTC olarak mikrosaniye cinsinden karşılaştırır.

build-write erişimiyle, `{"version":"3.2.0","channel":"production"}` gibi bir JSON gövdesiyle `PUT /api/projects/acme/mobile/builds/{build_id}/release` isteği de gönderebilirsiniz. build-read erişimiyle geçmişi okumak için `GET /api/projects/acme/mobile/releases?channel=production` kullanın. `channel` ile filtreleyin, `version` veya `build_id`. Sonuçlar en yeni sürümden başlar. Sonraki 50 sürümü getirmek için `has_more` true olduğu sürece `page` değerini 1'den itibaren artırın.
