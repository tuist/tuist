---
{
  "title": "ახალი პროექტის შექმნა",
  "titleTemplate": ":title · დანერგვა · პროექტები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ, როგორ შექმნათ ახალი პროექტი Tuist-ით."
}
---
# ახალი პროექტის შექმნა {#create-a-new-project}

Tuist-ით ახალი პროექტის დაწყების ყველაზე მარტივი გზა `tuist init` ბრძანების გამოყენებაა. ეს ბრძანება უშვებს ინტერაქტიულ CLI-ს, რომელიც პროექტის მორგებაში გაგიძღვებათ. როცა მოგეთხოვებათ, აუცილებლად აირჩიეთ "გენერირებული პროექტის" შექმნის ვარიანტი.

შემდეგ შეგიძლიათ <.localized_link href="/guides/features/projects/editing">პროექტის რედაქტირება</.localized_link> `tuist edit` ბრძანების გაშვებით, რის შემდეგაც Xcode გახსნის პროექტს, სადაც შეძლებთ მის რედაქტირებას. გენერირებული ფაილებიდან ერთ-ერთია `Project.swift`, რომელიც შეიცავს თქვენი პროექტის განსაზღვრებას. თუ Swift Package Manager-ს იცნობთ, ეს შეგიძლიათ წარმოიდგინოთ როგორც `Package.swift`, ოღონდ Xcode-ის პროექტების ტერმინოლოგიით.

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "MyApp",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.MyApp",
            infoPlist: .extendingDefault(
                with: [
                    "UILaunchScreen": [
                        "UIColorName": "",
                        "UIImageName": "",
                    ],
                ]
            ),
            sources: ["MyApp/Sources/**"],
            resources: ["MyApp/Resources/**"],
            dependencies: []
        ),
        .target(
            name: "MyAppTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyAppTests",
            infoPlist: .default,
            sources: ["MyApp/Tests/**"],
            resources: [],
            dependencies: [.target(name: "MyApp")]
        ),
    ]
)
```
<!-- -->
:::

> [!NOTE]
> ჩვენ განზრახ ვტოვებთ ხელმისაწვდომი შაბლონების სიას მოკლეს, რათა შევამციროთ მხარდაჭერის დამატებითი დატვირთვა. თუ გსურთ შექმნათ პროექტი, რომელიც არ წარმოადგენს აპლიკაციას, მაგალითად ფრეიმვორკი, შეგიძლიათ გამოიყენოთ `tuist init` როგორც საწყისი წერტილი და შემდეგ შეცვალოთ გენერირებული პროექტი თქვენი საჭიროებების მიხედვით.


## პროექტის ხელით შექმნა {#manually-creating-a-project}

ალტერნატიულად, შეგიძლიათ პროექტი ხელით შექმნათ. ამას ვურჩევთ მხოლოდ მაშინ, თუ უკვე გაქვთ გაცნობიერებული Tuist და მისი კონცეფციები. პირველი, რისი გაკეთებაც მოგიწევთ, არის დამატებითი დირექტორიების შექმნა პროექტის სტრუქტურისთვის:

```bash
mkdir MyFramework
cd MyFramework
```

შემდეგ შექმენით `Tuist.swift` ფაილი, რომელიც მოახდენს Tuist-ის კონფიგურაციას და გამოიყენება Tuist-ის მიერ პროექტის საბაზისო დირექტორიის დასადგენად, და `Project.swift` ფაილი, სადაც გამოცხადდება თქვენი პროექტი:

::: code-group
```swift [Project.swift]
import ProjectDescription

let project = Project(
    name: "MyFramework",
    targets: [
        .target(
            name: "MyFramework",
            destinations: .macOS,
            product: .framework,
            bundleId: "dev.tuist.MyFramework",
            sources: ["MyFramework/Sources/**"],
            dependencies: []
        )
    ]
)
```
```swift [Tuist.swift]
import ProjectDescription

let tuist = Tuist()
```
<!-- -->
:::

> [!WARNING]
> Tuist იყენებს `Tuist/` დირექტორიას თქვენი პროექტის საბაზისო დირექტორიის დასადგენად და იქიდან ის ეძებს სხვა მანიფესტ ფაილებს დირექტორიებში მოძიებით. გირჩევთ, ეს ფაილები შექმნათ თქვენთვის სასურველი რედაქტორით, ამის შემდეგ კი შეგიძლიათ გამოიყენოთ `tuist edit` პროექტის Xcode-ში რედაქტირებისთვის.

