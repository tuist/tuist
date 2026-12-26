## ტრეკები tuist share-ით {#share-tracks}

იმ სამუშაო პროცესებისთვის, რომლებიც აქვეყნებენ `tuist share`-ით, გამოიყენეთ `--track` ტრეკის ასარჩევად:

```bash
tuist share App --track beta
tuist share App --track nightly
```

## რელიზის შენიშვნები {#release-notes}

გამოიყენეთ ტრეკები გარემოების ჯგუფებისთვის და რელიზის შენიშვნები ცალკეული ბილდის დანიშნულებისთვის:

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

ჩაანაცვლეთ `App` თქვენი აპის სახელით, აპლიკაციის ფაილის ბილიკით ან გამშვები დისტრიბუტივით და მისი `--executable` ოფციით. რელიზის შენიშვნები არის არასავალდებულო უბრალო ტექსტი, 10,000 სიმბოლომდე. პირველი არაცარიელი ხაზი ჩანს ერთხაზოვანი ფრაგმენტის სახით პრევიუების სიებში, ასე რომ ბილდის ნომრები და სხვა საიდენტიფიკაციო ინფორმაცია აშკარად ჩანს. გრძელი ხაზები წყდება; სრული შენიშვნები ჩანს დეტალურ გვერდებზე. ძიება ემთხვევა საჩვენებელ სახელებს და რელიზის სრულ შენიშვნებს, ფრაგმენტში არ ნაჩვენები ხაზების ჩათვლით. მრავალხაზოვანი შენიშვნები მხარდაჭერილია, მაგალითად `--release-notes "$(< release-notes.txt)"`. ისინი არ ცვლიან აპის საჩვენებელ სახელს ან მის ტრეკს.

### თავსებადობა {#preview-metadata-compatibility}

რელიზის შენიშვნები არ ცვლიან იმას, თუ რომელ პრევიუს ეკუთვნის ბილდი. ინახება პრევიუს მიერ მიღებული პირველი შენიშვნები: მოგვიანებით ატვირთვას შეუძლია დაამატოს შენიშვნები პრევიუსთვის, რომელსაც არ აქვს, მაგრამ არ შეუძლია გადაწეროს ან გაასუფთაოს არსებული. პრევიუები, რომლებიც ატვირთული იყო რელიზის შენიშვნების არსებობამდე, რჩება ძალაში მათ გარეშე.

საკუთარ სერვერებზე განლაგებულ სისტემებს სჭირდებათ სერვერის ვერსია, რომელიც მხარს უჭერს რელიზის შენიშვნებს და ტრეკების ფილტრაციას, განახლებულ კლიენტთან ერთად. ძველი სერვერები უგულებელყოფენ შენიშვნებს. სიის endpoint-ების ტრეკისა და ძიების ფილტრებისთვის, იხილეთ [API-ის რეფერენსი](https://tuist.dev/api/docs).

## Pull/merge request-ების კომენტარები {#pullmerge-request-comments}

> [!WARNING]
> **საჭიროა Git forge-ის ინტეგრაცია**
>
> ავტომატური pull/merge request კომენტარების მისაღებად, დააინტეგრეთ თქვენი <.localized_link href="/guides/server/accounts-and-projects">დაშორებული პროექტი</.localized_link> Git forge-თან: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, ან <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.

როდესაც თქვენი Tuist-ის პროექტი დაკავშირებულია თქვენს Git პლატფორმასთან, დაამატეთ <.localized_link href="/cli/share">`tuist share`</.localized_link> აპლიკაციის წარმატებული ბილდის შემდეგ CI-ში. Tuist პირდაპირ დადებს პრევიუს ბმულს თქვენს pull/merge request-ებში, ასე რომ რევიუერებს შეეძლებათ ტესტირება ლოკალური ბილდის გარეშე:

![GitHub-ის აპის კომენტარი Tuist Preview-ის ბმულით](/images/guides/features/github-app-with-preview.png)

## ავტომატიზაციები {#automations}

ტესტერების შესატყობინებლად CI ნაბიჯის დამატების გარეშე, აირჩიეთ **პრევიუს გამოქვეყნება** <.localized_link href="/guides/features/automations#project-events">Automations</.localized_link>-ში და დაამატეთ Slack ან webhook მოქმედება.

მორგებული CI სამუშაო ნაკადისთვის, გამოიყენეთ `--json` `tuist share`-იდან JSON გამოტანის მისაღებად:

```bash
tuist share --json
```

გამოიყენეთ შედეგი მორგებული ავტომატიზაციებისთვის, როგორიცაა Slack-ის შეტყობინების გამოგზავნა CI-დან. `url` გასაღები შეიცავს პრევიუს სრულ ბმულს; `qrCodeURL` მიუთითებს QR კოდის სურათზე, რომელიც განკუთვნილია მოწყობილობაზე პრევიუს გასახსნელად:

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
