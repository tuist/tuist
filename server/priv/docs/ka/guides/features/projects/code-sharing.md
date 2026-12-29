---
{
  "title": "კოდის გაზიარება",
  "titleTemplate": ":title · პროექტები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაიგეთ, როგორ გააზიაროთ კოდი მანიფესტის ფაილებს შორის დუბლირების შესამცირებლად და თანმიმდევრულობის უზრუნველსაყოფად"
}
---
# კოდის გაზიარება {#code-sharing}

Xcode-ის ერთ-ერთი უხერხულობა დიდ პროექტებთან მუშაობისას ის არის, რომ ის არ გვაძლევს პროექტის ელემენტების ხელახლა გამოყენების საშუალებას, გარდა ბილდის პარამეტრებისა, რომლებიც `.xcconfig` ფაილებშია განსაზღვრული. პროექტის განსაზღვრებების ხელახლა გამოყენება შემდეგი მიზეზების გამოა სასარგებლო:

- ის ამარტივებს **მხარდაჭერას** , რადგან ცვლილებების ერთ ადგილას შეტანაა შესაძლებელი და ყველა პროექტი ავტომატურად იღებს ამ ცვლილებებს.
- ის საშუალებას იძლევა განისაზღვროს **კონვენციები** , რომლებსაც ახალი პროექტები დაიცავენ.
- პროექტებია უფრო **თანმიმდევრული**  და ამიტომ, არათანმიმდევრულობის გამო გაფუჭებული ბილდების ალბათობა მნიშვნელოვნად ნაკლებია.
- ახალი პროექტების დამატება მარტივი ამოცანა ხდება, რადგან არსებული ლოგიკის ხელახლა გამოყენება შეგვიძლია.

Tuist-ში მანიფესტის ფაილებს შორის კოდის ხელახლა გამოყენება შესაძლებელია **პროექტის აღწერის დამხმარე ფაილების**.

> [!TIP]
> **Tuist-ის უნიკალური მახასიათებელი**
>
> ბევრი ორგანიზაცია ირჩევს Tuist-ს, რადგან ისინი პროექტის აღწერის დამხმარე ფაილებში ხედავენ პლატფორმას, რომელიც პლატფორმის გუნდებს საშუალებას აძლევს, ჩამოაყალიბონ საკუთარი კონვენციები და შექმნან საკუთარი ენა პროექტების აღსაწერად. მაგალითად, YAML-ზე დაფუძნებულ პროექტის გენერატორებს უწევთ შეიმუშაონ საკუთარი YAML-ზე დაფუძნებული პროპრიეტარული შაბლონების გადაწყვეტა, ან აიძულონ ორგანიზაციები, საკუთარი ინსტრუმენტები მათზე დააშენონ.


## პროექტის აღწერის დამხმარე ფაილები {#project-description-helpers}

პროექტის აღწერის დამხმარე ფაილები არის Swift ფაილები, რომლებიც კომპილირდება `ProjectDescriptionHelpers` მოდულში, რომლის იმპორტირებაც მანიფესტის ფაილებს შეუძლიათ. მოდული კომპილირდება `Tuist/ProjectDescriptionHelpers` დირექტორიაში არსებული ყველა ფაილის შეგროვებით.

თქვენ შეგიძლიათ მათი იმპორტირება მანიფესტის ფაილში ფაილის თავში import ოპერატორის დამატებით:

```swift
// Project.swift
import ProjectDescription
import ProjectDescriptionHelpers
```

`ProjectDescriptionHelpers` ხელმისაწვდომია შემდეგ მანიფესტებში:
- `Project.swift`
- `Package.swift` (მხოლოდ `#TUIST` კომპილატორის დროშის ჩართვისას)
- `Workspace.swift`

## მაგალითი {#example}

ქვემოთ მოცემული ფრაგმენტები შეიცავს მაგალითს, თუ როგორ ვაფართოებთ `Project` მოდელს სტატიკური კონსტრუქტორების დასამატებლად და როგორ ვიყენებთ მათ `Project.swift` ფაილიდან:

::: code-group
```swift [Tuist/Project+Templates.swift]
import ProjectDescription

extension Project {
  public static func featureFramework(name: String, dependencies: [TargetDependency] = []) -> Project {
    return Project(
        name: name,
        targets: [
            .target(
                name: name,
                destinations: .iOS,
                product: .framework,
                bundleId: "dev.tuist.\(name)",
                infoPlist: "\(name).plist",
                sources: ["Sources/\(name)/**"],
                resources: ["Resources/\(name)/**",],
                dependencies: dependencies
            ),
            .target(
                name: "\(name)Tests",
                destinations: .iOS,
                product: .unitTests,
                bundleId: "dev.tuist.\(name)Tests",
                infoPlist: "\(name)Tests.plist",
                sources: ["Sources/\(name)Tests/**"],
                resources: ["Resources/\(name)Tests/**",],
                dependencies: [.target(name: name)]
            )
        ]
    )
  }
}
```

```swift {2} [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project.featureFramework(name: "MyFeature")
```
<!-- -->
:::

> [!TIP]
> **კონვენციების დასამკვიდრებელი ინსტრუმენტი**
>
> ყურადღება მიაქციეთ, თუ როგორ განვსაზღვრავთ კონვენციებს სამიზნეების სახელების, ბანდლის იდენტიფიკატორისა და საქაღალდეების სტრუქტურის შესახებ ამ ფუნქციის საშუალებით.

