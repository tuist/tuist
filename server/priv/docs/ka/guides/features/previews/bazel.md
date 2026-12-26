---
{
  "title": "Bazel-ის პრევიუები",
  "titleTemplate": ":title · პრევიუები · Tuist",
  "description": "გამოაქვეყნეთ Android აპები, Apple აპები და კომანდური სტრიქონის ხელსაწყოები Bazel-იდან პრევიუების სახით."
}
---
# Bazel-ის პრევიუები

გამოაქვეყნეთ Android APK-ები, Apple სიმულატორის და macOS აპები, ასევე კომანდური სტრიქონის ხელსაწყოები თქვენი არსებული Bazel-ის სამიზნეებიდან. დაამატეთ პრევიუს სამიზნე თითოეული გასაზიარებელი შედეგისთვის; თქვენი ჩვეულებრივი ბილდები უცვლელი რჩება.

## მოწყობა

დაამატეთ [`rules_tuist`-ს Tuist-ის რეპოზიტორიიდან](https://github.com/tuist/tuist/tree/main/bazel) ფაილში `MODULE.bazel`, კომიტის მითითებით, რომლის გამოყენებაც გსურთ:

```starlark
bazel_dep(name = "rules_tuist")

git_override(
    module_name = "rules_tuist",
    remote = "https://github.com/tuist/tuist.git",
    commit = "FULL_COMMIT_SHA",
    strip_prefix = "bazel",
)
```

შეინარჩუნეთ თქვენი არსებული აპლიკაციის სამიზნეები, ნატიური SDK-ები და ხელმოწერის მოწყობა. Bazel უზრუნველყოფს გამოქვეყნების ხელსაწყოებს.

შედით პირდაპირ Bazel-იდან:

```bash
bazel run @rules_tuist//:login
```

ეს იყენებს იგივე ავტორიზაციის მონაცემებს, რასაც Tuist CLI და Gradle-ის პლაგინი; უკვე არსებული შესვლაც გამოდგება. CI გარემოში გამოიყენეთ `TUIST_TOKEN` ან გაუშვით შესვლის სამიზნე Tuist-ის <.localized_link href="/guides/integrations/continuous-integration">OIDC ავთენტიფიკაციით</.localized_link>. არასდროს მოათავსოთ ავტორიზაციის მონაცემები BUILD ფაილებში ან წესის ატრიბუტებში. საკუთარი სერვერის ინსტანციაში შესასვლელად გადაეცით `-- --url https://tuist.example.com`.

ჩატვირთეთ მხოლოდ ის ადაპტერი, რომელიც გჭირდებათ თქვენს `BUILD.bazel`-ში:

```starlark
load("@rules_tuist//:android.bzl", "android_preview")

android_preview(name = "preview_android", app = ":android_app")
```

Apple აპლიკაციებისთვის:

```starlark
load("@rules_tuist//:apple.bzl", "apple_preview")

apple_preview(name = "preview_ios", app = ":ios_app")
apple_preview(name = "preview_macos", app = ":macos_app")
```

გასაშვები სამიზნეებისთვის, როგორიცაა `cc_binary`:

```starlark
load("@rules_tuist//:executable.bzl", "executable_preview")

executable_preview(name = "preview_cli", binary = ":my_tool")
```

გასაშვები პრევიუ მოიცავს სამიზნის მიერ დეკლარირებულ გაშვების ფაილებს. დეკლარირეთ ბიბლიოთეკები და რესურსები, რომლებიც თქვენს ხელსაწყოს სჭირდება მის Bazel სამიზნეში და გამოიყენეთ გზები, რომლებიც მუშაობს თქვენი ბილდის დირექტორიის გარეთ.

## ბილდი და გამოქვეყნება

```bash
bazel run //:preview_android -- \
  --publish --project acme/app --track review
bazel run //:preview_ios --platforms=//platforms:ios_simulator -- \
  --publish --project acme/app --track review
bazel run //:preview_macos -- --publish --project acme/app --track review
bazel run //:preview_cli -- --publish --project acme/app --track review
```

შეცვალეთ აპლიკაციის და სიმულატორის პლატფორმის ლეიბლები თქვენი საკუთრებით. გადაეცით `--url` საკუთარ ჰოსტინგზე განთავსებული Tuist-ის წყაროსთვის და `--revision` Git კომიტთან დასაკავშირებლად.

გადაეცით `--publish --project account/project` წარმატებული ბილდის გასაზიარებლად. `--publish`-ის გარეშე, ან `--no-publish`-ით, არაფერი იტვირთება და არ არის საჭირო შესვლა. ჩვეულებრივი `bazel build` არასდროს აქვეყნებს, ქეშში მოხვედრის შემთხვევაშიც კი. `tuist bazel setup` ააქტიურებს ქეშირებას და ანალიტიკას, გამოქვეყნებას კი არა.

## მხარდაჭერილი შედეგები

- **Android:** ხელმოწერილი აპლიკაციის APK-ები, დებაგ ბილდების ჩათვლით. დააინსტალირეთ Android SDK build-tools და command-line tools, დააყენეთ `ANDROID_HOME` ან `ANDROID_SDK_ROOT`. სატესტო APK-ები და Android App Bundles მხარდაჭერილი არ არის.
- **Apple:** ad-hoc ხელმოწერილი სიმულატორის და macOS აპლიკაციები, აგებული და გადამოწმებული macOS-ზე. ფიზიკური მოწყობილობების ბილდები, ფრეიმვორქები, გაფართოებები და ტესტები მხარდაჭერილი არ არის. გამოიყენეთ არქივის შედეგი ექსპერიმენტული tree არქივების ნაცვლად.
- **კომანდური სტრიქონის ხელსაწყოები:** macOS ან Linux გასაშვები ფაილები arm64 ან x86_64 არქიტექტურისთვის, უნივერსალური macOS ბინარულების ჩათვლით. სკრიპტებს სჭირდებათ shebang და ინტერპრეტატორი მიმღების სისტემაზე. დეკლარირეთ გაშვების დამოკიდებულებები თქვენს სამიზნეში; Tuist არ აინსტალირებს ნაკლულ ბიბლიოთეკებს ან ენის გაშვების გარემოებს.

## ქეშის განმეორება, შეცდომები და შენახვა

იგივე გამოქვეყნების გამეორება იყენებს არსებულ პრევიუს ხელახალი ატვირთვის გარეშე, მაშინაც კი, როცა Bazel აღადგენს ბილდს ქეშიდან. შედეგის, ტრეკის ან რევიზიის შეცვლა ქმნის ახალ გამოქვეყნებას. ატვირთვის შეცდომა აჩერებს ბრძანებას; შეგიძლიათ ხელახლა გაუშვათ ის, რათა შეამოწმოთ, დასრულდა თუ არა გამოქვეყნება ხელახლა ცდამდე.

ბრძანება გადაგზავნის თქვენი პროექტის პრევიუებზე, სადაც დამუშავებას შეიძლება გარკვეული დრო დასჭირდეს. პრევიუები იყენებენ პროექტის ნაგულისხმევ ხილვადობას.

არტეფაქტების გამოქვეყნებები იწურება 30 დღის შემდეგ ჰოსტინგზე განთავსებულ Tuist-ზე. საკუთარ ჰოსტინგზე განთავსებული ასლები იყენებენ `TUIST_APP_PREVIEW_RETENTION_DAYS`; მისი დაუყენებელი დატოვება გამორთავს ვადის გასვლას ამ ოჯახისთვის. ვადაგასული გამოქვეყნების ჩანაწერების აღდგენა იგივე მოთხოვნის გამეორებით შეუძლებელია.

იხილეთ <.localized_link href="/guides/features/previews#run-a-preview">პრევიუს გაშვება</.localized_link> გამოქვეყნებული ბილდების გასაშვებად, წვდომისთვის, ტრეკებისთვის და README ბეჯებისთვის.

## Apple-ის პრევიუები

Apple სიმულატორის და macOS პრევიუებისთვის, იხილეთ <.localized_link href="/guides/features/previews/run/macos">Tuist macOS-ის დამხმარე აპის ინსტრუქციები</.localized_link>. ეს არ ცვლის Bazel-ის აპლიკაციის შესაბამისობის ან ხელმოწერის მოთხოვნებს.

## დაკავშირებული სამუშაო პროცესები {#publish-from-once}

არსებულ Struo ინტეგრაციებს აქვთ ცალკეული <.localized_link href="/guides/features/previews/struo">არტეფაქტების გამოქვეყნების სახელმძღვანელო</.localized_link>. ორივე სამუშაო პროცესი გამოქვეყნებას ქეშირებული გრაფის შესრულებისგან ცალკე ინახავს.
