---
{
  "title": "უწყვეტი ინტეგრაცია",
  "titleTemplate": ":title · Swift · პაკეტების რეესტრები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ, როგორ გამოიყენოთ Tuist Registry უწყვეტ ინტეგრაციაში."
}
---
# უწყვეტი ინტეგრაცია (CI) {#continuous-integration-ci}

რეესტრი CI გარემოში დამატებითი ავთენტიფიკაციის მორგების გარეშე მზად არის გამოსაყენებლად. ნაგულისხმევად, არაავთენტიფიცირებული მოთხოვნების სიხშირე შეზღუდულია **1,000 მოთხოვნით წუთში** IP მისამართზე.

თუ გჭირდებათ უფრო მაღალი ლიმიტი, **20,000 მოთხოვნა წუთში**, ავთენტიფიკაცია შეგიძლიათ გაიაროთ `tuist registry login` ბრძანების შესრულებით. ამისთვის საჭიროა გარემოს ცვლადის `TUIST_TOKEN` მითითება. ანგარიშის ტოკენის შექმნა შეგიძლიათ <.localized_link href="/guides/server/authentication#account-tokens">ავთენტიფიკაციის სახელმძღვანელოს</.localized_link> მიყოლით.

> [!NOTE]
> ქვემოთ მოცემული Keychain-ის მორგება საჭიროა მხოლოდ მაშინ, თუ `tuist registry login`-ს იყენებთ სიხშირის უფრო მაღალი ლიმიტების მისაღებად. უმეტეს შემთხვევაში, ნაგულისხმევი, არაავთენტიფიცირებული ლიმიტი საკმარისია და შეგიძლიათ ეს სრულად გამოტოვოთ.
>
> დამატებით, ახალი, წინასწარ განბლოკილი Keychain-ის შექმნა საჭიროა მხოლოდ პაკეტების Xcode-ში ინტეგრაციის გამოყენებისას.


ვინაიდან `tuist registry login` ავტენტიფიკაციის მონაცემებს Keychain-ში ინახავს, დარწმუნდით, რომ Keychain-ს აქვს წვდომა CI გარემოში. გაითვალისწინეთ, რომ ზოგიერთი CI პროვაიდერი ან ავტომატიზაციის ინსტრუმენტი, როგორიცაა [Fastlane](https://fastlane.tools/) უკვე ქმნის დროებით Keychain-ს ან გთავაზობთ მისი შექმნის ჩაშენებულ გზას. თუმცა, თქვენ ასევე შეგიძლიათ შექმნათ იგი, თუ დაამატებთ სპეციალურ ბიჯს შემდეგი კოდით:
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

დარწმუნდით, რომ თქვენი ნაგულისხმევი Keychain შექმნილი და განბლოკილია _სანამ_ გაუშვებთ `tuist registry login`-ს.

## ინკრემენტული რეზოლუცია გარემოებს შორის {#incremental-resolution-across-environments}

სუფთა/ცივი რეზოლუცია ჩვენს რეესტრთან ოდნავ უფრო სწრაფია და კიდევ უფრო დიდ გაუმჯობესებას მიაღწევთ, თუ რეზოლვილ დამოკიდებულებებს შეინახავთ CI ბილდებს შორის. გაითვალისწინეთ, რომ რეესტრის წყალობით, დირექტორიის ზომა, რომლის შენახვაც და აღდგენაც გჭირდებათ, გაცილებით მცირეა, ვიდრე რეესტრის გარეშე, რაც მნიშვნელოვნად ნაკლებ დროს მოითხოვს.
Xcode-ის პაკეტების ნაგულისხმევი ინტეგრაციის გამოყენებისას დამოკიდებულებების ქეშში მოსათავსებლად, საუკეთესო გზაა მიუთითოთ მორგებული `clonedSourcePackagesDirPath` `xcodebuild`-ის საშუალებით დამოკიდებულებების რეზოლვისას. ეს შეგიძლიათ გააკეთოთ `Tuist.swift` ფაილში შემდეგი კოდის დამატებით:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            additionalPackageResolutionArguments: ["-clonedSourcePackagesDirPath", ".build"]
        )
    )
)
```

დამატებით, დაგჭირდებათ `Package.resolved` ფაილის მისამართის პოვნა. მისამართის აღება შეგიძლიათ `ls **/Package.resolved` ბრძანების გაშვებით. მისამართი უნდა გამოიყურებოდეს დაახლოებით ასე: `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

Swift პაკეტებისა და XcodeProj-ზე დაფუძნებული ინტეგრაციისთვის, შეგვიძლია გამოვიყენოთ ნაგულისხმევი `.build` დირექტორია, რომელიც მდებარეობს ან პროექტის ძირში, ან `Tuist` დირექტორიაში. პაიპლაინის მორგებისას დარწმუნდით, რომ მისამართი სწორია.

აი, GitHub Actions-ის სამუშაო ნაკადის მაგალითი, რომელიც გამოიყენება დამოკიდებულებების რეზოლვისა და ქეშირებისთვის Xcode-ის პაკეტების ნაგულისხმევი ინტეგრაციის გამოყენებისას:
```yaml
- name: Restore cache
  id: cache-restore
  uses: actions/cache/restore@v4
  with:
    path: .build
    key: ${{ runner.os }}-${{ hashFiles('App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}
- name: Resolve dependencies
  if: steps.cache-restore.outputs.cache-hit != 'true'
  run: xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath .build
- name: Save cache
  id: cache-save
  uses: actions/cache/save@v4
  with:
    path: .build
    key: ${{ steps.cache-restore.outputs.cache-primary-key }}
```
