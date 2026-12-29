---
{
  "title": "Xcode-ის არასტაბილური ტესტები",
  "titleTemplate": ":title · არასტაბილური ტესტები · ტესტების ინსაითები · ფუნქციები · გიდები · Tuist",
  "description": "Tuist-ით Xcode-ის პროექტებში არასტაბილური ტესტების აღმოჩენა, მართვა და კარანტინში მოთავსება."
}
---
# Xcode-ის არასტაბილური ტესტები {#xcode-flaky-tests}

> [!მნიშვნელოვანი]
> **მოთხოვნები**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode-ის ტესტების ინსაითები</.localized_link> კონფიგურირებული. Tuist აღმოაჩენს არასტაბილურ ტესტებს ტესტების ინსაითების ივენთებიდან, რომლებიც იტვირთება ყოველი ტესტების გაშვებისას.

<!-- @snippet: ./_intro -->

![არასტაბილური ტესტების გვერდი](/images/guides/features/test-insights/flaky-tests-page.png)

## როგორ მუშაობს არასტაბილურობის აღმოჩენა {#how-it-works}

Tuist აღმოაჩენს არასტაბილურ ტესტებს ორი გზით:

### ტესტების ხელახლა გაშვება {#test-retries}

როდესაც ტესტებს ხელახლა გაშვების ფუნქციონალით უშვებთ, Tuist აანალიზებს თითოეული მცდელობის შედეგებს. თუ ტესტი ზოგიერთ მცდელობაზე ვერ გადის, მაგრამ სხვებზე გადის, ის მონიშნული იქნება როგორც არასტაბილური.

გაატარეთ `-retry-tests-on-failure` ან `-test-iterations` `tuist xcodebuild test`-ის საშუალებით:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -retry-tests-on-failure \
  -test-iterations 3
```

![არასტაბილური სატესტო შემთხვევის დეტალები](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## არასტაბილური ტესტების კარანტინში მოთავსება {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

კარანტინში მოთავსებული ტესტი არის ერთ-ერთ ორ რეჟიმში:

- **დადუმებული**: ტესტი მაინც გაეშვება, მაგრამ `tuist xcodebuild test` მალავს შეცდომას. შეცდომები მაინც კვებავს არასტაბილური ტესტების დეტექტორს, ასე რომ შეგიძლიათ აკვირდებოდეთ ტესტს ბილდის გატეხვის გარეშე. აირჩიეთ ეს ტესტისთვის, რომელსაც აქტიურად იკვლევთ.
- **გამოტოვებული**: xcodebuild იღებს `-skip-testing <identifier>`-ს, ასე რომ ტესტი არასდროს იწყება. ის არ აწარმოებს ახალ შედეგებს და ქრება არასტაბილური ტესტების დაშბორდიდან მანამ, სანამ ხელახლა არ ჩართავთ. აირჩიეთ ეს, როცა ტესტი გატეხილია, ნელია, ან იმდენად მუდმივად არასტაბილურია, რომ მისი გაშვება უბრალოდ CI წუთების ფლანგვაა.

<!-- @snippet: ./_quarantined-passing -->

### ტესტების გაშვება {#running-tests}

`tuist xcodebuild test` არის გამჭოლი რაპერი, რომელიც ავტომატურად ითვალისწინებს ორივე რეჟიმს. გამოიყენეთ ის ისევე, როგორც xcodebuild-ს გამოიძახებდით:

```sh
tuist xcodebuild test -scheme MyScheme
```

გამოტოვებული ტესტები ემატება თქვენს xcodebuild-ის გამოძახებას, როგორც `-skip-testing <identifier>` და არასდროს იწყება. დადუმებული ტესტები ნორმალურად გაეშვება; თუ ისინი ვერ გადიან, შეცდომა იმალება მიღებული ბილდის სტატუსში.

#### კარანტინის გვერდის ავლა {#bypassing-quarantine}

`tuist xcodebuild test` იღებს `--skip-quarantine`-ს ყველაფრის გასაშვებად, დადუმებული და გამოტოვებული ტესტების ჩათვლით:

```sh
tuist xcodebuild test --skip-quarantine -scheme MyScheme
```

#### xcodebuild-ის პირდაპირ გამოძახება {#calling-xcodebuild-directly}

თუ `tuist xcodebuild test`-ის გავლით ვერ ისარგებლებთ, თავად გაშალეთ კარანტინში მოთავსებული ტესტები `-skip-testing` არგუმენტებად `tuist test case list`-ის საშუალებით:

```sh
xcodebuild test \
  -scheme MyScheme \
  $(tuist test case list --quarantined --skip-testing)
```

ეს არის უსაფრთხო ნაგულისხმევი ქცევა `tuist xcodebuild test`-ის გარეთ: შეცდომების დამალვა დადუმებული ტესტებისთვის ხდება მხოლოდ მაშინ, როცა ამ ბრძანებას გაივლით, ასე რომ ორივე რეჟიმის გამოტოვება თავიდან აგაცილებთ ყალბ CI შეცდომებს. თუ უფრო ზუსტი კონტროლი გჭირდებათ, ამის ნაცვლად გამოიყენეთ `tuist xcodebuild test`.

## ახალი ტესტების სტრეს-ტესტირება {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

სატესტო შემთხვევა ითვლება ახლად, თუ ის ბოლო 90 დღის განმავლობაში CI-ში არ გაშვებულა პროექტის ნაგულისხმევ ბრანჩზე ან კომიტზე, რომელიც მას შემდეგ დაემატა. merge queue-ის შემთხვევაში, სატესტო შემთხვევა, რომელიც queue-მ გაუშვა, ცნობილი ხდება მას შემდეგ, რაც queue-ის კომიტი დაემატება, და რჩება ახლად, თუ queue მას გამოტოვებს. კომიტები ემთხვევა <.localized_link href="/guides/features/test-insights/xcode#git-history">Git-ის ისტორიას</.localized_link>, რომელსაც Tuist CI-ზე აგროვებს.

<!-- @snippet: ./_stress-modes -->

გაატარეთ ის გამჭოლი არგუმენტების წინ, ან დააყენეთ `TUIST_TEST_STRESS_NEW_TESTS` რეჟიმის CI ლეინის მიხედვით შესაცვლელად:

```sh
tuist xcodebuild test --stress-new-tests report -scheme MyScheme
```

<!-- @snippet: ./_stress-reruns -->

ხელახალი გაშვებები იყენებს პირველი გაშვების ბილდს.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
