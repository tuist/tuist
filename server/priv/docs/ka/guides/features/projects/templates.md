---
{
  "title": "შაბლონები",
  "titleTemplate": ":title · პროექტები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "ისწავლეთ, როგორ შექმნათ და გამოიყენოთ შაბლონები Tuist-ში თქვენს პროექტებში კოდის გენერირებისთვის."
}
---
# შაბლონები {#templates}

დამკვიდრებული არქიტექტურის მქონე პროექტებში, დეველოპერებს შეიძლება დასჭირდეთ ახალი კომპონენტების ან ფუნქციების ინიციალიზება, რომლებიც პროექტის სტრუქტურასთან თავსებადია. `tuist scaffold`-ის საშუალებით შეგიძლიათ ფაილების გენერაცია შაბლონიდან. შეგიძლიათ შექმნათ საკუთარი შაბლონები ან გამოიყენოთ Tuist-ში ჩაშენებული შაბლონები. მოცემულია რამდენიმე სცენარი, სადაც შაბლონების გამოყენება სასარგებლო შეიძლება იყოს:

- ახალი ფუნქციის შექმნა, რომელიც მოცემულ არქიტექტურას მიჰყვება: `tuist scaffold viper --name MyFeature`.
- ახალი პროექტების შექმნა: `tuist scaffold feature-project --name Home`

> [!NOTE]
> **მოქნილი**
>
> Tuist არ აწესებს შეზღუდვებს თქვენი შაბლონების შინაარსზე ან მათ გამოყენებაზე. მათი განთავსება მხოლოდ კონკრეტულ დირექტორიაში არის სავალდებულო.


## შაბლონის განსაზღვრა {#defining-a-template}

შაბლონების განსაზღვრად, შეგიძლიათ გაუშვათ <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> და შემდეგ შექმნათ დირექტორია `name_of_template` `Tuist/Templates`-ის ქვეშ, რომელიც თქვენს შაბლონს წარმოადგენს. შაბლონებს სჭირდებათ მანიფესტი ფაილი, `name_of_template.swift`, რომელიც აღწერს შაბლონს. მაგალითად, თუ ქმნით შაბლონს სახელად `framework`, უნდა შექმნათ ახალი დირექტორია `framework` მისამართზე `Tuist/Templates` მანიფესტი ფაილით სახელად `framework.swift`, რომელიც შეიძლება ასე გამოიყურებოდეს:


```swift
import ProjectDescription

let nameAttribute: Template.Attribute = .required("name")

let template = Template(
    description: "Custom template",
    attributes: [
        nameAttribute,
        .optional("platform", default: "ios"),
    ],
    items: [
        .string(
            path: "Project.swift",
            contents: "My template contents of name \(nameAttribute)"
        ),
        .file(
            path: "generated/Up.swift",
            templatePath: "generate.stencil"
        ),
        .directory(
            path: "destinationFolder",
            sourcePath: "sourceFolder"
        ),
    ]
)
```

## შაბლონის გამოყენება {#using-a-template}

შაბლონის განსაზღვრის შემდეგ, შეგვიძლია გამოვიყენოთ ის `scaffold` ბრძანებით:

```bash
tuist scaffold name_of_template --name Name --platform macos
```

> [!NOTE]
> რადგან platform არასავალდებულო არგუმენტია, ბრძანების გამოძახება შესაძლებელია `--platform macos` არგუმენტის გარეშეც.


თუ `.string` და `.files` საკმარის მოქნილობას არ იძლევა, შეგიძლიათ გამოიყენოთ [Stencil](https://stencil.fuller.li/en/latest/) შაბლონების ენა `.file` შემთხვევის მეშვეობით. ამის გარდა, შეგიძლიათ გამოიყენოთ დამატებითი ფილტრები, რომლებიც განსაზღვრულია აქ.

სტრიქონული ინტერპოლაციის გამოყენებით, ზემოთ მოცემული `\(nameAttribute)` გარდაიქმნება `{{ name }}`-ად. თუ გსურთ Stencil ფილტრების გამოყენება შაბლონის განსაზღვრაში, შეგიძლიათ ეს ინტერპოლაცია ხელით გამოიყენოთ და დაამატოთ ნებისმიერი ფილტრი. მაგალითად, შეგიძლიათ გამოიყენოთ `{ { name | lowercase } }` `\(nameAttribute)`-ის ნაცვლად, რათა მიიღოთ name ატრიბუტის მნიშვნელობა პატარა ასოებით.

ასევე შეგიძლიათ გამოიყენოთ `.directory`, რომელიც იძლევა მთლიანი საქაღალდეების მითითებულ მისამართზე კოპირების საშუალებას.

> [!TIP]
> **პროექტის აღწერის ჰელპერები**
>
> შაბლონები მხარს უჭერს <.localized_link href="/guides/features/projects/code-sharing">პროექტის აღწერის ჰელპერების</.localized_link> გამოყენებას, რათა შაბლონებს შორის კოდის ხელახლა გამოყენება შესაძლებელი იყოს.

