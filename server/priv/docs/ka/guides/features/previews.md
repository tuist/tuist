---
{
  "title": "პრევიუები",
  "titleTemplate": ":title · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაუზიარეთ მობილური აპები, დესკტოპ აპები და კომანდური ხაზის ინსტრუმენტები Tuist Previews-ის საშუალებით, რათა გუნდის წევრებმა შეძლონ ბილდის გამოცდა მისი ლოკალურად ხელახალი აგების გარეშე."
}
---
# პრევიუები {#previews}

Tuist Previews საშუალებას აძლევს გუნდის წევრებს, გამოცადონ მობილური აპები, დესკტოპ აპები და კომანდური ხაზის ინსტრუმენტები მათი ლოკალურად ხელახალი აგების გარეშე. გამოაქვეყნეთ ბილდი თქვენს Tuist პროექტში, შემდეგ კი გაუზიარეთ მისი პრევიუს ბმული.

## რა შეგიძლიათ პრევიუთი ნახოთ {#what-you-can-preview}

- **მობილური აპები:** Android APK-ები და Apple-ის აპლიკაციის ბანდლები ან IPA ფაილები. მხარდაჭერილი მოწყობილობები, სიმულატორები და ხელმოწერის მოთხოვნები დამოკიდებულია გამოქვეყნების სამუშაო პროცესზე.
- **დესკტოპ აპები:** macOS-ის აპლიკაციის ბანდლები.
- **კომანდური ხაზის ინსტრუმენტები:** macOS-ის ან Linux-ის შესრულებადი ფაილები, როგორც ცალკე, ასევე დამოკიდებულებებთან ერთად.

იხილეთ <.localized_link href="/guides/features/previews/types">მხარდაჭერილი ტიპები</.localized_link> შეფუთვისა და თავსებადობის მოთხოვნებისთვის. არტეფაქტის ტიპი განსაზღვრავს, სად შეიძლება პრევიუს გაშვება; ის არ განსაზღვრავს, რომელი ბილდ-სისტემა აწარმოებს მას.

## პრევიუს გამოქვეყნება {#publish-a-preview}

აირჩიეთ თქვენი ბილდ-სისტემა კონფიგურაციისა და გამოქვეყნების ბრძანებებისთვის:

<.home_cards>
  <.home_card
    title="Xcode"
    details="Share applications from existing Xcode projects or Tuist-generated projects."
    link="/guides/features/previews/xcode"
  />
  <.home_card
    title="Gradle"
    details="Share Android apps and native command-line tools from Gradle projects."
    link="/guides/features/previews/gradle"
  />
  <.home_card
    title="Bazel"
    details="Share Android apps, Apple apps, and command-line tools with companion Bazel rules."
    link="/guides/features/previews/bazel"
  />
  <.home_card
    title="Struo"
    details="Publish eligible Android, Apple simulator, and macOS applications with Struo's native artifact provider."
    link="/guides/features/previews/struo"
  />
</.home_cards>

თუ უკვე გაქვთ მხარდაჭერილი ბილდი, გამოიყენეთ <.localized_link href="/cli/share">`tuist share`</.localized_link> მის გამოსაქვეყნებლად ბილდ-სისტემასთან ინტეგრაციის გარეშე. შეფუთვისა და ხელმოწერის მოთხოვნები ძალაში რჩება.

## პრევიუს გაშვება {#run-a-preview}

მიმღებებს არ სჭირდებათ ბილდ-სისტემა, რომელმაც პრევიუ შექმნა. აირჩიეთ, როგორ ისარგებლოთ თავსებადი ბილდით:

<.home_cards>
  <.home_card
    title="CLI"
    details="Run mobile apps, macOS apps, and command-line previews with tuist run."
    link="/guides/features/previews/run/cli"
  />
  <.home_card
    title="macOS app"
    details="Run compatible Apple previews through the Tuist menu bar app."
    link="/guides/features/previews/run/macos"
  />
  <.home_card
    title="iPhone app"
    details="Find and access your Apple previews on iPhone."
    link="/guides/features/previews/run/ios"
  />
</.home_cards>

## ხილვადობა {#visibility}

Previews იყენებს პროექტის ნაგულისხმევ ხილვადობას. კერძო Previews საჭიროებს ავთენტიფიკაციასა და პროექტზე წვდომას. <.localized_link href="/guides/features/remote-builds">დისტანციური ბილდების</.localized_link> მიერ შექმნილი Previews ყოველთვის კერძოა, საჯარო პროექტშიც კი. გახადეთ Previews საჯარო პროექტის პარამეტრებში მხოლოდ იმ შემთხვევაში, თუ ბილდის გაზიარება ნებისმიერ ადამიანთან არის შესაძლებელი. საჯარო ხილვადობა არ გვერდს უვლის პლატფორმის ხელმოწერისა და მოწყობილობაზე ინსტალაციის მოთხოვნებს.

## ტრეკები {#tracks}

ტრეკები პრევიუებს აერთიანებს დასახელებულ ჯგუფებად, როგორიცაა `beta` შიდა ტესტერებისთვის ან `nightly` ავტომატიზირებული ბილდებისთვის. მიუთითეთ ტრეკი თქვენი სამუშაო პროცესის გამოქვეყნების ბრძანებით; ტრეკები იქმნება პირველივე გამოყენებისას. გამოიყენეთ ისინი პრევიუების დანიშნულების მიხედვით დასაჯგუფებლად და პრევიუების გასაფილტრად Tuist დეშბორდში.

## README ბეჯი {#readme-badge}

დაამატეთ ბეჯი თქვენი რეპოზიტორიის `README` ფაილში, რომელიც მიუთითებს უახლეს პრევიუზე:

[![Tuist Preview](https://tuist.dev/Dimillian/IcySky/previews/latest/badge.svg)](https://tuist.dev/Dimillian/IcySky/previews/latest)

შეცვალეთ ანგარიშისა და პროექტის სახელები თქვენი მონაცემებით:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest)
```

თუ პროექტი შეიცავს რამდენიმე აპს განსხვავებული ბანდლის იდენტიფიკატორებით, დაამატეთ `bundle-id` მოთხოვნის პარამეტრი აპის ასარჩევად:

```markdown
[![Tuist Preview](https://tuist.dev/{account-handle}/{project-handle}/previews/latest/badge.svg)](https://tuist.dev/{account-handle}/{project-handle}/previews/latest?bundle-id=com.example.app)
```
