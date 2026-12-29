---
{
  "title": "გენერირებული Xcode პროექტი",
  "titleTemplate": ":title · Snapshots · Features · Guides · Tuist",
  "description": "გადაიღეთ სნეპშოთი Tuist-ის გენერირებული პროექტის ყველა SwiftUI პრივიუსთვის და გადახედეთ ცვლილებებს Tuist-ში."
}
---
# გენერირებული Xcode პროექტის სნეპშოთები {#generated-xcode-project-snapshots}

> [!IMPORTANT]
> **მოთხოვნები**
>
> - სნეპშოთები ჩართულია თქვენს ანგარიშზე. ისინი ამჟამად მხოლოდ მოწვევითაა ხელმისაწვდომი: [დაგვიკავშირდით](mailto:contact@tuist.dev) ან მოგვწერეთ [Discord-ის საზოგადოება](https://discord.gg/VDX5Tq8x99) წვდომის მოთხოვნისთვის.
> - პროექტი <.localized_link href="/guides/get-started/generated-xcode-project">დაკავშირებულია Tuist-თან</.localized_link>.
> - iOS 17 ან macOS 14 პრივიუების რენდერინგისთვის.

The [tuist/snapshots](https://github.com/tuist/snapshots) ბიბლიოთეკა თქვენი აპის ყველა SwiftUI პრივიუს გარდაქმნის გამოსახულებად, რის გამოც არ გჭირდებათ სნეპშოთი ტესტების ხელით დაწერა. `tuist test` გაშვების შემდეგ ტვირთავს გამოსახულებებს და Tuist ადარებს მათ <.localized_link href="/guides/features/snapshots#how-it-works">ბაზისურ ვერსიას</.localized_link>.

## კონფიგურაცია {#set-up}

დაამატეთ პაკეტი `Tuist/Package.swift`-ში:

```swift
let package = Package(
    name: "App",
    dependencies: [
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ]
)
```

შემდეგ დაამატეთ unit test target-ი, რომელიც დამოკიდებულია თქვენს აპსა და `TuistSnapshotsTesting`-ზე, და scheme, რომელიც მას გაუშვებს. scheme არქმევს სნეპშოთების ნაკრებს:

```swift
import ProjectDescription

let project = Project(
    name: "App",
    targets: [
        // Your app target, named "App".
        .target(
            name: "AppSnapshotTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.app-snapshot-tests",
            deploymentTargets: .iOS("17.0"),
            sources: ["Tests/AppSnapshotTests/**"],
            dependencies: [
                .target(name: "App"),
                .external(name: "TuistSnapshotsTesting"),
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "AppSnapshots",
            buildAction: .buildAction(targets: [.target("App")]),
            testAction: .targets([.testableTarget(target: "AppSnapshotTests")])
        ),
    ]
)
```

დაამატეთ ტესტის კლასი target-ში. ყველა პრივიუ გადაიქცევა ცალკე ტესტად:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

გაუშვით `tuist install` პაკეტის ჩამოსატვირთად.

## გაშვება {#run}

გაუშვით scheme `tuist test`-ით, ყოველთვის ერთსა და იმავე სიმულატორზე, რადგან სხვა მოწყობილობა სხვა ზომის გამოსახულებებს რენდერს უკეთებს:

```bash
tuist test AppSnapshots --device "iPhone 17"
```

CI-ში, ტესტების მიერ რენდერირებული გამოსახულებები იტვირთება გაშვების შემდეგ, და ბრძანება აბრუნებს შეცდომას, თუ ისინი შეიცვალა და არავინ დაადასტურა ცვლილებები. ლოკალური გაშვებები არაფერს ტვირთავს, რადგან ისინი ჩატვირთავდა დაუდასტურებელ ცვლილებებს.

> [!TIP]
> <.localized_link href="/guides/features/selective-testing">შერჩევითი ტესტირების</.localized_link> გამოყენებისას, სნეპშოთი ტესტის target გამოტოვებული იქნება მხოლოდ მაშინ, როდესაც მისი გამოსახულებები წარმატებით გაივლის ან დამტკიცდება, ასე რომ ხელახალი გაშვება ვერ გამოტოვებს target-ს, რომლის ცვლილებებსაც არავინ გადახედა. როდესაც გაშვება ტოვებს target-ებს, გამოსახულებები, რომლებიც მან არ დაარენდერა, ითვლება გამოტოვებულად და არა წაშლილად.

<!-- @snippet: ./_previews-library -->
