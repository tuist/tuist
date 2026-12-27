---
{
  "title": "პლაგინები",
  "titleTemplate": ":title · აგენტური კოდირება · ფუნქციები · გზამკვლევები · Tuist",
  "description": "დააინსტალირეთ Tuist-ის პლაგინი Cursor-ისთვის ან ვენდორ-ნეიტრალური Agent Plugins პაკეტი."
}
---

# პლაგინები

Tuist აერთიანებს თავისი აგენტის უნარებსა და ჰოსტინგულ MCP სერვერს პლაგინებად, რათა ორივე ერთად დააინსტალიროთ. აირჩიეთ პაკეტი, რომელიც შეესაბამება თქვენს კოდირების აგენტს.

## Claude Code

მოცემული [Claude Code marketplace](https://github.com/tuist/claude-plugin) გთავაზობთ Tuist-ის პლაგინს დასაინსტალირებლად:

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

პლაგინი უზრუნველყოფს Tuist-ის უნარებს და აკავშირებს Claude Code-ს ჰოსტინგულ MCP სერვერთან.

## Cursor

დააინსტალირეთ [Tuist-ის პლაგინი Cursor-ისთვის](https://github.com/tuist/cursor-plugin) შემდეგიდან: [Cursor Marketplace](https://cursor.com/marketplace):

1. გახსენით **მორგება** Cursor-ის გვერდითა ზოლში.
2. მოძებნეთ **Tuist**.
3. აირჩიეთ **დაინსტალირება**, , შემდეგ კი აირჩიეთ, დააინსტალიროთ ის მიმდინარე პროექტისთვის თუ თქვენი მომხმარებლის ანგარიშისთვის.

ასევე შეგიძლიათ აკრიფოთ `/add-plugin` Cursor-ში იგივე ინსტალაციის პროცესის გასახსნელად. პლაგინი უზრუნველყოფს Tuist-ის უნარებს და აკავშირებს Cursor-ს ჰოსტინგულ MCP სერვერთან.

თუ თქვენი ორგანიზაცია მართავს Cursor marketplace-ებს, შემოიტანეთ `https://github.com/tuist/cursor-plugin` -დან **პარამეტრები → პლაგინები → გუნდის Marketplace-ები → Marketplace-ის იმპორტი** ჯერ.

## სხვა კოდირების აგენტები

მოცემული [Tuist Agent Plugin](https://github.com/tuist/agent-plugin) ეფუძნება ღია, ვენდორ-ნეიტრალურ [Agent Plugins](https://agent-plugins.org/) სტანდარტს. მიმართეთ თავსებადი კლიენტი რეპოზიტორიაზე, კლიენტის ინსტრუქციების დაცვით პლაგინების დირექტორიების დასაინსტალირებლად ან მითითებისთვის:

```bash
git clone https://github.com/tuist/agent-plugin.git
```

ის აინსტალირებს Tuist-ის უნარებს და არეგისტრირებს `https://tuist.dev/mcp` -ს, როგორც დაშორებულ MCP სერვერს. იმ კლიენტებისთვის, რომლებიც ჯერ არ უჭერს მხარს Agent Plugins-ს, დააინსტალირეთ <.localized_link href="/guides/features/agentic-coding/skills">უნარები</.localized_link> ან დააკონფიგურირეთ <.localized_link href="/guides/features/agentic-coding/mcp">MCP სერვერი</.localized_link> ცალკე.

## ავთენტიფიკაცია

უნარების უმეტესობა იყენებს Tuist-ის ბრძანებების სტრიქონის ინტერფეისს, ამიტომ ერთხელ გაიარეთ ავთენტიფიკაცია, სანამ აგენტს პროექტის მონაცემებთან წვდომას სთხოვთ:

```bash
tuist auth login
```

ჰოსტინგული MCP სერვერი საჭიროებისამებრ ითხოვს საკუთარ ავტორიზაციას. იხილეთ <.localized_link href="/guides/features/agentic-coding/mcp">MCP სახელმძღვანელო</.localized_link> კლიენტზე მორგებული კონფიგურაციისა და ავთენტიფიკაციის დეტალებისთვის.
