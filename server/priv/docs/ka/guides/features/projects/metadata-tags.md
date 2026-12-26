---
{
  "title": "მეტამონაცემთა ტეგები",
  "titleTemplate": ":title · პროექტები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ სამიზნე მეტამონაცემთა ტეგების გამოყენება თქვენი პროექტის კონკრეტული ნაწილების ორგანიზებისა და ფოკუსირებისთვის"
}
---
# მეტამონაცემთა ტეგები {#metadata-tags}

როდესაც პროექტები ზომითა და სირთულით იზრდება, მთლიან კოდბაზასთან ერთდროულად მუშაობა არაეფექტური ხდება. Tuist გთავაზობთ **მეტამონაცემთა ტეგებს** როგორც საშუალებას სამიზნეების ლოგიკურ ჯგუფებად დასაყოფად და განვითარების პროცესში თქვენი პროექტის კონკრეტულ ნაწილებზე ფოკუსირებისთვის.

## რა არის მეტამონაცემთა ტეგები? {#what-are-metadata-tags}

მეტამონაცემთა ტეგები არის სტრიქონული ლეიბლები, რომლებიც შეგიძლიათ მიამაგროთ თქვენი პროექტის სამიზნეებს. ისინი მონიშვნებად გამოდგებიან, რაც საშუალებას გაძლევთ:

- **დაკავშირებული სამიზნეების დაჯგუფება** - მიაბანით ტეგები სამიზნეებს, რომლებიც ერთსა და იმავე ფუნქციას, გუნდს ან არქიტექტურულ ფენას მიეკუთვნებიან
- **სამუშაო სივრცის ფოკუსირება** - შექმნათ პროექტები, რომლებიც მოიცავენ მხოლოდ კონკრეტული ტეგების მქონე სამიზნეებს
- **სამუშაო პროცესის ოპტიმიზაცია** - იმუშაოთ კონკრეტულ ფუნქციებზე თქვენი კოდბაზის არაშესაბამისი ნაწილების ჩატვირთვის გარეშე
- **სამიზნეების შერჩევა წყაროებად შესანარჩუნებლად** - აირჩიეთ, სამიზნეების რომელი ჯგუფის შენარჩუნება გსურთ წყაროებად ქეშირების დროს

ტეგები განისაზღვრება სამიზნეების `metadata` თვისების გამოყენებით და ინახება სტრიქონების მასივის სახით.

## მეტამონაცემთა ტეგების განსაზღვრა {#defining-metadata-tags}

ტეგების დამატება შეგიძლიათ თქვენი პროექტის მანიფესტში ნებისმიერ სამიზნეზე:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "Authentication",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.authentication",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:auth", "team:identity"])
        ),
        .target(
            name: "Payment",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.payment",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:payment", "team:commerce"])
        ),
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "com.example.app",
            sources: ["Sources/**"],
            dependencies: [
                .target(name: "Authentication"),
                .target(name: "Payment")
            ]
        )
    ]
)
```

## ტეგირებულ სამიზნეებზე ფოკუსირება {#focusing-on-tagged-targets}

მას შემდეგ, რაც თქვენს სამიზნეებს ტეგებს დაურთავთ, შეგიძლიათ გამოიყენოთ `tuist generate` ბრძანება, რათა შექმნათ ფოკუსირებული პროექტი, რომელიც მოიცავს მხოლოდ კონკრეტულ სამიზნეებს:

### ფოკუსირება ტეგით

გამოიყენეთ `tag:` პრეფიქსი, რათა შექმნათ პროექტი კონკრეტულ ტეგზე მორგებული ყველა სამიზნით:

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### ფოკუსირება სახელით

ასევე შეგიძლიათ კონკრეტულ სამიზნეებზე ფოკუსირება სახელით:

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### როგორ მუშაობს ფოკუსირება

როდესაც ფოკუსირდებით სამიზნეებზე:

1. **ჩართული სამიზნეები** - თქვენი მოთხოვნის შესაბამისი სამიზნეები ჩართულია შექმნილ პროექტში
2. **დამოკიდებულებები** - ფოკუსირებული სამიზნეების ყველა დამოკიდებულება ავტომატურად ჩაირთვება
3. **სატესტო სამიზნეები** - ფოკუსირებული სამიზნეების სატესტო სამიზნეები ჩართულია
4. **გამორიცხვა** - ყველა სხვა სამიზნე გამორიცხულია სამუშაო სივრციდან

ეს ნიშნავს, რომ იღებთ უფრო მცირე და ადვილად მართვად სამუშაო სივრცეს, რომელიც შეიცავს მხოლოდ იმას, რაც გჭირდებათ თქვენს ფუნქციაზე სამუშაოდ.

## ტეგების სახელწოდების კონვენციები {#tag-naming-conventions}

მიუხედავად იმისა, რომ ნებისმიერი სტრიქონის გამოყენება შეგიძლიათ ტეგად, სახელწოდების თანმიმდევრული კონვენციის დაცვა გეხმარებათ თქვენი ტეგების მოწესრიგებულად შენარჩუნებაში:

```swift
// Organize by feature
metadata: .metadata(tags: ["feature:authentication", "feature:payment"])

// Organize by team ownership
metadata: .metadata(tags: ["team:identity", "team:commerce"])

// Organize by architectural layer
metadata: .metadata(tags: ["layer:ui", "layer:business", "layer:data"])

// Organize by platform
metadata: .metadata(tags: ["platform:ios", "platform:macos"])

// Combine multiple dimensions
metadata: .metadata(tags: ["feature:auth", "team:identity", "layer:ui"])
```

ისეთი პრეფიქსების გამოყენება, როგორიცაა `feature:`, `team:` ან `layer:` ამარტივებს თითოეული ტეგის დანიშნულების გაგებას და სახელწოდების კონფლიქტების თავიდან აცილებას.

## სისტემური ტეგები {#system-tags}

Tuist იყენებს `tuist:` პრეფიქსს სისტემის მიერ მართული თეგებისთვის. ეს თეგები ავტომატურად ენიჭება Tuist-ის მიერ და შეიძლება გამოყენებულ იქნას ქეშის პროფილებში გენერირებული კონტენტის კონკრეტული ტიპების სამიზნედ.

### ხელმისაწვდომი სისტემური თეგები

| თეგი | აღწერა |
| --- | --- |
| `tuist:synthesized` | ენიჭება სინთეზირებული ბანდლის თარგეთებს, რომლებსაც Tuist ქმნის სტატიკურ ბიბლიოთეკებსა და სტატიკურ ფრეიმვორქებში რესურსების მართვისთვის. ეს ბანდლები ისტორიული მიზეზების გამო არსებობს რესურსებზე წვდომის API-ების უზრუნველსაყოფად. |

### სისტემური თეგების გამოყენება ქეშის პროფილებთან ერთად

შეგიძლიათ გამოიყენოთ სისტემური თეგები ქეშის პროფილებში სინთეზირებული თარგეთების ჩასართავად ან გამოსარიცხად:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        cacheOptions: .options(
            profiles: .profiles(
                [
                    "development": .profile(
                        .onlyExternal,
                        and: ["tag:tuist:synthesized"]  // Also cache synthesized bundles
                    )
                ],
                default: .onlyExternal
            )
        )
    )
)
```

> [!TIP]
> **სინთეზირებული ბანდლები მემკვიდრეობით იღებენ მშობელი თარგეთის თეგებს**
>
> სინთეზირებული ბანდლის თარგეთები იღებენ ყველა თეგს თავიანთი მშობელი თარგეთისგან `tuist:synthesized` თეგის მიღების დამატებით. ეს ნიშნავს, რომ თუ სტატიკურ ბიბლიოთეკას დაარქმევთ `feature:auth` თეგს, მის სინთეზირებულ რესურსების ბანდლს ექნება როგორც `feature:auth`, ასევე `tuist:synthesized` თეგები.


## თეგების გამოყენება პროექტის აღწერის ჰელპერებთან ერთად {#using-tags-with-helpers}

შეგიძლიათ გამოიყენოთ <.localized_link href="/guides/features/projects/code-sharing">პროექტის აღწერის ჰელპერები</.localized_link> თქვენს პროექტში თეგების მინიჭების სტანდარტიზაციისთვის:

```swift
// Tuist/ProjectDescriptionHelpers/Project+Templates.swift
import ProjectDescription

extension Target {
    public static func feature(
        name: String,
        team: String,
        dependencies: [TargetDependency] = []
    ) -> Target {
        .target(
            name: name,
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.\(name.lowercased())",
            sources: ["Sources/**"],
            dependencies: dependencies,
            metadata: .metadata(tags: [
                "feature:\(name.lowercased())",
                "team:\(team.lowercased())"
            ])
        )
    }
}
```

შემდეგ გამოიყენეთ იგი თქვენს მანიფესტებში:

```swift
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
    name: "Features",
    targets: [
        .feature(name: "Authentication", team: "Identity"),
        .feature(name: "Payment", team: "Commerce"),
    ]
)
```

## მეტამონაცემთა თეგების გამოყენების უპირატესობები {#benefits}

### გაუმჯობესებული დეველოპერული გამოცდილება

თქვენი პროექტის კონკრეტულ ნაწილებზე ფოკუსირებით, შეგიძლიათ:

- **Xcode-ის პროექტის ზომის შემცირება** - იმუშაოთ უფრო მცირე პროექტებზე, რომლებიც უფრო სწრაფად იხსნება და ნავიგაცია მარტივია
- **ბილდების დაჩქარება** - დააკომპილიროთ მხოლოდ ის, რაც გჭირდებათ მიმდინარე სამუშაოსთვის
- **ფოკუსის გაუმჯობესება** - თავი აარიდოთ შეუსაბამო კოდით გამოწვეულ ყურადღების გადატანას
- **ინდექსაციის ოპტიმიზაცია** - Xcode ინდექსავს ნაკლებ კოდს, რაც ავტოშევსებას უფრო სწრაფს ხდის

### პროექტის უკეთესი ორგანიზება

თეგები უზრუნველყოფს თქვენი კოდბაზის ორგანიზების მოქნილ გზას:

- **მრავალგანზომილებიანობა** - დაადეთ თეგები თარგეთებს ფუნქციის, გუნდის, ფენის, პლატფორმის ან ნებისმიერი სხვა განზომილების მიხედვით
- **სტრუქტურული ცვლილებების გარეშე** - დაამატეთ ორგანიზაციული სტრუქტურა დირექტორიების განლაგების შეცვლის გარეშე
- **განივი მოთხოვნები** - ერთი თარგეთი შეიძლება ეკუთვნოდეს მრავალ ლოგიკურ ჯგუფს

### ინტეგრაცია ქეშინგთან

მეტამონაცემთა თეგები უწყვეტად მუშაობს <.localized_link href="/guides/features/cache">Tuist-ის ქეშინგის ფუნქციებთან</.localized_link>:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## საუკეთესო პრაქტიკები {#best-practices}

1. **დაიწყეთ მარტივად** - დაიწყეთ თეგების მინიჭების ერთი განზომილებით (მაგ., ფუნქციები) და გააფართოვეთ საჭიროებისამებრ
2. **იყავით თანმიმდევრული** - გამოიყენეთ ერთი და იგივე სახელწოდების კონვენციები თქვენს ყველა მანიფესტში
3. **დაადოკუმენტეთ თქვენი თეგები** - ინახეთ ხელმისაწვდომი ტეგებისა და მათი მნიშვნელობების სია თქვენი პროექტის დოკუმენტაციაში
4. **გამოიყენეთ დამხმარე ფუნქციები** - გამოიყენეთ პროექტის აღწერის დამხმარე ფუნქციები ტეგების გამოყენების სტანდარტიზაციისთვის
5. **პერიოდულად გადაამოწმეთ** - პროექტის განვითარებასთან ერთად, გადაამოწმეთ და განაახლეთ ტეგირების სტრატეგია

## დაკავშირებული ფუნქციები {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">კოდის გაზიარება</.localized_link> - გამოიყენეთ პროექტის აღწერის დამხმარე ფუნქციები ტეგების გამოყენების სტანდარტიზაციისთვის
- <.localized_link href="/guides/features/cache">ქეში</.localized_link> - გააერთიანეთ ტეგები ქეშირებასთან ბილდის ოპტიმალური წარმადობისთვის
- <.localized_link href="/guides/features/selective-testing">შერჩევითი ტესტირება</.localized_link> - გაუშვით ტესტები მხოლოდ შეცვლილი ტარგეთებისთვის
