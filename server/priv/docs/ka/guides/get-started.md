---
{
  "title": "დაწყება",
  "titleTemplate": ":title · სახელმძღვანელოები · Tuist",
  "description": "აირჩიეთ Tuist-ის გზა, რომელიც შეესაბამება თქვენი აპის დღევანდელ აგების მეთოდს: Xcode, გენერირებული Xcode-ის პროექტები, Gradle, Elixir, Rust, Bazel ან Struo."
}
---
# დაწყება {#get-started}

აირჩიეთ გზა, რომელიც შეესაბამება თქვენი აპის დღევანდელ აგების მეთოდს. თითოეული მათგანი დეტალურად განიხილავს, რა უნდა დააყენოთ, როგორ ჩართოთ ქეშირება, ანალიტიკა და ტესტირების ფუნქციები, და როგორ გადაამოწმოთ კონფიგურაცია ბოლომდე. შეგიძლიათ მიიღოთ ისინი დამოუკიდებლად, ან გააერთიანოთ, თუ აპს ერთზე მეტ პლატფორმაზე უშვებთ.

გზების უმეტესობა იყენებს <.localized_link href="/guides/install-tuist">Tuist-ის კომანდების სტრიქონის ინტერფეისს</.localized_link>. Elixir იყენებს Hex პაკეტს, ხოლო Struo კავშირდება მისივე native Tuist provider-ის საშუალებით; ინტეგრაციისთვის არცერთს Tuist CLI არ სჭირდება.

## ანგარიშისა და პროექტის შექმნა MCP-ით {#account-and-project}

აგენტებს შეუძლიათ Tuist-ის რესურსების განაწილება <.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCP endpoint</.localized_link>-ის საშუალებით მისამართზე `https://tuist.dev/mcp`, Tuist CLI-ის დაყენების ან dashboard-ში ნავიგაციის გარეშე:

1. მოახდინეთ MCP კავშირის ავთენტიფიკაცია მომხმარებლის სახელით. მიერთებული workspace-ის მხოლოდ წაკითხვის იდენტობას, ანონიმურ რეგისტრაციას ან build/CI ტოკენს არ შეუძლია ანგარიშების ან პროექტების შექმნა. MCP ავთენტიფიკაციის სახელმძღვანელო მოიცავს ბრაუზერით ავტორიზაციას და მხარდაჭერილ headless `auth.md` მოთხოვნებს; მომხმარებლის თანხმობა და ორგანიზაციული SSO კვლავ ძალაშია.
2. გამოიძახეთ `list_accounts` და აირჩიეთ სასურველი პირადი ან ორგანიზაციის ანგარიში პარამეტრით `can_create_projects: true`. როცა ახალი გუნდის ანგარიშია საჭირო, `create_organization` შეთანხმებული `handle`-ით ქმნის მას შესული მომხმარებლისთვის; ეს არ არის მომხმარებლის რეგისტრაციის შემცვლელი. გამოიყენეთ არსებული ანგარიში დუბლიკატის შექმნის ნაცვლად.
3. გამოიძახეთ `list_projects` სასურველი პროექტის შესამოწმებლად. თუ არ არსებობს, გამოიძახეთ `create_project` პარამეტრით `account_handle`, `project_handle` და ცხადი `build_system`, შემდეგ წაიკითხეთ ის `get_project`-ით. მნიშვნელობებია `xcode`, `gradle`, `bazel`, `mix`, `cargo` და `once` (Struo). build სისტემის ცხადი არჩევა თავიდან აგაცილებთ Xcode-ის პროექტის ნაგულისხმევად შექმნას.
4. მოირგეთ შესაბამისი native ინტეგრაცია რეპოზიტორიის რედაქტირებით და მისი build ინსტრუმენტების გაშვებით. MCP მართავს ჰოსტინგზე განთავსებულ რესურსებს; ის არ ასწორებს checkout-ს და არ უშვებს ლოკალურ ბილდს. Gradle და Bazel ასევე აწვდიან `get_gradle_integration_guide` და `get_bazel_integration_guide`-ს MCP-ის საშუალებით.
5. მიუთითეთ ცალკე <.localized_link href="/guides/server/authentication#continuous-integration">build ავთენტიფიკაცია</.localized_link> და დაადასტურეთ რეალური build/ტესტის ანგარიშები MCP-ის საშუალებით. MCP credential არ ახდენს ლოკალური build ინსტრუმენტების ავტორიზაციას. მხარდაჭერილი workload identity ან scoped `TUIST_TOKEN` თავიდან აგაცილებთ ბრაუზერით შესვლას; native ინტეგრაცია განსაზღვრავს, არის თუ არა CLI საჭირო.

ანგარიშის ადმინისტრატორს შეუძლია გამოიყენოს `connect_amp_workspace` Amp workspace-ის ავტორიზაციისთვის, რაც შეიძლება შეიზღუდოს ერთი Amp პროექტით, build ავთენტიფიკაციისთვის. ეს ანიჭებს CI-ს წვდომას, ქეშის ატვირთვების ჩათვლით, **ანგარიშის ყველა მიმდინარე და მომავალ Tuist პროექტზე**, ასე რომ, ადმინისტრატორმა უნდა დაამტკიცოს ეს ნდობის კავშირი. ის არ ანიჭებს orb ანგარიშის/პროექტის ადმინისტრირებას. იხილეთ <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect ავთენტიფიკაცია</.localized_link> მხარდაჭერილი გარემოების და განახლებისთვის.

## Xcode-ის პროექტი {#existing-xcode-project}

შეინარჩუნეთ თქვენი არსებული Xcode-ის პროექტი ან workspace და დაამატეთ Tuist-ის ფუნქციები თითო-თითოდ. პროექტის გენერაცია საჭირო არ არის.

<.localized_link href="/guides/get-started/existing-xcode-project">დაიწყეთ Xcode-ის პროექტით →</.localized_link>

## გენერირებული Xcode-ის პროექტი {#generated-xcode-project}

საშუალება მიეცით Tuist-ს, განსაზღვროს და დაგენერიროთ თქვენი Xcode-ის პროექტი Swift მანიფესტებიდან. გენერირებული პროექტები კუმშავს მოდულური Xcode-ის პროექტების სირთულეს გრაფის მოკლე, დეკლარატიულ აღწერაში და წარმოადგენს მკაცრ მოთხოვნას <.localized_link href="/guides/features/cache/module-cache">მოდულის ქეშისა</.localized_link> და <.localized_link href="/guides/features/selective-testing/generated-xcode-project">შერჩევითი ტესტირებისთვის</.localized_link>..

<.localized_link href="/guides/get-started/generated-xcode-project">დაიწყეთ გენერირებული პროექტით →</.localized_link>

## Gradle-ის პროექტი {#gradle-project}

დააკავშირეთ Gradle-ის პროექტი Tuist-ის დისტანციურ ქეშთან, build-ის ანალიტიკასა და ტესტების ანალიტიკასთან `dev.tuist` Gradle პლაგინის საშუალებით.

<.localized_link href="/guides/get-started/gradle-project">დაიწყეთ Gradle-ის პროექტით →</.localized_link>

## Elixir-ის პროექტი {#elixir-project}

დააკავშირეთ Elixir-ის პროექტი Tuist-ის build-ის ანალიტიკასთან, ტესტების ანალიტიკასთან, არასტაბილური ტესტების აღმოჩენასა და ტესტების შარდინგთან `tuist_ex` Hex პაკეტის საშუალებით.

<.localized_link href="/guides/get-started/elixir-project">დაიწყეთ Elixir-ის პროექტით →</.localized_link>

## Rust-ის პროექტი {#rust-project}

გაუშვით Cargo Tuist CLI-ის საშუალებით build-ებისა და ინდივიდუალური ტესტების შედეგების, doctests-ის ჩათვლით, ანგარიშისთვის და გამოიკვლიეთ არასტაბილური ტესტები.

<.localized_link href="/guides/get-started/rust-project">დაიწყეთ Rust-ის პროექტით →</.localized_link>

## Bazel-ის პროექტი {#bazel-project}

მიმართეთ Bazel workspace Tuist-ის Remote Execution API ქეშისა და Build Event Service-ისკენ, რათა გააზიაროთ ქეშში მოხვედრები და ანალიტიკა თქვენს გუნდსა და CI-ს შორის.

<.localized_link href="/guides/get-started/bazel-project">დაიწყეთ Bazel-ის პროექტით →</.localized_link>

## Struo-ს პროექტი {#struo-project}

<a id="once-project"></a>

დააკავშირეთ Struo-ს ქეშირებადი სკრიპტები და build გრაფები Tuist-თან გაზიარებული ქეშირების, ცოცხალი build და ტესტების ანალიტიკის, ჰოსტინგზე განთავსებული ტესტების შარდინგისა და აპლიკაციის პრევიუებისთვის.

<.localized_link href="/guides/get-started/struo-project">დაიწყეთ Struo-ს პროექტით →</.localized_link>
