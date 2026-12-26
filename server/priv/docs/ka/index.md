---
{
  "title": "რა არის Tuist?",
  "description": "Tuist არის ბილდ-პლატფორმა საინჟინრო გუნდებისა და მათი კოდის აგენტებისთვის. ის უზრუნველყოფს ბილდისა და ტესტების სამუშაო პროცესებს Xcode, Gradle, Bazel, Elixir და Rust-ისთვის; Struo-ის მხარდაჭერა canary სტადიაშია. ფუნქციები ინსტრუმენტარიაზეა დამოკიდებული, ხოლო Rust-ის კომპილაციის ქეშირება ექსპერიმენტულია."
}
---

# ბილდ-პლატფორმა გუნდებისა და მათი კოდის აგენტებისთვის

**Tuist არის ბილდ-პლატფორმა საინჟინრო გუნდებისა და მათი კოდის აგენტებისთვის.** ის უზრუნველყოფს ბილდისა და ტესტების სამუშაო პროცესებს Xcode, Gradle, Bazel, Elixir და Rust-ისთვის; Struo-ის მხარდაჭერა canary სტადიაშია. ის მუშაობს თქვენს მიერ უკვე გამოყენებულ ბილდ-სისტემებთან მათი ჩანაცვლების ნაცვლად. ხელმისაწვდომი ფუნქციები დამოკიდებულია თქვენს ინსტრუმენტარიაზე: Rust-ის პროექტები იღებს Cargo-ს ბილდისა და ტესტების ანალიტიკას, რაც მოიცავს doctests-ს, არასტაბილური ტესტების აღმოჩენას და კომპილაციის ექსპერიმენტულ ქეშირებას. Struo ნატიურად უკავშირდება გაზიარებული ქეშირების, ბილდისა და ტესტების ანალიტიკის, შარდირებისა და მხარდაჭერილი აპლიკაციის პრევიუებისთვის.

მიჰყევით <.localized_link href="/guides/get-started">დაწყების ერთ-ერთ გზას</.localized_link> თქვენი ბილდ-სისტემისთვის. Struo უკავშირდება პირდაპირ Tuist CLI-ის გარეშე; სხვა გზები განმარტავენ, თუ რომელი Tuist-ის ინსტრუმენტების დაყენებაა საჭირო.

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

## ენდობიან მასშტაბურად მომუშავე გუნდებს

წაიკითხეთ [კლიენტების ისტორიები](https://tuist.dev/customers) გუნდების მიერ დანერგილი სამუშაო პროცესებისა და მათ მიერ მიღებული შედეგების შესახებ.
