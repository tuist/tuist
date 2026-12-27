---
{
  "title": "Xcode",
  "titleTemplate": ":title · სნეპშოთები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Xcode-ის პროექტის ყველა SwiftUI preview-ს სნეპშოთის გადაღება და ცვლილებების გადახედვა Tuist-ში."
}
---
# Xcode-ის სნეპშოთები {#xcode-snapshots}

> [!IMPORTANT]
> **მოთხოვნები**
>
> - სნეპშოთები ჩართულია თქვენი ანგარიშისთვის. ისინი ამჟამად მხოლოდ მოწვევითაა ხელმისაწვდომი: [მოგვწერეთ](mailto:contact@tuist.dev) ან მოგვწერეთ [Discord-ის საზოგადოება](https://discord.gg/VDX5Tq8x99) წვდომის მოთხოვნისთვის.
> - Tuist-თან <.localized_link href="/guides/get-started/existing-xcode-project">დაკავშირებული პროექტი</.localized_link>.
> - iOS 17 ან macOS 14 preview-ების რენდერინგისთვის.

ბიბლიოთეკა [tuist/snapshots](https://github.com/tuist/snapshots) აპში ყველა SwiftUI preview-ს გაუკეთებს რენდერს და გადაიყვანს სურათად, რის გამოც სნეპშოთ ტესტებს ხელით აღარ დაწერთ. `tuist xcodebuild test` გაშვების შემდეგ ტვირთავს სურათებს, ხოლო Tuist მათ ადარებს <.localized_link href="/guides/features/snapshots#how-it-works">საბაზისო ვერსიას</.localized_link>.

## კონფიგურაცია {#set-up}

1. Xcode-ში დაამატეთ პაკეტი `https://github.com/tuist/snapshots`, ვერსია `0.1.0`.
2. შექმენით unit ტესტების target-ი თქვენი აპისთვის, მაგალითად `AppSnapshotTests`, და დაუკავშირეთ მას პაკეტის პროდუქტი `TuistSnapshotsTesting`.
3. დაამატეთ ტესტის კლასი ამ target-ში. ყველა preview გადაიქცევა ცალკე ტესტად:

```swift
import TuistSnapshotsTesting

final class PreviewSnapshotTests: PreviewSnapshotTestCase {}
```

4. დაამატეთ scheme, რომელიც გაუშვებს target-ს, მაგალითად `AppSnapshots`. scheme განსაზღვრავს სნეპშოთების ნაკრების სახელს.

## გაშვება {#run}

გაუშვით ტესტები `tuist xcodebuild test`-ით, ყოველთვის ერთსა და იმავე სიმულატორზე, რადგან სხვა მოწყობილობა სხვა ზომის სურათებს დაარენდერებს:

```bash
tuist xcodebuild test -scheme AppSnapshots -destination 'platform=iOS Simulator,name=iPhone 17'
```

CI-ში, ტესტების მიერ დაგენერირებული სურათები იტვირთება გაშვების შემდეგ, ხოლო ბრძანება ასრულებს მუშაობას შეცდომით, თუ ისინი შეიცვალა და ცვლილებები არავინ დაამტკიცა. ლოკალური გაშვებები არაფერს ტვირთავს, რადგან ეს ჩატვირთავდა არაკომიტებულ ცვლილებებს.

<!-- @snippet: ./_previews-library -->
