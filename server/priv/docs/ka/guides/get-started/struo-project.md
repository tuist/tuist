---
{
  "title": "Struo პროექტი",
  "titleTemplate": ":title · დაწყება · სახელმძღვანელოები · Tuist",
  "description": "დააკავშირეთ Struo Tuist-თან გაზიარებული ქეშის, ბილდისა და ტესტების რეალურ დროში ანალიტიკის, ტესტების შარდირებისა და აპლიკაციის პრევიუებისთვის."
}
---
# Struo პროექტი {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) ახორციელებს ქეშირებადი სკრიპტებისა და ბილდის გრაფების გაშვებას. დააკავშირეთ ის Tuist-თან ქეშირებული სამუშაოს მანქანებს შორის გასაზიარებლად, გაშვებებზე რეალურ დროში დასაკვირვებლად და აპლიკაციების თქვენი გუნდისთვის გამოსაქვეყნებლად. შეინარჩუნეთ პროექტის არსებული წყაროები და ბილდის განმარტებები; ინტეგრაცია განთავსებულია `struo.star`-ში, რეპოზიტორიის ძირში.

## წინაპირობები

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) ან უფრო ახალი ვერსია დაინსტალირებული და სამუშაო სივრცე ან ქეშირებადი სკრიპტი. მიჰყევით [ინსტალაციის სახელმძღვანელოს](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started), ან დააპინეთ mise-ით:

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- Tuist-ის ანგარიში. Tuist CLI არ არის საჭირო Struo-ის ინტეგრაციისთვის.

## struo.toml-დან განახლება {#upgrading-from-struo-toml}

Struo 4.4.0-მა `struo.toml` ერთი `struo.star`-ით ჩაანაცვლა რეპოზიტორიის ძირში. ის უგულებელყოფს `struo.toml` ფაილებს გაფრთხილების გარეშე, ამიტომ პროექტი, რომელსაც ისინი ჯერ კიდევ აქვს, კარგავს Tuist-თან კავშირს განახლებისას. განახლებამდე, გადაიტანეთ თითოეული `struo.toml`-ის პარამეტრები და სამიზნეები ძირეულ `struo.star`-ში. იხილეთ [ერთი struo.star მთლიანი რეპოზიტორიისთვის](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) როგორ განსაზღვროთ სამიზნეები ქვესაქაღალდეებში.

## Once-იდან განახლება {#upgrading-from-once}

Struo არის Once-ის ახალი სახელი. გადაიტანეთ თქვენი `once.toml` ფაილების პარამეტრები და სამიზნეები ერთ `struo.star`-ში რეპოზიტორიის ძირში, განაახლეთ mise-ის ფიქსაციები `github:tuist/once`-დან `github:tuist/struo`-ზე და ჩაანაცვლეთ `once` ბრძანებები `struo`-ით. განაახლეთ სკრიპტის თავსართები `# once`-დან `# struo`-ზე და shebang-ები `#!/usr/bin/env -S struo exec -- bash`-ზე. გადაარქვით `ONCE_*` გარემოს ცვლადებს `STRUO_*`, როგორიცაა `STRUO_CACHE_PROVIDER`; Tuist-ის ავტორიზაციის მონაცემები კვლავ იყენებს `TUIST_TOKEN`-ს.

შეცვალეთ `.once/` ჩანაწერები ignore ფაილებში `.struo/`-ით. გამოტანები ახლა განთავსებულია `.struo/out/` ქვეშ და გაზიარებული ლოკალური შინაარსის ქეში იყენებს `$XDG_CACHE_HOME/struo/cas`-ს (ნაგულისხმევად `~/.cache/struo/cas`). ქეშის გასაღებები და ლოკალური საცავი იყენებს ახალ სახელს, ამიტომ განახლების შემდეგ მოელოდით ცივ ლოკალურ ქეშს ძველი ქეშის ჩანაწერების გადატანის ნაცვლად. ხელახლა შედით `struo auth login --provider tuist`-ით.

სახელის გადაარქმევა არ ცვლის Tuist-ის თავსებადების ბოლოწერტილებს: რეალურ დროში ანგარიშგება კვლავ იყენებს `once.events.v1`-ს და არსებული `/api/.../once` მარშრუტები მხარდაჭერილია. იხილეთ [upstream სახელის გადაარქმევის სახელმძღვანელო](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## პროექტის დაკავშირება {#connect-the-project}

აგენტზე ორიენტირებული ინსტალაციისთვის, მიჰყევით <.localized_link href="/guides/get-started#account-and-project">MCP ანგარიშისა და პროექტის შექმნას</.localized_link> `build_system: "once"` პარამეტრით (Struo-ის თავსებადების მნიშვნელობა), შემდეგ კი გამოიყენეთ ქვემოთ მოცემული პროვაიდერის ხელით მიბმა. მიუთითეთ ავტორიზებული `TUIST_TOKEN` ან Struo-ის მხარდაჭერილი headless OIDC ავტორიზაცია. MCP ავტორიზაცია არ ახდენს Struo-ში შესვლას; ბრაუზერი ან Tuist CLI არ არის საჭირო, როცა ბილდის ავტორიზაციის დეტალები უკვე ხელმისაწვდომია.

ინტერაქტიული ინსტალაციისთვის, შეასრულეთ თქვენი რეპოზიტორიის ძირიდან:

```bash
struo connect --provider tuist --create
```

Struo საჭიროებისამებრ გაგივლით ავტორიზაციას, ქმნის Tuist-პროექტს თქვენი პირადი ანგარიშის ქვეშ და ჩაწერს პროვაიდერის ბმას `struo.star`-ში. იხილეთ [პროექტის დაკავშირება](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) სხვა ანგარიშის ან არსებული პროექტის ასარჩევად.

არსებული Tuist პროექტისთვის, პროვაიდერი და ქეშის მიბმა თავად დააკონფიგურირეთ:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

შეცვალეთ `acme` და `app` თქვენი ანგარიშისა და პროექტის ჰენდლებით. ავტორიზებული ბილდის დეტალების არსებობისას, ბრძანებები პირდაპირ გაუშვით; წინააღმდეგ შემთხვევაში, გაიარეთ ინტერაქტიული ავტორიზაცია:

```bash
struo auth login --provider tuist
```

დააკომიტეთ `struo.star`, რათა თქვენმა გუნდის წევრებმა და CI-მ გაიზიარონ სამიზნე და არა თქვენი ავტორიზაციის მონაცემები. თითოეული დეველოპერი ავტორიზაციას გაივლის საკუთარ მანქანაზე.

## გაზიარებული ქეში

ლოკალური ქეში ეხმარება მხოლოდ იმ მანქანას, რომელმაც შეავსო ის. Tuist-ის კონფიგურაციით, Struo-ს შეუძლია აღადგინოს შესაბამისი შედეგები, რომლებიც სხვა დეველოპერმა ან CI-მ შექმნა, იმავე სამუშაოს ხელახლა გაშვების ნაცვლად.

გაუშვით თქვენი ქეშირებადი სკრიპტი ან გრაფის სამიზნე ჩვეულებრივად:

```bash
struo build MyApplication
```

გახსენით **Struo Cache** დაფაზე დაშორებული ქეშის აქტივობის შესამოწმებლად. იხილეთ <.localized_link href="/guides/features/cache/struo">Struo cache</.localized_link> ინსტალაციისა და მანქანებს შორის ხელახლა გამოყენების შესამოწმებლად.

## ბილდის ანალიტიკა

Struo ბეჭდავს დაფის ბმულს გაშვების დაწყებისას. გახსენით ის, რათა თვალი ადევნოთ გრაფს, მოქმედების სტატუსსა და ქეშის გადაწყვეტილებებს გაშვების პროგრესში. გამოიყენეთ **ბილდები** ლოკალური და CI წარმადობის შესადარებლად და წარუმატებელი მოქმედებების გამოსაკვლევად. შეინახეთ CI ლოგები პროცესის სრული გამოტანისთვის; მოქმედების ლოგების პირდაპირი მიღება ამჟამად მიუწვდომელია.

იხილეთ <.localized_link href="/guides/features/build-insights/struo">Struo build insights</.localized_link> იმის გასაგებად, თუ რა ჩაიწერება და როგორ მიიღოთ ის კოდირების აგენტებიდან ან Grafana-დან.

## ტესტების ანალიტიკა და შარდირება

გაუშვით თქვენი Struo ტესტების სამიზნეები:

```bash
struo test
```

გახსენით **ტესტები** სატესტო სუიტების, ცალკეული შემთხვევების, ხანგრძლივობისა და შეცდომების სანახავად. შედეგები დამოკიდებულია ტესტის სამიზნის ანგარიშგების შესაძლებლობებზე; მოქმედება, რომელიც ტესტის პროცესს უშვებს, ავტომატურად არ ნიშნავს თითოეული შემთხვევის ანგარიშს.

როდესაც სატესტო სუიტი ერთი მანქანის მოცულობას აღემატება, შექმენით ჰოსტინგის შარდინგის გეგმა და გაანაწილეთ მისი ბაჩები CI ვორქერებზე. იხილეთ <.localized_link href="/guides/features/test-insights/struo">Struo ტესტების ანალიტიკა</.localized_link> და <.localized_link href="/guides/features/test-sharding/struo">Struo ტესტების შარდინგი</.localized_link>.

## პრევიუები და ბანდლის ზომა

დაამატეთ არტეფაქტის ბმა იმავე პროვაიდერზე მხარდაჭერილი Android, Apple simulator და macOS აპლიკაციების გამოსაქვეყნებლად. Struo იღებს ერთ `use_infrastructure` გამოძახებას, ამიტომ დაამატეთ `artifacts` არსებულ გამოძახებას:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

დაბრუნებული ბმული ხსნის თქვენი პროექტის პრევიუებს; დამუშავებას შეიძლება გარკვეული დრო დასჭირდეს. ხელმოწერის მოთხოვნებისა და ბილდების შემდეგ არასავალდებულო გამოქვეყნებისთვის იხილეთ <.localized_link href="/guides/features/previews/struo">Struo პრევიუები</.localized_link>.

ბანდლის ზომის თვალთვალისთვის, გამოიყენეთ Tuist CLI ცალკე აგებული `.app`-ისთვის, `.ipa`, `.xcarchive`, `.apk`, ან `.aab`. მიჰყევით <.localized_link href="/guides/features/bundle-insights">Apple-ის ან Android-ის ბანდლის ანალიტიკის სახელმძღვანელოს</.localized_link>; Struo არტეფაქტის გამოქვეყნება ავტომატურად არ ტვირთავს ბანდლის ზომის ანგარიშს.

## უწყვეტი ინტეგრაცია

გამოიყენეთ პროექტის ოპერაციებისთვის ავტორიზებული ანგარიშის ტოკენი `TUIST_TOKEN`-ში, ან გაიარეთ ავთენტიფიკაცია მხარდაჭერილი CI პროვაიდერის OpenID Connect იდენტიფიკატორით:

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

GitHub Actions-ზე, მიანიჭეთ ჯობს `id-token: write` და `contents: read`. მაგალითისთვის იხილეთ <.localized_link href="/guides/integrations/continuous-integration#struo">Struo უწყვეტ ინტეგრაციაში</.localized_link>. პირადი დეველოპერის ლოგინი არ არის CI-ის ავტორიზაციის საშუალება.

## დისტანციური შესრულება

ანგარიშებს, რომლებსაც ჩართული აქვთ დისტანციური შესრულება, ასევე შეუძლიათ შეასრულონ შესაბამისი გრაფიკის ბრძანების მოქმედებები Tuist-ის Linux ვორქერებზე. ეს გამოიყოფა ქეშში შენახული შედეგების გაზიარებისგან და მთლიანი CI სამუშაო პროცესის გაშვებისგან. ვორქერების მოთხოვნებისა და კონფიგურაციისთვის იხილეთ <.localized_link href="/guides/features/runners/struo">Struo დისტანციური შესრულება</.localized_link>.
