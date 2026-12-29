---
{
  "title": "Xcode",
  "titleTemplate": ":title · დისტანციური ბილდები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Apple-ის პროექტის აგება და ტესტირება Tuist-ის macOS რანერებზე Linux-იდან ან Mac-იდან tuist xcodebuild --remote ბრძანებით, და აპის მიღება Preview-ის სახით ღრუბლოვან სიმულატორზე გასაშვებად."
}
---
# Xcode-ის დისტანციური ბილდები {#xcode-remote-builds}

`tuist xcodebuild build --remote` აგებს Xcode-ის სქემას თქვენი ანგარიშის Tuist macOS რანერზე, ხოლო `tuist xcodebuild test --remote` აშვებს მის ტესტებს იქ. ის გზავნის თქვენს checkout-ს ისე, როგორც არის, კომიტის გარეშე ცვლილებების ჩათვლით, ასე რომ არაფრის წინასწარ push-ის გაკეთება არ არის საჭირო. ბრძანება გადასცემს ბილდის ლოგს თქვენს ტერმინალში. როცა სქემა აგებს აპს, ის აზიარებს აპს როგორც კერძო Preview-ს, რომლის დაყენებაც ღრუბლოვან სიმულატორზე შეგიძლიათ.

დისტანციურ ბილდებს Mac არ სჭირდებათ, ამიტომ შეგიძლიათ გაუშვათ ისინი:

- **Linux მანქანებიდან და ღრუბლოვანი აგენტებიდან.** აგენტი Linux კონტეინერში ცვლის კოდს, აგებს iOS აპს და ამოწმებს მას სიმულატორზე, Mac-ის ფლობის გარეშე.
- **Mac.** ააგეთ რანერზე, როცა თქვენს მანქანას აკლია Xcode-ის ვერსია ან რესურსი, ან დატოვეთ ის თავისუფალი სხვა სამუშაოსთვის.

## მოთხოვნები {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> ანგარიშზე მინიმუმ ერთი macOS რანერის პროფილით.
- Tuist-ის პროექტი, დაკავშირებული მის GitHub რეპოზიტორიასთან. მისი სრული handle იკითხება `project`-იდან `tuist.toml`-ში ან `fullHandle`-იდან `Tuist.swift`-ში..
- რეპოზიტორიის Git checkout, Linux-ზე ან macOS-ზე.
- ანგარიშის ადმინისტრატორი, ან ანგარიშის ტოკენი `account:remote_builds:write` ან `account:runners:write` scope-ით, რომელსაც აქვს პროექტზე წვდომა. <.localized_link href="/guides/features/remote-builds#agents">აგენტებს</.localized_link> დაკავშირებულ Amp workspace-ებსა და Claude Code გარემოებში აქვთ შესაბამისი ტოკენი. ანგარიშის ყველა წევრს შეუძლია წაიკითხოს დისტანციური ბილდების დავალებები და ლოგები.

## სწრაფი დაწყება {#quick-start}

რეპოზიტორიის root-იდან, ააგეთ აპის სქემა:

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` არის ნაგულისხმევი Linux-ზე და აუცილებელი Mac-ზე, სადაც `tuist xcodebuild` მის გარეშე ლოკალურად იგება. გადაეცით `-workspace` ან `-project` ბრძანების გაშვების ადგილის მიმართ ფარდობითი გზით, როცა რეპოზიტორი ერთზე მეტს შეიცავს:

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

ბრძანება ტვირთავს კომიტს და თქვენს ცვლილებებს, აყენებს დავალებას რიგში, ბეჭდავს დავალების ლოგს მისი გაშვებისას და მთავრდება Preview-ისა და დავალების ბმულებით:

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

დააყენეთ Preview ღრუბლოვან სიმულატორზე `tuist simulator install <simulator> --preview <id>` ბრძანებით. ბრძანება წყვეტს მუშაობას არანულოვანი სტატუსით, როცა დავალება ვერ სრულდება, და კომპილატორის შეცდომები მიუთითებს ფაილებზე თქვენს ლოკალურ checkout-ში.

გაუშვით ტესტები იგივე გზით:

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

`-destination`-ის გარეშე, ტესტები ეშვება რანერის Xcode-ის პირველ ხელმისაწვდომ iPhone სიმულატორზე. შედეგები ჩნდება <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>-ში და ბრძანება ბეჭდავს ტესტების გაშვების ბმულს.

## რა ეშვება რანერზე {#what-runs}

ყოველი დისტანციური ბილდი ეშვება როგორც დავალება ახალ macOS რანერზე:

1. **Checkout.** დავალება აკეთებს checkout-ს იმ კომიტზე, რომელზეც თქვენი checkout-ია, იმ გზაზე, სადაც CI აკეთებს რეპოზიტორიის checkout-ს, და იყენებს თქვენს კომიტის გარეშე ცვლილებებს, ტრეკინგის გარეშე დარჩენილი ფაილების ჩათვლით. რანერი არასდროს აკლონავს რეპოზიტორიას: CLI ტვირთავს თავად კომიტს, ასე რომ ბილდები მუშაობს კერძო რეპოზიტორიებისთვის და კომიტებისთვის, რომლებიც მხოლოდ თქვენს მანქანაზე არსებობს.
2. **ქეშები.** დავალება ამაგრებს რეპოზიტორიის Xcode კომპილაციის ქეშს და Tuist მოდულის ქეშს, პლუს [ქეშის ტომები, რომლებსაც ჩამოთვლით](#ci-caches). ის კითხულობს მათ და არასდროს ინახავს, რადგან თქვენი ცვლილებები არ გადახილულა.
3. **Setup.** ის აშვებს თქვენს [prepare სკრიპტს](#prepare), შემდეგ `tuist install` და `tuist generate`, როცა workspace-ის ან პროექტის დირექტორია შეიცავს `Tuist.swift`, `Project.swift` ან `Workspace.swift`. `tuist` არის ვერსია, რომელსაც რეპოზიტორი აფიქსირებს mise-ით, ან რანერის საკუთარი ვერსია, როცა ის არაფერს აფიქსირებს.
4. **ბილდი.** ის აშვებს `tuist xcodebuild` თქვენი სქემით, `Debug` კონფიგურაციით, თუ არ გადაეცით `-configuration`, და ზოგადი iOS Simulator destination-ით ბილდებისთვის.
5. **Preview.** როდესაც ბილდი iOS სიმულატორის აპს ქმნის, ის მას Preview-ად აზიარებს. Preview პრივატულია და შეტყობინებებს არ აგზავნის.

დავალებას შეუძლია გაგრძელდეს 60 წუთამდე. ატვირთული წყარო იშლება ბილდიდან დაახლოებით ერთი დღის შემდეგ.

## თვალთვალი, მოწყვეტა და გაუქმება {#jobs}

დააჭირეთ Ctrl-C-ს დავალების გასაუქმებლად, სანამ ბრძანება მას მიყვება. დავალების რიგში მოსათავსებლად და დაუყოვნებლივ დასაბრუნებლად, გადაეცით `--detach`:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

შემდეგ მიყევით ან გააჩერეთ ის ნებისმიერი კომპიუტერიდან <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job` ბრძანებებით</.localized_link>.

## გამოიყენეთ დისტანციური ბილდები აგენტისგან {#agents}

მისცეთ კოდის აგენტს მსგავსი მოთხოვნა, რათა მან დააკომპილიროს თქვენი აპი და გაჩვენოთ ის სიმულატორზე:

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## კონფიგურაცია {#configuration}

დისტანციური ბილდები კონფიგურაციის გარეშეც მუშაობს. რეპოზიტორიის ძირით `tuist.toml`-ს შეუძლია მიუთითოს Xcode-ის ვერსია, მოამზადოს runner და მიამაგროს CI ქეშები. CLI ამ ფაილს ბილდთან ერთად აგზავნის, ამიტომ ცვლილებები ძალაში შედის კომიტამდე.

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| გასაღები | აღწერა |
| --- | --- |
| `[sandbox.macos] xcode` | Xcode-ის ვერსია, მაგალითად `"26.3"` |
| `[sandbox.macos] os` | macOS-ის რელიზი, მაგალითად `"macos-26"` |
| `[remote.macos] prepare` | სკრიპტი, რომელიც [ამზადებს runner-ს](#prepare) |
| `[[remote.macos.caches]]` | [CI ქეშები](#ci-caches) მისამაგრებლად |

ბილდი ეშვება ანგარიშის პირველ macOS runner პროფილზე, სახელით, მითითებული Xcode-ისა და macOS-ის რელიზით, ან მის პირველ პროფილზე, თუ ფაილი არცერთს არ მიუთითებს. `prepare`-ის ნაგულისხმები მნიშვნელობაა `[sandbox.macos] boot`, რომელიც ასევე ამზადებს <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link>-ს.

### runner-ის მომზადება {#prepare}

prepare სკრიპტი აყენებს ყველაფერს, რაც ბილდს სჭირდება Xcode-ისა და Tuist-ის გარდა, როგორიცაა რეპოზიტორიის mise ხელსაწყოები, Ruby gems, CocoaPods ან კოდის გენერატორი. ის ეშვება ქეშების მიმაგრების შემდეგ, `PATH`-ზე mise-ის shims-ით, ამიტომ ხელსაწყოები, რომლებსაც `mise install` აყენებს, ასევე ხელმისაწვდომია მის შემდგომ ნაბიჯებში:

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

მიუთითეთ მისი გზა რეპოზიტორიის ძირის მიმართ და გახადეთ ის შესრულებადი (`chmod +x`). წარუმატებელი სკრიპტი ბილდსაც აჩერებს.

### CI ქეშების ხელახლა გამოყენება {#ci-caches}

Xcode-ის კომპილაციის ქეში და Tuist-ის მოდულის ქეში ყოველთვის მიმაგრებულია. Tuist Runners-ზე თქვენი CI-ის მიერ შენახული სხვა ქეშების ხელახლა გამოსაყენებლად, ჩამოთვალეთ იგივე გასაღებები, რომლებსაც თქვენი CI-ის <.localized_link href="/guides/features/runners/cache-volumes">cache volume</.localized_link> ნაბიჯები იყენებს, თითოეულის მიერ შენახული გზებით: 16-მდე ქეში, თითოეული 8-მდე გზით. გზები ფარდობითია რეპოზიტორიის ძირის მიმართ ან იწყება `~/`-ით. გასაღებები არ შეიძლება იწყებოდეს `tuist-`-ით, რასაც Tuist-ის საკუთარი ქეშები იყენებენ. `size` იღებს მნიშვნელობას, როგორიცაა `"20gb"` ან `"500mb"`.

როდესაც თქვენი CI აყენებს დამოკიდებულებებს <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link>-ით, მიუთითეთ გასაღები, რომელსაც ის იყენებს პაკეტის `.build` დირექტორიით როგორც გზით, და დისტანციური ბილდები პაკეტებს მისგან ისევე დააყენებს, როგორც CI. გასაღებია `install-v1-<job>`, რასაც მოსდევს პაკეტის დირექტორია, თუ ის არ არის რეპოზიტორიის ძირი, გარდა იმ შემთხვევისა, როცა ნაბიჯი აყენებს `cache-key`-ს:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

დისტანციური ბილდი კითხულობს cache volume-ს და არასდროს ინახავს მას, ამიტომ მხოლოდ CI-ის ბილდები რეპოზიტორიის ბრენჩებისა და pull request-ებისთვის ათბობენ მას. ქეშის პრობლემა არასდროს აჩერებს ბილდს: დავალება იწერს გაფრთხილებას და ბილდს ქეშის გარეშე აკეთებს.

> [!NOTE]
> macOS 27-ზე runner-ები ჯერ არ მიამაგრებს cache volume-ებს, ამიტომ ბილდები იქ ქეშების გარეშე იწყება. მათ გამოსაყენებლად მიუთითეთ Xcode, რომელიც ეშვება macOS 26-ზე `[sandbox.macos]`-ით.

### ბილდის საიდუმლოები {#secrets}

პირად Swift პაკეტებსა და CocoaPods რეპოზიტორიებს სჭირდებათ ავტორიზაციის მონაცემები. შეინახეთ ისინი ანგარიშის <.localized_link href="/guides/features/remote-builds#secrets">საიდუმლოებებში</.localized_link>, რათა პროექტის დაშორებულმა ბილდებმა შეძლონ მათი გამოყენება. ბილდი მათ იღებს გარემოს ცვლადების სახით, რომლების წაკითხვაც მომზადების სკრიპტს შეუძლია, მაგალითად, Git-ისთვის პირად პაკეტებზე წვდომის მისაცემად:

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## ბრძანების ცნობარი {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| პარამეტრი | აღწერა |
| --- | --- |
| `-scheme` | ბილდის ან ტესტის სქემა. სავალდებულოა. |
| `-workspace`, `-project` | სამუშაო სივრცე ან პროექტი, მიმდინარე დირექტორიის მიმართ. |
| `-configuration` | ბილდის კონფიგურაცია. ნაგულისხმევია `Debug`. |
| `-destination` | დანიშნულება. ნაგულისხმევია iOS Simulator. |
| `-only-testing` | გასაშვები ტესტები, განმეორებადი. მხოლოდ ტესტები. |
| `--remote` | ბილდი Tuist-ის runner-ებზე. ნაგულისხმევი Linux-ზე. |
| `--detach` | დავალების რიგში ჩაყენება და დაბრუნება მისი თანხლების გარეშე. |
| `--no-preview` | არ გააზიაროთ აპი Preview-ის სახით. |
| `--path` | დირექტორია `tuist.toml`-ით. ნაგულისხმევია მიმდინარე. |

ბილდების ნაგულისხმევია `generic/platform=iOS Simulator`, ხოლო ტესტებისთვის პირველი ხელმისაწვდომი iPhone სიმულატორი. სხვა `xcodebuild` პარამეტრები ჯერ არ არის მხარდაჭერილი და ბრძანება ჩერდება შეცდომით, რომელიც მათ ასახელებს.
