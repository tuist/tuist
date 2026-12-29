---
{
  "title": "Gradle",
  "titleTemplate": ":title · სნეპშოთები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გადაიღეთ ყველა Compose preview ან ატვირთეთ Paparazzi-სა და Roborazzi-ს მიერ ჩაწერილი კადრები Tuist Gradle პლაგინის გამოყენებით."
}
---
# Gradle სნეპშოთები {#gradle-snapshots}

> [!მნიშვნელოვანია]
> **მოთხოვნები**
>
> - სნეპშოთები თქვენს ანგარიშზე უნდა იყოს ჩართული. ეს ფუნქცია ამჟამად მხოლოდ მოწვევითაა ხელმისაწვდომი: [დაგვიკავშირდით](mailto:contact@tuist.dev) ან მოგვწერეთ [საზოგადოების Discord](https://discord.gg/VDX5Tq8x99) წვდომის მოთხოვნისთვის.
> - <.localized_link href="/guides/install-gradle-plugin">Tuist-ის Gradle პლაგინი</.localized_link>.
> - [Paparazzi](https://github.com/cashapp/paparazzi) ან [Roborazzi](https://github.com/takahirom/roborazzi) იმ მოდულებში, რომელთა სნეპშოთებსაც იღებთ.

Tuist Gradle პლაგინი ტვირთავს Paparazzi-სა და Roborazzi-ს მიერ ჩაწერილ სურათებს და Tuist მათ ადარებს <.localized_link href="/guides/features/snapshots#how-it-works">ბაზისურ ვერსიას</.localized_link>. მოდულებში, რომლებიც იყენებენ Paparazzi-ს, პლაგინი ასევე ქმნის ტესტს, რომელიც არენდერებს ყველა Compose `@Preview`-ს, ასე რომ, სნეპშოთ ტესტებს ხელით არ დაწერთ.

## კონფიგურაცია {#set-up}

ჩართეთ სნეპშოთები თქვენს `settings.gradle.kts` ფაილში:

```kotlin
tuist {
    snapshots {
        enabled = true
        set = "android-phone" // Defaults to the Gradle project's path.
    }
}
```

## გაშვება {#run}

CI-ში `./gradlew test` არენდერებს preview-ებს და ტვირთავს მათ, ხოლო ბილდი წყდება, თუ ისინი შეიცვალა და ცვლილებები არავის დაადასტურა. ლოკალური გაშვებები არაფერს ტვირთავს, რადგან ეს ჩაუბარებელ ცვლილებებს ატვირთავდა. გადაეცით `-Ptuist.snapshots=false` CI-ში ატვირთვის გამოსართავად.

Paparazzi-სა და Roborazzi-ს ჩაწერის ამოცანები, როგორიცაა `recordPaparazziDebug`, ყოველთვის ტვირთავს, როცა სნეპშოთები ჩართულია.

## პარამეტრები {#options}

`snapshots` ბლოკი იღებს შემდეგ პარამეტრებს:

- `enabled`: იტვირთება თუ არა სნეპშოთები. ნაგულისხმევად `false`.
- `set`: სეტი, რომლის ფარგლებშიც ხდება ბილდების შედარება. ნაგულისხმევად Gradle პროექტის ბილიკი.
- `directory`: ასატვირთი სურათების დირექტორია, Gradle პროექტის მიმართ. ნაგულისხმევად იქ, სადაც გენერირებული preview ტესტი ან სნეპშოთ ბიბლიოთეკა წერს.
- `failOnChanges`: წყდება თუ არა ბილდი ცვლილებებზე, რომლებიც არავის დაადასტურა. ნაგულისხმევად `true`.
- `diffThreshold`: პიქსელების წილი 0-დან 1-მდე, რომლებიც შეიძლება განსხვავდებოდეს, სანამ სურათი შეცვლილად ჩაითვლება. ნაგულისხმევად `0`.
- `previews { generateTests }`: გენერირდება თუ არა Compose preview ტესტი. ნაგულისხმევად `true`.
- `previews { packageTrees }`: პაკეტები, რომლებშიც ხდება preview-ების სკანირება. ნაგულისხმევად Android namespace.
- `previews { includePrivatePreviews }`: რენდერდება თუ არა კერძო `@Preview` ფუნქციებიც. ნაგულისხმევად `false`.
- `previews { theme }`: Android თემა, რომელშიც preview-ები რენდერდება. ნაგულისხმევად Paparazzi-ს თემა.
