---
{
  "title": "Xcode Previews",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "გააზიარეთ აპლიკაციის Previews არსებული Xcode პროექტებიდან და Tuist-ის გენერირებული პროექტებიდან."
}
---
# Xcode Previews

დააკომპილეთ თქვენი აპლიკაცია, შემდეგ კი გამოიყენეთ `tuist share` თქვენს Tuist პროექტში გამოსაქვეყნებლად. ჯერ დააკავშირეთ თქვენი პროექტი <.localized_link href="/guides/get-started/existing-xcode-project">არსებული Xcode პროექტის</.localized_link> ან <.localized_link href="/guides/get-started/generated-xcode-project">გენერირებული პროექტის</.localized_link> სახელმძღვანელოს გამოყენებით.

## კომპილაცია და გაზიარება

Tuist-ის გენერირებული პროექტისთვის:

```bash
tuist generate App
tuist xcodebuild build -scheme App -workspace App.xcworkspace \
  -configuration Debug -sdk iphonesimulator
tuist share App
```

არსებული Xcode პროექტისთვის:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -sdk iphonesimulator
tuist share App --configuration Debug --platforms iOS
```

შეცვალეთ scheme, project და workspace სახელები თქვენი სახელებით. Release ბილდის გასაზიარებლად, კომპილაციის დროს გამოიყენეთ `-configuration Release`, ხოლო გაზიარებისას `--configuration Release`.

## ფიზიკური მოწყობილობები

თქვენ პასუხისმგებელი ხართ მოწყობილობის ბილდების ხელმოწერაზე provisioning profile-ით, რომელიც მიმღების მოწყობილობაზე ინსტალაციის საშუალებას იძლევა. აწარმოეთ კომპილაცია მოწყობილობის დანიშნულებით (device destination) სიმულატორის SDK-ის ნაცვლად:

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS'
tuist share App --configuration Debug --platforms iOS
```

ასევე შეგიძლიათ გააზიაროთ უკვე ექსპორტირებული IPA:

```bash
tuist share App.ipa
```

მიმღებებს შეუძლიათ გახსნან IPA Preview-ის ბმული თავიანთ მობილურ მოწყობილობაზე აპლიკაციის დასაინსტალირებლად. ავთენტიფიკაცია და პროექტის Preview-ის ხილვადობა კვლავ ძალაში რჩება.

## CI და ბილდის ნომრები

გამოიყენეთ თქვენი არსებული <.localized_link href="/guides/integrations/continuous-integration">CI ავთენტიფიკაცია</.localized_link> და გახადეთ `CFBundleVersion` უნიკალური ყოველი ახალი ბილდისთვის. მაგალითად, გამოიყენეთ GitHub Actions-ის <code v-pre>${{ github.run_number }}</code>. ერთი და იმავე ბინარული ფაილისა და ბილდის ნომრის ხელახლა ატვირთვა `tuist share`-ის საშუალებით შეცდომით დასრულდება დუბლიკატის შექმნის ნაცვლად.

```bash
tuist share App --track beta --release-notes "Fix sign-in"
```

იხილეთ <.localized_link href="/guides/features/previews#run-a-preview">Preview-ის გაშვება</.localized_link> გამოქვეყნებული ბილდების გაშვების, წვდომის, ტრეკებისა და README ბეჯებისთვის.

<!-- @snippet: ./_tuist-share -->

მიმღებებს შეუძლიათ გამოიყენონ <.localized_link href="/guides/features/previews/run/macos">Tuist macOS აპლიკაცია</.localized_link> ან <.localized_link href="/guides/features/previews/run/ios">iPhone აპლიკაცია</.localized_link> ბილდ-სისტემის ინტეგრაციისგან დამოუკიდებლად. iPhone-ის სახელმძღვანელო ასევე მოიცავს <.localized_link href="/guides/features/previews/run/ios#in-app-update-notifications">აპლიკაციის შიგნით განახლების შეტყობინებებს</.localized_link> Tuist SDK-ით.
