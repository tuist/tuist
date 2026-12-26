---
{
  "title": "Rust პროექტი",
  "titleTemplate": ":title · დაწყება · სახელმძღვანელოები · Tuist",
  "description": "დააკავშირეთ თქვენი Rust პროექტი Tuist-თან ბილდებისა და ტესტების, მათ შორის doctest-ების მონიტორინგისთვის და არასტაბილური ტესტების გამოსავლენად."
}
---
# Rust პროექტი {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## წინაპირობები

- Cargo-ით აგებული Rust პროექტი.
- Tuist CLI და Tuist ანგარიში.

Tuist მუშაობს თქვენს არსებულ Cargo პროექტთან. არ არის საჭირო Rust დამოკიდებულების დამატება ან პროექტის აგების წესის შეცვლა.

## პროექტის დაკავშირება

დააინსტალირეთ <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> და Rust. შექმენით ან ხელახლა გამოიყენეთ პროექტი <.localized_link href="/guides/get-started#account-and-project">MCP ანგარიშისა და პროექტის მორგების</.localized_link> საშუალებით პარამეტრით `build_system: "cargo"`; დაშბორდის **Cargo (Rust)** ვარიანტი არის ალტერნატივა. დაამატეთ დაბრუნებული პროექტის handle სამუშაო სივრცის ძირითად `Cargo.toml`-ში:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo იგნორირებას უკეთებს `metadata` ცხრილებს, ასე რომ ეს არ ცვლის თქვენი პროექტის აგების წესს. ერთი crate-ისთვის `[workspace]` ცხრილის გარეშე, გამოიყენეთ `[package.metadata.tuist]`. ეს ცხრილი იღებს იგივე პარამეტრებს, რასაც `tuist.toml` ფაილი, რომლის გამოყენებაც შეგიძლიათ ამის ნაცვლად, მაგალითად, როდესაც რეპოზიტორი სხვა აგების სისტემების პროექტებსაც შეიცავს. როცა ორივე არსებობს, `tuist.toml`-ს აქვს პრიორიტეტი.

მიუთითეთ ავტორიზებული `TUIST_TOKEN` ან მხარდაჭერილი workload identity ბრაუზერით შესვლის გარეშე გასაშვებად. MCP ავთენტიფიკაცია არ ახდენს Cargo-ს Tuist wrapper-ის ავთენტიფიკაციას. ინტერაქტიული გამოყენებისთვის მოწოდებული ავტორიზაციის გარეშე, `tuist auth login` არის ალტერნატივა. გამოიყენეთ შეზღუდული CI ავტორიზაციები პირადი შესვლის ნაცვლად; იხილეთ <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენები</.localized_link>. ასევე შეგიძლიათ დააყენოთ `TUIST_PROJECT` კონფიგურაციის ფაილის დამატების ნაცვლად და `TUIST_URL`, თუ თვითმასპინძელ სერვერს იყენებთ.

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

გამოიყენეთ იგივე არგუმენტები, რომლებსაც ჩვეულებრივ Cargo-ს გადასცემთ, მათ შორის features, toolchains და ტესტების ფილტრები. Cargo ინარჩუნებს თავის ჩვეულებრივ გამოტანას და გასვლის კოდს, მაშინაც კი, თუ Tuist ვერ ატვირთავს ანგარიშს.

## განაგრძეთ Cargo-ს ბრძანებების აკრეფა

როცა [mise-ის ბრძანებების wrapper-ები](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) ჩართულია, დაამატეთ ეს `mise.toml`-ში:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

გაუშვით `mise reshim` wrapper-ის დამატების შემდეგ. შემდეგ შეგიძლიათ გამოიყენოთ `cargo build`, `cargo check` და `cargo test` ჩვეულებრივად. Mise მათ თქვენთვის Tuist-ის გავლით გაუშვებს.

> [!TIP] კოდირების აგენტები
> ეს სასარგებლოა კოდირების აგენტებთან მუშაობისას: მათ შეუძლიათ განაგრძონ `cargo build` და `cargo test`-ის გაშვება `tuist` პრეფიქსის დამატების შეხსენების გარეშე.

## კომპილაციის ქეში

`tuist cargo build` ავტომატურად ინახავს ქეშში შესაფერის კომპილაციებს, დამოკიდებულებებს და build-script-ების გაშვებებს, ლოკალურად და Kura-ს დისტანციური ქეშის საშუალებით. დამატებითი ინსტრუმენტი ან ქეშის კონფიგურაცია არ არის საჭირო. ქეში ექსპერიმენტულია, მხარდაჭერილია Apple silicon Mac-ებზე და ჯერ არ ფარავს ყველა კომპილაციას. იხილეთ <.localized_link href="/guides/features/cache/rust">Rust cache</.localized_link> მხარდაჭერილი კომპილაციების, ავთენტიფიკაციის და ხელახალი გამოყენების გადამოწმებისთვის.

## ბილდის ინსაითები

გახსენით **ბილდები** დაშბორდში, რათა ნახოთ, რამდენ ხანს გრძელდება თქვენი ბილდები და შეადაროთ ლოკალური ბილდები CI-ს. აირჩიეთ ბილდი, რათა იპოვოთ crate-ები, რომლებსაც კომპილაციას ყველაზე მეტი დრო დასჭირდა და შეამოწმეთ მათი გაფრთხილებები და შეცდომები.

კომპილატორის დროის განაწილება ეხება crate-ებს და არა ცალკეულ საწყის ფაილებს. იხილეთ <.localized_link href="/guides/features/build-insights/rust">Rust Build Insights</.localized_link> ბილდის ანგარიშის წაკითხვის შესახებ დამატებითი ინფორმაციისთვის.

## ტესტების ინსაითები

გაუშვით თქვენი ტესტები ჩვეულებრივად:

```sh
tuist cargo test --workspace
```

გახსენით **ტესტები** დაშბორდში, რათა ნახოთ გავლილი, ჩავარდნილი და იგნორირებული ტესტები, doctest-ების ჩათვლით. Cargo ანგარიშდება სუიტების ხანგრძლივობას, მაგრამ სტაბილური libtest არ ავლენს თითოეული ტესტის დროს.

მხოლოდ doctest-ების გასაშვებად:

```sh
tuist cargo test --doc
```

წაიკითხეთ მეტი <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link>-ში და <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust Flaky Tests</.localized_link>-ში.

## სავაჭრო ნიშნები {#trademarks}

Rust და Cargo არის Rust Foundation-ის სავაჭრო ნიშნები. Tuist არ არის დაკავშირებული Rust Project-თან ან Rust Foundation-თან და არ არის მათ მიერ აღიარებული. Rust-ის ლოგო ამ სახელმძღვანელოებში არის © Rust Foundation, გამოყენებულია [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) და გამოისახება ერთ ფერში, რომელიც გვერდის თემას ერგება.
