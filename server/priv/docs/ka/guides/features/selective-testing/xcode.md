---
{
  "title": "Xcode",
  "titleTemplate": ":title · შერჩევითი ტესტირება · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გამოტოვეთ ტესტები, რომლებზეც ცვლილება გავლენას ვერ მოახდენს Xcode-ის პროექტებში, რომლებსაც Tuist არ ქმნის, tuist xcodebuild test-ის დროს თითოეული ტესტის მიერ ჩაწერილი დაფარვის გათვალისწინებით."
}
---
# შერჩევითი ტესტირება Xcode-ისთვის {#selective-testing-for-xcode}

Xcode-ის პროექტში, რომელსაც Tuist არ აგენერირებს, `tuist xcodebuild test` იწერს, თუ რომელ ფაილებზე გაუშვა თითოეულ ტესტს წინა გაშვებებისას და მომდევნო გაშვებებისას გამოტოვებს იმ ტესტებს, რომლების კოდსაც თქვენი ცვლილება არ შეხებია. ეს მუშაობს XCTest და XCUITest ტესტებთან.

> [!TIP]
> თუ თქვენს პროექტს Tuist-ით აგენერირებთ, ამის ნაცვლად მიჰყევით <.localized_link href="/guides/features/selective-testing/generated-xcode-project">გენერირებული პროექტის სახელმძღვანელოს</.localized_link>: ის ასევე გამოტოვებს მთლიან სატესტო სამიზნეებს, რომელთა ჰეშიც უკვე გაიარა, რაიმეს აგებამდე.

## მოთხოვნები {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">კოდის დაფარვა</.localized_link> აიტვირთება თქვენი CI გაშვებებისას. გაშვებები, რომლებიც ყველა ტესტს აშვებებს, აღრიცხავენ, თუ რომელი ფაილები შეასრულა თითოეულმა ტესტმა.
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 ან უფრო ახალი** დალინკულია თქვენი სატესტო სამიზნეების მიერ. Xcode-ში დაამატეთ პაკეტი და დაამატეთ `TestCoverageAttribution` თითოეული სატესტო სამიზნის *Link Binary With Libraries* ფაზაში. არასდროს დაალინკოთ ის აპის სამიზნესთან. სამიზნე მის გარეშე ყოველთვის გაეშვება.
- **macOS ან სიმულატორი.** Tuist აღრიცხავს თითოეული ტესტის შესრულებას macOS-სა და iOS, tvOS, watchOS და visionOS სიმულატორებზე, და არა ფიზიკურ მოწყობილობებზე. tvOS, watchOS და visionOS სიმულატორებს სჭირდებათ Tuist CLI 4.221.0-rc.4 ან უფრო ახალი ვერსია.
- **სრული ტესტების გაშვება, საკმარისად ხშირად.** ყველა ტესტის გაშვება ხდება საბაზისო ხაზი, ხოლო შერჩევითი გაშვება ადარებს ბოლოს მისი კომიტის ისტორიაში, იგივე სქემასა და პლატფორმაზე. Tuist CLI 4.221.0-rc.1 ან უფრო ახალი ვერსიით, თქვენი პროექტის <.localized_link href="/guides/features/selective-testing#branch-rules">ბრანჩის წესები</.localized_link> წყვეტს, რომელი CI გაშვებებია ეს: ნაგულისხმევად, ყველა გაშვება თქვენს ნაგულისხმევ ბრანჩზე. უფრო ადრეული ვერსიით, გაუშვით ისინი თავად `--no-selective-testing`-ით, როგორც ქვემოთ.

## კონფიგურაცია {#setup}

დააყენეთ დაფარვის სტრატეგია `Tuist.swift`-ში, დაფარვის ატვირთვის გვერდით:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

შემდეგ გაუშვით თქვენი ტესტები `tuist xcodebuild`-ის საშუალებით სქემით, იგივე ბრძანებით ყველა ბრანჩზე:

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

ლოკალური გაშვება აშვებს ყველა ტესტს, თუ არ გადასცემთ `.coverage(local: true)`-ს ან არ დააყენებთ `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`-ს.

Tuist ირჩევს სქემის სატესტო გეგმის (`-testPlan`, ან ნაგულისხმევი) სატესტო სამიზნეებს შორის, ან სატესტო გეგმების არარსებობის შემთხვევაში, მის სატესტო მოქმედებას, რომელიც ვიწროვდება თქვენი `-only-testing` და `-skip-testing` პარამეტრებით. სატესტო სამიზნეები, რომლებშიც არჩეული ტესტი არ მოიძებნა, გამოტოვებულია `-skip-testing`-ის მეშვეობით, ასე რომ xcodebuild მაინც აგებს მათ; ცალკეული ტესტები კი გამოტოვებულია TestCoverageAttribution-ის მიერ ტესტის პროცესში. შედეგი აჩვენებს, თუ რამდენი ტესტი აირჩა, ან რატომ გაეშვა ყველა ტესტი. როცა ყველა ტესტი გამოტოვებულია, xcodebuild არ ეშვება და Tuist აბრუნებს ცარიელ, წარმატებულ გაშვებას.

### ბრანჩის წესები CI-ზე {#branch-rules-on-ci}

CI-ზე, თქვენი პროექტის <.localized_link href="/guides/features/selective-testing#branch-rules">ბრანჩის წესები</.localized_link> წყვეტს, აირჩევს თუ გაუშვებს ყველა ტესტს თითოეული გაშვება და ჩაიწერს თუ არა თითოეული ტესტის მიერ შესრულებულს, ასე რომ იგივე `tuist xcodebuild test` მუშაობს ყველა ბრანჩზე. ნაგულისხმევად, თქვენს ნაგულისხმევ ბრანჩზე გაშვებები აშვებს ყველა ტესტს და ჩაიწერს თითოეულის მიერ შესრულებულს, როცა ამ მტკიცებულების განახლებაა საჭირო, ხოლო ყველა სხვა ბრანჩი ირჩევს. შეცვალეთ წესები **პროექტის პარამეტრები → ტესტის არჩევა** დეშბორდზე. <.localized_link href="/guides/features/selective-testing#branch-rules">ბრანჩის წესები</.localized_link> შეიცავს მაგალითებს გუნდისთვის, რომელიც პირდაპირ ნაგულისხმევ ბრანჩზე აგზავნის, რელიზის ბრანჩებსა და შერწყმის რიგებს.

წესებს სჭირდება Tuist CLI 4.221.0-rc.1 ან უფრო ახალი. უფრო ადრეული ვერსიით, CI-ზე ყველა გაშვება ირჩევს, ამიტომ ყველა ტესტი თავად გაუშვით, როგორც ეს [ყველა ტესტის თავად გაშვება](#running-every-test-yourself) აღწერს.

### ტრეკირებული ფაილები {#tracked-files}

შეცვლილი ფაილი, რომელსაც არცერთი ტესტის დაფარვა არ მოიცავს, როგორიცაა README, არ ირჩევს არცერთ ტესტს. ზოგიერთმა ფაილმა შეიძლება მაინც მოახდინოს ტესტებზე გავლენა მათ დაფარვაში გამოჩენის გარეშე: ფაიქსსთური, რომელსაც ტესტი კითხულობს, რესურსი, რომელიც იტვირთება გაშვებისას, ან გენერირებული ფაილი. ჩამოთვალეთ ისინი როგორც ტრეკირებული ფაილები, glob შაბლონები `Tuist.swift`-ის დირექტორიის მიმართ და ნებისმიერ მათგანში ცვლილება აშვებს ყველა ტესტს:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

თქვენი შაბლონები ემატება Tuist-ის ნაგულისხმევებს: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` და `.xcode-version`. შაბლონი, რომელიც იწყება `!`-ით, გამორიცხავს მასში დამთხვეულ ფაილებს, Tuist-ის ნაგულისხმევების ჩათვლით.

> [!NOTE]
> **`project.pbxproj` არის ტრეკირებული ფაილი**
>
> მასში ცვლილება ყველა ტესტს უშვებს, რადგან აგების პარამეტრები იქ ინახება. ფაილის ბმულების მქონე პროექტში ის იცვლება ყოველ ჯერზე, როცა ფაილი ემატება, იშლება ან სახელი ეცვლება. სინქრონიზებული საქაღალდეების მქონე პროექტები, რომელთა განლაკებასაც Xcode 16 და უფრო ახალი ვერსიები ქმნიან, მას ბევრად იშვიათად ცვლიან.

> [!NOTE]
> **ნაგულისხმევები ემთხვევა ნებისმიერ ადგილას, თქვენი შაბლონები ემთხვევა თქვენს პროექტში**
>
> - **Tuist-ის ნაგულისხმევები** ემთხვევა რეპოზიტორიის ნებისმიერ სიღრმეზე, ამიტომ `Package.resolved` ტრეკირდება თქვენს პროექტში, მასზე ზემოთ ნებისმიერ დირექტორიაში და რეპოზიტორიის ყველა სხვა პროექტში. გამონაკლისია `.xcode-version`, რომელიც ტრეკირდება მხოლოდ რეპოზიტორიის ძირში.
> - **თქვენი შაბლონები**, გამონაკლისების ჩათვლით, ფარდობითია `Tuist.swift`-ის დირექტორიის მიმართ. `Tuist.swift`-ით `ios/`-ში, `Tests/Fixtures/**` აკონტროლებს `ios/Tests/Fixtures/**`-ს, ხოლო `!**/project.pbxproj` აჩერებს `project.pbxproj` ფაილების ტრეკირებას მხოლოდ `ios/`-ის ქვეშ.

გაშვების Selective Testing ტაბის Config ტაბი ჩამოთვლის ყველა შაბლონს, რომელიც გაშვებამ გამოიყენა, Tuist-ის ნაგულისხმევების ჩათვლით, და მონიშნავს იმას, რომელსაც შეცვლილი ფაილი დაემთხვა.

### მონორეპოები {#monorepos}

ნაგულისხმევი ტრეკირებული ფაილები ემთხვევა ნებისმიერ სიღრმეზე, ამიტომ რეპოში, რომელიც სხვა პროექტებსაც შეიცავს, სხვა პროექტის `Package.resolved` ან `.xcconfig`-ში ცვლილება აშვებს თქვენს ყველა ტესტს. დაასახელეთ ფაილები, რომლებიც თქვენს პროექტს ეკუთვნის <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">დაფარვის ბილიკებით</.localized_link>:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist მათ იყენებს ორი ნაბიჯით:

1. **ჯერ ბილიკები.** თქვენი ბილიკების გარეთ შეცვლილი ფაილები იგულისხმება უგულებელყოფილი: ისინი არ ირჩევენ არცერთ ტესტს და არასდროს აშვებენ ყველა ტესტს.
2. **ტრეკირებული ფაილები დარჩენილზე.** ტრეკირებული ფაილების შაბლონები, Tuist-ის ნაგულისხმევების ჩათვლით, ემთხვევა დარჩენილ შეცვლილ ფაილებს.

`paths` არ თიშავს არცერთ ნაგულისხმევს; ის წყვეტს, თუ რომელ ფაილებს ხედავენ ნაგულისხმევები. `ios/`-ში მყოფი პროექტისთვის `paths: ["**"]`-ით, `backend/Package.resolved`-ში ცვლილება იშლება პირველ ნაბიჯში, ხოლო `ios/Package.resolved`-ში ცვლილება მაინც ემთხვევა ნაგულისხმევს და აშვებს ყველა ტესტს. თქვენი საკუთარი ფაილის ტრეკირების შესაჩერებლად, დაამატეთ `!` შაბლონი [`trackedFiles`](#tracked-files).

ლოკალური Swift პაკეტები, რომლებსაც თქვენი პროექტი რეპოში შიგნიდან მოიხმობს, ავტომატურად ემატება თქვენს ბილიკებს. ტესტი, რომელიც აშვებს კოდს თქვენი ბილიკების გარეთ, არ აირჩევა, როცა ეს კოდი იცვლება, ამიტომ ჩამოთვალეთ გაზიარებული კოდი, რომელსაც თქვენი ტესტები აშვებენ. `paths`-ის გარეშე, მთლიანი რეპო ითვლება.

### ყველა ტესტის თავად გაშვება {#running-every-test-yourself}

4.221.0-rc.1-ზე ადრეული Tuist CLI-ით, CI-ზე ყველა გაშვება ირჩევს, ამიტომ ყველა ტესტი თავად გაუშვით იქ, საიდანაც საბაზისო ხაზები უნდა მოვიდეს, როგორიცაა თქვენი ნაგულისხმევი ბრანჩი:

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **ეს პარამეტრები გადაფარავს ბრანჩის წესებს**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` და `scope` `Tuist.swift`-ში სძლევს იმას, რასაც თქვენი პროექტის ბრანჩის წესები წყვეტს. გამოიყენეთ ისინი 4.221.0-rc.1-ზე ადრეული Tuist CLI-ით, რომელიც უგულებელყოფს წესებს, ან იმისთვის, რომ ერთი დავალება მიზნობრივად განსხვავებულად მოიქცეს.

`TUIST_TEST_COVERAGE` და `TUIST_TEST_COVERAGE_SCOPE` მუშაობს ისევე, როგორც <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">გენერირებული პროექტის სახელმძღვანელოში</.localized_link>.

## ცალკეული აგების და ტესტირების დავალებები {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` წყვეტს აგებამდე და ინახავს შერჩევას სატესტო პროდუქტებთან ერთად, ასე რომ `tuist xcodebuild test-without-building` იგივე პროდუქტებზე გამოიყენებს მას:

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

<.localized_link href="/guides/features/test-sharding">ტესტების შარდინგის</.localized_link> გამოყენებით, თითოეული შარდი გამოტოვებს შერჩევის თავის წილს.
