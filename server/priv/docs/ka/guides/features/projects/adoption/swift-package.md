---
{
  "title": "Tuist-ის გამოყენება Swift Package-თან ერთად",
  "titleTemplate": ":title · დანერგვა · პროექტები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ Tuist-ის გამოყენება Swift Package-თან ერთად."
}
---
# Tuist-ის გამოყენება Swift Package-თან ერთად <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuist მხარს უჭერს `Package.swift`-ის გამოყენებას როგორც DSL-ს თქვენი პროექტებისთვის და გარდაქმნის პაკეტის target-ებს ნატურალურ Xcode-ის პროექტად და target-ებად.

> [!WARNING]
> ამ ფუნქციის მიზანია დეველოპერებს მიაწოდოს მარტივი გზა, რათა შეაფასონ Tuist-ის დანერგვის გავლენა მათ Swift Package-ებზე. ამიტომ, ჩვენ არ ვგეგმავთ Swift Package Manager-ის ფუნქციების სრული სპექტრის მხარდაჭერას და არც Tuist-ის ყველა უნიკალური ფუნქციის, როგორიცაა <.localized_link href="/guides/features/projects/code-sharing">პროექტის აღწერის helper-ები</.localized_link> პაკეტების სამყაროში გადმოტანას.


> [!NOTE]
> **ძირითადი დირექტორია**
>
> Tuist-ის ბრძანებები მოითხოვენ გარკვეულ <.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">დირექტორიულ სტრუქტურას</.localized_link>, რომლის ფესვიც `Tuist` ან `.git` დირექტორიით განისაზღვრება.


## Tuist-ის გამოყენება Swift Package-თან ერთად {#using-tuist-with-a-swift-package}

ჩვენ გამოვიყენებთ Tuist-ს [TootSDK Package](https://github.com/TootSDK/TootSDK) რეპოზიტორიასთან ერთად, რომელიც შეიცავს Swift Package-ს. პირველი, რაც უნდა გავაკეთოთ, არის რეპოზიტორიის კლონირება:

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

რეპოზიტორიის დირექტორიაში შესვლის შემდეგ, უნდა დავაყენოთ Swift Package Manager-ის დამოკიდებულებები:

```bash
tuist install
```

შიდა მექანიზმით `tuist install` იყენებს Swift Package Manager-ს პაკეტის დამოკიდებულებების ამოსაცნობად და ჩამოსატვირთად.
დამოკიდებულებების ამოცნობის დასრულების შემდეგ, შეგიძლიათ დააგენერიროთ პროექტი:

```bash
tuist generate
```

მზადაა! თქვენ გაქვთ ნატურალური Xcode-ის პროექტი, რომლის გახსნაც და მასზე მუშაობის დაწყებაც შეგიძლიათ.
