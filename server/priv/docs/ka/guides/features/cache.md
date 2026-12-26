---
{
  "title": "ქეში",
  "titleTemplate": ":title · ფუნქციები · გიდები · Tuist",
  "description": "ოპტიმიზაცია გაუკეთეთ ბილდის დროს Tuist Cache-ით Xcode, Gradle, Bazel, Elixir, Rust და Struo-სთვის."
}
---
# ქეში {#cache}

ბილდის არტეფაქტები არ ნაწილდება გარემოებს შორის, რაც გაიძულებთ თავიდან და თავიდან აკომპილიროთ ერთი და იგივე კოდი. Tuist-ის ქეშირების ფუნქცია აზიარებს არტეფაქტებს დისტანციურად, რათა თქვენმა გუნდმა და CI-მ მიიღონ უფრო სწრაფი ბილდები უკვე აგებულის ხელახალი აგების გარეშე. იმისთვის, თუ როგორ მუშაობს ლოკალური და დისტანციური ბილდის ქეშები სხვადასხვა ბილდ სისტემებში და რა არის Xcode-ის საკუთარი ქეშები, იხილეთ <.localized_link href="/references/concepts/build-cache">რა არის ბილდის ქეში?</.localized_link>. იმის დასადგენად, თუ რატომ არის ბილდები ნელი, სანამ ქეშს აირჩევთ, იხილეთ [ნელი ბილდები](https://tuist.dev/solutions/slow-builds).

ქეშში მოხვედრის მაჩვენებლის დაცემაზე შეტყობინების მისაღებად, შექმენით <.localized_link href="/guides/features/automations#project-regressions">ქეშში მოხვედრის მაჩვენებლის ავტომატიზაცია</.localized_link>.

გაეცანით ქეშის სამუშაო პროცესს, რომელიც შეესაბამება თქვენი პროექტის ან დეპლოიმენტის მოდელს:

<.home_cards>
  <.home_card
    title="Module cache"
    details="Cache individual modules as binaries for projects using Tuist's generated projects. Requires Tuist project generation."
    link="/guides/features/cache/module-cache"
/>
  <.home_card
    title="Xcode cache"
    details="Share Xcode compilation artifacts across environments. Works with any Xcode project, no project generation required."
    link="/guides/features/cache/xcode-cache"
/>
  <.home_card
    title="Gradle cache"
    details="Share Gradle build cache artifacts remotely. Includes build insights for performance visibility."
    link="/guides/features/cache/gradle-cache"
/>
  <.home_card
    title="Bazel cache"
    details="Point Bazel at Tuist's Remote Execution API cache to share action outputs across your team and CI."
    link="/guides/features/cache/bazel-cache"
/>
  <.home_card
    title="Elixir cache"
    details="Enable caching for supported Elixir dependencies and keep using Mix. Inspect cache hits and transfers in the dashboard."
    link="/guides/features/cache/elixir"
/>
  <.home_card
    title="Rust cache (experimental)"
    details="Reuse supported Rust compilation outputs and build-script runs locally and through Kura. Learn how to enable caching and inspect cache activity."
    supported_for="rust"
    link="/guides/features/cache/rust"
/>
  <.home_card
    title="Struo cache"
    details="Share cached script and graph action results across developer machines and CI with Struo's native Tuist provider."
    link="/guides/features/cache/struo"
/>
  <.home_card
    title="Self-hosting"
    details="Run cache nodes close to CI, offices, or regional compute and connect them to hosted or self-hosted Tuist."
    link="/guides/features/cache/self-hosting"
/>
</.home_cards>

> [!TIP]
> **ყველაზე სწრაფი Tuist Runners-ზე**
>
> ჩართული <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, ქეში განთავსებულია runner-ის პირად ქსელში და საერთოა იმავე ქეშთან, რომელსაც დეველოპერული მანქანები იყენებენ, ამიტომ CI-ს ამოცანები თავიდანვე იღებს ქეშში მოხვედრებს, ცალკე CI ქეშის გახურების საჭიროების გარეშე.


## ატვირთვის შეზღუდვა მხოლოდ CI-სთვის {#restrict-uploads-to-ci}

ანგარიშის ადმინისტრატორებს შეუძლიათ დეველოპერებს მხოლოდ კითხვის უფლება მისცენ, ხოლო CI-ს დაუტოვონ ქეშის არტეფაქტების ატვირთვის ნებართვა. გახსენით ანგარიშის **ქეში** პარამეტრები Tuist-ში და დააყენეთ **ქეშის ატვირთვაზე წვდომა** მნიშვნელობაზე **მხოლოდ CI და ანგარიშის ტოკენები**. ამის შემდეგ, შესვლის სესიებით ავთენტიფიცირებულ წევრებს კვლავ შეუძლიათ ქეშიდან ჩამოტვირთვა, მაგრამ ატვირთვას სჭირდება CI OIDC ავთენტიფიკაცია ან ანგარიშის ტოკენი ქეშის ჩაწერის უფლებებით, როგორიცაა `project:cache:write` ან `ci`.

გამოიყენეთ ეს, როცა CI სანდო ქეშის მწარმოებელია და ლოკალურ მანქანებს მხოლოდ ქეშის მოხმარება შეუძლიათ. ეს პარამეტრი გავლენას ახდენს მხოლოდ ქეშის ატვირთვის ავტორიზაციაზე.
