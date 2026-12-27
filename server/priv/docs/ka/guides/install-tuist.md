---
{
  "title": "Tuist-ის ინსტალაცია",
  "titleTemplate": ":title · გზამკვლევები · Tuist",
  "description": "დააინსტალირეთ Tuist-ის კომანდების ხაზის ინტერფეისი macOS-ზე ან Linux-ზე mise-ის ან Homebrew-ის საშუალებით და დააფიქსირეთ ვერსია გუნდებისა და უწყვეტი ინტეგრაციისთვის."
}
---
# Tuist-ის ინსტალაცია {#install-tuist}

Tuist-ის კომანდების ხაზის ინტერფეისი მუშაობს **macOS** და **Linux**  და აკავშირებს თქვენს Xcode, გენერირებულ, Gradle, Bazel და Rust პროექტებს Tuist-ის ქეშთან, ინსაითებსა და runner ინფრასტრუქტურასთან. მიუხედავად იმისა, რომ Tuist-ის აწყობა შეგიძლიათ [კოდისგან](https://github.com/tuist/tuist), გირჩევთ გამოიყენოთ ქვემოთ მოცემული ინსტალაციის ერთ-ერთი მეთოდი სწორი და გადამოწმებადი ინსტალაციის უზრუნველსაყოფად. Elixir-ის პროექტები კი იყენებენ `tuist_ex` Hex პაკეტს და CLI არ სჭირდებათ.

## Mise {#recommended-mise}

> [!NOTE]
> თუ Mise არ გაქვთ ინსტალირებული, მიჰყევით [დაწყების სახელმძღვანელოს](https://mise.jdx.dev/getting-started.html) პირველ რიგში. Mise არის რეკომენდებული ალტერნატივა [Homebrew](https://brew.sh) -ის, თუ ხართ გუნდი ან ორგანიზაცია, რომელსაც სჭირდება ინსტრუმენტების დეტერმინისტული ვერსიების უზრუნველყოფა სხვადასხვა გარემოში.


Homebrew-ის მსგავსი ინსტრუმენტებისგან განსხვავებით, რომლებიც ინსტრუმენტის ერთ ვერსიას აინსტალირებენ და ააქტიურებენ გლობალურად, **Mise აფიქსირებს ვერსიას** გლობალურად ან პროექტისთვის. გაუშვით `mise use` Tuist-ის ინსტალაციისა და აქტივაციისთვის:

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

თუ დააკლონავთ პროექტს, რომელსაც უკვე აქვს Tuist-ის ვერსია დაფიქსირებული `mise.toml`-ში, გაუშვით `mise install` მისი ინსტალაციისთვის.

> [!TIP]
> `tuist@latest` რეზოლვდება უახლეს **სტაბილურ** რელიზს. Tuist ასევე აქვეყნებს prerelease canary და release candidate ბილდებს; ისინი მხოლოდ opt-in რეჟიმშია და `latest`-ის მიერ არასდროს რეზოლვდება. იხილეთ <.localized_link href="/cli/release/channels">რელიზის არხები</.localized_link> სანდო სტაბილური ხაზის დასაფიქსირებლად და prerelease-ებზე გადასართავად.

<details>
<summary>Linux support</summary>

Linux-ზე, Tuist ხელმისაწვდომია ექსკლუზიურად Mise-ის საშუალებით. Xcode-ზე დამოკიდებული ბრძანებები (როგორიცაა `tuist generate`) Linux-ზე ხელმისაწვდომი არაა, მაგრამ პლატფორმისგან დამოუკიდებელი ბრძანებები, როგორიცაა `tuist inspect bundle`, მოსალოდნევად მუშაობს.

</details>


## Homebrew (მხოლოდ macOS) {#recommended-homebrew}

Tuist-ის ინსტალაცია შეგიძლიათ [Homebrew](https://brew.sh) და [ჩვენი ფორმულების](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **ბინარული ფაილების ავთენტიკურობის გადამოწმება**
>
> შეგიძლიათ გადაამოწმოთ, რომ თქვენი ინსტალაციის ბინარული ფაილები ჩვენ მიერ არის აწყობილი შემდეგი ბრძანების გაშვებით, რომელიც ამოწმებს, არის თუ არა სერტიფიკატის გუნდი `U6LC622NKF`:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTP proxy {#http-proxy}

თუ თქვენი ქსელი გამავალ ტრაფიკს HTTP proxy-ს გავლით მართავს, იხილეთ <.localized_link href="/guides/integrations/http-proxy">HTTP proxy-ის სახელმძღვანელო</.localized_link>.

## შემდეგი ნაბიჯები {#next-steps}

- მიჰყევით <.localized_link href="/guides/get-started">დაწყების სახელმძღვანელოს</.localized_link> თქვენი პროექტის Tuist-თან დასაკავშირებლად.
- შეისწავლეთ [Tuist-ის ბილდის ინფრასტრუქტურა საინჟინრო გუნდებისა და კოდის აგენტებისთვის](https://tuist.dev) პროდუქტის უფრო ფართო კონტექსტისთვის.
