---
{
  "title": "არასტაბილური ტესტები",
  "titleTemplate": ":title · ტესტების ინსაითები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "ავტომატურად აღმოაჩინეთ და თვალყური ადევნეთ არასტაბილურ ტესტებს თქვენს CI პაიპლაინებში."
}
---
# არასტაბილური ტესტები {#flaky-tests}

არასტაბილური ტესტები არის ტესტები, რომლებიც ერთი და იგივე კოდით მრავალჯერადი გაშვებისას სხვადასხვა შედეგს (გავლას ან ჩავარდნას) იძლევა. ისინი ასუსტებენ ნდობას ტესტების ნაკრების მიმართ და აკარგვინებენ დეველოპერებს დროს ყალბი ჩავარდნების გამოძიებას. Tuist ავტომატურად აღმოაჩენს არასტაბილურ ტესტებს და გეხმარებათ დროთა განმავლობაში მათზე თვალყურის მიდევნებაში. გუნდურად მათი გამოძიებისა და შეკავებისთვის იხილეთ [არასტაბილური ტესტები](https://tuist.dev/solutions/flaky-tests). ინსტრუმენტისგან დამოუკიდებელი ახსნისთვის გავრცელებული მიზეზებისა და არასტაბილურობის გაზომვის შესახებ, იხილეთ <.localized_link href="/references/concepts/flaky-test">რა არის არასტაბილური ტესტი?</.localized_link>.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Detect, manage, and quarantine flaky tests in Xcode projects via tuist xcodebuild test."
    link="/guides/features/test-insights/flaky-tests/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Detect, manage, and quarantine flaky tests in Tuist generated projects via tuist test."
    link="/guides/features/test-insights/flaky-tests/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Detect and manage flaky tests in Gradle projects."
    link="/guides/features/test-insights/flaky-tests/gradle"
/>
  <.home_card
    title="Bazel"
    details="Detect, mute, and skip flaky Bazel test cases through tuist bazel test."
    link="/guides/features/test-insights/flaky-tests/bazel"
/>
  <.home_card
    title="Elixir"
    details="Detect and manage flaky tests in Elixir projects with test retries."
    link="/guides/features/test-insights/flaky-tests/elixir"
/>
  <.home_card
    title="Rust"
    details="Detect and investigate flaky Cargo tests using results across CI runs."
    link="/guides/features/test-insights/flaky-tests/rust"
/>
  <.home_card
    title="Struo"
    details="Investigate inconsistent test results through reported retry attempts and CI history."
    link="/guides/features/test-insights/flaky-tests/struo"
/>
</.home_cards>
