---
{
  "title": "GitHub Actions",
  "titleTemplate": ":title · CI პროვაიდერები · რანერები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაუშვით თქვენი პირველი GitHub Actions ჯობი Tuist Runners-ზე: დააკავშირეთ GitHub, მიუთითეთ runs-on Tuist პროფილზე და მიყევით მას დეშბორდზე."
}
---
# GitHub Actions {#github-actions}

> [!IMPORTANT]
> **მხოლოდ GitHub ორგანიზაციები**
>
> Tuist Runners-ს შეუძლია ჯობების გაშვება მხოლოდ GitHub ორგანიზაციის კუთვნილი რეპოზიტორიებიდან და არა პირადი ანგარიშებიდან.

ფლიტზე ჯობის გასაშვებად საჭიროა სამი ცვლილება: დააკავშირეთ GitHub, მიუთითეთ `runs-on` Tuist <.localized_link href="/guides/features/runners/profiles">პროფილზე</.localized_link> და დააპუშეთ.

1. **დააკავშირეთ GitHub.** დარწმუნდით, რომ თქვენი პროექტი <.localized_link href="/guides/integrations/gitforge/github">დაკავშირებულია თქვენს GitHub ორგანიზაციასთან</.localized_link>. Tuist იღებს `workflow_job` ივენთებს ამ ორგანიზაციისთვის და გადაამისამართებს შესაბამის ჯობებს ფლიტზე. ამ კავშირის გარეშე, ჯობები ვერ მიაღწევს თქვენს რანერებს.
2. **მიუთითეთ `runs-on` Tuist პროფილზე.** ყოველი აქტივირებული ანგარიში იწყება ორი მზა <.localized_link href="/guides/features/runners/profiles">პროფილით</.localized_link>: `linux` და `macos`. გამოიყენეთ ისინი `tuist-` პრეფიქსით:

   ```yaml
   jobs:
     build:
       runs-on: tuist-macos # or tuist-linux
       steps:
         - uses: actions/checkout@v4
         - run: tuist test
   ```

   > [!IMPORTANT]
   > **აირჩიეთ Xcode რანერის პროფილით**
   >
   > macOS რანერის იმიჯი შეიცავს Xcode-ის მხოლოდ ერთ ვერსიას, რომელსაც Tuist ირჩევს ჯობის დაწყებამდე პროფილის საფუძველზე. თუ GitHub-ის ჰოსტინგზე არსებული რანერებიდან მიგრაციას აკეთებთ, წაშალეთ ნაბიჯები, რომლებიც იყენებს `xcode-select --switch` (ან `xcode-select -s`) ან სხვა ინსტრუმენტებსა და მოქმედებებს Xcode-ის ვერსიების გადასართავად. ეს ნაბიჯები ჩვეულებრივ მიმართავს Xcode-ის ინსტალაციებს, რომლებიც სპეციფიკურია GitHub-ის ჰოსტინგზე არსებული იმიჯებისთვის და შეიძლება ვერ მუშაობდეს Tuist Runners-ზე.
   >
   > Xcode-ის სხვა ვერსიის გამოსაყენებლად, <.localized_link href="/guides/features/runners/profiles#creating-a-profile">შექმენით ან აირჩიეთ პროფილი</.localized_link> ამ ვერსიით და განაახლეთ `runs-on`, მაგალითად `runs-on: tuist-xcode-26-4`. `xcodebuild`, `xcrun` და `swift` შემდგომში გამოიყენებს პროფილის მიერ არჩეულ Xcode-ს ვორქფლოუში დამატებითი მორგების გარეშე.

3. **დააპუშეთ და მიყევით.** ჯობი ემატება რიგს, რანერის მიერ აღიქმება და გადაიცემა **რანერები** სექციაში თქვენს Tuist დეშბორდზე, სადაც შეგიძლიათ მიყვეთ მის ლოგებს, ნაბიჯებს და მანქანის მეტრიკებს.

## ქეშის ტომები {#cache-volumes}

შეინახეთ Xcode-ის, მოდულებისა და Gradle-ის ქეში და სხვა დირექტორიები ჯობებს შორის <.localized_link href="/guides/features/runners/cache-volumes">ქეშის ტომების</.localized_link> საშუალებით. დაამატეთ ისინი checkout-ის შემდეგ და მათი გამომყენებელი ბრძანებების წინ.

მიანიჭეთ ჯობს `id-token: write`, რათა მისი ქეშის ტომები და ქეშირებული checkout მიმაგრდეს მისი დაწყებისთანავე. ამის გარეშე, რანერი ელოდება GitHub-ის ანგარიშს, თუ რომელ ჯობს ასრულებს, და ჯობი, რომელსაც GitHub გვიან აგზავნის, იწყება ცარიელი ქეშებით. ვორქფლოუ, რომელიც Tuist-ში შედის OpenID Connect-ით, უკვე ანიჭებს მას ამ უფლებას.

```yaml
permissions:
  contents: read
  id-token: write
```
