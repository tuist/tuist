---
{
  "title": "დამოკიდებულებები",
  "titleTemplate": ":title · პროექტები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ, როგორ გამოაცხადოთ დამოკიდებულებები თქვენს Tuist პროექტში."
}
---
# დამოკიდებულებები {#dependencies}

როდესაც პროექტი იზრდება, ხშირად მისი რამდენიმე სამიზნედ დაყოფა ხდება კოდის გასაზიარებლად, საზღვრების დასადგენად და კომპილაციის დროის გასაუმჯობესებლად.
მრავალი სამიზნე ნიშნავს მათ შორის დამოკიდებულებების განსაზღვრას, რაც ქმნის **დამოკიდებულებების გრაფს**, რომელიც შეიძლება გარე დამოკიდებულებებსაც შეიცავდეს.

## XcodeProj-ით კოდირებული გრაფები {#xcodeprojcodified-graphs}

Xcode-ისა და XcodeProj-ის დიზაინიდან გამომდინარე,
დამოკიდებულებების გრაფის მართვა შეიძლება შრომატევადი და შეცდომების წყარო იყოს.
აი რამდენიმე მაგალითი პრობლემებისა, რომლებიც შეიძლება შეგხვდეთ:

- რადგან Xcode-ის build სისტემა პროექტის ყველა პროდუქტს derived data-ის ერთსა და იმავე საქაღალდეში გამოიტანს, სამიზნეებს შეიძლება შეეძლოთ ისეთი პროდუქტების იმპორტი, რაც არ უნდათ. კომპილაცია შეიძლება ჩაიშალოს CI-ზე, სადაც სუფთა ბილდები უფრო ხშირია, ან მოგვიანებით, როდესაც სხვა კონფიგურაცია გამოიყენება.
- სამიზნის ტრანზიტული დინამიური დამოკიდებულებები უნდა დაკოპირდეს `LD_RUNPATH_SEARCH_PATHS` ბილდის პარამეტრში მითითებული რომელიმე საქაღალდეში. თუ ეს არ მოხდა, სამიზნე ვერ შეძლებს მათ პოვნას გაშვებისას. ეს ადვილად წარმოსადგენი და მოსაწყობია, როცა გრაფი პატარაა, მაგრამ პრობლემად იქცევა გრაფის ზრდასთან ერთად.
- როდესაც სამიზნე ლინკავს სტატიკურ [XCFramework-ს](https://developer.apple.com/documentation/xcode/creating-a-multi-platform-binary-framework-bundle), სამიზნეს სჭირდება დამატებითი ბილდის ფაზა, რათა Xcode-მა დაამუშაოს ბანდლი და ამოიღოს სწორი ბინარი მიმდინარე პლატფორმისა და არქიტექტურისთვის. ეს ბილდის ფაზა ავტომატურად არ ემატება და ადვილია მისი დავიწყება.

ზემოთ ჩამოთვლილი მხოლოდ რამდენიმე მაგალითია, მაგრამ წლების განმავლობაში ბევრი სხვა პრობლემაც შეგვხვედრია.
წარმოიდგინეთ, რომ გჭირდებოდეთ ინჟინრების გუნდი დამოკიდებულებების გრაფის შესანარჩუნებლად და მისი ვალიდურობის უზრუნველსაყოფად.
ან კიდევ უარესი,
რო ეს სირთულეები ბილდის დროს წყდებოდა დახურული კოდის build სისტემის მიერ, რომელსაც ვერ აკონტროლებთ ან ვერ მოირგებთ.
გეცნობათ? ეს არის მიდგომა, რომელიც Apple-მ Xcode-სა და XcodeProj-ში გამოიყენა და რომელიც Swift Package Manager-მა მემკვიდრეობით მიიღო.

მტკიცედ გვწამს, რომ დამოკიდებულებების გრაფი უნდა იყოს **ცალსახა** და **სტატიკური** რადგან მხოლოდ ამ შემთხვევაში შეიძლება მისი **ვალიდაცია** და **ოპტიმიზაცია**.
Tuist-ის გამოყენებით, თქვენ ყურადღებას ამახვილებთ იმაზე, თუ რას რაზე აქვს დამოკიდებულება, ჩვენ კი დანარჩენს მივხედავთ.
სირთულეები და იმპლემენტაციის დეტალები თქვენგან დაფარულია.

შემდეგ სექციებში ისწავლით, როგორ გამოაცხადოთ დამოკიდებულებები თქვენს პროექტში.

> [!TIP]
> **გრაფის ვალიდაცია**
>
> Tuist პროექტის გენერაციისას ამოწმებს გრაფს, რათა დარწმუნდეს, რომ არ არის ციკლები და ყველა დამოკიდებულება ვალიდურია. ამის წყალობით, ნებისმიერ გუნდს შეუძლია მონაწილეობა მიიღოს დამოკიდებულებების გრაფის განვითარებაში მისი გაფუჭების შიშის გარეშე.


## ლოკალური დამოკიდებულებები {#local-dependencies}

სამიზნეებს შეიძლება ჰქონდეთ დამოკიდებულება იგივე და სხვადასხვა პროექტების სხვა სამიზნეებზე, ასევე ბინარებზე.
`Target`-ის ინსტანცირებისას, შეგიძლიათ გადასცეთ `dependencies` არგუმენტი შემდეგი ვარიანტებიდან რომელიმით:

- `Target`: აცხადებს დამოკიდებულებას იგივე პროექტის სამიზნესთან.
- `Project`: აცხადებს დამოკიდებულებას სხვა პროექტის სამიზნესთან.
- `Framework`: აცხადებს დამოკიდებულებას ბინარულ ფრეიმვორკთან.
- `Library`: აცხადებს დამოკიდებულებას ბინარულ ბიბლიოთეკაზე.
- `XCFramework`: აცხადებს დამოკიდებულებას ბინარულ XCFramework-ზე.
- `SDK`: აცხადებს დამოკიდებულებას სისტემურ SDK-ზე.
- `XCTest`: აცხადებს დამოკიდებულებას XCTest-ზე.
- `Macro`: აცხადებს დამოკიდებულებას იმავე პროექტში განსაზღვრულ Swift macro-ის სამიზნეზე (იხ. [Swift მაკროები](#swift-macros)).

> [!NOTE]
> **დამოკიდებულების პირობები**
>
> დამოკიდებულების ყველა ტიპი იღებს `condition` პარამეტრს, რათა პლატფორმის მიხედვით პირობითად დააკავშიროს დამოკიდებულება. ნაგულისხმევად, დამოკიდებულება იკავშირება ყველა იმ პლატფორმისთვის, რომელსაც სამიზნე მხარდაჭერილი აქვს.


## გარე დამოკიდებულებები {#external-dependencies}

Tuist ასევე საშუალებას გაძლევთ, გამოაცხადოთ გარე დამოკიდებულებები პროექტში.

### Swift Packages {#swift-packages}

Swift Packages არის ჩვენი რეკომენდებული გზა პროექტში დამოკიდებულებების გამოსაცხადებლად. Tuist იყენებს Swift Package Manager-ს მათ რეზოლვისთვის; იმისათვის, თუ როგორ შედარდება ლოკალური პაკეტებით მოდულარიზაცია Tuist პროექტს, იხ. [Swift Package Manager vs Tuist](https://tuist.dev/compare/swift-package-manager).
შეგიძლიათ მათი ინტეგრაცია Xcode-ის ნაგულისხმევი ინტეგრაციის მექანიზმით ან Tuist-ის XcodeProj-ზე დაფუძნებული ინტეგრაციით.

#### Tuist-ის XcodeProj-ზე დაფუძნებული ინტეგრაცია {#tuists-xcodeprojbased-integration}

Xcode-ის ნაგულისხმევი ინტეგრაცია, მიუხედავად იმისა, რომ ყველაზე მოსახერხებელია,
არ აქვს ის მოქნილობა და კონტროლი, რაც საჭიროა საშუალო და დიდი პროექტებისთვის.
ამის გადასალახად, Tuist გთავაზობთ XcodeProj-ზე დაფუძნებულ ინტეგრაციას, რომელიც საშუალებას გაძლევთ, ჩართოთ Swift Packages თქვენს პროექტში XcodeProj-ის სამიზნეების გამოყენებით.
ამის წყალობით, ჩვენ არა მხოლოდ გაძლევთ ინტეგრაციაზე მეტ კონტროლს, არამედ მას თავსებადს ვხდით ისეთ სამუშაო პროცესებთან, როგორიცაა <.localized_link href="/guides/features/cache">ქეშირება</.localized_link> და <.localized_link href="/guides/features/selective-testing">შერჩევითი ტესტების გაშვება</.localized_link>.

XcodeProj-ის ინტეგრაციას სავარაუდოდ მეტი დრო დასჭირდება ახალი Swift Package ფუნქციების მხარდასაჭერად ან პაკეტის მეტი კონფიგურაციის დასამუშავებლად. თუმცა, Swift Packages-სა და XcodeProj-ის სამიზნეებს შორის მაპინგის ლოგიკა ღია კოდია და საზოგადოებას შეუძლია მასში წვლილის შეტანა. ეს განსხვავდება Xcode-ის ნაგულისხმევი ინტეგრაციისგან, რომელიც დახურული კოდია და Apple-ის მიერ მხარდაჭერილი.

გარე დამოკიდებულებების დასამატებლად, უნდა შექმნათ `Package.swift` ან `Tuist/` დირექტორიაში, ან პროექტის ძირითად საქაღალდეში.

::: code-group
```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription
    import ProjectDescriptionHelpers

    let packageSettings = PackageSettings(
        productTypes: [
            "Alamofire": .framework, // default is .staticFramework
        ]
    )

#endif

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
    ],
    targets: [
        .binaryTarget(
            name: "Sentry",
            url: "https://github.com/getsentry/sentry-cocoa/releases/download/8.40.1/Sentry.xcframework.zip",
            checksum: "db928e6fdc30de1aa97200576d86d467880df710cf5eeb76af23997968d7b2c7"
        ),
    ]
)
```
<!-- -->
:::

> [!TIP]
> **პაკეტის პარამეტრები**
>
> კომპილატორის დირექტივაში გახვეული `PackageSettings` ინსტანცია საშუალებას გაძლევთ, დააკონფიგურიროთ პაკეტების ინტეგრაციის წესი. მაგალითად, ზემოთ მოყვანილ მაგალითში ის გამოიყენება პაკეტებისთვის ნაგულისხმევი პროდუქტის ტიპის გადასაფარად. ნაგულისხმევად, მისი გამოყენება არ უნდა დაგჭირდეთ. ასევე შეგიძლიათ გამოიყენოთ ის SwiftPM-ის ბინარული სამიზნეების მოსალოდნელი ხელმოწერების დასაკონფიგურებლად `expectedSignatures`-ის მეშვეობით.


### ბინარული სამიზნეების ხელმოწერები

თუ ლოკალური ან დისტანციური Swift პაკეტი შეიცავს ბინარულ XCFramework სამიზნეს, შეგიძლიათ დააკონფიგურიროთ მისი მოსალოდნელი ხელმოწერა `PackageSettings.expectedSignatures`-ის გამოყენებით:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        expectedSignatures: [
            "SelfSignedXCFramework": .selfSigned(
                fingerprint: "EF61C3C0339FC84805357AFEC2E0BB0E6A0D5EE64165B333F934BF9E282785BC"
            ),
        ]
    )
#endif
```

> [!IMPORTANT] მორგებული ბილდის კონფიგურაციები
> თუ თქვენი პროექტი იყენებს მორგებულ ბილდის კონფიგურაციებს (კონფიგურაციებს, რომლებიც განსხვავდება სტანდარტული `Debug` და `Release`-ისგან), უნდა მიუთითოთ ისინი `PackageSettings`-ში `baseSettings`-ის გამოყენებით. გარე დამოკიდებულებებმა უნდა იცოდნენ თქვენი პროექტის კონფიგურაციების შესახებ, რათა კომპილაცია სწორად განხორციელდეს. მაგალითად:
>
> ```swift
> #if TUIST
>     import ProjectDescription
>
>     let packageSettings = PackageSettings(
>         productTypes: [:],
>         baseSettings: .settings(configurations: [
>             .debug(name: "Base"),
>             .release(name: "Production")
>         ])
>     )
> #endif
> ```
>
> იხ. [#8345](https://github.com/tuist/tuist/issues/8345) დამატებითი ინფორმაციისთვის.

ფაილი `Package.swift` არის უბრალოდ ინტერფეისი გარე დამოკიდებულებების გამოსაცხადებლად, არაფერი სხვა. სწორედ ამიტომ, პაკეტში არ განისაზღვრება არც სამიზნეები და არც პროდუქტები. მას შემდეგ, რაც დამოკიდებულებები განსაზღვრული გექნებათ, შეგიძლიათ გაუშვათ შემდეგი ბრძანება დამოკიდებულებების რეზოლვისთვის და `Tuist/Dependencies` დირექტორიაში ჩასატვირთად:

```bash
tuist install
# Resolving and fetching dependencies.
# Installing Swift Package Manager dependencies.
```

როგორც ალბათ შეამჩნიეთ, ჩვენ ვიყენებთ მსგავს მიდგომას, როგორიცაა [CocoaPods](https://cocoapods.org), სადაც დამოკიდებულებების რეზოლუცია ცალკე ბრძანებაა. ეს მომხმარებლებს აძლევს კონტროლს იმაზე, თუ როდის სურთ დამოკიდებულებების რეზოლუცია და განახლება, და საშუალებას აძლევს გახსნან პროექტი Xcode-ში ისე, რომ ის მზად იყოს კომპილაციისთვის. ეს არის ისეთი სფერო, სადაც ვფიქრობთ, რომ Apple-ის მიერ Swift Package Manager-თან ინტეგრაციის მიერ უზრუნველყოფილი დეველოპერული გამოცდილება დროთა განმავლობაში უარესდება, როცა პროექტი იზრდება.

თქვენი პროექტის სამიზნეებიდან შეგიძლიათ მიმართოთ ამ დამოკიდებულებებს `TargetDependency.external` ტიპის გამოყენებით:

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "App",
    organizationName: "tuist.io",
    targets: [
        .target(
            name: "App",
            destinations: [.iPhone],
            product: .app,
            bundleId: "dev.tuist.app",
            deploymentTargets: .iOS("13.0"),
            infoPlist: .default,
            sources: ["Targets/App/Sources/**"],
            dependencies: [
                .external(name: "Alamofire"),
            ]
        ),
    ]
)
```
<!-- -->
:::

> [!NOTE]
> **გარე პაკეტებისთვის სქემები არ გენერირდება**
>
> The **სქემები** ავტომატურად არ იქმნება Swift Package პროექტებისთვის, რათა სქემების სია სუფთა დარჩეს. მათი შექმნა Xcode-ის UI-დან შეგიძლიათ.


#### Xcode-ის ნაგულისხმევი ინტეგრაცია {#xcodes-default-integration}

თუ გსურთ გამოიყენოთ Xcode-ის ნაგულისხმევი ინტეგრაციის მექანიზმი, შეგიძლიათ გადასცეთ სია `packages` პროექტის ინსტანცირებისას:

```swift
let project = Project(name: "MyProject", packages: [
    .package(url: "https://github.com/krzyzanowskim/CryptoSwift", .exact("1.8.0"))
])
```

ხოლო შემდეგ მიმართეთ მათ თქვენი სამიზნეებიდან:

```swift
let target: Target = .target(name: "MyTarget", destinations: .iOS, product: .framework, bundleId: "dev.tuist.MyTarget", dependencies: [
    .package(product: "CryptoSwift", type: .runtime)
])
```

Xcode-ის ნაგულისხმევი ინტეგრაციის საშუალებით გარე Swift Package-დან Swift Macro-ს ან Build Tool Plugin-ის ინტეგრაციისას, გამოაცხადეთ ის შესაბამისად `.macro` და `.plugin` ტიპებით. მაკროსების მოხმარება ასევე შესაძლებელია [Tuist-ის XcodeProj-ზე დაფუძნებული ინტეგრაცია](#tuists-xcodeprojbased-integration), და თუ გსურთ განსაზღვროთ თქვენი საკუთარი Swift მაკროსი პაკეტიდან მოხმარების ნაცვლად, იხილეთ [Swift მაკროები](#swift-macros).

> [!WARNING]
> **SPM აგების ხელსაწყოების პლაგინები**
>
> SPM აგების ხელსაწყოების პლაგინები უნდა გამოცხადდეს [Xcode-ის ნაგულისხმევი ინტეგრაცია](#xcodes-default-integration) მექანიზმით, მაშინაც კი, თუ გამოიყენება Tuist-ის [XcodeProj-ზე დაფუძნებული ინტეგრაცია](#tuists-xcodeprojbased-integration) თქვენი პროექტის დამოკიდებულებებისთვის.

SPM აგების ხელსაწყოების პლაგინები არის Swift პროგრამები, რომლებსაც Xcode და SwiftPM ასრულებენ სამიზნისთვის გასაშვები კონკრეტული აგების ბრძანებების აღმოსაჩენად.
ეს ბრძანებები შეიძლება დამოკიდებული იყოს პაკეტის გრაფზე, სამიზნის ფაილებზე, პლაგინის სამუშაო დირექტორიაზე, პლაგინის რეზოლვირებულ ხელსაწყოებსა და პლაგინის მიერ გამოცხადებულ გამომავალ ფაილებზე.
ზოგიერთი პლაგინი ასევე აგენერირებს ფაილებს, რომლებიც უნდა გახდეს იმავე სამიზნის აგების ნაწილი.

Tuist-ის XcodeProj-ზე დაფუძნებული ინტეგრაცია აკავშირებს პაკეტის პროდუქტებს Xcode-ის ნატიურ სამიზნეებთან, როდესაც ეს კავშირი სტატიკურია, მაგალითად, ბიბლიოთეკები, ბინარულები, გამშვები ფაილები და მაკროსები.
აგების ხელსაწყოების პლაგინებს არ გააჩნიათ ექვივალენტური ნატიური Xcode პროექტის პრიმიტივი Xcode-ის SwiftPM ინტეგრაციის გარეთ.
მიუხედავად იმისა, რომ პლაგინს საბოლოოდ შეუძლია გამშვები ფაილის გაშვება, ამ გამშვები ფაილის გამოძახება ჩვეულებრივი სკრიპტის აგების ფაზიდან არ არის ექვივალენტური პლაგინის გაშვებისა: Tuist-ს ჯერ მოუწევდა შეეფასებინა პლაგინის Swift კოდი, აღედგინა SwiftPM-ის პლაგინის კონტექსტი, აღმოეჩინა ბრძანებები, დაემოდელებინა გამოცხადებული შეყვანები და გამომავალი მონაცემები, და დაემატებინა ნებისმიერი გენერირებული ფაილი სამიზნის გრაფში, სანამ Xcode დაგეგმავს აგებას.

ამიტომ, პლაგინის პაკეტის მხოლოდ `Tuist/Package.swift`-ში გამოცხადება და მისი `.external(name:)`-ის საშუალებით მოხმარება მხარდაუჭერელია.
მხარდაჭერილი ალტერნატივაა გამოაცხადოთ პაკეტი `Project.packages`-ში და დაამატოთ პლაგინის პროდუქტი მომხმარებელ სამიზნეს `.package(product:type: .plugin)`-ით.
ეს ინახავს პლაგინს მიბმულს გენერირებულ Xcode პროექტზე, როგორც Swift Package პროდუქტის დამოკიდებულებას, რათა Xcode-ს და SwiftPM-ს შეეძლოთ მისი გაშვება ნატიური პლაგინის კონტექსტით.

კომპრომისი ის არის, რომ Xcode ფლობს ამ პლაგინის ინტეგრაციას:

- Xcode ახდენს პლაგინის პაკეტის რეზოლუციას და აგებას მისი SwiftPM ინტეგრაციის საშუალებით.
- პაკეტი გენერირებულ პროექტში ჩნდება, როგორც Swift Package-ის რეფერენსი Tuist-ის მიერ გენერირებული გარე სამიზნის ნაცვლად.
- Tuist-ს არ შეუძლია მიაწოდოს პლაგინს კონტროლის, ვალიდაციის, ქეშირების და შერჩევითი ტესტირების იგივე დონე, რასაც ის უზრუნველყოფს სტატიკურად დაკავშირებული პაკეტის პროდუქტებისთვის.
- CI და ლოკალური აგებები უნდა უშვებდეს Xcode-ის პაკეტების რეზოლუციას ამ პლაგინის პაკეტებისთვის.

ამ შედეგების გამო, ჩვენ ზოგადად არ გირჩევთ SPM აგების ხელსაწყოების პლაგინების გამოყენებას Tuist პროექტებში.
როცა ეს შესაძლებელია, უპირატესობა მიანიჭეთ სამიზნეში გამოცხადებულ აგების ფაზის სკრიპტს, ან გაუშვით ხელსაწყო სკრიპტიდან გენერირებული Xcode პროექტის გარეთ, სანამ გამოიძახებთ Tuist-ს ან Xcode-ს.

SPM აგების ხელსაწყოების პლაგინის პრაქტიკული გამოყენებაა კოდის ლინტინგის შესრულება Xcode-ის "Run Build Tool Plug-ins" აგების ფაზის დროს.
იმისათვის, რომ დააგენერიროთ Xcode პროექტი აგების ხელსაწყოების პლაგინის უცვლელობით, გამოაცხადეთ პაკეტი პროექტის მანიფესტის `packages` მასივში და შემდეგ ჩართეთ `.plugin` ტიპის პაკეტი სამიზნის დამოკიდებულებებში.

```swift
import ProjectDescription

let project = Project(
    name: "Framework",
    packages: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", from: "0.56.1"),
    ],
    targets: [
        .target(
            name: "Framework",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.Framework",
            dependencies: [
                .package(product: "SwiftLintBuildToolPlugin", type: .plugin),
            ]
        ),
    ]
)
```

### Carthage {#carthage}

რადგან [Carthage](https://github.com/carthage/carthage) გამოიტანს `frameworks`-ს ან `xcframeworks`-ს, შეგიძლიათ გაუშვათ `carthage update` დამოკიდებულებების `Carthage/Build` დირექტორიაში გამოსატანად და შემდეგ გამოიყენოთ `.framework` ან `.xcframework` სამიზნე დამოკიდებულების ტიპი თქვენს სამიზნეში დამოკიდებულების გამოსაცხადებლად. შეგიძლიათ ეს გაახვიოთ სკრიპტში, რომლის გაშვებაც პროექტის გენერაციამდე შეგიძლიათ.

```bash
#!/usr/bin/env bash

carthage update
tuist generate
```

> [!WARNING]
> **აგება და ტესტირება**
>
> თუ თქვენს პროექტს აგებთ და ამოწმებთ `xcodebuild build` და `tuist test`-ის მეშვეობით, ასევე მოგიწევთ დარწმუნდეთ, რომ Carthage-ით ამოხსნილი დამოკიდებულებები ხელმისაწვდომია `carthage update` ბრძანების გაშვებით აგებამდე ან ტესტირებამდე.


### CocoaPods {#cocoapods}

[CocoaPods](https://cocoapods.org) მოითხოვს Xcode პროექტს დამოკიდებულებების ინტეგრაციისთვის. შეგიძლიათ გამოიყენოთ Tuist პროექტის გენერაციისთვის და შემდეგ გაუშვათ `pod install` დამოკიდებულებების ინტეგრაციისთვის სამუშაო სივრცის შექმნით, რომელიც შეიცავს თქვენს პროექტს და Pods დამოკიდებულებებს. შეგიძლიათ ეს გაახვიოთ სკრიპტში, რომლის გაშვებაც პროექტის გენერაციამდე შეგიძლიათ.

```bash
#!/usr/bin/env bash

tuist generate
pod install
```

> [!WARNING]
> CocoaPods დამოკიდებულებები თავსებადი არაა ისეთ სამუშაო პროცესებთან, როგორიცაა `build` ან `test`, რომლებიც `xcodebuild`-ს უშვებენ პროექტის გენერაციისთანავე. ისინი ასევე თავსებადი არაა ბინარული ქეშირებასთან და შერჩევით ტესტირებასთან, რადგან ანაბეჭდის ლოგიკა Pods დამოკიდებულებებს არ ითვალისწინებს.


## Swift მაკროები {#swift-macros}

არსებობს ორი განსხვავებული სცენარი მუშაობისას [Swift მაკროები](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) Tuist პროექტში და ღირს ცალსახად მიუთითოთ, თუ რომელში ხართ:

- **გარე Swift Package-ში განსაზღვრული მაკროს გამოყენება.** ორივე ინტეგრაციის მექანიზმი მხარს უჭერს მაკროებს.  [Tuist-ის XcodeProj-ზე დაფუძნებული ინტეგრაცია](#tuists-xcodeprojbased-integration), პაკეტს აცხადებთ `Tuist/Package.swift`-ში და ეყრდნობით მას `.external(name:)`-ით - Tuist მაკროს პროდუქტს ნატიურ სამიზნეში ასახავს.  [Xcode-ის ნაგულისხმევი ინტეგრაცია](#xcodes-default-integration), დამოკიდებულებას აცხადებთ `.package(product:type: .macro)`-ით. ბილდის ხელსაწყოების პლაგინებისგან განსხვავებით, მაკროები შეზღუდული არაა Xcode-ის ნაგულისხმევი ინტეგრაციით.
- **საკუთარი მაკროს განსაზღვრა** თქვენი პროექტის ნაწილად - მაგალითად, გაზიარებულ ბიბლიოთეკაში თქვენს მონორეპოში. ამისთვის `Package.swift` არ გჭირდებათ: Tuist-ს აქვს პირველი კლასის `.macro` პროდუქტის ტიპი, ასე რომ შეგიძლიათ მაკროს სამიზნე პირდაპირ თქვენს მანიფესტებში გამოაცხადოთ.

### საკუთარი მაკროს განსაზღვრა {#defining-your-own-macro}

Swift მაკრო არის კომპილატორის პლაგინი: შესრულებადი ფაილი, რომელსაც Swift კომპილატორი ტვირთავს და აშვებს კომპილაციის დროს. Tuist ამას ნატიურად `.macro` პროდუქტის ტიპით მოდელს უკეთებს. მიუხედავად იმისა, რომ Apple Xcode პროექტებში Swift Macro სამიზნის ტიპს არ ავლენს, Tuist ამას საშუალებას აძლევს ბრძანების სტრიქონის ხელსაწყოს სამიზნის გენერირებით, მის დამოკიდებულებად დაკავშირებით იმ სამიზნეებისთვის, რომლებიც იყენებენ მაკროს, და `-load-plugin-executable` ალმის ინჟექციით მათი Swift კომპილატორის პარამეტრებში. ეს ყველაფერი თქვენთვის ავტომატურად მუშავდება.

ტიპური მაკრო იყოფა ორ სამიზნედ: **პლაგინი** სამიზნე, რომელიც ახორციელებს მაკროს (`product: .macro`), და **ბიბლიოთეკა** სამიზნე, რომელიც აცხადებს მაკროს საჯარო ინტერფეისს (`@attached`/`@freestanding` აღწერებს) და ეყრდნობა პლაგინს `.macro(name:)`-ის მეშვეობით. რადგან პლაგინი ბილდის მანქანაზე ეშვება, მისი სამიზნე მხოლოდ ჰოსტისთვისაა (macOS).

მაკროს იმპლემენტაცია ეყრდნობა [swift-syntax](https://github.com/swiftlang/swift-syntax)-ს, რომელსაც აცხადებთ როგორც ჩვეულებრივ გარე დამოკიდებულებას `Tuist/Package.swift`-ში:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PackageName",
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", from: "600.0.0"),
    ]
)
```

შემდეგ შეგიძლიათ განსაზღვროთ მაკროს პლაგინის და ბიბლიოთეკის სამიზნეები პირდაპირ თქვენს პროექტში:

```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyLibrary",
    targets: [
        // The compiler plugin that implements the macro. macOS-only, since it
        // runs on the build machine at compile time.
        .target(
            name: "MyMacrosImplementation",
            destinations: [.mac],
            product: .macro,
            bundleId: "dev.tuist.MyMacrosImplementation",
            sources: ["Sources/MyMacrosImplementation/**"],
            dependencies: [
                .external(name: "SwiftSyntax"),
                .external(name: "SwiftSyntaxMacros"),
                .external(name: "SwiftCompilerPlugin"),
            ]
        ),
        // The library that exposes the macro declarations to consumers and
        // depends on the plugin via `.macro(name:)`.
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .framework,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["Sources/MyLibrary/**"],
            dependencies: [
                .macro(name: "MyMacrosImplementation"),
            ]
        ),
    ]
)
```

ნებისმიერ სამიზნეს, რომელიც აკავშირებს `MyLibrary`-ს, ახლა შეუძლია გამოიყენოს მაკრო - Tuist ავრცელებს პლაგინს, რათა კომპილატორმა შეძლოს მისი ჩატვირთვა.


## სტატიკური თუ დინამიური {#static-or-dynamic}

ფრეიმვორქები და ბიბლიოთეკები შეიძლება დაკავშირდეს სტატიკურად ან დინამიურად, **არჩევანი, რომელსაც მნიშვნელოვანი შედეგები აქვს ისეთი ასპექტებისთვის, როგორიცაა აპის ზომა და ჩატვირთვის დრო**. მიუხედავად მისი მნიშვნელობისა, ეს გადაწყვეტილება ხშირად დიდი ფიქრის გარეშე მიიღება.

The **ზოგადი პრაქტიკული რჩევა** მდგომარეობს იმაში, რომ რელიზის ბილდებში მაქსიმალურად ბევრი კომპონენტის სტატიკურად დაკავშირება გსურთ სწრაფი ჩატვირთვის დროის მისაღწევად, ხოლო დახვეწის ბილდებში მაქსიმალურად ბევრის დინამიკურად დაკავშირება იტერაციის სისწრაფისთვის.

პროექტის გრაფში სტატიკურ და დინამიკურ დაკავშირებას შორის გადართვის სირთულე ისაა, რომ Xcode-ში ეს არ არის მარტივი, რადგან ცვლილება კასკადურ გავლენას ახდენს მთელ გრაფზე (მაგ. ბიბლიოთეკები არ შეიძლება შეიცავდეს რესურსებს, სტატიკურ ფრეიმვორქებს არ სჭირდებათ ჩაშენება). Apple-მ სცადა პრობლემის გადაჭრა კომპილაციის დროის გადაწყვეტებით, როგორიცაა Swift Package Manager-ის ავტომატური არჩევანი სტატიკურ და დინამიკურ დაკავშირებას შორის, ან [Mergeable Libraries](https://developer.apple.com/documentation/xcode/configuring-your-project-to-use-mergeable-libraries). თუმცა, ეს კომპილაციის გრაფს ამატებთ ახალ დინამიკურ ცვლადებს, რაც ზრდის არადეტერმინიზმის წყაროებს და პოტენციურად იწვევს ისეთი ფუნქციების არასანდოობას, როგორიცაა Swift Previews, რომლებიც კომპილაციის გრაფს ეყრდნობა.

საბედნიეროდ, Tuist კონცეპტუალურად ამცირებს სტატიკურ და დინამიკურ რეჟიმებს შორის გადართვასთან დაკავშირებულ სირთულეს და აგენერირებს <.localized_link href="/guides/features/projects/synthesized-files#bundle-accessors">ბანდლის აქცესორებს</.localized_link> რომლებიც სტანდარტულია დაკავშირების ყველა ტიპისთვის. კომბინაციაში <.localized_link href="/guides/features/projects/dynamic-configuration">დინამიკურ კონფიგურაციებთან გარემოს ცვლადების გამოყენებით</.localized_link>, შეგიძლიათ გადასცეთ დაკავშირების ტიპი გამოძახების დროს და გამოიყენოთ ეს მნიშვნელობა თქვენს მანიფესტებში თქვენი სამიზნეების პროდუქტის ტიპის დასაყენებლად.

```swift
// Use the value returned by this function to set the product type of your targets.
func productType() -> Product {
    if case let .string(linking) = Environment.linking {
        return linking == "static" ? .staticFramework : .framework
    } else {
        return .framework
    }
}
```

გაითვალისწინეთ, რომ Tuist <.localized_link href="/guides/features/projects/cost-of-convenience">ნაგულისხმევად არ ირჩევს მოხერხებულობას იმპლიციტური კონფიგურაციის გზით მისი ხარჯების გამო</.localized_link>. ეს ნიშნავს, რომ ჩვენ ვეყრდნობით თქვენ, რომ დააყენოთ დაკავშირების ტიპი და ნებისმიერი დამატებითი ბილდის პარამეტრი, რომლებიც ზოგჯერ საჭიროა, როგორიცაა [`-ObjC` ლინკერის დროშა](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184), რათა უზრუნველვყოთ მიღებული ბინარების სისწორე. შესაბამისად, ჩვენი პოზიციაა მოგაწოდოთ რესურსები, ჩვეულებრივ დოკუმენტაციის სახით, სწორი გადაწყვეტილებების მისაღებად.

> [!TIP]
> **მაგალითი: The Composable Architecture**
>
> Swift Package, რომელსაც ბევრი პროექტი იყენებს, არის [The Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture). დეტალები იხილეთ [ამ სექციაში](#the-composable-architecture).


### სცენარები {#scenarios}

არსებობს სცენარები, სადაც დაკავშირების მთლიანად სტატიკურ ან დინამიკურ რეჟიმზე დაყენება არ არის მიზანშეწონილი ან კარგი იდეა. ქვემოთ მოცემულია არასრული ჩამონათვალი სცენარებისა, სადაც შეიძლება დაგჭირდეთ სტატიკური და დინამიკური დაკავშირების შერევა:

- **აპები გაფართოებებით:** რადგან აპებსა და მათ გაფართოებებს კოდის გაზიარება სჭირდებათ, შეიძლება დაგჭირდეთ ამ სამიზნეების დინამიკურად ქცევა. წინააღმდეგ შემთხვევაში, მიიღებთ ერთსა და იმავე კოდს დუბლირებულს როგორც აპში, ასევე გაფართოებაში, რაც გაზრდის ბინარის ზომას.
- **წინასწარ კომპილირებული გარე დამოკიდებულებები:** ზოგჯერ მოწოდებული გაქვთ წინასწარ კომპილირებული ბინარები, რომლებიც ან სტატიკურია, ან დინამიკური. სტატიკური ბინარები შეიძლება ჩაისვას დინამიკურ ფრეიმვორქებში ან ბიბლიოთეკებში დინამიკურად დასაკავშირებლად.

გრაფში ცვლილებების შეტანისას, Tuist გააანალიზებს მას და გამოაჩენს გაფრთხილებას, თუ აღმოაჩენს "სტატიკურ გვერდით ეფექტს". ეს გაფრთხილება განკუთვნილია იმ პრობლემების იდენტიფიცირებისთვის, რომლებიც შეიძლება წარმოიშვას სამიზნის სტატიკურად დაკავშირებისას, როდესაც ის ტრანზიტულად არის დამოკიდებული სტატიკურ სამიზნეზე დინამიკური სამიზნეების გავლით. ეს გვერდითი ეფექტები ხშირად ვლინდება ბინარის ზომის ზრდით ან, უარეს შემთხვევაში, გაშვების დროს კრახებით.

## პრობლემების გადაჭრა {#troubleshooting}

### Objective-C დამოკიდებულებები {#objectivec-dependencies}

Objective-C დამოკიდებულებების ინტეგრაციისას, შეიძლება საჭირო გახდეს მომხმარებელ სამიზნეზე გარკვეული დროშების ჩართვა გაშვების დროს კრახების თავიდან ასაცილებლად, როგორც ეს დეტალურად არის აღწერილი [Apple Technical Q&A QA1490](https://developer.apple.com/library/archive/qa/qa1490/_index.html).

რადგან ბილდის სისტემასა და Tuist-ს არ აქვთ საშუალება, დაასკვნან არის თუ არა ეს დროშა საჭირო, და რადგან დროშას შეიძლება მოჰყვეს პოტენციურად არასასურველი გვერდითი ეფექტები, Tuist ავტომატურად არ გამოიყენებს ამ დროშებს. გარდა ამისა, რადგან Swift Package Manager თვლის, რომ `-ObjC` უნდა ჩაირთოს `.unsafeFlag`-ის საშუალებით, პაკეტების უმეტესობას არ შეუძლია მისი ჩართვა ნაგულისხმევი დაკავშირების პარამეტრებში, როცა ეს საჭიროა.

Objective-C დამოკიდებულებების მომხმარებლებმა (ან შიდა Objective-C სამიზნეებმა) უნდა გამოიყენონ `-ObjC` ან `-force_load` დროშები საჭიროებისამებრ, `OTHER_LDFLAGS`-ის დაყენებით მომხმარებელ სამიზნეებზე.

### Firebase და Google-ის სხვა ბიბლიოთეკები {#firebase-other-google-libraries}

Google-ის ღია კოდის ბიბლიოთეკები, მიუხედავად იმისა, რომ მძლავრია, შეიძლება რთული იყოს Tuist-ში ინტეგრირებისთვის, რადგან ისინი ხშირად იყენებენ არასტანდარტულ არქიტექტურას და ტექნიკებს თავიანთი აგებისას.

აქ არის რამდენიმე რჩევა, რომლების დაცვაც შეიძლება საჭირო გახდეს Firebase-ისა და Google-ის Apple-ის პლატფორმის სხვა ბიბლიოთეკების ინტეგრაციისთვის:

#### დარწმუნდით, რომ `-ObjC` დამატებულია `OTHER_LDFLAGS`-ში {#ensure-objc-is-added-to-other_ldflags}

Google-ის ბიბლიოთეკების უმეტესობა Objective-C-შია დაწერილი. ამის გამო, ნებისმიერი მომხმარებელი target-ი უნდა შეიცავდეს `-ObjC` ტეგს მის `OTHER_LDFLAGS` ბილდის პარამეტრში. ეს შეიძლება დაყენდეს `.xcconfig` ფაილში ან ხელით მიეთითოს target-ის პარამეტრებში თქვენს Tuist მანიფესტებში. მაგალითი:

```swift
Target.target(
    ...
    settings: .settings(
        base: ["OTHER_LDFLAGS": "$(inherited) -ObjC"]
    )
    ...
)
```

იხილეთ [Objective-C დამოკიდებულებები](#objectivec-dependencies) ზემოთ მოცემულ სექციაში დეტალებისთვის.

#### მიუთითეთ `FBLPromises`-ის პროდუქტის ტიპად dynamic framework {#set-the-product-type-for-fblpromises-to-dynamic-framework}

Google-ის გარკვეული ბიბლიოთეკები დამოკიდებულია `FBLPromises`-ზე, რომელიც ასევე Google-ის ბიბლიოთეკაა. შეიძლება წააწყდეთ კრეშს, რომელიც ახსენებს `FBLPromises`-ს და გამოიყურება დაახლოებით ასე:

```
NSInvalidArgumentException. Reason: -[FBLPromise HTTPBody]: unrecognized selector sent to instance 0x600000cb2640.
```

`Package.swift` ფაილში `FBLPromises`-ის პროდუქტის ტიპის `.framework`-ად ცალსახად მითითებამ უნდა მოაგვაროს პრობლემა:

```swift [Tuist/Package.swift]
// swift-tools-version: 5.10

import PackageDescription

#if TUIST
import ProjectDescription
import ProjectDescriptionHelpers

let packageSettings = PackageSettings(
    productTypes: [
        "FBLPromises": .framework,
    ]
)
#endif

let package = Package(
...
```

### The Composable Architecture {#the-composable-architecture}

როგორც აღწერილია [აქ](https://github.com/pointfreeco/swift-composable-architecture/discussions/1657#discussioncomment-4119184) და [პრობლემების გადაჭრის სექცია](#troubleshooting), პაკეტების სტატიკურად დაკავშირებისას (რაც Tuist-ის ნაგულისხმევი დაკავშირების ტიპია) `OTHER_LDFLAGS` ბილდის პარამეტრი უნდა დააყენოთ `$(inherited) -ObjC`-ზე. ალტერნატიულად, შეგიძლიათ გადაფაროთ პაკეტის პროდუქტის ტიპი, რათა ის იყოს დინამიური.
სტატიკურად დაკავშირებისას, ტესტებისა და აპლიკაციის target-ები ჩვეულებრივ მუშაობს პრობლემების გარეშე, მაგრამ SwiftUI previews გაფუჭებულია. ამის გადაჭრა შესაძლებელია ყველაფრის დინამიურად დაკავშირებით. ქვემოთ მოცემულ მაგალითში [Sharing](https://github.com/pointfreeco/swift-sharing) ასევე დამატებულია როგორც დამოკიდებულება, რადგან ის ხშირად გამოიყენება The Composable Architecture-სთან ერთად და აქვს თავისი [კონფიგურაციის ხარვეზები](https://github.com/pointfreeco/swift-sharing/issues/150#issuecomment-2797107032).

შემდეგი კონფიგურაცია დინამიურად დააკავშირებს ყველაფერს - ასე რომ აპლიკაციის + ტესტების target-ები და SwiftUI previews მუშაობს.

> [!TIP]
> **სტატიკური თუ დინამიური**
>
> დინამიური დაკავშირება ყოველთვის არ არის რეკომენდებული. იხილეთ სექცია [სტატიკური თუ დინამიური](#static-or-dynamic) დეტალებისთვის. ამ მაგალითში, სიმარტივისთვის, ყველა დამოკიდებულება დინამიურად არის დაკავშირებული პირობების გარეშე.


```swift [Tuist/Package.swift]
// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import enum ProjectDescription.Environment
import struct ProjectDescription.PackageSettings

let packageSettings = PackageSettings(
    productTypes: [
        "CasePaths": .framework,
        "CasePathsCore": .framework,
        "Clocks": .framework,
        "CombineSchedulers": .framework,
        "ComposableArchitecture": .framework,
        "ConcurrencyExtras": .framework,
        "CustomDump": .framework,
        "Dependencies": .framework,
        "DependenciesTestSupport": .framework,
        "IdentifiedCollections": .framework,
        "InternalCollectionsUtilities": .framework,
        "IssueReporting": .framework,
        "IssueReportingPackageSupport": .framework,
        "IssueReportingTestSupport": .framework,
        "OrderedCollections": .framework,
        "Perception": .framework,
        "PerceptionCore": .framework,
        "Sharing": .framework,
        "SnapshotTesting": .framework,
        "SwiftNavigation": .framework,
        "SwiftUINavigation": .framework,
        "UIKitNavigation": .framework,
        "XCTestDynamicOverlay": .framework
    ],
    targetSettings: [
        "ComposableArchitecture": .settings(base: [
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ]),
        "Sharing": .settings(base: [
            "PRODUCT_NAME": "SwiftSharing",
            "OTHER_SWIFT_FLAGS": ["-module-alias", "Sharing=SwiftSharing"]
        ])
    ]
)
#endif
```

> [!WARNING]
> `import Sharing`-ის ნაცვლად, მოგიწევთ გამოიყენოთ `import SwiftSharing`.


### ტრანზიტული სტატიკური დამოკიდებულებები, რომლებიც იჟონება `.swiftmodule`-ის მეშვეობით {#transitive-static-dependencies-leaking-through-swiftmodule}

როდესაც დინამიური ფრეიმვორქი ან ბიბლიოთეკა სტატიკურებზეა დამოკიდებული `import StaticSwiftModule`-ის საშუალებით, სიმბოლოები ხვდება დინამიური ფრეიმვორქის ან ბიბლიოთეკის `.swiftmodule`-ში, რამაც <.localized_link href="https://forums.swift.org/t/compiling-a-dynamic-framework-with-a-statically-linked-library-creates-dependencies-in-swiftmodule-file/22708/1">შეიძლება გამოიწვიოს კომპილაციის ჩავარდნა</.localized_link>. ამის თავიდან ასაცილებლად, სტატიკური დამოკიდებულება უნდა შემოიტანოთ <.localized_link href="https://github.com/swiftlang/swift-evolution/blob/main/proposals/0409-access-level-on-imports.md">`internal import`</.localized_link>-ის გამოყენებით.:

```swift
internal import StaticModule
```

> [!NOTE]
> იმპორტების წვდომის დონე Swift 6-ში დაემატა. თუ იყენებთ Swift-ის უფრო ძველ ვერსიებს, უნდა გამოიყენოთ <.localized_link href="https://github.com/apple/swift/blob/main/docs/ReferenceGuides/UnderscoredAttributes.md#_implementationonly">`@_implementationOnly`</.localized_link> ნაცვლად:


```swift
@_implementationOnly import StaticModule
```

## დაკავშირებული {#related}

წაიკითხეთ [როგორ დანერგა monday.com მოდულური პროექტის გრაფი Tuist-ის გამოყენებით](https://tuist.dev/customers/monday), რაც იწყება იმ target-ებით, რომლებსაც ყველაზე ნაკლები დამოკიდებულება აქვთ.
