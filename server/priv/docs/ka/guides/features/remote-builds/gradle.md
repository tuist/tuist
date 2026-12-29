---
{
  "title": "Gradle",
  "titleTemplate": ":title · დისტანციური ბილდები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაუშვით Android პროექტის Gradle ამოცანები Tuist-ის Linux რანერებზე ბრძანებით tuist gradle --remote და მიიღეთ APK როგორც პრევიუ."
}
---
# Gradle-ის დისტანციური ბილდები {#gradle-remote-builds}

`tuist gradle <tasks> --remote` უშვებს თქვენი პროექტის Gradle wrapper-ს თქვენს მიერ გადაცემული ამოცანებით თქვენი ანგარიშის რომელიმე Tuist Linux რანერზე, რომლებიც Android SDK-ს შეიცავს. ის თქვენს checkout-ს ისე გაგზავნის, როგორც არის, გადაუცემელი ცვლილებების ჩათვლით, ასე რომ არაფრის push-ვა არ არის საჭირო. ბრძანება Gradle-ის გამოტანას თქვენს ტერმინალში გადმოსცემს. როცა ბილდი APK-ს დაწერს, ის APK-ს გააზიარებს როგორც პრივატულ პრევიუს, რომლის დაყენებაც Android ტელეფონზე შეგიძლიათ.

## მოთხოვნები {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> ანგარიშზე მინიმუმ ერთი Linux რანერის პროფილით.
- Tuist პროექტი, დაკავშირებული მის GitHub რეპოზიტორიასთან. მისი სრული სახელი იკითხება `project` ველიდან `tuist.toml` ფაილში.
- რეპოზიტორიის Git checkout Gradle wrapper-ით (`gradlew`), Linux ან macOS სისტემაზე.
- ანგარიშის ადმინისტრატორი, ან ანგარიშის ტოკენი `account:remote_builds:write` ან `account:runners:write` scope-ით, რომელსაც აქვს პროექტზე წვდომა. <.localized_link href="/guides/features/remote-builds#agents">აგენტებს</.localized_link> დაკავშირებულ Amp სამუშაო სივრცეებსა და Claude Code გარემოებში ის გააჩნიათ.

## სწრაფი დაწყება {#quick-start}

Gradle wrapper-ის შემცველი დირექტორიიდან, ან მის ქვემოთ მდებარე ნებისმიერი დირექტორიიდან, გადაეცით გასაშვები ამოცანები:

```bash
tuist gradle :app:assembleDebug --remote
```

```text
✔ Sent 06daaaa0c5 (4.1 MB) and 2 changed files (612 bytes)
✔ Queued job 4000000000000091
Running gradle :app:assembleDebug on Tuist Runners
Applied the local changes (2 files)
Tuist cache volume attached (warm=true)
openjdk version "17.0.13" 2024-10-15
...
BUILD SUCCESSFUL in 41s
Sharing app-debug.apk as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000091/jobs/4000000000000091
```

ყოველი არგუმენტი wrapper-ს გადაეცემა ზუსტად ისე, როგორც თქვენ ჩაბეჭდეთ, ასე რომ ტესტები და სხვა ამოცანები იგივე გზით ეშვება:

```bash
tuist gradle :app:testDebugUnitTest --remote
tuist gradle :app:lintDebug -Pci=true --info --remote
```

`--remote` აუცილებელია: ლოკალურად ბილდისთვის გაუშვით `./gradlew`. ბრძანება ასრულებს მუშაობას არანულოვანი სტატუსით, როცა ჯობი ვერ სრულდება წარმატებით, და Gradle-ის გამოტანაში მითითებული ბილიკები თქვენს ლოკალურ checkout-ზე მიუთითებს.

## რა ეშვება რანერზე {#what-runs}

1. **Checkout.** ჯობი აკეთებს იმავე კომიტის checkout-ს, რომელზეც თქვენი checkout-ია და გადააქვს თქვენი გადაუცემელი ცვლილებები, გადაუკვალო ფაილების ჩათვლით. რანერი რეპოზიტორიას არასდროს კლონავს.
2. **ქეშები.** ჯობი ამაგრებს Gradle ქეშებსა და wrapper დისტრიბუტივებს, რომლებსაც თქვენი CI ინახავს `tuist-gradle` <.localized_link href="/guides/features/runners/cache-volumes">ქეშის მოცულობაში</.localized_link>, პლუს [ჩამოთვლილს](#configuration). ის კითხულობს მათ და არასდროს ინახავს. როცა პროექტი იყენებს <.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle პლაგინს</.localized_link>, Gradle ასევე კითხულობს მის დისტანციური ბილდის ქეშს.
3. **JDK.** ის აყენებს Temurin JDK 17-ს ან თქვენს მიერ მითითებულ ვერსიას, გარდა იმ შემთხვევისა, როცა runner image-ს უკვე აქვს JDK და თქვენ არ აფიქსირებთ ვერსიას. Tuist აფიქსირებს თითოეული ვერსიის ზუსტ რელიზს და გაშლის წინ ამოწმებს მის checksum-ს.
4. **მოწყობა.** ის უშვებს თქვენს მოსამზადებელ სკრიპტს, თუ არსებობს.
5. **ბილდი.** ის უშვებს `./gradlew`-ს თქვენი არგუმენტებით wrapper-ის იმ დირექტორიაში, რომელიც ყველაზე ახლოსა იმ ადგილთან, სადაც ბრძანება გაუშვით. Tuist Gradle პლაგინით, ბილდი და მისი ტესტები ჩნდება <.localized_link href="/guides/features/build-insights/gradle">Build Insights</.localized_link>-ში და <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>-ში.
6. **პრევიუ.** როცა ბილდი დაწერს ზუსტად ერთ ხელმოწერილ APK-ს, მაგალითად `app-debug.apk`-ს, ის გააზიარებს APK-ს როგორც პრივატულ პრევიუს, რომელიც შეტყობინებებს არ აგზავნის. სატესტო და ხელმოუწერელი APK-ები არ ითვლება. როცა რამდენიმეს დაწერს, მაგალითად თითო თითოეული flavor-ისთვის, დაბილდეთ ერთი ვარიანტი პრევიუს მისაღებად.

ჯობს შეუძლია გაეშვას 60 წუთამდე. Android App Bundles (`.aab`) არ გაზიარდება და ჯერჯერობით არც ერთი ღრუბლოვანი Android მოწყობილობა არ უშვებს პრევიუს.

## კონფიგურაცია {#configuration}

დისტანციური Gradle ბილდები მუშაობს კონფიგურაციის გარეშე. რეპოზიტორიის ძირით `tuist.toml`-ს შეუძლია აირჩიოს რანერის პროფილი და JDK, მოამზადოს რანერი და მიამაგროს მეტი CI ქეში:

```toml
project = "acme/app"

[remote.linux]
profile = "linux-large"
java = "21"
prepare = "scripts/prepare-remote-build"

[[remote.linux.caches]]
key = "npm"
paths = ["~/.npm"]
```

| გასაღები | აღწერა |
| --- | --- |
| `[remote.linux] profile` | Linux რანერის პროფილი ბილდისთვის |
| `[remote.linux] java` | Temurin JDK-ის ძირითადი ვერსია: `"8"`, `"11"` ან `"16"`-დან `"27"`-მდე. ნაგულისხმევი მნიშვნელობაა `"17"`, როცა runner image-ს არ აქვს JDK |
| `[remote.linux] prepare` | სკრიპტი, რეპოზიტორიის ძირის მიმართ, რომელიც ეშვება Gradle-მდე |
| `[[remote.linux.caches]]` | CI ქეშები მისამაგრებლად, როგორც <.localized_link href="/guides/features/remote-builds/xcode#ci-caches">Xcode-ის დისტანციურ ბილდებში</.localized_link> |

`profile`-ის გარეშე, ბილდი ანგარიშის პირველ Linux პროფილზე გაეშვება სახელის მიხედვით, რომელიც იყენებს Tuist-ის იმიჯს Android SDK-ით. `prepare`-ის ნაგულისხმები მნიშვნელობაა `[sandbox.linux] boot`. პროექტის დაშორებული ბილდებისთვის გამოყენებული <.localized_link href="/guides/features/remote-builds#secrets">ანგარიშის საიდუმლოებები</.localized_link> გადაიცემა გარემოს ცვლადების სახით, მაგალითად, კერძო Maven რეპოზიტორიის წასაკითხად.

## ბრძანებების ცნობარი {#reference}

```bash
tuist gradle <tasks and options> --remote [--detach] [--no-preview] [--path <directory>]
```

| პარამეტრი | აღწერა |
| --- | --- |
| `--remote` | გაუშვით ბილდი Tuist-ის რანერებზე. სავალდებულოა. |
| `--detach` | ჩააყენეთ დავალება რიგში და დაბრუნდით მისი თვალთვალის გარეშე. |
| `--no-preview` | არ გააზიაროთ APK, როგორც Preview. |
| `--path` | დირექტორია `tuist.toml`-ით და რაპერით. ნაგულისხმევად მიმდინარე დირექტორიაა. |
