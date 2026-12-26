---
{
  "title": "Gradle პლაგინის ინსტალაცია",
  "titleTemplate": ":title · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ, როგორ დააინსტალიროთ და მოარგოთ Tuist-ის Gradle პლაგინი თქვენს პროექტში."
}
---
# Gradle პლაგინის ინსტალაცია {#install-the-gradle-plugin}

Tuist გთავაზობთ Gradle პლაგინს, რომელიც ინტეგრირდება თქვენს Gradle პროექტში ისეთი ფუნქციების ჩასართავად, როგორიცაა <.localized_link href="/guides/features/cache/gradle-cache">დისტანციური ბილდების ქეშირება</.localized_link> და <.localized_link href="/guides/features/build-insights/gradle">ბილდების ინსაითები</.localized_link>. ეს სახელმძღვანელო გასწავლით პლაგინის ინსტალაციასა და კონფიგურაციას.

პლაგინს სჭირდება Gradle 8.12.1 ან უფრო ახალი ვერსია.

## 1. Tuist-ის ინიციალიზაცია {#initialize-tuist}

შეასრულეთ შემდეგი ბრძანება თქვენი Gradle პროექტის ძირითად საქაღალდეში:

::: code-group

```bash [Mise]
mise x tuist@latest -- tuist init
```

```bash [Global Tuist (Homebrew)]
tuist init
```
<!-- -->
:::

ბრძანება შეასრულებს ავთენტიფიკაციას, შექმნის ან აირჩევს Tuist პროექტს და დაგენერირებთ კონფიგურაციას თქვენი Gradle პროექტისთვის.

## 2. პლაგინის გამოყენება {#apply-the-plugin}

`tuist init`-ის გაშვების შემდეგ, ბრძანების გამოტანის ინსტრუქციის შესაბამისად, Tuist პლაგინი უნდა დაამატოთ თქვენს `settings.gradle.kts` ფაილში:

<!-- @snippet: ./_gradle-plugin-block -->

## 3. ავთენტიფიკაცია თქვენი გუნდისა და უწყვეტი ინტეგრაციისთვის {#authenticate}

როცა `tuist init` გაავლით ლოკალურ ავთენტიფიკაციას, თქვენს გუნდის წევრებსა და <.localized_link href="/guides/integrations/continuous-integration">უწყვეტი ინტეგრაციის</.localized_link> გარემოებს ცალკე მოუწევთ ავთენტიფიკაციის გავლა.

თითოეულმა გუნდის წევრმა უნდა შეასრულოს შემდეგი ბრძანება თავის კომპიუტერზე Tuist-ის ფუნქციებზე წვდომის მისაღებად:

```bash
tuist auth login
```

როცა იყენებთ საკუთარ ან ლოკალურ Tuist სერვერს, გადაეცით იგივე საბაზისო URL, რომელიც მითითებულია `tuist.toml` ფაილში:

```bash
tuist auth login --url http://localhost:8080
tuist auth whoami --url http://localhost:8080
```

შინახვისას ჰოსტის სახელის წერა თანმიმდევრული უნდა იყოს. მაგალითად, `localhost`-ისთვის შენახული ავტორიზაცია განცალკევებულია `127.0.0.1`-ისთვის შენახული ავტორიზაციისგან..

ავტომატიზებული runner-ებისთვის, მიჰყევით <.localized_link href="/guides/server/authentication#continuous-integration">უწყვეტი ინტეგრაციის ავთენტიფიკაციის სახელმძღვანელოს</.localized_link> თქვენი გარემოსთვის ავთენტიფიკაციის დასაკონფიგურირებლად.

GitHub Actions-სა და CircleCI-ში, ასევე Bitrise-ში <.localized_link href="/guides/server/authentication#bitrise">ნდობის პოლიტიკით</.localized_link> და `TUIST_OIDC_ACCOUNT`-ით, პლაგინი ავტომატურად ავთენტიფიცირდება CI პროვაიდერის <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect ტოკენით</.localized_link>, ამიტომ CI-ს არ სჭირდება არც `TUIST_TOKEN` საიდუმლო და არც Tuist CLI. GitHub Actions-სა და CircleCI-ში, დააკავშირეთ რეპოზიტორი თქვენს Tuist პროექტს და მიანიჭეთ ჯობს იდენტობის ტოკენი. GitHub Actions-ში ეს არის `permissions: id-token: write`:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v5
        with:
          distribution: temurin
          java-version: "21"
      - run: ./gradlew build
```

როცა არც `TUIST_TOKEN` და არც `tuist auth login`-ით მიღებული ავტორიზაცია არ არის წარმოდგენილი, პლაგინი Tuist-ზე პირველი მოთხოვნისას ცვლის იდენტიფიკაციის ტოკენს და მიღებულ სესიას ინახავს მეხსიერებაში ბილდისთვის. ის არასდროს ჩაიწერს ამ სესიას დისკზე. სხვა პროვაიდერის workload identity შეიძლება გადაიცეს `TUIST_OIDC_TOKEN`-ის მეშვეობით, `TUIST_OIDC_ACCOUNT`-თან ერთად, როგორც ეს აღწერილია <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">workload identity-ის ნდობის პოლიტიკებში</.localized_link>..

## კონფიგურაციის ქეში და Isolated Projects {#configuration-cache-and-isolated-projects}

პლაგინი უჭერს მხარს Gradle-ის კონფიგურაციის ქეშს და [Isolated Projects-ს](https://docs.gradle.org/current/userguide/isolated_projects.html). დატოვეთ პლაგინი `settings.gradle.kts` ფაილში; არ არის საჭირო მისი ცალკე გამოყენება თითოეული ქვეპროექტისთვის.

Tuist ამ ორივე ფუნქციას ავტომატურად არ რთავს. ჩასართავად, დაამატეთ შემდეგი `gradle.properties` ფაილში:

```properties
org.gradle.configuration-cache=true
org.gradle.unsafe.isolated-projects=true
```

თქვენს ბილდის სკრიპტებსა და სხვა პლაგინებს ასევე უნდა ჰქონდეთ ამ ფუნქციების მხარდაჭერა. Gradle ატყობინებს თავსებადობის პრობლემებს კონფიგურაციის ქეშის შენახვისას.

## პრევიუების გამოქვეყნება {#publish-previews}

Android აპლიკაციის მოდულებისთვის, პლაგინი არეგისტრირებს `tuistShare<Variant>` ტასკებს:

```bash
./gradlew :app:tuistShareDebug --track nightly
```

ტასკი აგებს და ამოწმებს ერთ ხელმოწერილ APK-ს, შემდეგ კი აქვეყნებს მას თქვენი არსებული Tuist ავთენტიფიკაციით. ტასკის გამოძახება არის ოპტირება: ჩვეულებრივი `assemble`, `build` და ტესტების ტასკები არ აქვეყნებენ პრევიუებს. CLI-თ ატვირთვის ნაბიჯი საჭირო არ არის. იხილეთ <.localized_link href="/guides/features/previews/gradle">Gradle პრევიუები</.localized_link> ხელმისაწვდომობის, ქეშის თავიდან გამოყენების და შეცდომების ქცევის შესახებ.

## კონფიგურაციის ცნობარი {#configuration-reference}

შემდეგი პარამეტრები ხელმისაწვდომია `tuist` გაფართოების ბლოკში `settings.gradle.kts` ფაილში:

| პარამეტრი | ტიპი | ნაგულისხმევი | აღწერა |
| --- | --- | --- | --- |
| `project` | `String?` | `null` (არასავალდებულო) | პროექტის იდენტიფიკატორი `account/project` ფორმატით. თუ არ არის მითითებული, პლაგინი მას კითხულობს `tuist.toml` ფაილიდან. |
| `url` | `String?` | `null` | Tuist სერვერის საბაზისო URL. თუ არ არის მითითებული, ნაგულისხმევად არის `"https://tuist.dev"` ან `tuist.toml`-ში განსაზღვრული მნიშვნელობა. |
| `uploadInBackground` | `Boolean?` | `null` | უნდა აიტვირთოს თუ არა ბილდებისა და ტესტების ინსაითები ფონურ რეჟიმში. როცა მნიშვნელობა არის `null` (ნაგულისხმევი), ატვირთვა ფონურ რეჟიმში მიმდინარეობს ლოკალური ბილდებისთვის და წინა პლანზე — უწყვეტი ინტეგრაციის runner-ებზე. |
| `stressNewTests.mode` | `String?` | `null` | `"report"` ან `"enforce"`. თავიდან უშვებს ტესტების იმ შემთხვევებს, რომლებსაც ბილდი ამატებს და მონიშნავს ნებისმიერ არასტაბილურს; იხილეთ <.localized_link href="/guides/features/test-insights/flaky-tests/gradle#stress-testing-new-tests">ახალი ტესტების სტრეს-ტესტირება</.localized_link>. გამორთულია, თუ არ არის მითითებული. |
| `coverage.enabled` | `Boolean?` | `null` | ზომავს ტესტების დაფარვას JaCoCo-ს საშუალებით და ტვირთავს მას ყოველი ტესტების გაშვებისას. გამორთულია, თუ არ არის მითითებული. `TUIST_TEST_COVERAGE` გარემოს ცვლადი გადაფარავს მას; იხილეთ <.localized_link href="/guides/features/test-code-coverage/gradle">Gradle კოდის დაფარვა</.localized_link>. |

ლოკალური სერვერისთვის, რომელიც იყენებს `http://` URL-ს, დაუშვით არაუსაფრთხო პროტოკოლი მხოლოდ ამ ლოკალურ კონფიგურაციაში:

```kotlin
tuist {
    buildCache {
        allowInsecureProtocol = true
    }
}
```

არ ჩართოთ `allowInsecureProtocol` ჰოსტინგური ან სხვა `https://` სერვერებისთვის.

> [!NOTE]
> **Tuist.toml**
>
> `project`-ის (და სურვილისამებრ `url`-ის) კონფიგურაციის რეკომენდებული გზა არის `tuist.toml` ფაილის გამოყენება თქვენი პროექტის ძირითად დირექტორიაში. ამ გზით, კონფიგურაცია გაზიარებულია Tuist-ის ბრძანების სტრიქონის ინტერფეისსა და Gradle-ის პლაგინს შორის. საჭიროების შემთხვევაში, ამ მნიშვნელობების გადაფარვა კვლავ შეგიძლიათ `settings.gradle.kts`-ში.

```toml
project = "account/project"
url = "https://tuist.dev"
```

## HTTP proxy {#http-proxy}

თუ თქვენი ქსელი გამავალ ტრაფიკს HTTP proxy-ს გავლით ატარებს, იხილეთ <.localized_link href="/guides/integrations/http-proxy">HTTP proxy-ის სახელმძღვანელო</.localized_link>.

## შემდეგი ნაბიჯები {#next-steps}

პლაგინის დაყენებისა და კონფიგურაციის შემდეგ, შეგიძლიათ ჩართოთ:

- <.localized_link href="/guides/features/cache/gradle-cache">დაშორებული ბილდის ქეში</.localized_link> ბილდის არტეფაქტების გასაზიარებლად თქვენს გუნდსა და უწყვეტი ინტეგრაციის რანერებს შორის.
- <.localized_link href="/guides/features/build-insights/gradle">Build insights</.localized_link> ამოცანების შესრულების დროისა და ქეშის ქცევის ტრეკინგისთვის Tuist-ის დაშბორდზე.
- <.localized_link href="/guides/features/test-insights/gradle">Test insights</.localized_link> ტესტების წარმადობის ტრეკინგისა და არასტაბილური ტესტების აღმოჩენისთვის.
- <.localized_link href="/guides/features/test-insights/flaky-tests">არასტაბილური ტესტები</.localized_link> არასტაბილური ტესტების ავტომატურად აღმოსაჩენად, ტრეკინგისა და კარანტინში მოსათავსებლად.
- <.localized_link href="/guides/features/test-code-coverage/gradle">კოდის დაფარვა</.localized_link> თქვენი ტესტების დაფარვის თვალთვალისთვის კომიტის, პროექტისა და ფაილის მიხედვით.
