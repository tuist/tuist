---
{
  "title": "გენერირებული პროექტი Xcode-ის პაკეტების ინტეგრაციით",
  "titleTemplate": ":title · Swift · Package Registries · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაიგეთ, როგორ გამოიყენოთ Tuist Registry გენერირებულ Xcode-ის პროექტში Xcode-ის პაკეტების ინტეგრაციით."
}
---
# გენერირებული პროექტი Xcode-ის პაკეტების ინტეგრაციით {#generated-project-with-xcode-based-integration}

თუ იყენებთ <.localized_link href="/guides/features/projects/dependencies#xcodes-default-integration">Xcode-ის ნაგულისხმევ ინტეგრაციას</.localized_link> პაკეტებისთვის Tuist Projects-თან ერთად, პაკეტის დამატებისას URL-ის ნაცვლად Registry-ის იდენტიფიკატორი უნდა გამოიყენოთ:
```swift
import ProjectDescription

let project = Project(
    name: "MyProject",
    packages: [
        // Source control resolution
        // .package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.0.0")
        // Registry resolution
        .package(id: "pointfreeco.swift-composable-architecture", from: "1.0.0")
    ],
    targets: [
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "dev.tuist.App",
            dependencies: [
                .package(product: "ComposableArchitecture"),
            ]
        )
    ]
)
```

> [!TIP]
> არ დაგჭირდებათ ყველა პაკეტის რეესტრის იდენტიფიკატორით დამატება. `tuist registry setup`-ის გაშვება პროექტის გენერირების შემდეგ ასევე აკონფიგურირებს Xcode-ს, რეესტრიდან source control URL-ით მითითებული პაკეტების ამოსაცნობად, რასაც `registryEnabled` თავისთავად ვერ უზრუნველყოფს. იხილეთ <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">source control პაკეტების ამოცნობა</.localized_link>.
