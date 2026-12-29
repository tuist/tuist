---
{
  "title": "Struo ქეში",
  "titleTemplate": ":title · ქეში · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გააზიარეთ Struo-ს ქმედებების შედეგები დეველოპერების მანქანებსა და CI-ს შორის Tuist-ის დისტანციური ქეშის საშუალებით."
}
---
# Struo ქეში {#struo-cache}

<a id="once-cache"></a>

Struo-ს შეუძლია შედეგების ლოკალურად ხელახლა გამოყენება, მაგრამ დეველოპერის ლოკალური ქეში არ ვრცელდება მის გუნდის წევრებზე ახალ CI worker-ზე. Tuist უზრუნველყოფს გაზიარებულ დისტანციურ ქეშს, რათა იდენტური სამუშაო მხოლოდ ერთ მანქანაზე შესრულდეს.

## დაყენება {#setup}

დაასრულეთ <.localized_link href="/guides/get-started/struo-project#connect-the-project">Struo-სთან დაწყება</.localized_link>, შემდეგ კი შეამოწმეთ ქეშის მიბმა `struo.star` ფაილში, რომელიც თქვენი რეპოზიტორიის ფესვში მდებარეობს:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

გაიარეთ ავთენტიფიკაცია `struo auth login --provider tuist`. Tuist-ის გამშვები ფაილი ან დამატებითი ქეშის პლაგინი არ არის საჭირო. იგივე პროვაიდერი მხარს უჭერს [ქეშირებად სკრიპტებს](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) და [გრაფის სამიზნეებს](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

მხოლოდ Struo-ს მიერ ქეშირებადად გამოცხადებული სამუშაოების ხელახლა გამოყენებაა შესაძლებელი. მიუთითეთ შეყვანები, გამოტანები და გარემო, რომელზეც სამუშაოა დამოკიდებული; დისტანციური ქეშის კონფიგურაცია ნებისმიერ ბრძანებას გამეორებადს არ გახდის.

## გაზიარებული ხელახლა გამოყენების გადამოწმება {#verify-shared-reuse}

გაუშვით იგივე ქეშირებადი სკრიპტი ან გრაფის სამიზნე ორ მანქანაზე, იდენტური შეყვანებითა და კონფიგურაციით:

```bash
struo build MyApplication
```

პირველი მანქანა ავსებს გაზიარებულ ქეშს. მეორე მანქანაზე, რომლის ლოკალურ ქეშსაც ეს შედეგი არ აქვს, ქეშში მოხვედრა და აღდგენილი გამოტანები ადასტურებს დისტანციურ ხელახლა გამოყენებას. ბრძანების მხოლოდ პირველ მანქანაზე გამეორებამ შეიძლება აჩვენოს ლოკალური ქეშში მოხვედრა და არა ის, რომ შედეგი Tuist-მა მოაწოდა.

## ქეშის აქტივობის ინსპექტირება {#inspect-cache-activity}

გაახსენით **Struo Cache** თქვენს Tuist პროექტში ქმედებების ქეშში მოხვედრის, გადაცემების, დაყოვნებისა და გამტარუნარიანობის შესამოწმებლად. გაახსენით გაშვების **ქეში** ხედი, რომ შეამოწმოთ მისი ანგარიშგებული ქმედების გადაწყვეტილებები და შინაარსის ობიექტების აქტივობა.

ქმედების შედეგები და შინაარსის ობიექტები სხვადასხვა კითხვებს პასუხობენ: ქმედების შედეგის არარსებობა ნიშნავს, რომ Struo-მ სამუშაო უნდა შეასრულოს, ხოლო შინაარსის ობიექტის მოთხოვნა გადასცემს შეყვანას ან გამოტანას. ნუ ჩათვლით blob-ის ჩამოტვირთვას შესრულებულ ქმედებად ან ქმედებების ქეშში მოხვედრად.

გაშვების ქმედების გრაფისა და სტრუქტურირებული შეცდომებისთვის, იხილეთ <.localized_link href="/guides/features/build-insights/struo">Struo ბილდის ინსაითები</.localized_link>.

## უწყვეტი ინტეგრაცია {#continuous-integration}

გამოიყენეთ `TUIST_TOKEN` ან Struo-ის headless OIDC შესვლა, როგორც ეს აღწერილია <.localized_link href="/guides/integrations/continuous-integration#struo">Struo უწყვეტ ინტეგრაციაში</.localized_link>. არ ჩასვათ პირადობის მონაცემები `struo.star`.

ანგარიშის <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">ქეშის ატვირთვის პოლიტიკა</.localized_link> განსაზღვრავს, ვის შეუძლია შედეგების გამოქვეყნება. მხოლოდ წაკითხვის უფლების მქონე დეველოპერს შეუძლია გამოიყენოს CI-ის მიერ შექმნილი ჩანაწერები ქეშის მწერლად ქცევის გარეშე.

იხილეთ [Struo-ის Tuist ინტეგრაცია](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) კავშირის ხელახალი ცდებისა და პრობლემების მოგვარებისთვის. ხელახალი ცდები შეწყვეტილ ატვირთვებს გაგრძელებადს არ ხდის.
