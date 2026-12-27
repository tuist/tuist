---
{
  "title": "უნარები",
  "titleTemplate": ":title · აგენტური კოდირება · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "წინასწარ მომზადებული უნარები, რომლებიც კოდირების აგენტებს შეუძლიათ გამოიყენონ Tuist-ის ისეთი გავრცელებული ამოცანების შესასრულებლად, როგორიცაა პროექტის მიგრაცია."
}
---

# უნარები

უნარები არის წინასწარ მომზადებული ინსტრუქციების ნაკრებები Tuist-ის რთული, მრავალსაფეხურიანი ამოცანების შესასრულებლად. მიგრაციის ან კონფიგურაციის პროცესში აგენტის ხელით მართვის ნაცვლად, თქვენ აყენებთ უნარს და აგენტს აძლევთ მისი დამუშავების საშუალებას.

თუ თქვენი კოდირების აგენტი მხარს უჭერს დამატებებს, <.localized_link href="/guides/features/agentic-coding/plugins">Tuist-ის დამატებები</.localized_link> ერთად აყენებს ამ უნარებსა და ჰოსტინგზე განთავსებულ Model Context Protocol სერვერს.

## ხელმისაწვდომი უნარები

| უნარი | აღწერა |
| --- | --- |
| `migrate` | არსებული Xcode-ის პროექტების მიგრაცია Tuist-ის მიერ გენერირებულ სამუშაო სივრცეებში კომპილაციისა და გაშვების ვალიდაციით, გარე დამოკიდებულებების ასახვით და მიგრაციის საკონტროლო სიებით. |
| `generated-projects` | გაგიწევთ მითითებებს Tuist-ის მიერ გენერირებულ სამუშაო სივრცეებში ყოველდღიური მუშაობისთვის: გენერაცია, კომპილაციის/ტესტების ბრძანებები და კომპილირებადი საქაღალდეები. |
| `fix-flaky-tests` | ასწორებს არასტაბილურ ტესტებს Tuist-ის ტესტების ანალიტიკიდან წარუმატებლობის ნიმუშების ანალიზით, ძირითადი მიზეზების იდენტიფიცირებით და მიზნობრივი კორექტივების გამოყენებით. |
| `debug-generated-project` | აგვარებს Tuist-ის მიერ გენერირებულ პროექტებთან დაკავშირებულ პრობლემებს სცენარის აღწარმოებით, საჭიროების შემთხვევაში Tuist-ის კოდით აწყობით და იმის დადგენით, არის თუ არა ეს შეცდომა, არასწორი კონფიგურაცია თუ გუნდის ჩართულობის მომთხოვნი საკითხი. |
| `compare-gradle-builds` | ადარებს Gradle-ის კომპილაციის ორ გაშვებას ხანგრძლივობის რეგრესიების, ქეშის ცვლილებებისა და ამოცანების შედეგების სხვაობების დასადგენად. შეიძლება გამოიძახოს კომპილაციის ID-ებით, დაფის URL-ებით ან ბრენჩების სახელებით. |

## დაყენება {#installation}

Tuist-ის უნარების დაყენების რეკომენდებული გზა არის [`skills`](https://github.com/vercel-labs/skills) CLI. ის ავტომატურად ავლენს თქვენს კოდირების აგენტებს და ათავსებს `SKILL.md` ფაილებს სწორ ადგილას.

### ყველა უნარის დაყენება

```bash
npx skills add tuist/agent-skills
```

ინტერაქტიული მოთხოვნა გაძლევთ საშუალებას აირჩიოთ, რომელი უნარები და აგენტები დააყენოთ.

### კონკრეტული უნარის დაყენება

```bash
npx skills add tuist/agent-skills --skill migrate
```

### კონკრეტული აგენტისთვის დაყენება

```bash
npx skills add tuist/agent-skills -a claude-code
```

### გლობალურად დაყენება

დაამატეთ `-g` დროშა, რათა დააყენოთ უნარები თქვენს საწყის საქაღალდეში, რომ ისინი ხელმისაწვდომი იყოს ყველა პროექტისთვის:

```bash
npx skills add tuist/agent-skills -g
```

### უნარების განახლება

```bash
npx skills update
```

### არაინტერაქტიული (CI)

```bash
npx skills add tuist/agent-skills --all -y
```

### ხელით დაყენება {#manual}

თუ არ გსურთ გამოიყენოთ `skills` CLI, შეგიძლიათ ჩამოტვირთოთ `SKILL.md` ფაილები პირდაპირ. მიუთითეთ ცვლადები სასურველი უნარისთვის და გაუშვით `curl` ბრძანება თქვენი აგენტისთვის:

```bash
SKILL_NAME=tuist-migrate          # or tuist-generated-projects
SKILL_URL=https://tuist.dev/skills/migrate/SKILL.md  # or .../generated-projects/SKILL.md
```

::: code-group

```bash [Claude Code]
mkdir -p .claude/skills/$SKILL_NAME
curl -o .claude/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Codex]
mkdir -p .codex/skills/$SKILL_NAME
curl -o .codex/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Amp]
mkdir -p .agents/skills/$SKILL_NAME
curl -o .agents/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [OpenCode]
mkdir -p .opencode/skills/$SKILL_NAME
curl -o .opencode/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

:::
