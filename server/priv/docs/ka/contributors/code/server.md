---
{
  "title": "სერვერი",
  "titleTemplate": ":title · კოდი · კონტრიბუტორები · Tuist",
  "description": "შეიტანეთ წვლილი Tuist სერვერის განვითარებაში."
}
---
# სერვერი {#server}

წყარო: [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## რისთვის გამოიყენება {#what-it-is-for}

სერვერი უზრუნველყოფს Tuist-ის სერვერის მხარეს ფუნქციებს, როგორიცაა ავთენტიფიკაცია, ანგარიშები და პროექტები, ქეშის შენახვა, ინსაითები, პრივიუები, რეგისტრი და ინტეგრაციები (GitHub, Slack და SSO). ეს არის Phoenix/Elixir აპლიკაცია Postgres-ითა და ClickHouse-ით.

## როგორ შეიტანოთ წვლილი {#how-to-contribute}

სერვერში წვლილის შეტანა მოითხოვს CLA-ზე ხელმოწერას (`server/CLA.md`).

### ლოკალურად მომზადება {#set-up-locally}

```bash
cd server
mise install

# Dependencies
brew services start postgresql@16
mise run clickhouse:start

# Install dependencies + set up the database
mise run install

# Run the server
mise run dev
```

გახსენით `http://localhost:8080` თქვენს ბრაუზერში. დეველოპმენტის დროს, შესვლის გვერდი შეიცავს **შესვლა სატესტო მომხმარებლით** ღილაკს, რომელიც შეგიყვანთ წინასწარ შექმნილ ანგარიშში (`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> პირველი მხარის დეველოპერები ტვირთავენ დეველოპერულ საიდუმლოებებს 1Password-იდან fnox-ის საშუალებით — `mise run dev` სერვერს გარს აკრავს `fnox exec` (იხილეთ `server/fnox.toml`). გარე კონტრიბუტორებს არ სჭირდებათ 1Password-ზე წვდომა; სერვერი ლოკალურად მუშაობს მის გარეშე. OAuth, Stripe და სხვა მესამე მხარის ინტეგრაციები გამორთული იქნება, მაგრამ ძირითადი ფუნქციონალი მუშაობს.

### ლოკალური Helm ტესტირება {#local-helm-testing}

სრული სტეკის გაშვება თქვენს კომპიუტერზე შეგიძლიათ გამოყენებით [kind](https://kind.sigs.k8s.io/) და ჩაშენებული mise ამოცანებით. ეს აგებს Docker იმიჯებს ლოკალურად, ქმნის kind კლასტერს, აყენებს chart-ს და ავტომატურად ახდენს ყველა სერვისის პორტების გადამისამართებას:

```bash
# Deploy everything (builds images from source)
mise run helm:up --license "YOUR_LICENSE_KEY"

# Include the observability stack (Grafana, Prometheus, Loki, Tempo)
mise run helm:up --license "YOUR_LICENSE_KEY" --observability

# Check status
mise run helm:status

# Tear down
mise run helm:down
```

**წინაპირობები:** `docker`, `kind`, `helm`, და `kubectl`.

### ტესტები და ფორმატირება {#tests-and-formatting}

- ტესტები: `mix test`
- ფორმატი: `mise run format`
