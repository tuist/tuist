---
{
  "title": "რანერები",
  "titleTemplate": ":title · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist Runners არის მართული macOS და Linux რანერები GitHub Actions, Buildkite, GitLab CI და Bitrise-სთვის, ქეშით, რომელიც განთავსებულია გამოთვლითი სიმძლავრეების გვერდით და გაზიარებულია თქვენი ლოკალური მანქანებისთვის."
}
---
# რანერები {#runners}

Tuist Runners არის მართული macOS და Linux რანერები თქვენი GitHub Actions, Buildkite, GitLab CI და Bitrise პაიპლაინებისთვის. CI პროვაიდერის ჰოსტინგ მანქანებზე დავალებების გაშვების ნაცვლად, თქვენ მიმართავთ დავალებას Tuist-ის <.localized_link href="/guides/features/runners/profiles">პროფილისკენ</.localized_link> და ის ეშვება Tuist-ის ფლოტზე, იმავე <.localized_link href="/guides/features/cache">ქეშის</.localized_link> გვერდით, რომელსაც თქვენი გუნდი უკვე იყენებს, რანერის აგენტის ინსტალაციის და ინფრასტრუქტურის მოვლის გარეშე. იმის გასაგებად, თუ რა განსაზღვრავს თქვენს CI ხარჯებს მანქანების შეცვლამდე, იხილეთ [CI ხარჯები](https://tuist.dev/solutions/ci-costs).

მათი დანერგვა ჩვეულებრივ დავალებაში ერთი ხაზის შეცვლას მოითხოვს:

::: code-group

```diff [GitHub Actions]
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

```diff [Buildkite]
 steps:
   - label: "Test"
     command: tuist test
     agents:
-      queue: macos
+      queue: tuist-macos
```
<!-- -->
:::

## Android ემულატორები Linux-ზე {#android-emulators}

Linux რანერები უზრუნველყოფენ აპარატურულად აჩქარებულ ვირტუალიზაციას `/dev/kvm`-ის საშუალებით ყველა პროფილზე, ამიტომ x86_64 Android ემულატორები, Gradle Managed Devices-ის ჩათვლით, გაეშვება დამატებითი კონფიგურაციის გარეშე. ემულატორის დასაყენებლად და სნეპშოტიდან რამდენიმე წამში ჩასატვირთად, იხილეთ <.localized_link href="/guides/features/runners/android-emulators">Android ემულატორები</.localized_link>.

## პარალელურობის ლიმიტები {#concurrency-limits}

თითოეულ ანგარიშს აქვს დამოუკიდებელი vCPU და მეხსიერების პარალელურობის ლიმიტები macOS და Linux-ისთვის. სანამ Tuist დაუშვებს დავალებას, ის ამოწმებს დავალების <.localized_link href="/guides/features/runners/profiles#machine-shapes">მანქანის ტიპს</.localized_link> იმ პლატფორმაზე ამჟამად გაშვებული ყველა დავალების მიმართ. დავალება იწყება მხოლოდ მაშინ, როცა მისი vCPU და მეხსიერება ეტევა დარჩენილ მოცულობაში; წინააღმდეგ შემთხვევაში, ის რიგში რჩება, სანამ მოცულობა თავისუფალი არ გახდება. ერთ პლატფორმაზე შესრულებული სამუშაო არასდროს მოიხმარს მეორე პლატფორმის მოცულობას.

Air ანგარიშებს აქვთ ფიქსირებული პარალელური გაშვების ლიმიტები: ორი სტანდარტული macOS დავალება (16 vCPU / 48 GB) და 16 vCPU / 64 GB Linux-ზე. Pro და Enterprise ანგარიშები იწყება ექვსი სტანდარტული macOS დავალებით (48 vCPU / 144 GB) და 64 vCPU / 128 GB Linux-ზე, ხოლო Tuist ავტომატურად ამატებს რეზერვს განმეორებადი გამოყენებისა და ბოლო დროს რიგში მოთავსებული სამუშაოს საფუძველზე, რომელიც ვერ ეტევა აქტიურ რანერებთან ერთად. როცა ლიმიტი დაბალია (12 სტანდარტულ macOS დავალებამდე ან 128 vCPU / 512 GB-მდე Linux-ზე), ის შეიძლება გაიზარდოს საათში ერთხელ, ისე, რომ მოიცავდეს ბოლო საათში თქვენი ანგარიშის მიერ ერთდროულად გაშვებული ან რიგში მოთავსებული მაქსიმალური სამუშაოს მოცულობას, დამატებული მეოთხედი რეზერვის სახით. ამ ზღვარს ზემოთ, ის იზრდება არაუმეტეს დღეში ერთხელ და ერთჯერადად არაუმეტეს 50%-ით, უსაფრთხოების ზედა ზღვრამდე, რათა უეცარმა ნახტომმა არ მოგანიჭოთ შეუზღუდავი პარალელური გაშვების შესაძლებლობა. ავტომატური ცვლილებები მხოლოდ ზრდის ლიმიტებს: ადრე მინიჭებული ლიმიტები და კონტრაქტით გათვალისწინებული მინიმალური სიმძლავრე უცვლელი რჩება. ანგარიშის უფრო მაღალი ლიმიტი არ იძლევა მანქანების დაუყოვნებლივ ხელმისაწვდომობის გარანტიას.

რანერების **პარალელურობის** სექცია რანერების დეშბორდზე აჩვენებს პიკურ დაშვებულ vCPU და მეხსიერების მოხმარებას თითოეული საათისთვის, საფეხუროვანი ხაზით თითოეული საათის დასაწყისში ცნობილი ლიმიტისთვის. წითელი ზოლები აღწევდა ამ ისტორიულ ზღვარს; ისინი თავისთავად არ ამტკიცებენ, რომ დავალება ელოდებოდა. საათის განმავლობაში ზრდამ შეიძლება პიკი საათის დასაწყისის ხაზის ზემოთ აწიოს. მიმდინარე ლიმიტები ნაჩვენებია თითოეული გრაფიკის გვერდით. პერიოდებს ისტორიის თვალთვალის დაწყებამდე არ აქვთ ლიმიტის ხაზი მინიჭებული ისტორიული მნიშვნელობის ნაცვლად.

თუ სამუშაო პროცესები განაგრძობენ რიგში დგომას უსაფრთხოების ჭერზე, [დაგვიკავშირდით](mailto:contact@tuist.dev) თქვენი ანგარიშის სახელით, პლატფორმით და მოსალოდნელი პარალელური დატვირთვით, რათა ჩვენ გადავხედოთ საჭირო მოცულობას.

## ინტერაქტიული წვდომა {#interactive-access}

სანამ დავალება აღებულია ან გაშვებულია, თქვენ შეგიძლიათ გახსნათ shell მის რანერზე ან უყუროთ მის ეკრანს, მაგალითად, წარუმატებელი ბილდის ან გაჭედილი სიმულატორის შესამოწმებლად. ორივეს სჭირდება როლი, რომელსაც შეუძლია რანერებზე მიერთება; **Viewer** როლს არ შეუძლია.

| | დეშბორდი | CLI | პლატფორმები |
| --- | --- | --- | --- |
| Shell | **ტერმინალი** ჩანართი დავალების გვერდზე | `tuist runner ssh <job>` | macOS და Linux |
| Screen | **VNC** ჩანართი დავალების გვერდზე | `tuist runner vnc <job>` | macOS |

ორივე ბრძანება იღებს Tuist რანერის დავალების URL-ს, GitHub Actions დავალების URL-ს ან GitHub Actions workflow-ის დავალების ID-ს:

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc` ემსახურება დავალების ეკრანს `127.0.0.1`-ზე Tuist სერვერის საშუალებით და მუშაობს მანამ, სანამ არ გააჩერებთ Ctrl-C-ით. ის ბეჭდავს ერთჯერად პაროლს თქვენი VNC მნახველისთვის და, macOS-ზე, ხსნის ეკრანს Screen Sharing-ში. გამოიყენეთ `--no-open` სხვა მნახველთან დასაკავშირებლად, როგორიცაა TigerVNC ან Remmina Linux-ზე, და `--port` ლოკალური პორტის ასარჩევად თავისუფლის ნაცვლად.

წვდომა წყდება სამუშაოს დასრულებისთანავე. გასამართად მანქანის შესანარჩუნებლად, დაამატეთ მოლოდინის ნაბიჯი, მაგალითად `sleep 1800`, იმ ნაბიჯის შემდეგ, რომლის ინსპექტირებაც გსურთ.

## ქსელზე წვდომა {#network-access}

სამუშაოებს შეუძლიათ გახსნან გამავალი კავშირები საჯარო ინტერნეტში. კერძო მისამართების დიაპაზონები (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) დაბლოკილია და რანერები არ იღებენ შემავალ კავშირებს.

| პლატფორმა | გამავალი პორტები |
| --- | --- |
| Linux | TCP 22 (SSH), 80 (HTTP) და 443 (HTTPS), ასევე DNS |
| macOS | ყველა პორტი |

SSH მოიცავს `git@` დამოკიდებულებებს, SSH ქვემოდულებს, განლაგების გასაღებებს და `ssh` ან `scp` განლაგებებს. თუ Linux-ის სამუშაო პროცესს სჭირდება სხვა გამავალი პორტი, [დაგვიკავშირდით](mailto:contact@tuist.dev).

<.home_cards>
  <.home_card
    title="GitHub Actions"
    details="Connect GitHub, point runs-on at a Tuist profile, and run your first job on the fleet."
    link="/guides/features/runners/ci-providers/github-actions"
/>
  <.home_card
    title="Buildkite"
    details="Connect your cluster, name a queue after a Tuist profile, and target it from a step."
    link="/guides/features/runners/ci-providers/buildkite"
/>
  <.home_card
    title="GitLab CI"
    details="Connect GitLab once and choose each job’s machine with pipeline tags."
    link="/guides/features/runners/ci-providers/gitlab-ci"
/>
  <.home_card
    title="Bitrise"
    details="Connect your workspace and run builds of your self-hosted runner pools on Tuist profiles."
    link="/guides/features/runners/ci-providers/bitrise"
/>
  <.home_card
    title="API"
    details="Run jobs from your own git forge or orchestrator with one request and follow them with webhooks."
    link="/guides/features/runners/ci-providers/api"
/>
  <.home_card
    title="Profiles"
    details="Choose a platform, size, and Xcode version with named machine profiles you reference from your jobs."
    link="/guides/features/runners/profiles"
/>
  <.home_card
    title="Images"
    details="See what's preinstalled on macOS and Linux runners: Xcode, simulators, the Metal toolchain, Docker, the Android SDK and more."
    link="/guides/features/runners/images"
/>
  <.home_card
    title="Cache volumes"
    details="Keep the Xcode, module and Gradle caches and any other directory between jobs, with a private writable copy for each run."
    link="/guides/features/runners/cache-volumes"
/>
</.home_cards>

## Struo-ის გრაფის მოქმედებები {#struo-graph-actions}

<a id="once-graph-actions"></a>

Struo-ს შეუძლია შეასრულოს შესაბამისი გრაფის ბრძანების მოქმედებები Tuist-ის Linux-ის ვორქერებზე, როდესაც ანგარიშს აქვს ჩართული დისტანციური შესრულება და სერვერი ავრცელებს თავსებადი ვორქერის შესაძლებლობებს. ეს არის მოქმედების დონის შესრულება, გამოყოფილი ზემოთ აღწერილი CI-მომწოდებლის სამუშაოებისგან. მოწყობის, გამოსახულების მოთხოვნების და თავსებადობის შემოწმებებისთვის იხილეთ <.localized_link href="/guides/features/runners/struo">Struo-ის დისტანციური შესრულება</.localized_link>.

## რატომ Tuist Runners {#why-tuist-runners}

CI-ის რანერების უმეტესი მომწოდებლები სამუშაოებს აჩქარებენ უფრო მძლავრი მანქანებისა და მუდმივი ქეშის, ჩვეულებრივ, თქვენი CI-ის გაშვებებში უკან მონტირებული გაზიარებული ტომის საშუალებით. ეს ეხმარება, მაგრამ ტომი უბრალოდ დისკია: ის ინახავს ყველაფერს, რაც წინა CI-ის გაშვებებმა შეიძლება დატოვოს მასზე. ის არ რეპლიცირდება, რომ მხოლოდ უახლესი არტეფაქტები შეინახოს ბილდების შესრულების ადგილთან ახლოს და ის არასდროს აღწევს სხვა ადგილებში, სადაც თქვენი კოდი კომპილირდება.

კომპილაცია აღარ ხდება მხოლოდ ერთ ადგილას. ერთი და იგივე კოდი კომპილირდება დეველოპერების ლეპტოპებზე, CI-ში და სულ უფრო ხშირად კოდის აგენტებისა და სხვა ავტომატიზირებული გარემოების მიერ. Tuist Runners განსხვავდება იმით, რომ ისინი იზიარებენ იმავე <.localized_link href="/guides/features/cache">ქეშს</.localized_link>, რომელსაც ეს გარემოები უკვე კითხულობენ და წერენ, მიუხედავად იმისა, რომელ ბილდის სისტემას იყენებთ. არტეფაქტები, რომელიც გუნდის წევრმა გაათბო თავის ლეპტოპზე, რომელიც აგენტმა შექმნა, ან რომელიც ადრინდელმა ბილდმა დატოვა, წარმოადგენს ქეშში მოხვედრას რანერზე და პირიქით. არ არსებობს ცალკეული CI ქეში გასათბობად და სიჩქარის მატება არ შემოიფარგლება მხოლოდ CI-ით.

ამის გარდა, ქეში განთავსებულია რანერთან ერთსა და იმავე კერძო ქსელში, ასე რომ ქეშის წაკითხვა და ჩაწერა რჩება შიდა და გამოთვლითი სიმძლავრეების ახლოს, ნაცვლად საჯარო ინტერნეტის გავლისა.

შეჯამებით:

- **გაზიარებულია ყველა გარემოში.** რანერი კითხულობს და წერს იმავე ქეშს, რასაც თქვენი დეველოპერული მანქანები, CI და კოდის აგენტები, ასე რომ ნებისმიერ ადგილას შესრულებული სამუშაო ათბობს ქეშს ყველგან.
- **განთავსებულია გამოთვლითი სიმძლავრეების გვერდით.** ქეშის ტრაფიკი რჩება შიდა ქსელში რანერის გვერდით და არა საჯარო შესასვლელის გავლით.
- **სნეპშოტები რანერების საცავს იყენებენ.** <.localized_link href="/guides/features/snapshots">სნეპშოტის</.localized_link> გამოსახულებები იტვირთება და ჩამოიტვირთება რანერების საკუთარ საცავში.
- **ერთიანი სისტემა, არა ცალკეული დანართი.** ქეშირება, <.localized_link href="/guides/features/selective-testing">შერჩევითი ტესტირება</.localized_link>, <.localized_link href="/guides/features/test-sharding">ტესტების შარდინგი</.localized_link> და <.localized_link href="/guides/features/build-insights">ბილდის ინსაითები</.localized_link> ყველა ერთი და იმავე პროექტისა და ანგარიშის წინააღმდეგ მუშაობს, ასე რომ რანერი არ არის ბილდის მონაცემების ცალკეული იზოლირებული სისტემა.
