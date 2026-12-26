---
{
  "title": "Swift",
  "titleTemplate": ":title · პაკეტების რეესტრები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist Swift პაკეტების რეესტრი, რომელიც Tuist-ის გლობალურ ქეშის ქსელს ეყრდნობა, Swift Package Manager-ის რეზოლუციას წუთებიდან წამებამდე აჩქარებს."
}
---
# Swift Package Registry {#swift-package-registry}

დამოკიდებულებების რაოდენობის ზრდასთან ერთად, იზრდება მათი რეზოლუციის დროც. სანამ სხვა პაკეტების მენეჯერები, როგორიცაა [CocoaPods](https://cocoapods.org/) ან [npm](https://www.npmjs.com/) ცენტრალიზებულია, Swift Package Manager არ არის ცენტრალიზებული. ამის გამო, SwiftPM-ს დამოკიდებულებების რეზოლუციისთვის თითოეული რეპოზიტორიის ღრმა კლონირება სჭირდება, რაც დროს მოითხოვს და ცენტრალიზებულ მიდგომასთან შედარებით მეტ მეხსიერებას იკავებს. ამის გადასაჭრელად, Tuist გთავაზობთ [Package Registry](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md)-ს, რათა ჩამოტვირთოთ მხოლოდ ის კომიტები, რომლებიც _რეალურად გჭირდებათ_. რეესტრში არსებული პაკეტები ეფუძნება [Swift Package Index](https://swiftpackageindex.com/) -- თუ პაკეტს იქ იპოვით, ის Tuist Registry-შიც იქნება ხელმისაწვდომი. დამატებით, პაკეტები მსოფლიოს მასშტაბით ნაწილდება edge storage-ის გამოყენებით, რეზოლუციის დროს მინიმალური დაყოვნების უზრუნველსაყოფად.

## გამოყენება {#usage}

რეესტრის კონფიგურაციისთვის არსებობს ორი გზა:

### ვარიანტი 1: ავტომატური კონფიგურაცია გენერაციის დროს (რეკომენდებულია) {#automatic-setup}

თუ Tuist-ს პროექტის გენერაციისთვის იყენებთ, რეესტრის ჩართვა შესაძლებელია `registryEnabled` პარამეტრის მითითებით თქვენს `Tuist.swift` კონფიგურაციაში:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true
        )
    )
)
```

ამ ვარიანტით, `tuist generate` ავტომატურად შექმნის რეესტრის კონფიგურაციის ფაილს თქვენს სამუშაო სივრცეში. ეს აღმოფხვრის საჭიროებას, ცალკე გაუშვათ `tuist registry setup` ცალკე.

> [!TIP]
> `registryEnabled` ასევე აკონფიგურირებს რეესტრს პროექტებისთვის, რომლებიც დამოკიდებულებებს Xcode-ის ნაგულისხმები Swift Package Manager ინტეგრაციით აერთიანებენ, Tuist-ის XcodeProj-ზე დაფუძნებული ინტეგრაციის ნაცვლად. ის არ აკონფიგურირებს Xcode-ს, რეესტრიდან source control URL-ით გამოცხადებული პაკეტების რეზოლუციისთვის. ამისთვის, გაუშვით `tuist registry setup` თითოეულ მანქანაზე ერთხელ, როგორც ეს აღწერილია <.localized_link href="/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages">source control პაკეტების რეზოლუცია</.localized_link>.


### ვარიანტი 2: ხელით კონფიგურაცია {#manual-setup}

რეესტრის ხელით კონფიგურაციისთვის, გაუშვით შემდეგი ბრძანება თქვენი პროექტის დირექტორიაში:

```bash
tuist registry setup
```

ეს ბრძანება ქმნის რეესტრის კონფიგურაციის ფაილს, რომელიც თქვენი პროექტისთვის რეესტრს ჩართავს. დარწმუნდით, რომ ეს ფაილი კომიტდება, რათა თქვენმა გუნდმაც ისარგებლოს რეესტრით.

### ავთენტიფიკაცია (არასავალდებულო) {#authentication}

ავთენტიფიკაცია არის **არასავალდებულო**. ავთენტიფიკაციის გარეშე, შეგიძლიათ გამოიყენოთ რეესტრი ლიმიტით **1,000 მოთხოვნა წუთში** თითოეულ IP მისამართზე. უფრო მაღალი ლიმიტის მისაღებად, რომელიც არის **20,000 მოთხოვნა წუთში**, , შეგიძლიათ გაიაროთ ავთენტიფიკაცია შემდეგი ბრძანებით:

```bash
tuist registry login
```

> [!NOTE]
> ავთენტიფიკაციას სჭირდება <.localized_link href="/guides/server/accounts-and-projects">Tuist ანგარიში და პროექტი</.localized_link>.


### დამოკიდებულებების რეზოლუცია {#resolving-dependencies}

იმისათვის, რომ დამოკიდებულებები რეესტრიდან გარჩეთ კოდის მართვის სისტემის ნაცვლად, განაგრძეთ კითხვა თქვენი პროექტის კონფიგურაციის მიხედვით:
- <.localized_link href="/guides/features/package-registries/swift/xcode-project">Xcode-ის პროექტი</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/generated-project">გენერირებული პროექტი Xcode-ის პაკეტების ინტეგრაციით</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/xcodeproj-integration">გენერირებული პროექტი XcodeProj-ზე დაფუძნებული პაკეტების ინტეგრაციით</.localized_link>
- <.localized_link href="/guides/features/package-registries/swift/swift-package">Swift-ის პაკეტი</.localized_link>

CI-ში რეესტრის დასაყენებლად, მიჰყევით ამ სახელმძღვანელოს: <.localized_link href="/guides/features/package-registries/swift/continuous-integration">უწყვეტი ინტეგრაცია</.localized_link>.

### პაკეტების რეესტრის იდენტიფიკატორები {#package-registry-identifiers}

როდესაც იყენებთ პაკეტების რეესტრის იდენტიფიკატორებს `Package.swift` ან `Project.swift` ფაილში, პაკეტის URL რეესტრის კონვენციის შესაბამისად უნდა გარდაქმნათ. რეესტრის იდენტიფიკატორი ყოველთვის არის ფორმატში `{organization}.{repository}`. მაგალითად, რეესტრის გამოსაყენებლად `https://github.com/pointfreeco/swift-composable-architecture` პაკეტისთვის, პაკეტის რეესტრის იდენტიფიკატორი იქნება `pointfreeco.swift-composable-architecture`.

> [!NOTE]
> იდენტიფიკატორი არ შეიძლება შეიცავდეს ერთზე მეტ წერტილს. თუ რეპოზიტორიის სახელი შეიცავს წერტილს, ის იცვლება ქვედა ტირით.
> მაგალითად, `https://github.com/groue/GRDB.swift` პაკეტს ექნებოდა რეესტრის იდენტიფიკატორი `groue.GRDB_swift`.

