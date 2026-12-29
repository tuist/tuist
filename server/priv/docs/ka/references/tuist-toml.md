---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · References · Tuist",
  "description": "tuist.toml კონფიგურაციის ფაილის ფორმატის ცნობარი."
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` არის ბილდ-სისტემისგან დამოუკიდებელი კონფიგურაციის ფაილი და `Tuist.swift`-ის განვითარება. `Tuist.swift`-ისგან განსხვავებით, ის არ საჭიროებს Swift-ს, რაც მას ნებისმიერ პლატფორმასა და ბილდ-სისტემაში გამოყენებადს ხდის. ის იდეალურია ისეთი გარემოებისთვის, სადაც Swift მიუწვდომელია, როგორიცაა Linux-ზე დაფუძნებული CI რანერები, ან როცა გჭირდებათ მხოლოდ სერვერთან დაკავშირებული პარამეტრების კონფიგურაცია სრული `Tuist.swift` მანიფესტის გარეშე.

Tuist ეძებს `tuist.toml`-ს მიმდინარე სამუშაო დირექტორიიდან ზემოთ, დირექტორიების იერარქიის გავლით, და ჩერდება პირველვე დამთხვევაზე. ეს ნიშნავს, რომ შეგიძლიათ განათავსოთ ის თქვენი პროექტის ძირში და Tuist-ის ბრძანებები ნებისმიერი ქვედირექტორიიდან გაუშვათ.

## მხარდაჭერილი გასაღებები {#supported-keys}

| გასაღები | ტიპი | სავალდებულო | ნაგულისხმევი | აღწერა |
| --- | --- | --- | --- | --- |
| `project` | `String` | დიახ | — | თქვენი პროექტის სრული ჰენდლი (მაგ., `"tuist/tuist"`). |
| `url` | `String` | არა | `https://tuist.dev` | Tuist სერვერის URL. |

### ქსელი {#network}

`[network]` ცხრილი აკონფიგურებს, თუ როგორ ამყარებს Tuist გამავალ HTTP კავშირებს.

| გასაღები | ტიპი | სავალდებულო | ნაგულისხმევი | აღწერა |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | არა | `true` | როცა `true`-ია, Tuist იყენებს პროქსის, რომელიც განსაზღვრულია `HTTPS_PROXY`-ით/`HTTP_PROXY`, თუ არსებობს. იხილეთ <.localized_link href="/guides/integrations/http-proxy">HTTP პროქსის სახელმძღვანელო</.localized_link>. |
| `ca_certificate` | `String` | არა | — | PEM ან DER CA სერტიფიკატების ნაკრების ბილიკი, რომელსაც ენდობით სისტემის ძირითადი საცავის ზემოთ, მაგალითად, თვითმასპინძელი სერვერისთვის, რომელიც კერძო CA-ს იყენებს. გარემოს ცვლადს `TUIST_CA_CERTIFICATE` აქვს უმაღლესი პრიორიტეტი. იხილეთ <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">კერძო CA სერტიფიკატის ნდობა</.localized_link>. |

### სენდბოქსი {#sandbox}

`[sandbox.macos]` ცხრილი ამზადებს <.localized_link href="/guides/features/sandboxes#ready-macs">მზა Mac-ებს</.localized_link>, რომლებსაც აგენტები ქმნიან რეპოზიტორიისთვის. Tuist მას კითხულობს `tuist.toml`-დან რეპოზიტორიის ნაგულისხმევი ბრენჩის ძირში GitHub-ზე ან GitLab-ზე, ასე რომ ის ძალაში შედის შერწყმის შემდეგ.

| გასაღები | ტიპი | სავალდებულო | ნაგულისხმევი | აღწერა |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | არა | — | გამშვები ფაილი, რეპოზიტორიის ძირის მიმართ ფარდობითი ბილიკით, რომელსაც builder Mac ასრულებს ნაგულისხმევი ბრენჩის კლონში სნეპშოტის შენახვამდე, რომლიდანაც რეპოზიტორიის Mac-ები იტვირთებიან. |
| `boot` | `String` | არა | — | გამშვები ფაილი, რეპოზიტორიის ძირის მიმართ ფარდობითი ბილიკით, რომელსაც რეპოზიტორიის თითოეული Mac-ი ასრულებს თავისი მომხმარებლით, ცივი ჩატვირთვის შემდეგ თავის პირველ ბრძანებამდე. |
| `xcode` | `String` | არა | — | <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>-ის ზუსტი ვერსია, მაგალითად `"27.2"`, რომელსაც რეპოზიტორიის Mac-ები და prebuild-ები იყენებენ, როცა საკუთარს არ ასახელებენ. მის გარეშე ისინი იყენებენ ნაგულისხმევ Xcode-ს. |
| `os` | `String` | არა | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOS-ის ვერსია</.localized_link>, მაგალითად, `"macos-26"`, რომელსაც რეპოზიტორიის Mac-ები და prebuild-ები იყენებენ, როცა სხვა არ არის მითითებული. მისი მითითების გარეშე, ისინი გაუშვებენ იმ macOS-ს, რომელზეც Xcode-ის იმიჯია. |

`xcode`-ისა და `os`-ის წყვილი, რომელსაც Tuist არ გთავაზობთ, <.localized_link href="/guides/features/sandboxes#repository-toolchain">უარყოფილი იქნება</.localized_link>, როცა რეპოზიტორიისთვის Mac-ი ან prebuild-ი იქმნება. აქ არ განისაზღვრება, თუ რა სიხშირით უშვებს Tuist ახალ prebuild-ს: ყოველი prebuild-ი ფასდება, ამიტომ ანგარიში ირჩევს <.localized_link href="/guides/features/sandboxes#prebuild-schedule">განრიგს პროექტის პარამეტრებში</.localized_link>.

## მაგალითი {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## კონფიგურაციის პრიორიტეტი {#configuration-precedence}

როდესაც ერთი და იგივე პარამეტრი რამდენიმე ადგილას არის განსაზღვრული, Tuist მის მნიშვნელობას ადგენს შემდეგი პრიორიტეტული თანმიმდევრობით (უმაღლესიდან დაბლისკენ):

1. **CLI ფლაგები**
2. **გარემოს ცვლადები**
3. **Tuist.swift**
4. **tuist.toml**
5. **ნაგულისხმევი მნიშვნელობები**

