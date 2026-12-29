---
{
  "title": "CLI",
  "titleTemplate": ":title · კოდი · კონტრიბუტორები · Tuist",
  "description": "შეიტანეთ წვლილი Tuist CLI-ში."
}
---
# CLI {#cli}

წყარო: [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) და [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## რისთვისაა განკუთვნილი {#what-it-is-for}

CLI არის Tuist-ის გული. ის მართავს პროექტების გენერაციას, ავტომატიზაციის სამუშაო პროცესებს (ტესტირება, გაშვება, გრაფი და ინსპექტირება) და უზრუნველყოფს ინტერფეისს Tuist სერვერთან ისეთი ფუნქციებისთვის, როგორიცაა ავთენტიფიკაცია, ქეში, ინსაითები, პრევიუები, რეგისტრი და შერჩევითი ტესტირება.

## როგორ შეიტანოთ წვლილი {#how-to-contribute}

### მოთხოვნები {#requirements}

- macOS 14.0+
- Xcode 26+

### ლოკალურად დაყენება {#set-up-locally}

- რეპოზიტორიის კლონირება: `git clone git@github.com:tuist/tuist.git`
- დააინსტალირეთ Mise-ის მეშვეობით [მათი ოფიციალური ინსტალაციის სკრიპტის](https://mise.jdx.dev/getting-started.html) (არა Homebrew) და გაუშვით `mise install`
- Tuist-ის დამოკიდებულებების ინსტალაცია: `tuist install`
- სამუშაო სივრცის გენერაცია: `tuist generate`

გენერირებული პროექტი ავტომატურად იხსნება. თუ მოგვიანებით ხელახლა გახსნა დაგჭირდებათ, გაუშვით `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> თუ პროექტის გახსნას ეცდებით გამოიყენოთ `xed .`, ის გახსნის პაკეტს და არა Tuist-ის მიერ გენერირებულ სამუშაო სივრცეს. გამოიყენეთ `Tuist.xcworkspace`.


### Tuist-ის გაშვება {#run-tuist}

#### Xcode-დან {#from-xcode}

დაარედაქტირეთ `tuist` სქემა და დააყენეთ არგუმენტები, როგორიცაა `generate --no-open`. დააყენეთ სამუშაო დირექტორია პროექტის root-ზე (ან გამოიყენეთ `--path`).

> [!WARNING]
> **ProjectDescription-ის კომპილაცია**
>
> CLI დამოკიდებულია `ProjectDescription` აგებაზე. თუ გაშვება ვერ ხერხდება, ჯერ ააგეთ `Tuist-Workspace` სქემა.


#### ტერმინალიდან {#from-the-terminal}

ჯერ დაგენერირეთ სამუშაო სივრცე:

```bash
tuist generate --no-open
```

შემდეგ ააგეთ `tuist` გამშვები ფაილი Xcode-ით და გაუშვით DerivedData-დან:

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

ან Swift Package Manager-ის საშუალებით:

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
