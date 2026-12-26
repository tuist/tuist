---
{
  "title": "Hex პაკეტის ინსტალაცია",
  "titleTemplate": ":title · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ, როგორ დააინსტალიროთ და დააკონფიგურიროთ Tuist-ის Hex პაკეტი თქვენს Elixir პროექტში."
}
---
# Hex პაკეტის ინსტალაცია {#install-the-hex-package}

Tuist გთავაზობთ [Hex](https://hex.pm/packages/tuist_ex) პაკეტს, `tuist_ex`, რომელიც ინტეგრირდება თქვენს Elixir პროექტში ისეთი ფუნქციების ჩასართავად, როგორიცაა <.localized_link href="/guides/features/build-insights/elixir">ბილდის ინსაითები</.localized_link> და <.localized_link href="/guides/features/test-insights/elixir">ტესტების ინსაითები</.localized_link>. ეს სახელმძღვანელო გასწავლით მის ინსტალაციასა და კონფიგურაციას.

პაკეტს სჭირდება Elixir 1.18 ან უფრო ახალი ვერსია. მას არ სჭირდება Tuist-ის კომანდების სტრიქონის ინტერფეისი.

## 1. პროექტის შექმნა {#create-the-project}

შექმენით ან ხელახლა გამოიყენეთ პროექტი MCP-ის საშუალებით: `list_accounts` ირჩევს ავტორიზებულ ანგარიშს, `create_organization` ქმნის გუნდის ანგარიშს საჭიროებისამებრ, ხოლო `create_project` `account_handle`-ით, `project_handle` და `build_system: "mix"` ქმნის პროექტს. შექმნამდე შეამოწმეთ `list_projects` და დაადასტურეთ შედეგი `get_project`-ით. მიყევით <.localized_link href="/guides/get-started#account-and-project">ანგარიშისა და პროექტის დაყენებას</.localized_link> MCP ავთენტიფიკაციისა და ნებართვებისთვის. Tuist CLI არ არის საჭირო. ალტერნატივა არის დეშბორდი. ჰენდლი, `account/project`, აკავშირებს თქვენს Mix პროექტს მასთან.

## 2. პაკეტის დამატება {#add-the-package}

დაამატეთ `tuist_ex` დამოკიდებულებებში თქვენს `mix.exs` ფაილში:

<!-- @snippet: ./_tuist-ex-dependency -->

შემდეგ მიიღეთ ის:

```bash
mix deps.get
```

`runtime: false` ტოვებს Tuist-ს თქვენი გაშვებული აპლიკაციის გარეთ. გააგრძელეთ <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">დაიწყეთ Elixir-თან ერთად</.localized_link> ქეშის, ბილდის ინსაითებისა და ტესტების ინსაითების ერთად კონფიგურაციისთვის. ქვემოთ მოცემული სექციები მოიცავს ავთენტიფიკაციისა და კონფიგურაციის დეტალებს.

## 3. ავთენტიფიკაცია თქვენი გუნდისა და უწყვეტი ინტეგრაციისთვის {#authenticate}

თითოეული გუნდის წევრი აშვებს შემდეგს, რათა მიიღოს წვდომა Tuist-ის ფუნქციებზე თავის მოწყობილობაზე:

```bash
mix tuist.login
```

თუ ავტორიზებული `TUIST_TOKEN` ან მხარდაჭერილი OpenID Connect იდენტობა უკვე მიწოდებულია, შესვლის ბრძანება არ არის საჭირო: კომპილაცია და ტესტები ავთენტიფიცირდება ავტომატურად. Tuist MCP კავშირი არ აწვდის მომხმარებლის მონაცემებს ლოკალურ Mix ამოცანებს.

ის ბეჭდავს მოკლე შესვლის კოდს, ხსნის ბრაუზერს, სადაც თქვენ შეგყავთ ის, და ელოდება თქვენს ავტორიზაციას. ბრაუზერის გარეშე შესასვლელად, გადაეცით თქვენი მომხმარებლის მონაცემები:

```bash
mix tuist.login --email person@example.com --password secret
```

როდესაც იყენებთ საკუთარ ან ლოკალურ Tuist სერვერს, დააყენეთ მისი საბაზისო URL `mix.exs`-ში, ან გადაეცით ის `--url`-ით:

```bash
mix tuist.login --url http://localhost:8080
```

შინახოს სახელის მართლწერა თანმიმდევრული. მაგალითად, `localhost`-ისთვის შენახული შესვლა გამოყოფილია `127.0.0.1`-ისთვის შენახული შესვლისგან.

GitHub Actions-სა და CircleCI-ში, ასევე Bitrise-ში <.localized_link href="/guides/server/authentication#bitrise">ნდობის პოლიტიკითა</.localized_link> და `TUIST_OIDC_ACCOUNT`-ით, უწყვეტ ინტეგრაციას შესვლის ნაბიჯი არ სჭირდება. პირველად, როცა ამოცანა ანგარიშს აგზავნის, იგი პროვაიდერის OpenID Connect ტოკენს Tuist-ის ტოკენში ცვლის. GitHub Actions-სა და CircleCI-ში, <.localized_link href="/guides/integrations/gitforge/github">დააკავშირეთ თქვენი GitHub რეპოზიტორი</.localized_link> თქვენს Tuist პროექტთან, ხოლო GitHub Actions-ში მიანიჭეთ დავალებას `id-token: write` ნებართვა:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix test
```

ნებისმიერ სხვა OpenID Connect იდენტობის პროვაიდერთან, როგორიცაა Fly.io Machines, დააკონფიგურირეთ სამუშაო იდენტობის ნდობის პოლიტიკა **სამუშაო იდენტობები** სექციაში თქვენი ანგარიშის **პარამეტრები → ავთენტიფიკაცია** გვერდზე, რომელიც ანიჭებს CI-ს წვდომას იმ ანგარიშის ყველა მიმდინარე და მომავალ პროექტზე. დააყენეთ `TUIST_OIDC_ACCOUNT` იმ Tuist ანგარიშზე, რომელსაც ეკუთვნის პროექტი, და მიწოდეთ ახლად შექმნილი იდენტობის ტოკენი პოლიტიკის აუდიტორიით `TUIST_OIDC_TOKEN`-ის საშუალებით. ინტეგრაცია მას ავტომატურად ცვლის, როცა ანგარიშის ტოკენი ან ძალაში არსებული შენახული შესვლა არ არის ხელმისაწვდომი; `mix tuist.login` ასევე იღებს მას CI-ს გარეთ. ავტომატური ცვლა იყენებს ვადაგასულ სესიას მხოლოდ იგივე სერვერის, ანგარიშისა და მიწოდებული იდენტობის ტოკენისთვის. ამ იდენტობის შეცვლა იწვევს ახალ ცვლას, და ცარიელი მიწოდებული იდენტობა ვერ გამოიყენებს ადრინდელ სესიას და შეცდომით სრულდება. Tuist-ის სესიები გრძელდება ერთი საათი განახლების ტოკენების გარეშე, ამიტომ ხანგრძლივი სამუშაოებისთვის, შექმენით ახალი იდენტობის ტოკენი და ხელახლა გაუშვით `mix tuist.login` სესიის ვადის გასვლამდე. მიყევით <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">სამუშაო იდენტობის დაყენებას</.localized_link> და <.localized_link href="/guides/server/authentication#flyio-machines">Fly.io მაგალითს</.localized_link>.

Pull request-ები ფორკებიდან არ იღებენ OpenID Connect ტოკენს, ამიტომ მათი გაშვებები არ იგზავნება ანგარიშებში და ჩვეულებრივად წარმატებით ან შეცდომით სრულდება. სხვა პროვაიდერებზე, დააყენეთ `TUIST_TOKEN` გარემოს ცვლადი ანგარიშის ტოკენზე. მიყევით <.localized_link href="/guides/server/authentication#continuous-integration">უწყვეტი ინტეგრაციის ავთენტიფიკაციის სახელმძღვანელოს</.localized_link> მის შესაქმნელად.

## 4. განაგრძეთ `mix test` და `mix compile`-ის გამოყენება {#aliases}

<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">გაზიარებული დაყენება</.localized_link> აინსტალირებს კომპილაციისა და ტესტების მოკლე ბრძანებებს თქვენთვის. `mix test test/my_app_test.exs:12 --trace` ანგარიშდება გაშვებას იგივე გამოტანით და გასვლის კოდით, ხოლო კომპილაციის ინტეგრაცია ფარავს ბილდებს, რომლებიც გამოწვეულია `mix test` ან `mix phx.server`-ით. კომპილაცია, რომელიც ვერ პოულობს გასაკეთებელს, არ ანგარიშდება.

ამოცანები ასევე მუშაობს, როცა მათ საკუთარი სახელით მიმართავთ. Mix იწყებს ამოცანას, რომელიც ასეა აკრეფილი, `dev` გარემოში, ამიტომ ამოცანას უწევს თავიდან დაწყება მეორე პროცესში ტესტების გარემოსთვის. დაამატეთ ამოცანები სასურველ გარემოებს, რომ გამოტოვოთ ეს:

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## კონფიგურაციის ცნობარი {#configuration-reference}

შემდეგი პარამეტრები ხელმისაწვდომია `tuist`-ის ქვეშ `mix.exs`-ის პროექტის პარამეტრებში:

| პარამეტრი | ტიპი | ნაგულისხმევი | აღწერა |
| --- | --- | --- | --- |
| `project` | `String` | არცერთი (სავალდებულოა) | პროექტის იდენტიფიკატორი `account/project` ფორმატში. |
| `url` | `String` | `"https://tuist.dev"` | Tuist სერვერის საბაზისო URL. |
| `cache` | `boolean` ან საკვანძო სიტყვების სია | გამორთული | კონფიგურაცია საშუალებას იძლევა დამოკიდებულებების ქეშირების. გამონაკლისებისა და დამატებითი შეყვანებისთვის იხილეთ <.localized_link href="/guides/features/cache/elixir">Elixir-ის ქეში</.localized_link>. |
| `test_retries` | `integer` | `0` | რამდენჯერ უნდა განმეორდეს წარუმატებელი ტესტები; იხილეთ <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">ტესტების გამეორებები</.localized_link>. |
| `tags` | `String`-ების სია | `[]` | თეგები, რომლებიც დაემატება ყველა ბილდს; იხილეთ <.localized_link href="/guides/features/build-insights/elixir#custom-metadata">მორგებული მეტამონაცემები</.localized_link>. |
| `values` | ასოცირებული მასივი | `%{}` | გასაღებ-მნიშვნელობის მონაცემები, რომლებიც დაემატება ყველა ბილდს. |

გარემოს ცვლადები უპირატესობას იღებენ `mix.exs`-თან მიმართებაში:

| ცვლადი | აღწერა |
| --- | --- |
| `TUIST_PROJECT` | პროექტის იდენტიფიკატორი `account/project` ფორმატში. |
| `TUIST_URL` | Tuist სერვერის საბაზისო URL. |
| `TUIST_TOKEN` | ტოკენი ავთენტიფიკაციისთვის, შენახული შესვლის ნაცვლად. |
| `TUIST_OIDC_TOKEN` | ახლად გაცემული OpenID Connect იდენტობის ტოკენი, რომელიც Tuist-ის ტოკენში იცვლება. მისი audience უნდა იყოს `tuist` GitHub Actions-ისთვის ან ემთხვეოდეს ანგარიშის სამუშაო იდენტობას სხვა პროვაიდერებისთვის. გამოიყენება `mix tuist.login`-ის მიერ ან როგორც სათადარიგო ვარიანტი, როდესაც ანგარიშის ტოკენი ან ძალაში მყოფი შენახული შესვლა არ არის ხელმისაწვდომი. |
| `TUIST_OIDC_ACCOUNT` | Tuist-ის ანგარიშის handle, რომელიც ფლობს პროექტს. აუცილებელია ტოკენის გაცვლისას ანგარიშის workload identity-ის მეშვეობით. ის ახდენს არსებულ workload identity-ებს შორის არჩევას და თავისთავად წვდომას არ გასცემს. |
| `TUIST_TEST_RETRIES` | რამდენჯერ უნდა განმეორდეს წარუმატებელი ტესტები. |
| `TUIST_TAGS` | მძიმით გამოყოფილი თეგები, რომლებიც დაემატება ბილდს. |
| `TUIST_VALUES` | მძიმით გამოყოფილი `key=value` წყვილები, რომლებიც დაემატება ბილდს. |
| `TUIST_DEBUG` | დააყენეთ `1`-ზე, რომ დაიბეჭდოს, რატომ ვერ გაიგზავნა ანგარიში. |

ანგარიშგება არასდროს ცვლის `mix test`-ის ან `mix compile`-ის გასვლის კოდს. თუ ანგარიშის გაგზავნა შეუძლებელია, ამოცანა არაფერს ამბობს, თუ `TUIST_DEBUG=1` არ არის დაყენებული.

## შემდეგი ნაბიჯები {#next-steps}

პაკეტის დაინსტალირებისა და კონფიგურირების შემდეგ, შეგიძლიათ გამოიყენოთ:

- <.localized_link href="/guides/features/cache/elixir">დამოკიდებულებების ქეშირება</.localized_link> კომპილირებული დამოკიდებულებების ლოკალურად და CI ბილდებს შორის ხელახლა გამოყენებისთვის.
- <.localized_link href="/guides/features/build-insights/elixir">ბილდების ანალიტიკა</.localized_link> კომპილაციის დროის, გაფრთხილებებისა და ბილდების შენელების მიზეზების თვალყურის სადევნებლად.
- <.localized_link href="/guides/features/test-insights/elixir">ტესტების ანალიტიკა</.localized_link> ტესტების წარმადობის თვალყურის სადევნებლად თითოეული ტესტის დონეზე.
- <.localized_link href="/guides/features/test-insights/flaky-tests/elixir">არასტაბილური ტესტები</.localized_link> პერიოდულად წარუმატებელი ტესტების აღმოსაჩენად და მათზე თვალყურის სადევნებლად.
- <.localized_link href="/guides/features/test-sharding/elixir">ტესტების შარდირება</.localized_link> თქვენი ტესტების უწყვეტი ინტეგრაციის runner-ებს შორის გასანაწილებლად.
