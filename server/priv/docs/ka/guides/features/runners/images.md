---
{
  "title": "იმიჯები",
  "titleTemplate": ":title · რანერები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "რა არის წინასწარ დაინსტალირებული Tuist რანერებზე: macOS იმიჯები Xcode-ით, სიმულატორებითა და Metal ინსტრუმენტებით, და Ubuntu იმიჯები Docker-ითა და Android SDK-ით."
}
---
# იმიჯები {#images}

Tuist რანერის ყოველი დავალება იწყება ახალ ვირტუალურ მანქანაში, რომელიც ჩაიტვირთება რანერის იმიჯიდან. თქვენი <.localized_link href="/guides/features/runners/profiles">პროფილი</.localized_link> ირჩევს იმიჯს: პლატფორმას, Xcode-ის ვერსიას macOS-ზე და Ubuntu-ის რელიზს Linux-ზე. ვირტუალური მანქანა თავიდან იშლება დავალების დასრულებისას, ამიტომ ყველაფერი, რასაც დავალება დააინსტალირებს, ქრება შემდეგისთვის.

იმიჯები მიყვება GitHub-ის ჰოსტინგზე მყოფ რანერებს იმ ასპექტებში, რომლებიც მნიშვნელოვანია სამუშაო პროცესებისთვის: იგივე მომხმარებლის, საწყისი და სამუშაო სივრცის ბილიკები, `ImageOS`, პაროლის გარეშე `sudo` და ინსტრუმენტები, რომლებსაც მოსალოდნელია iOS, macOS და Linux-ის სამუშაო პროცესების უმეტესობა. ისინი განზრახ უფრო მცირეა, ვიდრე GitHub-ის, ამიტომ განსხვავებები ჩამოთვლილია თითოეული პლატფორმისთვის ქვემოთ.

## იმიჯის არჩევა {#choosing-an-image}

- **Xcode, Apple SDK-ები ან სიმულატორები:** macOS-ის პროფილი, მიმაგრებული Xcode-ის ვერსიაზე, რომლითაც თქვენი პროექტი კომპილირდება.
- **Docker, Android-ის ბილდები და ემულატორები, ან სხვა Linux-ის ინსტრუმენტები:** Linux-ის პროფილი Ubuntu 24.04-ზე.
- **დამოკიდებულება, რომელსაც ჯერ არ აქვს Ubuntu 24.04-ის მხარდაჭერა:** Linux-ის პროფილი Ubuntu 22.04-ზე.
- **თქვენი საკუთარი Linux-ის ხელსაწყოთა ნაკრები წინასწარ დაინსტალირებული:** Linux-ის პროფილი <.localized_link href="/guides/features/runners/custom-images">მორგებულ image-ზე</.localized_link> (ადრეული წვდომა).

macOS-ზე თქვენ ირჩევთ Xcode-ს და არა იმიჯს: Xcode-ის ყოველი ვერსია არის თავისი იმიჯი, და პროფილი, მიმაგრებული `26.4.1`-ზე, ყოველთვის გაეშვება იმიჯზე, რომელიც აგებულია Xcode 26.4.1-ით. ორი Xcode-ის ვერსიის გასაშვებად, შექმენით პროფილი თითოეულისთვის.

## macOS {#macos}

macOS-ის რანერები არის Apple silicon (arm64) ვირტუალური მანქანები, რომლებზეც გაშვებულია **macOS 26 Tahoe** ან **macOS 27 Golden Gate**, რაზეც არ უნდა იყოს მითითებული პროფილის **ოპერაციული სისტემა** სახელები. ახალ პროფილებს, მათ შორის `macos` პროფილს, რომელსაც ყოველი ახალი ანგარიში იღებს, ნაგულისხმევად აქვს Golden Gate. პროფილები, რომლებიც შეიქმნა არჩევანის არსებობამდე, გაშვებულია Tahoe-ზე. Xcode-ის ყოველი ვერსია ცალკე იქმნება macOS-ის თითოეული რელიზისთვის, ამიტომ Xcode-ის ვერსიები, რომლის პროფილსაც შეუძლია აირჩიოს, დამოკიდებულია მის ოპერაციულ სისტემაზე. რანერის სახელი შეიცავს macOS-ის ზუსტ ვერსიას, მაგალითად `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`, და ჩნდება დავალების **დავაების მომზადება** ბიჯში.

### Xcode {#xcode}

ყოველი იმიჯი შეიცავს **ზუსტად ერთ Xcode-ს**, რომელიც არის არჩეული `xcode-select`-ით, ამიტომ `xcodebuild` და `xcrun` მას გამოიყენებენ მომზადების ბიჯის გარეშე. ეს არის მთავარი განსხვავება GitHub-ის ჰოსტინგზე მყოფი იმიჯებისგან, რომლებიც შეიცავს Xcode-ის რამდენიმე ვერსიას დავალების დროს გადასართავად. ხელმისაწვდომი ვერსიები:

{{runner_macos_xcode_versions}}

macOS-ის თითოეული ვერსია Xcode-ის ამ ვერსიებს გთავაზობთ. <.localized_link href="/guides/features/sandboxes#xcode">macOS-ის სენდბოქსები</.localized_link> იგივე იმიჯებს გთავაზობთ, იგივე ნაგულისხმევი პარამეტრებით:

{{runner_macos_releases_table}}

- **ბილიკი.** Xcode არის `/Applications/Xcode_<version>.app`-ში. პაჩის კომპონენტის მქონე ვერსიისთვის, `/Applications/Xcode_<major>.<minor>.app` მიუთითებს იგივე ბანდლზე, ამიტომ `Xcode_26.4.app` რეზოლვდება `Xcode_26.4.1.app`-ზე. სამუშაო პროცესები, რომლებიც აფიქსირებენ GitHub-ის სტილის ბილიკს ან იძახებენ `xcode-select -s`-ს მისით, აგრძელებენ მუშაობას.
- **სიმულატორები.** iOS, tvOS, watchOS და visionOS სიმულატორების რანტაიმები, რომლებიც მოყვება იმ Xcode-ს, ჩამოტვირთულია იმიჯში, ამიტომ პირველ `xcodebuild test`-ს არ უწევს მათი გამოთხოვა.
- **Metal ინსტრუმენტები.** Xcode 26-ის შემდეგ, Metal კომპილერი არ მოყვება Xcode-ს და უნდა ჩამოიტვირთოს ცალკე. ყოველი იმიჯი შეიცავს Metal-ის ინსტრუმენტების ნაკრებს, რომელიც შეესაბამება მის Xcode-ს, დაინსტალირებული იმ მომხმარებლისთვის, რომლის სახელითაც დავალებები გაშვებულია, ამიტომ `xcrun metal` და `.metal` წყაროების მქონე პროექტები კომპილირდება `xcodebuild -downloadComponent MetalToolchain`-ის გაშვების გარეშე.
- **ბეტა და რელიზის კანდიდატები.** წინასწარი რელიზის პროფილები (მაგალითად, `27.3-rc`) ადევნებს თვალყურს ამ რელიზის უახლეს ბეტა ვერსიას ან რელიზის კანდიდატს. როდესაც Apple ახალ ვერსიას გამოუშვებს, იმიჯი თავიდან იქმნება და პროფილი მასზე გადადის თქვენი მხრიდან ცვლილებების გარეშე. თითოეული რელიზი ერთდროულად მხოლოდ ერთ წინასწარ ვერსიას ითვალისწინებს: როგორც კი მისი რელიზის კანდიდატი გამოვა, ბეტა ვერსიაზე არსებული პროფილები გადაერთვება რელიზის კანდიდატზე.

### წინასწარ ჩატვირთული სიმულატორები {#pre-booted-simulators}

სიმულატორები, რომლებსაც დავალებები იყენებენ, უმეტესად ჩატვირთული იყო ერთხელ და გამორთული, როცა იმიჯი იქმნებოდა, ამიტომ თქვენს დავალებაში ერთ-ერთის ჩატვირთვა აცდენს ერთჯერად მომზადებას, რომელსაც ახალი სიმულატორი აკეთებს პირველი ჩატვირთვისას. ისინი იწყებენ გამორთულები, როგორც ყველა სხვა სიმულატორი და არ იყენებენ CPU-ს ან მეხსიერებას, სანამ თქვენი დავალება არ ჩატვირთავს მათ. სიმულატორი, რომელსაც თქვენი დავალება თავად ქმნის, მაგალითად `xcrun simctl create`-ით, მაინც აკეთებს ამ მომზადებას პირველი ჩატვირთვისას.

{{runner_macos_prebooted_simulators}}

### წინასწარ დაინსტალირებული პროგრამები {#macos-software}

- **Apple-ის ინსტრუმენტები:** Xcode (თითოეულ image-ზე), სიმულატორის რანტაიმები, Metal toolchain, `xcodes`, `xcbeautify`
- **Swift-ისა და iOS-ის ინსტრუმენტები:** SwiftLint, SwiftFormat, SwiftGen, LicensePlist, Mint, Carthage, CocoaPods, fastlane
- **მოწყობილობები:** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **ენები და რანტაიმები:** Ruby `rbenv`-ის მეშვეობით (2.7 და ორი უახლესი 3.x რელიზი, უახლესი ნაგულისხმევად) Bundler-თან ერთად, Node.js 24 npm, Yarn და pnpm-ით, Go, Java 21 (Temurin, დაყენებული როგორც `JAVA_HOME`)
- **პაკეტებისა და ვერსიების მენეჯერები:** Homebrew, mise
- **ვერსიის კონტროლი:** Git, Git LFS, Git Credential Manager, GitHub CLI (`gh`)
- **უტილიტები:** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`, CMake, GCC, AWS CLI
- **CI აგენტები:** GitHub Actions runner, Buildkite agent, Bitrise agent და CLI, GitLab job executor
- **სხვა:** Rosetta 2, `safaridriver` ჩართულია

ინსტრუმენტების ვერსიები მიიღება Homebrew-დან image-ის აგებისას და image-ები რეგულარულად თავიდან იქმნება. runner-ზე ზუსტი ვერსიის სანახავად, დაბეჭდეთ ის ნაბიჯში, მაგალითად `swiftlint version` ან `xcodebuild -version`.

### გარემო {#macos-environment}

- **მომხმარებელი და გზები.** ჯობები გაშვებულია `runner`-ის სახელით, საწყისი გზით `/Users/runner` და სამუშაო სივრცით `/Users/runner/work`, იგივე გზებით, რაც GitHub-ის ჰოსტინგზე არსებულ runner-ებს, ასე რომ მათზე მიბმული actions-ები მუშაობს.
- **`sudo`.** პაროლის გარეშე. VM ეკუთვნის მხოლოდ თქვენს ჯობს.
- **Homebrew.** პრეფიქსი (`/opt/homebrew`) `runner`-ის საკუთრებაა, ასე რომ `brew install <formula>` მუშაობს `sudo`-ის გარეშე. `HOMEBREW_NO_AUTO_UPDATE` დაყენებულია.
- **Shell.** ნაბიჯები გაშვებულია login shell-ში, ამიტომ Homebrew, `rbenv` და Node.js `PATH`-ზეა. `LANG` არის `en_US.UTF-8`.
- **`ImageOS`** არის `macos26`, ისევე როგორც GitHub-ის ჰოსტინგზე არსებულ runner-ებზე, setup actions-ებისთვის, რომლებიც ამის მიხედვით ირჩევენ წინასწარ აგებულ ბინარებს.
- **სერტიფიკატები.** Apple-ის WWDR (G3) და Developer ID (G2) შუალედური სერტიფიკატები სისტემურ ნდობის საცავშია ხელმოწერისა და ნოტარიზაციისთვის.
- **კონფიდენციალურობის ნებართვები.** ორი macOS-ის კონფიდენციალურობის ნებართვა წინასწარ არის მინიჭებული, ისევე როგორც GitHub-ის ჰოსტინგზე არსებულ image-ებზე: Finder-ის სკრიპტინგი Apple Events-ის მეშვეობით, რაც `create-dmg`-სა და `osascript`-ს სჭირდებათ, და iOS სიმულატორის წვდომა მიკროფონზე, რაც UI ტესტებში აუდიოს ჩამწერ აპლიკაციებს სჭირდებათ. სიმულატორის შიგნით არსებული ნებართვები, როგორიცაა `simctl privacy`, რჩება თქვენი ჯობის პასუხისმგებლობად.
- **დისკი.** თითოეული ჯობი იწყება მინიმუმ 100 გბ თავისუფალი დისკის სივრცით.

### არ არის ჩართული {#macos-not-included}

- **Tuist CLI.** დააინსტალირეთ ის ჯობში, მაგალითად mise-ის მეშვეობით, რათა თქვენმა პროექტმა აკონტროლოს ვერსია.
- **Xcode-ის სხვა ვერსიები.** გამოიყენეთ პროფილი თითოეული Xcode-ის ვერსიისთვის `xcode-select`-ის ნაცვლად.
- **Docker.** macOS რანერებს არ აქვთ Docker-ის დემონი. გამოიყენეთ Linux-ის პროფილი; იხილეთ <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>.
- **macOS-ზე GitHub-ის მიერ მოყოლილი Toolchain-ები** რომლებიც iOS-ის ბილდებს იშვიათად სჭირდებათ, როგორიცაა Java-ს სხვა ვერსიები, Android SDK, .NET, Rust, Python-ის ვერსიები ან ბრაუზერები. დააინსტალირეთ ისინი სტეპში Homebrew-ით, mise-ით ან setup action-ით.

## Linux {#linux}

Linux რანერები არის x86_64 (amd64) ვირტუალური მანქანები **Ubuntu 24.04** ან **Ubuntu 22.04**, რომელსაც პროფილი ირჩევს. იხილეთ <.localized_link href="/guides/features/runners/profiles#linux">Profiles</.localized_link> რელიზის ასარჩევად.

### წინასწარ დაინსტალირებული პროგრამები {#linux-software}

- **Build toolchain:** `build-essential` (GCC, G++, make), autoconf, automake, libtool, `pkg-config`, CMake, Ninja, m4, bison, flex, gettext
- **Development headers:** OpenSSL, libffi, zlib, bzip2, readline, SQLite, ncurses, libxml2, libxslt, libyaml, libcurl, uuid
- **Java:** OpenJDK 21 (headless), `JAVA_HOME` და `JAVA_HOME_21_X64` ცვლადებით, ისევე როგორც GitHub-ის Ubuntu-ის იმიჯზე
- **Python:** Python 3 `pip` და `venv` პაკეტებით (Ubuntu-ის რელიზის ვერსია); `pip` აყენებს სისტემურ Python-ში `--break-system-packages` ფლაგის გარეშე, ისევე როგორც GitHub-ის Ubuntu-ის იმიჯზე
- **კონტეინერები:** Docker CLI Buildx-ით და Compose-ით; დემონი ჯობთან ერთად გაეშვება (იხილეთ <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>)
- **Kubernetes:** `kubectl`, Helm
- **Android:** Android SDK `/usr/local/lib/android/sdk`-ში command-line tools, platform-tools და API 34-დან ზემოთ ყველა platform და build-tools რელიზით, მიღებული ლიცენზიებით
- **ვერსიის კონტროლი:** Git, Git LFS, OpenSSH client, GitHub CLI (`gh`)
- **მონაცემთა ბაზების კლიენტები:** PostgreSQL, MariaDB, Redis (`redis-cli`), SQLite
- **არქივები:** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **უტილიტები:** `curl`, `wget`, `jq`, ripgrep, `fd`, `tree`, `less`, `vim`, HTTPie, `netcat`, `dig`, `ip`, `ping`, `file`
- **CI აგენტები:** GitHub Actions runner, Buildkite agent, Bitrise agent და CLI, GitLab job executor

### გარემო {#linux-environment}

- **მომხმარებელი და გზები.** ჯობები გაეშვება `runner`-ის (UID 1000) სახელით, home-ით `/home/runner`, `docker` ჯგუფში, პაროლის გარეშე `sudo`-ით.
- **`ImageOS`** არის `ubuntu24` ან `ubuntu22`, რაც შეესაბამება GitHub-ის ჰოსტინგზე მყოფ რანერებს.
- **Android.** `ANDROID_HOME` და `ANDROID_SDK_ROOT` მიუთითებს SDK-ზე. ემულატორი წინასწარ არ არის დაყენებული; იხილეთ <.localized_link href="/guides/features/runners/android-emulators">Android-ის ემულატორები</.localized_link>.
- **ლოკალი.** `LANG` და `LC_ALL` არის `C.UTF-8`, ხოლო `DEBIAN_FRONTEND` არის `noninteractive`, ამიტომ `sudo apt-get install` არ ითხოვს შეყვანას.

### არ არის ჩართული {#linux-not-included}

Linux-ის იმიჯი ფოკუსირებულია ბილდის საბაზისო კომპონენტებზე და არა ყველა ენის ინსტრუმენტარიაზე, რომელსაც GitHub წინასწარ აყენებს. დააინსტალირეთ თქვენი ჯობისთვის საჭირო ინსტრუმენტები ჩვეულებრივი setup action-ების (`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`), mise-ის ან `apt-get`-ის გამოყენებით:

- **სხვა ენების გარემოები** როგორიცაა Java-ს სხვა ვერსიები, Node.js, Go, Ruby, .NET და Rust.
- **Android NDK.** დააინსტალირეთ საჭირო ვერსია `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"`-ის გამოყენებით. `ANDROID_NDK_HOME` ცარიელი რჩება, რათა ბილდი ნათლად შეწყდეს შეცდომით, ნაცვლად იმისა, რომ მიუთითოს არარსებულ NDK-ზე.
- **ბრაუზერები** და ღრუბლოვანი CLIs, `kubectl`, Helm და `gh`-ის გარდა.

იმისთვის, რომ ინსტრუმენტარი ჯობებს შორის შეინახოთ და ყოველ ჯერზე არ დააინსტალიროთ, მოათავსეთ იგი <.localized_link href="/guides/features/runners/cache-volumes">ქეშის ტომზე</.localized_link>.

## იმიჯის განახლებები {#image-updates}

იმიჯები თავიდან იქმნება, როდესაც Apple ახალ Xcode-ს ან ბეტას უშვებს, როდესაც CI აგენტები განახლდება და როდესაც ჩვენ ვცვლით უშუალოდ იმიჯებს. ჯობი ყოველთვის სრულ, შემოწმებულ იმიჯზე ეშვება: ახალი იმიჯები ფლოტზე თანდათან ნაწილდება და არასდროს იცვლება ჯობის შესრულების დროს.

თუ თქვენი სამუშაო პროცესისთვის საჭირო ინსტრუმენტი აკლია, [დაგვიკავშირდით](mailto:contact@tuist.dev) ან ჰკითხეთ [Discord საზოგადოება](https://discord.gg/VDX5Tq8x99).
