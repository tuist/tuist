---
{
  "title": "Xcode-ის ტესტების ინსაითები",
  "titleTemplate": ":title · ტესტების ინსაითები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "თვალყური ადევნეთ Xcode-ის ტესტების ანალიტიკას Tuist Test Insights-ის საშუალებით, რათა გამოავლინოთ ნელი და არასტაბილური ტესტები."
}
---
# Xcode-ის ტესტების ინსაითები {#xcode-test-insights}

Tuist Test Insights გაძლევთ Xcode-ის ტესტების ანალიტიკას, რათა თვალყური ადევნოთ თქვენი ტესტების ნაკრების ჯანმრთელობას ნელი ტესტების გამოვლენით ან CI-ის წარუმატებელი გაშვებების სწრაფი გაგებით. როდესაც თქვენი ტესტების ნაკრები იზრდება, სულ უფრო რთული ხდება ისეთი ტენდენციების შემჩნევა, როგორიცაა ტესტების თანდათანობითი ნელება ან პერიოდული შეცდომები. Tuist Test Insights გაძლევთ იმ ხილვადობას, რომელიც გჭირდებათ სწრაფი და საიმედო ტესტების ნაკრების შესანარჩუნებლად.

Test Insights-ის საშუალებით, შეგიძლიათ უპასუხოთ ისეთ კითხვებს, როგორიცაა:
- შენელდა ჩემი ტესტები? რომლები?
- რომელი ტესტებია არასტაბილური და საჭიროებს ყურადღებას?
- რატომ წარუმატებელი იყო ჩემი CI-ის გაშვება?

## კონფიგურაცია {#setup}

ტესტებზე თვალყურის დევნის დასაწყებად, შეგიძლიათ გამოიყენოთ `tuist inspect test` ბრძანება, თქვენი სქემის ტესტის post-action-ში დამატებით:

![ტესტების ინსპექტირების post-action](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

იმ შემთხვევაში, თუ იყენებთ [Mise](https://mise.jdx.dev/), თქვენს სკრიპტს დასჭირდება `tuist`-ის აქტივაცია post-action გარემოში:
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [რჩევა]
> **Mise და პროექტის ბილიკები**
>
> თქვენი გარემოს `PATH` ცვლადი არ გადაეცემა სქემის post action-ს, ამიტომ უნდა გამოიყენოთ Mise-ის აბსოლუტური ბილიკი,
> რომელიც დამოკიდებულია იმაზე, თუ როგორ დააყენეთ Mise. გარდა ამისა, არ დაგავიწყდეთ ბილდის პარამეტრების მემკვიდრეობით მიღება თქვენი პროექტის სამიზნიდან (target), რათა
> შეძლოთ Mise-ის გაშვება $SRCROOT-ით მითითებული დირექტორიიდან.

თქვენს ტესტების გაშვებებზე თვალყური ახლა ედება, სანამ შეხვიდეთ თქვენს Tuist ანგარიშზე. თქვენ შეგიძლიათ ნახოთ თქვენი ტესტების ინსაითები Tuist-ის დეშბორდზე და იხილოთ, როგორ ვითარდება ისინი დროთა განმავლობაში:

![დეშბორდი ტესტების ინსაითებით](/images/guides/features/build-insights/tests-dashboard.png)

მთლიანი ტენდენციების გარდა, შეგიძლიათ ღრმად ჩაუღრმავდეთ თითოეულ ინდივიდუალურ ტესტს, მაგალითად, CI-ზე შეცდომების ან ნელი ტესტების დებაგინგისას:

![ტესტის დეტალები](/images/guides/features/build-insights/test-detail.png)

## გენერირებული პროექტები {#generated-projects}

> [შენიშვნა]
> ავტომატურად გენერირებული სქემები ავტომატურად მოიცავს `tuist inspect test` post-action-ს.
>
> თუ არ გაინტერესებთ ტესტების ინსაითებზე თვალყურის დევნა თქვენს ავტომატურად გენერირებულ სქემებში, გამორთეთ ისინი [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) გენერაციის ოფციის გამოყენებით.

თუ იყენებთ გენერირებულ პროექტებს მორგებული სქემებით, შეგიძლიათ დააყენოთ post-actions ტესტების ინსაითებისთვის:

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

თუ არ იყენებთ Mise-ს, თქვენი სკრიპტები შეიძლება გამარტივდეს:

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## უწყვეტი ინტეგრაცია {#continuous-integration}

CI-ზე ტესტების ინსაითებზე თვალყურის დევნისთვის, დარწმუნდით, რომ თქვენი CI არის <.localized_link href="/guides/server/authentication#continuous-integration">ავთენტიფიცირებული</.localized_link>.

დამატებით, დაგჭირდებათ:
- გამოიყენოთ <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> ბრძანება `xcodebuild` მოქმედებების გამოძახებისას.
- დაამატოთ `-resultBundlePath` თქვენს `xcodebuild` გამოძახებას.

როდესაც `xcodebuild` ამოწმებს თქვენს პროექტს `-resultBundlePath`-ის გარეშე, საჭირო შედეგების ბანდლის ფაილები არ გენერირდება. `tuist inspect test` post-action-ს სჭირდება ეს ფაილები თქვენი ტესტების ანალიზისთვის.

### Git-ის ისტორია {#git-history}

CI-ზე, Tuist ასევე ტვირთავს checkout-ის კომიტების ისტორიას: კომიტების SHA-ებს, მათ მშობლებს, კომიტების თარიღებს და იმ ბრანჩს, რომელზეც იყო გაშვება და მისი pull request-ის საბაზისო ბრანჩი. არ იტვირთება ფაილების შიგთავსი, კომიტების შეტყობინებები ან ავტორები. ეს ეუბნება Tuist-ს, რომელი კომიტები მოხვდა თქვენს ნაგულისხმევ ბრანჩზე, მაგალითად, ისინი, რომლებიც merge queue-მ შეამოწმა. Tuist კითხულობს ისტორიას, რომელიც checkout-ს უკვე აქვს, და როცა checkout-ს არ აქვს საბაზისო ბრანჩი, ითხოვს მის უახლეს კომიტს რიმოუტიდან (`git ls-remote`). კოდის დაფარვის გარეთ, ის არ ითხოვს ისტორიას. კოდის დაფარვის დროს, ზედაპირული checkout ღრმავდება, ფაილების შიგთავსის გარეშე, რათა იპოვოს, სად განტოტა pull request და მიაღწიოს კომიტებს, რომლებიც Tuist-ს უკვე აქვს, ასე რომ კომიტი არასდროს იტვირთება მშობლის გარეშე, რომელსაც ის ეყრდნობა.

| ცვლადი | ეფექტი |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | არ კითხულობს და არ ატვირთავს Git-ის ისტორიას. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | კითხულობს მხოლოდ checkout-ს, remote-სთან დაკავშირების გარეშე. |
| `TUIST_GIT_BRANCH=<branch>` | ასახელებს გაშვების ბრენჩს, CI პროვაიდერისა და checkout-ის მონაცემებზე მაღალი პრიორიტეტით. მიუთითეთ ისეთ CI სისტემებისთვის, რომლებსაც Tuist ვერ ცნობს და რომლებიც ბრენჩის ნაცვლად კომიტს ითხოვენ, რის გამოც მათ გაშვებებს ბრენჩი არ ენიჭებათ. |
