---
{
  "title": "პრევიუების გაშვება iPhone-ის აპით",
  "titleTemplate": ":title · პრევიუები · Tuist",
  "description": "იპოვეთ, გაფილტრეთ და მიიღეთ Apple-ის პრევიუები Tuist-ის iOS აპით."
}
---
# პრევიუების გაშვება iPhone-ის აპით

დააინსტალირეთ [Tuist-ის iOS აპი App Store-დან](https://apps.apple.com/us/app/tuist/id6748460335) , რომ იპოვოთ და გამოიყენოთ თქვენი Apple-ის პრევიუები. გამოქვეყნების სამუშაო პროცესის ხელმოწერისა და მოწყობილობის დაშვების მოთხოვნები კვლავ ძალაში რჩება.

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

მოძებნეთ აპის სახელით ან რელიზის შენიშვნებით, შემდეგ აირჩიეთ ტრეკი პრევიუების გასაფილტრად. აირჩიეთ **ყველა** , რომ დაათვალიეროთ ყველა ტრეკი, ტრეკის გარეშე პრევიუების ჩათვლით. გახსენით პრევიუ მისი სრული რელიზის შენიშვნების წასაკითხად.

## კლიენტისა და სერვერის თავსებადობა {#client-and-server-compatibility}

განაახლეთ Tuist-ის აპი. თუ Tuist-ს საკუთარ სერვერზე ჰოსტინგავთ, განაახლეთ თქვენი სერვერი ტრეკების ფილტრაციისა და რელიზის შენიშვნების გამოსაყენებლად. ძველ სერვერებზე პრევიუების ნახვა ფილტრაციის გარეშეც შეგიძლიათ.

## აპის შიდა განახლების შეტყობინებები {#in-app-update-notifications}

ის [Tuist SDK](https://github.com/tuist/sdk)  საშუალებას აძლევს თქვენს Apple-ის აპს, აღმოაჩინოს უფრო ახალი პრევიუ და აცნობოს ტესტერებს. ის ამოწმებს განახლებებს იგივე **პრევიუ ტრეკში**. `tuist share --track`-ით გამოქვეყნებული პრევიუებისთვის ის იყენებს ამ ცხად ტრეკს. ცხადი ტრეკის გარეშე გამოიყენება git-ის ბრანჩი, ამიტომ `main`-დან აგებული პრევიუ აცნობებს მხოლოდ `main`-ის უფრო ახალ პრევიუებზე.

### ინსტალაცია {#sdk-installation}

დაამატეთ Tuist SDK, როგორც Swift Package-ის დამოკიდებულება:

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### განახლებებზე მონიტორინგი {#sdk-monitor-updates}

გამოიყენეთ `monitorPreviewUpdates` პრევიუების ახალი ვერსიების პერიოდულად შესამოწმებლად:

```swift
import TuistSDK

struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    TuistSDK(
                        fullHandle: "myorg/myapp",
                        apiKey: "your-api-key"
                    )
                    .monitorPreviewUpdates()
                }
        }
    }
}
```

### ერთჯერადი განახლების შემოწმება {#sdk-single-check}

ხელით განახლების შემოწმებისთვის:

```swift
let sdk = TuistSDK(
    fullHandle: "myorg/myapp",
    apiKey: "your-api-key"
)

if let preview = try await sdk.checkForUpdate() {
    print("New version available: \(preview.version ?? "unknown")")
}
```

### განახლებებზე მონიტორინგის შეჩერება {#sdk-stop-monitoring}

`monitorPreviewUpdates` აბრუნებს `Task`-ს, რომლის გაუქმებაც შესაძლებელია:

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [!NOTE]
> განახლებების შემოწმება ავტომატურად გამორთულია სიმულატორებსა და App Store-ის ბილდებზე.
