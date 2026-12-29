---
{
  "title": "Apple",
  "titleTemplate": ":title · Bundle insights · Features · Guides · Tuist",
  "description": "iOS, iPadOS, macOS, watchOS და tvOS ბანდლების (.ipa, .xcarchive, .app) ანალიზი Tuist Bundle Insights-ის საშუალებით."
}
---
# Apple {#bundle-insights-apple}

Apple-ის ბანდლის ანალიზი მითითებით `tuist inspect bundle` არქივზე, დასაყენებელ ფაილზე ან აგებულ აპზე:

::: code-group
```bash [Analyze an .ipa]
tuist inspect bundle App.ipa
```
```bash [Analyze an .xcarchive]
tuist inspect bundle App.xcarchive
```
```bash [Analyze an app bundle]
tuist inspect bundle App.app
```
```bash [Analyze by app name]
tuist inspect bundle App --platforms ios --configuration Debug
```
<!-- -->
:::

როდესაც macOS-ზე ბილიკის ნაცვლად აპის სახელს გადასცემთ, Tuist პოულობს აგებულ `.app` Xcode-ის ბილდის პროდუქტებიდან (ითვალისწინებს `--derived-data-path` როცა დაყენებულია), ზუსტად ისევე, როგორც `tuist share` აკეთებს.

<!-- @snippet: ./_upload-result -->

## შედარება App Store Connect-თან {#app-store-connect}

Tuist ზომავს ბანდლს ზუსტად ისე, როგორც თქვენ გადასცემთ მას და არ იყენებს [აპის თინინგს](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size). მითითებული ზომები შეესაბამება **უნივერსალურ** (შეუკვეცელ) ვარიანტს — App Store Connect-ის აპის ფაილების ზომების ანგარიშში "Universal" ეტიკეტით მონიშნულ სტრიქონს — და არა თითოეული მოწყობილობის ვარიანტებს.

მოელით, რომ რიცხვები იგივე დიაპაზონში იქნება, რაც Universal სტრიქონი, მაგრამ არა იდენტური:

- **დასაყენებელი ზომა** ახლოსაა Universal ინსტალაციის ზომასთან. App Store Connect იტყობინებს ოდნავ მაღალ მნიშვნელობას, რადგან ის მოიცავს მოწყობილობაზე არსებულ დამატებით ხარჯებს, როგორიცაა ფაილური სისტემის ბლოკების განაწილება და Apple-ის საკუთარი შეფასება, რასაც ფაილის ზომის პირდაპირი გაზომვა ვერ ითვალისწინებს.
- **ჩამოტვირთვის ზომა** ნაკლებია Universal ჩამოტვირთვის ზომაზე. Apple აშიფრავს აპის ბინარულ ფაილს ატვირთვის შემდეგ, დაშიფრული მონაცემები კი ნაკლებად ეფექტურად იკუმშება, ამიტომ App Store-ის შეკუმშული ჩამოტვირთვა საბოლოოდ აღმოჩნდება უფრო დიდი, ვიდრე `.ipa` არქივი, რომელსაც Tuist ზომავს. ეს ხდება Apple-ის მხრიდან ატვირთვის შემდეგ, ამიტომ ის არ აისახება Tuist-ის რიცხვში.

App Store Connect-ში თითოეული მოწყობილობის სტრიქონები კიდევ უფრო მცირეა, რადგან აპის თინინგი შლის CPU არქიტექტურებს და რესურსების ვარიანტებს, რომლებიც კონკრეტულ მოწყობილობას არ სჭირდება. Tuist ამჟამად არ იტყობინებს თითოეული მოწყობილობის (შეკვეცილ) ზომებს.

<!-- @snippet: ./_shared -->

