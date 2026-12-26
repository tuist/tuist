---
{
  "title": "გენერირებული Xcode პროექტი",
  "titleTemplate": ":title · შერჩევითი ტესტირება · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist-ის შერჩევითი ტესტირების გამოყენებით, გაუშვით მხოლოდ Xcode-ისა და გენერირებული პროექტის ის ტესტები, რომლებზეც გავლენა მოახდინა თქვენმა ბოლო ცვლილებებმა, რათა უწყვეტმა ინტეგრაციამ უკუკავშირი წამებში მოგაწოდოთ."
}
---
# გენერირებული Xcode პროექტი {#generated-xcode-project}

პროექტის ზრდასთან ერთად, ყოველი ცვლილებისას ყველა ტესტის გაშვება ეფექტურობას კარგავს. Tuist-ის შერჩევითი ტესტირება უშვებს მხოლოდ იმ ტესტებს, რომელთა target-ებიც შეიცვალა ბოლო წარმატებული გაშვების შემდეგ, Tuist-ის <.localized_link href="/guides/features/projects/hashing">ჰეშირების ალგორითმის</.localized_link> საფუძველზე..

თქვენს <.localized_link href="/guides/features/projects">გენერირებულ პროექტში</.localized_link> ტესტების შერჩევითად გასაშვებად, გამოიყენეთ ბრძანება `tuist test`. ეს ბრძანება <.localized_link href="/guides/features/projects/hashing">აჰეშავს</.localized_link> თქვენს პროექტს ისევე, როგორც <.localized_link href="/guides/features/cache/module-cache">მოდულების ქეშისთვის</.localized_link>, და წარმატების შემთხვევაში, ინახავს ჰეშებს, რათა მომავალ გაშვებებში განსაზღვროს ცვლილებები. მომავალ გაშვებებში, `tuist test` გამჭვირვალედ იყენებს ჰეშებს ტესტების გასაფილტრად და უშვებს მხოლოდ მათ, რომლებიც ბოლო წარმატებული გაშვების შემდეგ შეიცვალა.

`tuist test` პირდაპირ ინტეგრირდება <.localized_link href="/guides/features/cache/module-cache">მოდულების ქეშთან</.localized_link>, რათა გამოიყენოს მაქსიმალური რაოდენობის ბინარული ფაილები თქვენი ლოკალური ან დისტანციური საცავიდან და გააუმჯობესოს ბილდის დრო თქვენი ტესტების ნაკრების გაშვებისას. შერჩევითი ტესტირებისა და მოდულების ქეშის კომბინაციამ შეიძლება მნიშვნელოვნად შეამციროს CI-ზე ტესტების გაშვების დრო.

თუ თქვენი ტესტების გაშვება მხოლოდ სიმულატორებს ეხება, გადაეცით `--destination simulator`, რათა `tuist test` გამოიყენოს და ჩამოტვირთოს მხოლოდ ქეშირებული ბინარული ფაილების სიმულატორის ნაწილები (slices). იხილეთ <.localized_link href="/guides/features/cache/module-cache#destination-selection">დანიშნულების არჩევა</.localized_link>. შერჩევითი ტესტირების ჰეშები ერთნაირია `--destination`-ის ყველა მნიშვნელობისთვის.

## ბილდისა და ტესტის ცალკეული დავალებები {#separate-build-and-test-jobs}

შერჩევით ტესტირებას აქვს ბილდისა და ტესტის ცალკეული დავალებების მხარდაჭერა. გაუშვით `tuist test --build-only` ბილდის დავალებაში, რათა Tuist-მა შეინახოს `selective-testing-graph.json` ფაილი ბილდის მიერ გენერირებულ პროდუქტებთან ერთად. ეს გრაფი შეიცავს შერჩევითი ტესტირებისთვის საჭირო ჰეშებს, რის გამოც ტესტის დავალებას არ სჭირდება პროექტის ხელახლა გენერირება ან Swift Package-ის დამოკიდებულებების გარკვევა გასაშვები target-ების დასადგენად.

Tuist `--build-only`-ის დროს გრაფს ინახავს ორ ადგილას:

- `.xctestproducts` ბანდლში, როდესაც გადასცემთ `-testProductsPath`-ს.
- ყველა `.xctestrun` ფაილის გვერდით, derived data-ის `Build/Products/` დირექტორიაში.

დაქეშეთ რომელიმე გამონატანი ბილდის პროდუქტებთან ერთად და გადაეცით იგივე გზა `--without-building`-ს ტესტის დავალებაში. ორივე ფორმა მუშაობს:

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

როდესაც Tuist ვერ პოულობს ამ გრაფს შეყვანის გვერდით (მაგალითად, როდესაც ბილდის დავალებამ გამოიყენა ჩვეულებრივი `xcodebuild build-for-testing` `tuist test --build-only`-ის ნაცვლად), ის მიმართავს პროექტის ხელახლა გენერირებას, რათა მაინც გამოთვალოს დაზარალებული target-ები. ამ რეზერვს სჭირდება Swift Package-ის დამოკიდებულებების გარკვევა ტესტის დავალებაში, ამიტომ ჯერ გაუშვით `tuist install` ან დაქეშეთ `Tuist/.build` დავალებებს შორის.

გრაფი ასახავს source tree-ს ისე, როგორც ის იყო ბილდის დროს. გაუშვით ტესტის დავალება ბილდის დავალების იგივე კომიტზე — თუ კოდი შეიცვლება ამ ორს შორის, ჰეშები ვეღარ ემთხვევა კოდს და შერჩევითმა ტესტირებამ შეიძლება გამოტოვოს ტესტები, რომლებიც რეალურად ჩაიჭრებოდა უფრო ახალ კოდზე გაშვებისას.

### რომელი flag-ი უნდა გამოვიყენო? {#which-flag-should-i-use}

`.xctestrun` და `.xctestproducts` Xcode-ის ორი განსხვავებული გამონატანის ფორმატია და ისინი აბალანსებენ პორტაბელურობასა და pipeline-ის მოხერხებულობას შორის:

- **`-testProductsPath` (`.xctestproducts`) — რეკომენდებულია ახალი pipeline-ებისთვის.** ეს არის დამოუკიდებელი დირექტორია: ბილდირებული `.xctest` ბინარული ფაილები და მათი `.xctestrun` ფაილები მოთავსებულია მასში ბანდლის root-ის მიმართ ფარდობითი გზებით, რის გამოც ის ვალიდური რჩება ნებისმიერ ადგილას.
- **`-xctestrun` (ნედლი `.xctestrun`) — გამოიყენეთ, თუ უკვე გაქვთ pipeline-ი, რომელიც derived data-ზეა აგებული.** `xcodebuild build-for-testing` ნაგულისხმევად წერს `.xctestrun`-ს `<derivedData>/Build/Products/`-ის თავში და მიუთითებს მასზე სატესტო ბანდლებს, რომლებიც ამ ხეში სხვაგანაა. მისი ხელახლა გამოყენება სხვა დავალებაში ნიშნავს `Build/Products/`-ში გზების უცვლელად შენარჩუნებას.

თუ იწყებთ თავიდან, უპირატესობა მიანიჭეთ `-testProductsPath`-ს. თუ Tuist-ს ართმევთ არსებულ pipeline-ს, რომელიც უკვე ქეშავს derived data-ს, `-xctestrun` იგივე სწრაფ გზას იღებს, იმ პირობით, რომ ბილდის დავალება გადის `tuist test --build-only`-ზე..

ორივე შეყვანის რეჟიმი ურთიერთგამომრიცხავია `-workspace`-სთან/`-project`/`-scheme`, ამიტომ Tuist გამოტოვებს ამ ალმებს, როდესაც passthrough არგუმენტები შეიცავს `-xctestrun`-ს ან `-testProductsPath`-ს, და გადაამისამართებს არჩეულ target-ებს `-only-testing`-ის საშუალებით..

> [!WARNING]
> **მოდულისა და ფაილის დონის დეტალიზაცია**
>
> კოდში ტესტებსა და წყაროებს შორის დამოკიდებულებების გამოვლენის შეუძლებლობის გამო, ნაგულისხმევი შერჩევითი ტესტირების მაქსიმალური დეტალიზაცია target-ის დონეზეა.  [დაფარვის სტრატეგია](#coverage-based-test-selection) ამას ამცირებს ცალკეულ ტესტებამდე. ამიტომ, შერჩევითი ტესტირების სარგებლის მაქსიმიზაციისთვის, გირჩევთ, target-ები მცირე და ფოკუსირებული იყოს.


## დაფარვაზე დაფუძნებული ტესტის შერჩევა {#coverage-based-test-selection}

ნაგულისხმევად, შერჩევითი ტესტირება გამოტოვავს მთლიან სატესტო target-ებს, რომელთა ჰეშიც უკვე გაიარა. `.coverage()` სტრატეგია უფრო შორს მიდის: დარჩენილ სატესტო target-ებში, ის ასევე გამოტოვებს ტესტებს, რომელთა კოდის დაფარვა წინა გაშვებაზე არ მოიცავს თქვენი ცვლილების მიერ შეხებულ ფაილებს. ის მუშაობს XCTest და XCUITest ტესტებთან, ასევე [Swift Testing](#swift-testing) ტესტებთან, სუიტებში, რომლებიც მისთვის არის მორგებული. ჩართეთ ის `Tuist.swift`-ში:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

ლოკალური `tuist test` ასრულებს სკოპში არსებულ ყველა ტესტს, ნაგულისხმევი სტრატეგიის მსგავსად. ლოკალურადაც შერჩევისთვის, გადაეცით `local: true`:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) რთავს ან თიშავს ლოკალურ შერჩევას ერთი გაშვებისთვის, მიუხედავად იმისა, რაც მანიფესტში წერია.

სტრატეგიას სჭირდება:

- **დაფარვა იტვირთება თქვენი CI გაშვებებისას.** Tuist ტესტებს ირჩევს თითოეული ტესტის მიერ ატვირთული გაშვებების დაფარვის მიხედვით. ყველა გაშვება ირჩევს, დაფარვის ატვირთვის გარეშეც კი: იხილეთ [თითოეული ტესტის მიერ შესრულებულის ჩაწერა](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 ან უფრო ახალი** [დაკავშირებულია თქვენი ტესტების სამიზნეებით](#linking-testcoverageattribution). ის აღრიცხავს, თუ რომელ ფაილებს ასრულებს თითოეული ტესტი და აცდენს ტესტებს, რომლებიც Tuist-მა არ შეარჩია. სამიზნე მის გარეშე ყოველთვის მთლიანად იცდენს, როგორც ნაგულისხმევად.
- **macOS ან სიმულატორი.** Tuist აღრიცხავს თითოეული ტესტის გაშვებას macOS-ზე და iOS, tvOS, watchOS და visionOS სიმულატორებზე, არა მოწყობილობებზე. tvOS, watchOS და visionOS სიმულატორებისთვის საჭიროა Tuist CLI 4.221.0-rc.4 ან უფრო ახალი ვერსია.
- **სრული ტესტების გაშვება, საკმარისად ხშირად.** ყველა ტესტის გაშვება ხდება საბაზისო წერტილი და იწერს, თუ რა შეასრულა თითოეულმა ტესტმა. შერჩევითი გაშვება ადარებს უახლეს გაშვებას მისი კომიტის ისტორიაში იმავე პლატფორმაზე და არ იყენებს დაფარვას მის გარეშე. Tuist CLI 4.221.0-rc.1 ან უფრო ახალი ვერსიით, თქვენი პროექტის <.localized_link href="/guides/features/selective-testing#branch-rules">ბრანჩის წესები</.localized_link> წყვეტს, რომელი CI გაშვებებია ეს: ნაგულისხმევად, ყველა გაშვება თქვენს ნაგულისხმევ ბრანჩზე. სრული გაშვება, რომელსაც წესები განსაზღვრავს, ასევე უშვებს იმ სამიზნეებს, რომელთა ჰეშიც უკვე გავლილია, როგორც `--no-selective-testing`. უფრო ადრინდელი ვერსიით, გაუშვით ისინი თავად, როგორც [თითოეული ტესტის მიერ შესრულებულის ჩაწერა](#recording-what-each-test-executed) აღწერს.

სტრატეგიის ჩართვისას, `tuist test` აცდენს სამიზნეებს, რომელთა ჰეშიც უკვე გავლილია, შემდეგ კი ეკითხება Tuist-ს, თუ რომელი სამიზნეების რომელ ტესტებზე შეიძლება იმოქმედოს თქვენმა ცვლილებამ. სამიზნეები, რომლებსაც არ აქვთ დამოკიდებული ტესტები, არ კომპილირდება. ახალი ტესტები, ტესტები, რომლებიც ბოლოს ჩაიშალნენ, ცვლილ ტესტის ფაილში არსებული ტესტები და ტესტები ჩაწერილი დაფარვის გარეშე, ყოველთვის ეშვება.

ზოგჯერ დაფარვა არ გამოიყენება და გამოტანა ხსნის მიზეზს: ყველა ტესტი სამიზნეებისთვის, რომელთა ჰეშიც არ გასულა, ეშვება, როგორც ნაგულისხმევ შერჩევით ტესტირებაში. ეს ხდება იმავე პლატფორმაზე ბოლო საბაზისო ხაზის არარსებობისას, როცა ცვლილება 5,000-ზე მეტ ფაილს ეხება, ან როცა იცვლება ფაილი, რომელსაც შეუძლია ნებისმიერ ტესტზე იმოქმედოს, როგორიცაა `Package.resolved`, `Project.swift`, ან `.xcconfig`. ყველა ტესტის გასაშვებად გადაეცით `--no-selective-testing`.

### ბრანჩის წესები CI-ზე {#branch-rules-on-ci}

CI-ზე, თქვენი პროექტის <.localized_link href="/guides/features/selective-testing#branch-rules">ბრანჩის წესები</.localized_link> წყვეტს, უშვებს თუ არა თითოეული გაშვება ყველა ტესტს ან ირჩევს მათ, და იწერს თუ არა თითოეული ტესტის მიერ შესრულებულს, ასე რომ ერთი და იგივე `tuist test` მუშაობს ყველა ბრანჩზე. ნაგულისხმევად, გაშვებები თქვენს ნაგულისხმევ ბრანჩზე უშვებს ყველა ტესტს და იწერს თითოეულის მიერ შესრულებულს, როცა ამ მონაცემების განახლებაა საჭირო, ხოლო ყველა სხვა ბრანჩი ირჩევს. შეცვალეთ წესები **პროექტის პარამეტრები → ტესტების შერჩევა** დაშბორდზე. <.localized_link href="/guides/features/selective-testing#branch-rules">ბრანჩის წესები</.localized_link> შეიცავს მაგალითებს გუნდისთვის, რომელიც პირდაპირ ნაგულისხმევ ბრანჩზე აგზავნის ცვლილებებს, რელიზის ბრანჩებისა და შერწყმის რიგებისთვის.

წესებს სჭირდება Tuist CLI 4.221.0-rc.1 ან უფრო ახალი. უფრო ადრინდელი ვერსიით, CI-ზე ყველა გაშვება ირჩევს, ამიტომ ყველა ტესტი თავად გაუშვით, როგორც [ყველა ტესტის თავად გაშვება](#recording-what-each-test-executed) აღწერს.

### თვალთვალის ფაილები {#tracked-files}

ცვლილი ფაილი, რომელსაც არცერთი ტესტის დაფარვა არ მოიცავს, როგორიცაა README, არცერთ ტესტს არ ირჩევს. ზოგიერთ ფაილს შეუძლია ტესტებზე იმოქმედოს მათი დაფარვის გარეშე: fixture, რომელსაც ტესტი კითხულობს, runtime-ში ჩატვირთული რესურსი, ან გენერირებული ფაილი. ჩამოთვალეთ ისინი, როგორც თვალთვალის ფაილები, glob შაბლონები `Tuist.swift`-ის დირექტორიის მიმართ, და ნებისმიერ მათგანში ცვლილება აშვებს ყველა ტესტს იმ სამიზნეებისთვის, რომელთა ჰეშიც არ გასულა:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

თქვენი შაბლონები ემატება Tuist-ის ნაგულისხმევებს: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` და `.xcode-version`. შაბლონი, რომელიც იწყება `!`-ით, გამორიცხავს მასზე დამთხვეულ ფაილებს, Tuist-ის ნაგულისხმევების ჩათვლით.

> [!NOTE]
> **ნაგულისხმევები ემთხვევა ნებისმიერ ადგილას, თქვენი შაბლონები ემთხვევა თქვენს პროექტში**
>
> - **Tuist-ის ნაგულისხმევები** ემთხვევა რეპოზიტორიის ნებისმიერ სიღრმეზე, ამიტომ `Package.resolved` თვალთვალის ქვეშაა თქვენს პროექტში, მასზე ზემოთ მდებარე ნებისმიერ დირექტორიაში და რეპოზიტორიის ყველა სხვა პროექტში. გამონაკლისია `.xcode-version`, რომელიც თვალთვალის ქვეშაა მხოლოდ რეპოზიტორიის root-ში.
> - **თქვენი შაბლონები**, გამონაკლისების ჩათვლით, ფარდობითია `Tuist.swift`-ის დირექტორიის მიმართ. როცა `Tuist.swift` არის `ios/`-ში, `Tests/Fixtures/**` აკვირდება `ios/Tests/Fixtures/**`-ს, ხოლო `!**/project.pbxproj` წყვეტს `project.pbxproj` ფაილების თვალთვალს მხოლოდ `ios/`-ში.

გაშვების Selective Testing ჩანართის Config ჩანართი ჩამოთვლის ყველა შაბლონს, რომელიც გაშვებამ გამოიყენა, Tuist-ის ნაგულისხმევების ჩათვლით, და მონიშნავს იმას, რომელსაც ცვლილი ფაილი დაემთხვა.

> [!NOTE]
> **ტესტების დაფარვა**
>
> დაფარვის ინსტრუმენტები, რომლებიც კითხულობენ ერთი გაშვების ანგარიშს, Xcode-ის ჩათვლით, უშვებენ, რომ მთლიანი ტესტების ნაკრები გაეშვა, ამიტომ შერჩევითი გაშვების ანგარიში ტოვებს გამოტოვებულ ტესტებს. Tuist-ის <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">კოდის დაფარვა</.localized_link> ამის ნაცვლად გადააქვს გამოტოვებული ტესტების სამიზნეების დაფარვა წინა გაშვებიდან, იყენებს რა <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">სამიზნეების დონის დაფარვას</.localized_link>, რომელსაც ის აღრიცხავს ყოველ გაშვებაზე.

### მონორეპოზიტორიები {#monorepos}

ნაგულისხმევი თვალთვალის ფაილები ემთხვევა ნებისმიერ სიღრმეზე, ამიტომ რეპოზიტორიაში, რომელიც სხვა პროექტებსაც შეიცავს, სხვა პროექტის `Package.resolved`-ში ან `.xcconfig`-ში ცვლილება აშვებს თქვენს ყველა ტესტს. დაასახელეთ ფაილები, რომლებიც თქვენს პროექტს ეკუთვნის <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">დაფარვის ბილიკებით</.localized_link>:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist მათ იყენებს ორი ნაბიჯით:

1. **ჯერ ბილიკები.** თქვენი ბილიკების გარეთ ცვლილი ფაილები გამოიტოვება: ისინი არ ირჩევენ ტესტს და არასდროს აშვებენ ყველა ტესტს.
2. **დარჩენილებისთვის თვალთვალის ფაილები.** თვალთვალის ფაილების შაბლონები, Tuist-ის ნაგულისხმევების ჩათვლით, ემთხვევა დარჩენილ ცვლილ ფაილებს.

`paths` არ თიშავს ვერცერთ ნაგულისხმევს; ის წყვეტს, თუ რომელ ფაილებს ხედავენ ნაგულისხმევები. `ios/`-ში მყოფი პროექტისთვის `paths: ["**"]`-ით, `backend/Package.resolved`-ში ცვლილება პირველ ნაბიჯზე გამოიტოვება, ხოლო `ios/Package.resolved`-ში ცვლილება მაინც ემთხვევა ნაგულისხმევს და აშვებს ყველა ტესტს. თქვენი საკუთარი ფაილის თვალთვალის შესაწყვეტად, დაამატეთ `!` შაბლონი [`trackedFiles`](#tracked-files).

ლოკალური Swift პაკეტები, რომლებსაც თქვენი პროექტი აგებს რეპოზიტორიის შიგნიდან, ავტომატურად ემატება თქვენს ბილიკებს. ტესტი, რომელიც ასრულებს კოდს თქვენი ბილიკების გარეთ, არ შეირჩევა, როცა ეს კოდი იცვლება, ამიტომ ჩამოთვალეთ გაზიარებული კოდი, რომელსაც თქვენი ტესტები ასრულებენ. `paths`-ის გარეშე, მთლიანი რეპოზიტორია ითვლება.

### TestCoverageAttribution-ის დაკავშირება {#linking-testcoverageattribution}

დაამატეთ პაკეტი `Tuist/Package.swift`-ში, მიმაგრებული მის minor ვერსიაზე, რადგან 0.x minor რელიზმა შეიძლება შეცვალოს ის, რასაც ის აღრიცხავს:

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

შემდეგ დაამატეთ ის თქვენს ტესტების სამიზნეებში, და არასდროს აპის სამიზნეში:

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist ნაგულისხმევად აკავშირებს პაკეტებს, როგორც სტატიკურ ფრეიმვორქებს. მხოლოდ XCTest-ის სამიზნე არაფერს არ მიმართავს პაკეტიდან, ამიტომ linker-ი მას აგდებს, და მასთან ერთად ჩაწერასა და გამოტოვებას. ან დაამატეთ `-ObjC` ტესტის სამიზნის `OTHER_LDFLAGS`-ში, ან დააკავშირეთ პაკეტი დინამიურად `Tuist/Package.swift`-ში:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing-ს არ აქვს დაკვირვების API, რომელსაც ბიბლიოთეკა შეუერთდება, ამიტომ მის ტესტებს სჭირდებათ TestCoverageAttribution-ის `.coverageAttribution` თვისება მათ ნაკრებზე. თვისება ვრცელდება ნაკრებებზე, რომლებიც ჩადებულია იმ ნაკრებში, რომელსაც აქვს ის. ტესტები ნაკრებებში ამ თვისების გარეშე არ აღრიცხავენ ტესტის დაფარვას, ამიტომ ისინი ეშვება ყოველ ჯერზე, როცა მათი სამიზნე ეშვება.

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **ტესტები არ უნდა იკვეთებოდეს.** Swift Testing ნაგულისხმევად ასრულებს პროცესის ტესტებს პარალელურად, და დაფარვის მთვლელებს არ შეუძლიათ ერთდროულად გაშვებული ტესტების გარჩევა, ამიტომ ეს ტესტები არ აღრიცხავენ საკუთარ დაფარვას და ყოველთვის ეშვებიან. `.serialized` მხოლოდ ალაგებს ნაკრების საკუთარ ტესტებს, ამიტომ ის საკმარისია მხოლოდ მაშინ, როცა სამიზნეს აქვს ერთი ნაკრები. XCTest-ს არაფერი სჭირდება: პარალელური ტესტირება აშვებს თითოეული ტესტის კლონს საკუთარ პროცესში.
- **გამორთეთ პარალელიზაცია თითოეული ტესტის სამიზნისთვის.** Xcode პარამეტრს თითოეულ სატესტო target-ს უნიშნავს, ამიტომ მისი გამორთვა შეგიძლიათ მხოლოდ იმ target-ებისთვის, რომლებიც გსურთ, ტესტი ტესტზე შერჩევით, ხოლო სქემის დანარჩენი target-ები პარალელურად გაგრძელდება. ცალკე სქემის შექმნა საჭირო არ არის. დააყენეთ იგი testable target-ზე, `.testableTarget(target: "CheckoutTests", parallelization: .disabled)`, რაც ასევე გაუშვებს ამ target-ის XCTest ტესტებს კლონების გარეშე. სქემები, რომლებსაც Tuist ქმნის, მნიშვნელობას იღებს პროექტის `testingOptions`-დან და გამორთულია, თუ ისინი არ შეიცავენ `.parallelizable` ან `.swiftTestingOnlyParallelizable`-ს. `-parallel-testing-enabled YES` ან `NO`-ს გადაცემა `tuist test`-ისთვის გადაფარავს თითოეული target-ის პარამეტრს ამ გაშვებისთვის.
- **გამოტოვებას სჭირდება Swift 6.3 (Xcode 26.4) ან უფრო ახალი ვერსია.** ეს თვისება აუქმებს ტესტებს, რომლებიც Tuist-მა არ შეარჩია და მათ გამოტოვებულად აღნიშნავს. უფრო ადრინდელ ვერსიებში, ტესტები მაინც იწერენ დაფარვას, მაგრამ ისინი, რომლებიც Tuist-მა არ შეარჩია, მაინც გაეშვება.

### ტესტები, რომლებიც ყოველთვის გაეშვება {#tests-that-always-run}

დაფარვა ხედავს მხოლოდ იმ კოდს, რომელსაც ტესტი ასრულებს. ტესტს, რომლის რეალური შეყვანებია ფიქსტურები, რესურსები, ქსელი ან გარემო, შეუძლია გატყდეს დაფარული კოდის ცვლილების გარეშე. მონიშნეთ იგი როგორც გამოუტოვებელი და ის გაეშვება მაშინაც კი, როცა Tuist მას არ შეარჩევს:

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

ის მოქმედებს მხოლოდ იმ სატესტო target-ებში, რომლებიც გაეშვება. target-ი, რომლის ჰეშიც უკვე გაიარა, ან რომლის ტესტებიც Tuist-მა არ შეარჩია, სრულად გამოიტოვება და არასდროს დაიწყებს მუშაობას, ამიტომ მისი გამოუტოვებელი ტესტებიც არ გაეშვება.

იხილეთ [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) ყველა პარამეტრისთვის.

### შერჩევის ინსპექტირება {#inspecting-a-selection}

ტესტების გაშვების Selective Testing ჩანართი აჩვენებს, თუ რა შეარჩია დაფარვამ და რატომ. იგივე მონაცემები ხელმისაწვდომია CLI-დან, `--json` ფლაგით სკრიპტინგისთვის, და აგენტებისთვის <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol სერვერის</.localized_link> მეშვეობით.:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

როდესაც დაფარვა არ გამოიყენება, ტესტები მაინც ითვლება დაფარვაზე დაფუძნებულ შერჩევად: მათი მიზეზი განმარტავს, რატომ ვერ გადაწყვიტა დაფარვამ, მაგალითად, `tracked_file_changed`.

### თითოეული ტესტის მიერ შესრულებულის ჩაწერა {#recording-what-each-test-executed}

> [!WARNING]
> **ეს პარამეტრები გადაფარავს ბრანჩის წესებს**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` და `scope` `Tuist.swift`-ში უპირატესობას ანიჭებს იმას, რასაც თქვენი პროექტის ბრანჩის წესები წყვეტს. გამოიყენეთ ისინი Tuist CLI 4.221.0-rc.1-ზე ადრინდელ ვერსიასთან, რომელიც უგულებელყოფს წესებს, ან იმისთვის, რომ ერთი დავალება განზრახ სხვანაირად იმოქმედოს.

Tuist ირჩევს იმის მიხედვით, თუ რომელი ფაილები შეასრულა თითოეულმა ტესტმა, რაც მხოლოდ იმ გაშვებებს ითვალისწინებს, რომლებიც ტესტებით შეზღუდული დაფარვის ატვირთვას ახდენენ. თქვენი საკუთარი სკოპის გარეშე, ბრანჩის წესები ირჩევს მას. უფრო ადრინდელი CLI-ით, დაფარვა ნაგულისხმევად შეზღუდულია ტესტებით, როცა დაფარვის სტრატეგია დაყენებულია, მაშინაც კი, როცა გაშვებები თიშავს შერჩევას. შეზღუდეთ ის გაშვებით, რომ ატვირთოთ მხოლოდ ამ გაშვების დაფარვა:

```swift
coverage: .coverage(upload: true, scope: .run)
```

ჩაწერას სჭირდება TestCoverageAttribution თქვენს სატესტო პროცესებში და, Swift Testing-ისთვის, ტესტები, რომლებიც [არ იკვეთება](#swift-testing). გაშვებაზე შეზღუდულ გაშვებას არ სჭირდება არცერთი, ამიტომ შეგიძლიათ დატოვოთ Swift Testing-ის პარალელიზმი მასზე. `TUIST_TEST_COVERAGE` (`1`/`0`) ჩართავს ან გამორთავს დაფარვის ატვირთვას, ხოლო `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) აყენებს მოქმედების ფარგლებს ერთი გაშვებისთვის, მიუხედავად იმისა, რასაც `Tuist.swift` მიუთითებს, რათა თქვენმა CI-მ მონაცემები მხოლოდ ნაგულისხმევ ბრენჩზე დააფიქსიროს:

| რას აკეთებს გაშვება | ბრძანება |
| --- | --- |
| ასრულებს ყველა ტესტს და ჩაიწერს თითოეულის შესრულებულს (ნაგულისხმევი branch) | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| ასრულებს ყველა ტესტს და ტვირთავს დაფარვას | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| ირჩევს, ტვირთავს დაფარვას და ჩაიწერს თითოეული ტესტის შესრულებულს | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| ირჩევს და ტვირთავს დაფარვას | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| ირჩევს, დაფარვის გარეშე | `TUIST_TEST_COVERAGE=0 tuist test` |

ბრძანებები უშვებს `upload: true`-ს `Tuist.swift`-ში. `TUIST_COVERAGE_UPLOAD` კვლავ მუშაობს და ჯობნის `TUIST_TEST_COVERAGE`-ს, ხოლო `TUIST_TEST_SELECTIVE_TESTING=0` გამორთავს შერჩევას ისევე, როგორც `--no-selective-testing`.

გაშვება, რომელიც ირჩევს ჩაწერის გარეშე, ამას ამბობს თავის გამოტანაში. ის არ ანახლებს იმას, რასაც Tuist ირჩევს: ტესტი, რომელსაც ის გაივლის, თავიდან გადაწყდება იმავე ჩანაწერებიდან მომდევნო ჯერზე, და ტესტი, რომელიც დამატებულია ბოლო ჩამწერი გაშვების შემდეგ, ყოველთვის გაეშვება. დაფარვის გარეშე გაშვება ასევე არ ტოვებს კვალს მომდევნო შერჩევებისთვის, როცა ტესტი ვერ გაივლის. დატოვეთ ჩამწერი გაშვებები თქვენს ნაგულისხმევ branch-ზე: ისინი ანახლებენ ჩანაწერებს და იჭერენ იმას, რაც შერჩევამ გამოტოვა.

## Pull/merge request კომენტარები {#pullmerge-request-comments}

> [!WARNING]
> **საჭიროა Git forge-ის ინტეგრაცია**
>
> ავტომატური pull/merge request კომენტარების მისაღებად, ინტეგრირეთ თქვენი <.localized_link href="/guides/server/accounts-and-projects">Tuist პროექტი</.localized_link> Git forge-თან: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, ან <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


როგორც კი თქვენი Tuist პროექტი დაკავშირდება თქვენს Git პლატფორმასთან, როგორიცაა [GitHub](https://github.com), და დაიწყებთ `tuist test`-ის გამოყენებას თქვენი CI სამუშაო პროცესის ნაწილად, Tuist პირდაპირ დატოვებს კომენტარს თქვენს pull/merge request-ებში, რომელიც მოიცავს, რომელი ტესტები გაეშვა და რომელი გამოიტოვა:
![GitHub აპის კომენტარი Tuist Preview ბმულით](/images/guides/features/selective-testing/github-app-comment.png)


## ქეშში არყოფნის გამოკვლევა dashboard-ზე {#investigating-misses-on-the-dashboard}

როდესაც ადრე ქეშირებული სატესტო target ჩანს როგორც ქეშში არყოფნა, **Selective Testing** ჩანართი ტესტების გაშვების გვერდზე საშუალებას გაძლევთ ჩაუღრმავდეთ იმ შეყვანებს, რომლებმაც ჰეში წარმოქმნა. სტრიქონის გაშლა აჩენს თითოეული კომპონენტის ქვეჰეშებს — წყაროები, დამოკიდებულებები, გარემოს ცვლადები, პროექტისა და target-ის პარამეტრები, Info.plist, უფლებები, ჰედერები და ა.შ. — რათა შეძლოთ ზუსტად განსაზღვროთ ის შეყვანა, რომელიც გაშვებებს შორის შეიცვალა.

გამოიყენეთ **Copy as JSON** ღილაკი Selective Testing ბარათის თავში, რათა გაიტანოთ ყველა შერჩევითი ტესტირების target მისი ჰეშითა და ქვეჰეშებით. JSON-ის შედარება ორ გაშვებას შორის არის უსწრაფესი გზა იმის დასადასტურებლად, თუ რომელი შეყვანა შეიცვალა, როცა სატესტო target-ის ჰეში შეიცვალა.
