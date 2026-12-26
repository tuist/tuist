---
{
  "title": "Build Insights",
  "titleTemplate": ":title · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist Build Insights-ის საშუალებით თვალყური ადევნეთ ბილდების წარმადობას Xcode, Gradle, Bazel, Elixir, Rust და Struo პროექტებში."
}
---
# Build Insights {#build-insights}

გამოიყენეთ Build Insights ლოკალური და CI ბილდების წარმადობაზე თვალყურის სადევნებლად. ის ამჟამად მხარს უჭერს Xcode, Gradle, Bazel, Elixir, Rust და Struo-ს. ნელი ბილდებისა და CI ხარჯების ზრდის ეტაპობრივი კვლევისთვის იხილეთ [ნელი ბილდები](https://tuist.dev/solutions/slow-builds) და [CI ხარჯები](https://tuist.dev/solutions/ci-costs).

გამოიყენეთ <.localized_link href="/guides/features/automations">ავტომატიზაციები</.localized_link> გუნდის შესატყობინებლად, როდესაც ბილდი ვერ ხერხდება ან ბილდის დრო იზრდება.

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

## რელიზის ჩაწერა {#record-a-release}

მას შემდეგ, რაც თქვენი დისტრიბუციის სერვისი ბილდს მომხმარებლებისთვის ხელმისაწვდომს გახდის, ჩაწერეთ რელიზი თქვენს პაიპლაინში. ეს ბრძანება მხოლოდ ფიქსაციას ახდენს იმისა, რაც გამოუშვით. ის არ აქვეყნებს ბილდს.

```sh
tuist build release "$BUILD_ID" --project acme/mobile --version 3.2.0 --channel production
```

გამოიყენეთ ბილდის ID Build Insights-დან, `bazel build`-ის invocation ID, ან Struo-ს ბილდის run ID. Tuist ბილდს პროექტის მორგებულ ბილდ-სისტემაში ეძებს. რელიზის ჩაწერამდე დაელოდეთ ბილდის ანგარიშის გამოჩენას.

თუ Tuist-ს საკუთარ სერვერზე მასპინძლობთ, CI-ში ამ ბრძანების დამატებამდე განაახლეთ სერვერის ყველა რეპლიკა. ძველი კლიენტები ბილდების რეპორტინგს განაგრძობენ. მხოლოდ `tuist build release` საჭიროებს ახალ endpoint-ს. თუ სერვერს ის არ გააჩნია, ბრძანება ვერ შესრულდება და რელიზი არ ჩაიწერება.

არხის ნაგულისხმევი მნიშვნელობაა `production`. შეგიძლიათ ერთი და იგივე ბილდი ცალ-ცალკე დაარეპორტოთ `beta` და `production` არხებზე. Tuist იწერს პირველი რეპორტის დროს, თუ არ გადასცემთ `--released-at 2026-12-16T10:00:00Z`. ხელახალი ცდა ინარჩუნებს საწყის დროს. განსხვავებული ვერსია ან პირდაპირ მითითებული დრო იგივე ბილდისა და არხისთვის კონფლიქტს აბრუნებს. Tuist ადარებს UTC დროის შტამპებს მიკროწამების სიზუსტით.

build-write წვდომით, შეგიძლიათ ასევე გაგზავნოთ `PUT /api/projects/acme/mobile/builds/{build_id}/release` JSON სხეულით, მაგალითად, `{"version":"3.2.0","channel":"production"}`. ისტორიის წასაკითხად build-read წვდომით, გამოიყენეთ `GET /api/projects/acme/mobile/releases?channel=production`. გაფილტვრა `channel`-ით, `version` ან `build_id`. შედეგები იწყება უახლესი რელიზით. გაზარდეთ `page` 1-დან, სანამ `has_more` true-ა, მომდევნო 50 რელიზის მისაღებად.
