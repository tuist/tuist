---
{
  "title": "ტესტების ინსაითები",
  "titleTemplate": ":title · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist Test Insights-ის საშუალებით აღმოაჩინეთ არასტაბილური და ნელი ტესტები Xcode, Gradle, Bazel, Elixir, Rust და Struo პროექტებში."
}
---
# ტესტების ინსაითები {#test-insights}

გამოიყენეთ ტესტების ინსაითები თქვენი ტესტების ნაკრების მდგომარეობის მონიტორინგისთვის ნელი ტესტების იდენტიფიცირებით, არასტაბილური ტესტების თვალთვალით და CI-ის წარუმატებელი გაშვებების სწრაფად გაგებით. ის ამჟამად მხარს უჭერს Xcode, Gradle, Bazel, Elixir, Rust და Struo-ს. ხელმისაწვდომი შედეგები და დრო დამოკიდებულია თქვენს runner-ზე. იმისათვის, რომ მიყვეთ, თუ რომელ კოდს ასრულებენ თქვენი ტესტები მხარდაჭერილ ბილდ სისტემებში, იხილეთ <.localized_link href="/guides/features/test-code-coverage">კოდის დაფარვა</.localized_link>. მითითებებისთვის [ნელი ტესტები](https://tuist.dev/solutions/slow-tests) და [არასტაბილური ტესტები](https://tuist.dev/solutions/flaky-tests), იხილეთ ამოხსნის სახელმძღვანელოები.

გამოიყენეთ <.localized_link href="/guides/features/automations">ავტომატიზაცია</.localized_link>, რათა აცნობოთ თქვენს გუნდს ტესტების წარუმატებელი გაშვებების შესახებ, მონიშნოთ ნელი ტესტები ან კარანტინში მოათავსოთ არასტაბილური ტესტები.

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
