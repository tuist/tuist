---
{
  "title": "Xcode-ის პროექტის მიგრაცია",
  "titleTemplate": ":title · მიგრაცია · დანერგვა · პროექტები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "ისწავლეთ, როგორ გადაიტანოთ Xcode-ის პროექტი Tuist-ის პროექტზე."
}
---
# Xcode-ის პროექტის მიგრაცია {#migrate-an-xcode-project}

თუ არ <.localized_link href="/guides/features/projects/adoption/new-project">ქმნით ახალ პროექტს Tuist-ის გამოყენებით</.localized_link>, რა დროსაც ყველაფერი ავტომატურად კონფიგურირდება, მოგიწევთ თქვენი Xcode-ის პროექტები Tuist-ის პრიმიტივების გამოყენებით განსაზღვროთ. ამ პროცესის სირთულე დამოკიდებულია თქვენი პროექტების სირთულეზე.

როგორც ალბათ იცით, Xcode-ის პროექტები დროთა განმავლობაში შეიძლება გახდეს მოუწესრიგებელი და რთული: ჯგუფები, რომლებიც არ ემთხვევა დირექტორიების სტრუქტურას, ფაილები, რომლებიც გაზიარებულია სამიზნეებს შორის, ან ფაილის ბმულები, რომლებიც არარსებულ ფაილებზე მიუთითებს (ეს მხოლოდ ზოგიერთია). ეს დაგროვილი სირთულე ჩვენთვის ართულებს ისეთი ბრძანების შეთავაზებას, რომელიც პროექტის საიმედოდ მიგრაციას უზრუნველყოფს.

უფრო მეტიც, ხელით მიგრაცია შესანიშნავი ვარჯიშია თქვენი პროექტების გასასუფთავებლად და გასამარტივებლად. ამისთვის მადლიერი იქნება არა მხოლოდ თქვენი პროექტის დეველოპერები, არამედ Xcode, რომელიც მათ დამუშავებასა და ინდექსაციას უფრო სწრაფად შეძლებს. Tuist-ის სრულად დანერგვის შემდეგ, ის უზრუნველყოფს, რომ პროექტები თანმიმდევრულად იყოს განსაზღვრული და დარჩეს მარტივი.

ამ საქმის გასამარტივებლად, ჩვენ გაძლევთ რჩევებს, რომლებიც ეფუძნება მომხმარებლებისგან მიღებულ უკუკავშირს.

## პროექტის სკაფოლდის შექმნა {#create-project-scaffold}

პირველ რიგში, შექმენით სკაფოლდი თქვენი პროექტისთვის შემდეგი Tuist ფაილებით:

::: code-group

```js [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```

```js [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp-Tuist",
    targets: [
        /** Targets will go here **/
    ]
)
```

```js [Tuist/Package.swift]
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
    ]
)
```
<!-- -->
:::

`Project.swift` არის მანიფესტის ფაილი, სადაც განსაზღვრავთ თქვენს პროექტს, ხოლო `Package.swift` არის მანიფესტის ფაილი, სადაც განსაზღვრავთ თქვენს დამოკიდებულებებს. `Tuist.swift` ფაილი არის ადგილი, სადაც შეგიძლიათ განსაზღვროთ პროექტის მასშტაბით Tuist-ის პარამეტრები თქვენი პროექტისთვის.

> [!TIP]
> **პროექტის სახელი -Tuist სუფიქსით**
>
> არსებულ Xcode-ის პროექტთან კონფლიქტების თავიდან ასაცილებლად, გირჩევთ დაამატოთ `-Tuist` სუფიქსი პროექტის სახელს. მისი მოშორება შეგიძლიათ მას შემდეგ, რაც თქვენს პროექტს Tuist-ზე სრულად გადაიტანთ.


## Tuist-ის პროექტის აგება და ტესტირება CI-ში {#build-and-test-the-tuist-project-in-ci}

იმის უზრუნველსაყოფად, რომ თითოეული ცვლილების მიგრაცია ვალიდურია, გირჩევთ გააფართოვოთ თქვენი უწყვეტი ინტეგრაცია, რათა ააგოთ და დატესტოთ Tuist-ის მიერ თქვენი მანიფესტის ფაილიდან გენერირებული პროექტი:

```bash
tuist install
tuist generate
xcodebuild build {xcodebuild flags} # or tuist test
```

## პროექტის აგების პარამეტრების `.xcconfig` ფაილებში ამოღება {#extract-the-project-build-settings-into-xcconfig-files}

ამოიღეთ აგების პარამეტრები პროექტიდან `.xcconfig` ფაილში, რათა პროექტი გახდეს უფრო მსუბუქი და ადვილად მიგრირებადი. შეგიძლიათ გამოიყენოთ შემდეგი ბრძანება პროექტიდან `.xcconfig` ფაილში აგების პარამეტრების ამოსაღებად:


```bash
mkdir -p xcconfigs/
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -x xcconfigs/MyApp-Project.xcconfig
```

შემდეგ განაახლეთ თქვენი `Project.swift` ფაილი, რომ მიუთითოს `.xcconfig` ფაილზე, რომელიც ახლახან შექმენით:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/MyApp-Project.xcconfig"),
    ]),
    targets: [
        /** Targets will go here **/
    ]
)
```

შემდეგ გააფართოვეთ თქვენი უწყვეტი ინტეგრაციის პაიპლაინი, რომ გაუშვას შემდეგი ბრძანება, რათა უზრუნველყოთ, რომ აგების პარამეტრებში ცვლილებები პირდაპირ `.xcconfig` ფაილებში შევიდეს:

```bash
tuist migration check-empty-settings -p Project.xcodeproj
```

## პაკეტის დამოკიდებულებების ამოღება {#extract-package-dependencies}

ამოიღეთ თქვენი პროექტის ყველა დამოკიდებულება `Tuist/Package.swift` ფაილში:

```swift
// swift-tools-version: 5.9
import PackageDescription

#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        // Customize the product types for specific package product
        // Default is .staticFramework
        // productTypes: ["Alamofire": .framework,]
        productTypes: [:]
    )
#endif

let package = Package(
    name: "MyApp",
    dependencies: [
        // Add your own dependencies here:
        // .package(url: "https://github.com/Alamofire/Alamofire", from: "5.0.0"),
        // You can read more about dependencies here: https://tuist.dev/en/docs/guides/features/projects/dependencies
        .package(url: "https://github.com/onevcat/Kingfisher", .upToNextMajor(from: "7.12.0"))
    ]
)
```

> [!TIP]
> **პროდუქტის ტიპები**
>
> შეგიძლიათ გადაფაროთ პროდუქტის ტიპი კონკრეტული პაკეტისთვის `PackageSettings` სტრუქტურის `productTypes` ლექსიკონში დამატებით. ნაგულისხმევად, Tuist უშვებს, რომ ყველა პაკეტი სტატიკური ფრეიმვორკია.


## მიგრაციის თანმიმდევრობის განსაზღვრა {#determine-the-migration-order}

გირჩევთ სამიზნეების მიგრაცია დაიწყოთ იმით, რომელზეც ყველაზე მეტად არიან დამოკიდებულნი, ბოლოდან. შეგიძლიათ გამოიყენოთ შემდეგი ბრძანება პროექტის სამიზნეების ჩამონათვალის მისაღებად, დამოკიდებულებების რაოდენობის მიხედვით დალაგებული:

```bash
tuist migration list-targets -p Project.xcodeproj
```

დაიწყეთ სამიზნეების მიგრაცია სიის თავიდან, რადგან სწორედ მათზეა ყველაზე მეტი დამოკიდებულება.


## სამიზნეების მიგრაცია {#migrate-targets}

გადაიტანეთ სამიზნეები ერთმანეთის მიყოლებით. გირჩევთ გააკეთოთ pull request თითოეული სამიზნისთვის, რათა უზრუნველყოთ, რომ ცვლილებები გადახილული და დატესტილი იქნება მათ შერწყმამდე.

### სამიზნის აგების პარამეტრების `.xcconfig` ფაილებში ამოღება {#extract-the-target-build-settings-into-xcconfig-files}

ისევე, როგორც პროექტის აგების პარამეტრების შემთხვევაში, ამოიღეთ სამიზნის აგების პარამეტრები `.xcconfig` ფაილში, რათა სამიზნე გახდეს უფრო მსუბუქი და ადვილად მიგრირებადი. შეგიძლიათ გამოიყენოთ შემდეგი ბრძანება სამიზნიდან `.xcconfig` ფაილში აგების პარამეტრების ამოსაღებად:

```bash
tuist migration settings-to-xcconfig -p MyApp.xcodeproj -t TargetX -x xcconfigs/TargetX.xcconfig
```

### განსაზღვრეთ სამიზნე `Project.swift` ფაილში {#define-the-target-in-the-projectswift-file}

განსაზღვრეთ სამიზნე `Project.targets`-ში:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    settings: .settings(configurations: [
        .debug(name: "Debug", xcconfig: "./xcconfigs/Project.xcconfig"),
        .release(name: "Release", xcconfig: "./xcconfigs/Project.xcconfig"),
    ]),
    targets: [
        .target(
            name: "TargetX",
            destinations: .iOS,
            product: .framework, // or .staticFramework, .staticLibrary...
            bundleId: "dev.tuist.targetX",
            sources: ["Sources/TargetX/**"],
            dependencies: [
                /** Dependencies go here **/
                /** .external(name: "Kingfisher") **/
                /** .target(name: "OtherProjectTarget") **/
            ],
            settings: .settings(configurations: [
                .debug(name: "Debug", xcconfig: "./xcconfigs/TargetX.xcconfig"),
                .release(name: "Release", xcconfig: "./xcconfigs/TargetX.xcconfig"),
            ])
        ),
    ]
)
```

> [!NOTE]
> **სატესტო სამიზნეები**
>
> თუ სამიზნეს აქვს ასოცირებული სატესტო სამიზნე, თქვენ ასევე უნდა განსაზღვროთ იგი `Project.swift` ფაილში, იმავე ნაბიჯების გამეორებით.


### სამიზნის მიგრაციის ვალიდაცია {#validate-the-target-migration}

გაუშვით `tuist generate`, შემდეგ კი `xcodebuild build`, რათა დარწმუნდეთ, რომ პროექტი იგება, და `tuist test`, რათა დარწმუნდეთ, რომ ტესტები გადის. დამატებით, შეგიძლიათ გამოიყენოთ [xcdiff](https://github.com/bloomberg/xcdiff) გენერირებული Xcode პროექტის არსებულთან შესადარებლად, რათა დარწმუნდეთ ცვლილებების სისწორეში.

### გაიმეორეთ {#repeat}

გაიმეორეთ მანამ, სანამ ყველა target სრულად არ მიგრირდება. დასრულების შემდეგ, გირჩევთ, განაახლოთ თქვენი CI და CD pipeline-ები, რათა პროექტის კომპილაციისა და ტესტირებისთვის გამოიყენოთ `tuist generate`, რასაც მოჰყვება `xcodebuild build` და `tuist test`.

## პრობლემების გადაჭრა {#troubleshooting}

### კომპილაციის შეცდომები აკლული ფაილების გამო. {#compilation-errors-due-to-missing-files}

თუ თქვენი Xcode პროექტის target-ებთან დაკავშირებული ფაილები მთლიანად არ იყო თავმოყრილი target-ის შესაბამის დირექტორიაში, შეიძლება მიიღოთ პროექტი, რომელიც არ კომპილირდება. დარწმუნდით, რომ Tuist-ით პროექტის გენერირების შემდეგ ფაილების სია ემთხვევა Xcode-ის პროექტში არსებულ ფაილების სიას და გამოიყენეთ ეს შესაძლებლობა ფაილების სტრუქტურის target-ის სტრუქტურასთან შესაწყობად.
