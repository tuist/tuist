---
{
  "title": "XcodeGen-ის პროექტის მიგრაცია",
  "titleTemplate": ":title · მიგრაცია · ადაპტაცია · პროექტები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "ისწავლეთ, როგორ გადაიტანოთ თქვენი პროექტები XcodeGen-იდან Tuist-ზე."
}
---
# XcodeGen-ის პროექტის მიგრაცია {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) არის პროექტების გენერაციის ინსტრუმენტი, რომელიც YAML-ს იყენებს, როგორც [კონფიგურაციის ფორმატს](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) Xcode-ის პროექტების აღსაწერად. მრავალი ორგანიზაცია **მას მიმართავდა, რათა თავი აერიდებინა ხშირი Git-ის კონფლიქტებისთვის, რომლებიც Xcode-ის პროექტებთან მუშაობისას წარმოიქმნება.** თუმცა, ხშირი Git-ის კონფლიქტები მხოლოდ ერთ-ერთია იმ მრავალ პრობლემას შორის, რომელსაც ორგანიზაციები აწყდებიან. Xcode დეველოპერებს უმხელს არაერთ სირთულესა და ფარულ კონფიგურაციას, რაც მასშტაბური პროექტების შენარჩუნებასა და ოპტიმიზაციას ართულებს. XcodeGen-ი ამ მხრივ მიზანმიმართულად ჩამოუვარდება, რადგან ის არის ინსტრუმენტი, რომელიც ქმნის Xcode-ის პროექტებს და არა პროექტების მენეჯერი. თუ გჭირდებათ ინსტრუმენტი, რომელიც Xcode-ის პროექტების გენერაციის მიღმაც დაგეხმარებათ, Tuist-ის განხილვა ღირს. Tuist-ის გამოსაყენებლად მიგრაცია სულაც არ არის სავალდებულო: [XcodeGen vs Tuist](https://tuist.dev/compare/xcodegen) ხსნის, რომელი ფუნქციები, როგორიცაა Xcode-ის ქეში და ბილდის ანალიტიკა, მუშაობს XcodeGen-ის პროექტთან და როდის ღირს მიგრაცია.

> [!TIP]
> **Swift YAML-ის ნაცვლად**
>
> მრავალი ორგანიზაცია Tuist-ს ასევე ამჯობინებს როგორც პროექტების გენერაციის ინსტრუმენტს, რადგან ის კონფიგურაციის ფორმატად Swift-ს იყენებს. Swift არის პროგრამირების ენა, რომელსაც დეველოპერები კარგად იცნობენ და რომელიც მათ Xcode-ის ავტოდასრულების, ტიპების შემოწმებისა და ვალიდაციის ფუნქციების გამოყენების მოხერხებულებას აძლევს.


ქვემოთ მოცემულია რჩევები და მითითებები, რომლებიც XcodeGen-იდან Tuist-ზე თქვენი პროექტების მიგრაციაში დაგეხმარებათ.

## პროექტის გენერაცია {#project-generation}

როგორც Tuist, ასევე XcodeGen გთავაზობთ `generate` ბრძანებას, რომელიც თქვენი პროექტის დეკლარაციას Xcode-ის პროექტებად და სამუშაო სივრცეებად გარდაქმნის.

::: code-group

```bash [XcodeGen]
xcodegen generate
```

```bash [Tuist]
tuist generate
```
<!-- -->
:::

განსხვავება რედაქტირების გამოცდილებაშია. Tuist-ით შეგიძლიათ გაუშვათ `tuist edit` ბრძანება, რომელიც მყისიერად ქმნის Xcode-ის პროექტს, რომლის გახსნაც და მუშაობის დაწყებაც შეგიძლიათ. ეს განსაკუთრებით მოსახერხებელია, როცა პროექტში სწრაფი ცვლილებების შეტანა გსურთ.

## `project.yaml` {#projectyaml}

XcodeGen-ის `project.yaml` აღწერის ფაილი გარდაიქმნება `Project.swift`-ად. ამის გარდა, შეგიძლიათ გამოიყენოთ `Workspace.swift`, რათა მოარგოთ, თუ როგორ არიან პროექტები დაჯგუფებული სამუშაო სივრცეებში. ასევე შეგიძლიათ გქონდეთ `Project.swift` პროექტი ტარგეთებით, რომლებიც სხვა პროექტების ტარგეთებს მიმართავენ. ასეთ შემთხვევებში, Tuist შექმნის Xcode Workspace-ს, რომელიც მოიცავს ყველა პროექტს.

::: code-group

```bash [XcodeGen directory structure]
/
  project.yaml
```

```bash [Tuist directory structure]
/
  Tuist.swift
  Project.swift
  Workspace.swift
```
<!-- -->
:::

> [!TIP]
> **Xcode-ის ენა**
>
> როგორც XcodeGen, ასევე Tuist იზიარებს Xcode-ის ენასა და კონცეფციებს. თუმცა, Tuist-ის Swift-ზე დაფუძნებული კონფიგურაცია გაძლევთ Xcode-ის ავტოდასრულების, ტიპების შემოწმებისა და ვალიდაციის ფუნქციების გამოყენების მოხერხებულებას.


## სპეციფიკაციის შაბლონები {#spec-templates}

YAML-ის, როგორც პროექტის კონფიგურაციის ენის, ერთ-ერთი უარყოფითი მხარე ის არის, რომ ის ყუთიდანვე არ უჭერს მხარს YAML ფაილებს შორის ხელახლა გამოყენებადობას. ეს ხშირად საჭიროებაა პროექტების აღწერისას, რაც XcodeGen-მა მოუწია გადაეჭრა საკუთარი პროპრიეტარული გადაწყვეტით, რომელსაც ეწოდება *"შაბლონები"*. Tuist-ში ხელახლა გამოყენებადობა ჩაშენებულია უშუალოდ ენაში, Swift-ში, და Swift-ის მოდულის მეშვეობით, რომელსაც ეწოდება <.localized_link href="/guides/features/projects/code-sharing">project description helpers</.localized_link>, რომელიც საშუალებას გაძლევთ ხელახლა გამოიყენოთ კოდი თქვენს ყველა მანიფესტ ფაილში.

::: code-group
```swift [Tuist/ProjectDescriptionHelpers/Target+Features.swift]
import ProjectDescription

extension Target {
  /**
    This function is a factory of targets that together represent a feature.
  */
  static func featureTargets(name: String) -> [Target] {
    // ...
  }
}
```
```swift [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(name: "MyProject",
                      targets: Target.featureTargets(name: "MyFeature"))
```
:::
