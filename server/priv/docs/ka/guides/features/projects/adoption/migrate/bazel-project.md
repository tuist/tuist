---
{
  "title": "Bazel-ის პროექტის მიგრაცია",
  "titleTemplate": ":title · მიგრაცია · ადაპტაცია · პროექტები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ თქვენი პროექტების Bazel-იდან Tuist-ზე მიგრაცია."
}
---
# Bazel-ის პროექტის მიგრაცია {#migrate-a-bazel-project}

[Bazel](https://bazel.build) არის ბილდ-სისტემა, რომელიც Google-მა 2015 წელს ღია კოდით გაავრცელა. ეს არის მძლავრი ინსტრუმენტი, რომელიც საშუალებას გაძლევთ სწრაფად და საიმედოდ ააწყოთ და დატესტოთ ნებისმიერი ზომის პროგრამული უზრუნველყოფა. ზოგიერთი მსხვილი ორგანიზაცია, როგორიცაა [Spotify](https://engineering.atspotify.com/2023/10/switching-build-systems-seamlessly/), [Tinder](https://medium.com/tinder/bazel-hermetic-toolchain-and-tooling-migration-c244dc0d3ae), ან [Lyft](https://semaphoreci.com/blog/keith-smiley-bazel) იყენებს მას, თუმცა მისი დანერგვა და შენარჩუნება საწყის (ანუ ტექნოლოგიის შესწავლა) და გრძელვადიან ინვესტიციას (ანუ Xcode-ის განახლებებზე თვალის მიდევნება) მოითხოვს. მიუხედავად იმისა, რომ ეს ზოგიერთი ორგანიზაციისთვის მუშაობს, რომლებიც მას როგორც გამჭოლ საკითხს უყურებენ, ეს შეიძლება არ იყოს საუკეთესო არჩევანი სხვებისთვის, რომლებიც პროდუქტის განვითარებაზე ფოკუსირებას აპირებენ. მაგალითად, ჩვენ გვინახავს ორგანიზაციები, რომელთა iOS პლატფორმის გუნდმა Bazel-ი დანერგა და მისი მიტოვება მოუწია მას შემდეგ, რაც ამ ინიციატივის ხელმძღვანელი ინჟინრები კომპანიას დატოვეს. Xcode-სა და ბილდ-სისტემას შორის მჭიდრო კავშირის მიმართ Apple-ის პოზიციაც კიდევ ერთი ფაქტორია, რაც დროთა განმავლობაში Bazel-ის პროექტების შენარჩუნებას ართულებს.

> [!TIP]
> **Tuist-ის უნიკალურობა მის დახვეწილობაშია**
>
> Xcode-სა და Xcode-ის პროექტებთან ბრძოლის ნაცვლად, Tuist მას ეგუება. ეს არის იგივე კონცეფციები (მაგ., target-ები, scheme-ები, build settings-ები), ნაცნობი ენა (ანუ Swift) და მარტივი და სასიამოვნო გამოცდილება, რაც პროექტების შენარჩუნებას და მასშტაბირებას ყველას საქმედ აქცევს და არა მხოლოდ iOS პლატფორმის გუნდისას.


## წესები {#rules}

Bazel იყენებს წესებს იმის განსასაზღვრად, თუ როგორ უნდა აიწყოს და დაიტესტოს პროგრამული უზრუნველყოფა. წესები დაწერილია [Starlark](https://github.com/bazelbuild/starlark), Python-ის მსგავს ენაზე. Tuist იყენებს Swift-ს კონფიგურაციის ენად, რაც დეველოპერებს Xcode-ის ავტოდასრულების, ტიპების შემოწმებისა და ვალიდაციის ფუნქციების გამოყენების მოხერხებულობას აძლევს. მაგალითად, შემდეგი წესი აღწერს, თუ როგორ უნდა აიწყოს Swift-ის ბიბლიოთეკა Bazel-ში:

::: code-group
```txt [BUILD (Bazel)]
swift_library(
    name = "MyLibrary.library",
    srcs = glob(["**/*.swift"]),
    module_name = "MyLibrary"
)
```

```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibrary",
            destinations: .iOS,
            product: .staticLibrary,
            bundleId: "dev.tuist.MyLibrary",
            sources: ["**/*.swift"]
        )
    ]
)
```
<!-- -->
:::

აი, კიდევ ერთი მაგალითი, რომელიც ადარებს, თუ როგორ უნდა განისაზღვროს unit ტესტები Bazel-სა და Tuist-ში:

::: code-group
```txt [BUILD (Bazel)]
ios_unit_test(
    name = "MyLibraryTests",
    bundle_id = "dev.tuist.MyLibraryTests",
    minimum_os_version = "16.0",
    test_host = "//MyApp:MyLibrary",
    deps = [":MyLibraryTests.library"],
)

```
```swift [Project.swift (Tuist)]
let project = Project(
    // ...
    targets: [
        .target(
            name: "MyLibraryTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "dev.tuist.MyLibraryTests",
            sources: "Tests/MyLibraryTests/**",
            dependencies: [
                .target(name: "MyLibrary"),
            ]
        )
    ]
)
```
<!-- -->
:::


## Swift Package Manager-ის დამოკიდებულებები {#swift-package-manager-dependencies}

Bazel-ში შეგიძლიათ გამოიყენოთ [`rules_swift_package_manager`](https://github.com/cgrindel/rules_swift_package_manager) [Gazelle](https://github.com/bazelbuild/bazel-gazelle/blob/master/extend.md) პლაგინი Swift Packages-ის დამოკიდებულებებად გამოსაყენებლად. პლაგინს სჭირდება `Package.swift`, როგორც დამოკიდებულებების ჭეშმარიტი წყარო. Tuist-ის ინტერფეისი ამ მხრივ Bazel-ის ინტერფეისს ჰგავს. შეგიძლიათ გამოიყენოთ `tuist install` ბრძანება პაკეტის დამოკიდებულებების გასარჩევად და ჩამოსატვირთად. რეზოლუციის დასრულების შემდეგ, შეგიძლიათ დააგენერიროთ პროექტი `tuist generate` ბრძანებით.

```bash
tuist install # Fetch dependencies defined in Tuist/Package.swift
tuist generate # Generate an Xcode project
```

## პროექტის გენერაცია {#project-generation}

კომუნიტი უზრუნველყოფს წესების ნაკრებს, [rules_xcodeproj](https://github.com/MobileNativeFoundation/rules_xcodeproj), Bazel-ით აღწერილი პროექტებიდან Xcode-ის პროექტების დასაგენერირებლად. Bazel-ისგან განსხვავებით, სადაც `BUILD` ფაილში გარკვეული კონფიგურაციის დამატება გჭირდებათ, Tuist საერთოდ არ საჭიროებს არანაირ კონფიგურაციას. შეგიძლიათ გაუშვათ `tuist generate` თქვენი პროექტის ძირითად დირექტორიაში და Tuist თქვენთვის დააგენერირებს Xcode-ის პროექტს.
