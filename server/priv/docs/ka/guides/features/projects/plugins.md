---
{
  "title": "პლაგინები",
  "titleTemplate": ":title · პროექტები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "ისწავლეთ, როგორ შექმნათ და გამოიყენოთ პლაგინები Tuist-ში მისი ფუნქციონალის გასაფართოებლად."
}
---
# პლაგინები {#plugins}

პლაგინები არის ინსტრუმენტი Tuist-ის არტეფაქტების გასაზიარებლად და ხელახლა გამოსაყენებლად მრავალ პროექტში. მხარდაჭერილია შემდეგი არტეფაქტები:

- <.localized_link href="/guides/features/projects/code-sharing">პროექტის აღწერის დამხმარე საშუალებები</.localized_link> მრავალ პროექტში.
- <.localized_link href="/guides/features/projects/templates">შაბლონები</.localized_link> მრავალ პროექტში.
- დავალებები მრავალ პროექტში.
- <.localized_link href="/guides/features/projects/synthesized-files">რესურსებზე წვდომის</.localized_link> შაბლონი მრავალ პროექტში

გაითვალისწინეთ, რომ პლაგინები შექმნილია Tuist-ის ფუნქციონალის გასაფართოებლად მარტივი გზით. ამიტომ არსებობს **გარკვეული შეზღუდვები, რომლებიც უნდა გაითვალისწინოთ**:

- პლაგინს არ შეუძლია სხვა პლაგინზე დამოკიდებულება.
- პლაგინს არ შეუძლია მესამე მხარის Swift პაკეტებზე დამოკიდებულება
- პლაგინს არ შეუძლია გამოიყენოს პროექტის აღწერის დამხმარე საშუალებები იმ პროექტიდან, რომელიც იყენებს ამ პლაგინს.

თუ გჭირდებათ მეტი მოქნილობა, განიხილეთ ინსტრუმენტისთვის ახალი ფუნქციის შეთავაზება ან საკუთარი გადაწყვეტის აგება Tuist-ის გენერაციის ფრეიმვორკზე დაყრდნობით, [`TuistGenerator`](https://github.com/tuist/tuist/tree/main/cli/Sources/TuistGenerator).

## პლაგინის ტიპები {#plugin-types}

### პროექტის აღწერის დამხმარე პლაგინი {#project-description-helper-plugin}

პროექტის აღწერის დამხმარე პლაგინი წარმოდგენილია დირექტორიით, რომელიც შეიცავს `Plugin.swift` მანიფესტის ფაილს, რომელიც აცხადებს პლაგინის სახელს, და `ProjectDescriptionHelpers` დირექტორიას, რომელიც შეიცავს დამხმარე Swift ფაილებს.

::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ProjectDescriptionHelpers
└── ...
```
<!-- -->
:::

### რესურსებზე წვდომის შაბლონების პლაგინი {#resource-accessor-templates-plugin}

თუ გჭირდებათ გააზიაროთ <.localized_link href="/guides/features/projects/synthesized-files#resource-accessors">სინთეზირებული რესურსებზე წვდომის საშუალებები</.localized_link>, შეგიძლიათ გამოიყენოთ
ამ ტიპის პლაგინი. პლაგინი წარმოდგენილია დირექტორიით, რომელიც შეიცავს `Plugin.swift` მანიფესტის ფაილს, რომელიც აცხადებს პლაგინის სახელს, და `ResourceSynthesizers` დირექტორიას, რომელიც შეიცავს რესურსებზე წვდომის შაბლონების ფაილებს.


::: code-group
```bash [Plugin.swift]
import ProjectDescription

let plugin = Plugin(name: "MyPlugin")
```
```bash [Directory structure]
.
├── ...
├── Plugin.swift
├── ResourceSynthesizers
├───── Strings.stencil
├───── Plists.stencil
├───── CustomTemplate.stencil
└── ...
```
<!-- -->
:::

შაბლონის სახელი არის რესურსის ტიპის [camel case](https://en.wikipedia.org/wiki/Camel_case) ვერსია:

| რესურსის ტიპი | შაბლონის ფაილის სახელი |
| ------------- | ------------------ |
| Strings | Strings.stencil |
| Assets | Assets.stencil |
| Property Lists | Plists.stencil |
| შრიფტები | Fonts.stencil |
| Core Data | CoreData.stencil |
| Interface Builder | InterfaceBuilder.stencil |
| JSON | JSON.stencil |
| YAML | YAML.stencil |

პროექტში რესურსების სინთეზატორების განსაზღვრისას, შეგიძლიათ მიუთითოთ პლაგინის სახელი, რათა გამოიყენოთ პლაგინის შაბლონები:

```swift
let project = Project(resourceSynthesizers: [.strings(plugin: "MyPlugin")])
```

### Task პლაგინი <Badge type="warning" text="deprecated" /> {#task-plugin-badge-typewarning-textdeprecated-}

> [!WARNING]
> **მოძველებულია**
>
> Task პლაგინები მოძველებულია. შეამოწმეთ [ეს ბლოგპოსტი](https://tuist.dev/blog/2025/04/15/automation-in-swift-projects) თუ თქვენი პროექტისთვის ავტომატიზაციის გადაწყვეტას ეძებთ.


Tasks არის `$PATH`-ში ხელმისაწვდომი გამშვები ფაილები, რომლებიც `tuist` ბრძანებით გამოიძახება, თუ ისინი `tuist-<task-name>` სახელწოდების კონვენციას იცავენ. ადრეულ ვერსიებში, Tuist გთავაზობდათ ნაკლებად მკაცრ კონვენციებსა და ინსტრუმენტებს `tuist plugin` ქვეშ `build`, `run`, `test` და `archive` დავალებებს, რომლებიც Swift Packages-ში გამშვები ფაილებით არიან წარმოდგენილი, მაგრამ ეს ფუნქცია მოვაძველეთ, რადგან ის ზრდის ინსტრუმენტის მოვლის ტვირთსა და სირთულეს.

თუ დავალებებს პლაგინებად ავრცელებდით, ამის ნაცვლად, შექმენით ისინი როგორც დამოუკიდებელი გამშვები ფაილები:

- შეგიძლიათ განაგრძოთ `ProjectAutomation.xcframework`-ის გამოყენება, რომელიც Tuist-ის ყველა რელიზთან ერთად ვრცელდება, რათა თქვენი ლოგიკიდან გქონდეთ წვდომა პროექტის გრაფზე `let graph = try Tuist.graph()`-ის საშუალებით. ის `tuist`-ს ქვეპროცესად უშვებს და აბრუნებს პროექტის გრაფის მეხსიერებაში არსებულ წარმოდგენას.
- დავალებების გასავრცელებლად, გირჩევთ GitHub releases-ში გამოაქვეყნოთ უნივერსალური ბინარული ფაილი, რომელიც მხარს უჭერს `arm64` და `x86_64` არქიტექტურებს, და გამოიყენოთ [Mise](https://mise.jdx.dev) ინსტალაციის ინსტრუმენტად. Mise-ისთვის ინსტრუქტაციის მისაცემად, თუ როგორ უნდა დააინსტალიროს თქვენი ინსტრუმენტი, დაგჭირდებათ პლაგინების რეპოზიტორი. შეგიძლიათ გამოიყენოთ [Tuist-ის](https://github.com/asdf-community/asdf-tuist) როგორც ნიმუშს.
- თუ თქვენს ინსტრუმენტს `tuist-{xxx}` სახელს დაარქმევთ და მომხმარებლებს შეეძლებათ მისი ინსტალაცია `mise install` ბრძანებით, მათ შეეძლებათ მისი გაშვება როგორც პირდაპირი გამოძახებით, ასევე `tuist xxx` ბრძანებით..

> [!NOTE]
> **ProjectAutomation-ის მომავალი**
>
> ვგეგმავთ `ProjectAutomation`-ისა და `XcodeGraph`-ის მოდელების კონსოლიდაციას ერთ უკუთავსებად ფრეიმვორქში, რომელიც მომხმარებელს პროექტის გრაფის სრულ წარმოდგენას მიაწვდის. გარდა ამისა, გენერაციის ლოგიკას ახალ ფენაში, `XcodeGraph`-ში გამოვყოფთ, რომლის გამოყენებაც თქვენი საკუთარი CLI-დანაც შეგეძლებათ. წარმოიდგინეთ ეს, როგორც თქვენი საკუთარი Tuist-ის აგება.


## პლაგინების გამოყენება {#using-plugins}

პლაგინის გამოსაყენებლად, თქვენ უნდა დაამატოთ ის თქვენი პროექტის [`Tuist.swift`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) მანიფესტის ფაილში:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .local(path: "/Plugins/MyPlugin")
    ])
)
```

თუ გსურთ პლაგინის ხელახლა გამოყენება სხვადასხვა რეპოზიტორიაში არსებულ პროექტებში, შეგიძლიათ პლაგინი Git რეპოზიტორიაში განათავსოთ და მიუთითოთ ის `Tuist.swift` ფაილში:

```swift
import ProjectDescription


let tuist = Tuist(
    project: .tuist(plugins: [
        .git(url: "https://url/to/plugin.git", tag: "1.0.0"),
        .git(url: "https://url/to/plugin.git", sha: "e34c5ba")
    ])
)
```

პლაგინების დამატების შემდეგ, `tuist install` პლაგინებს გლობალური ქეშის დირექტორიაში გადმოტვირთავს.

> [!NOTE]
> **ვერსიების რეზოლუცია არ ხდება**
>
> როგორც შეიძლება შეამჩნიეთ, ჩვენ არ ვაწვდით ვერსიების რეზოლუციას პლაგინებისთვის. რეპროდუცირებადობის უზრუნველსაყოფად გირჩევთ გამოიყენოთ Git ტეგები ან SHA-ები.


> [!TIP]
> **პროექტის აღწერის დამხმარე პლაგინები**
>
> პროექტის აღწერის დამხმარე პლაგინის გამოყენებისას, მოდულის სახელი, რომელიც შეიცავს დამხმარე საშუალებებს, ემთხვევა პლაგინის სახელს
> ```swift
> import ProjectDescription
> import MyTuistPlugin
> let project = Project.app(name: "MyCoolApp", platform: .iOS)
> ```

