---
{
  "title": "Claude",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "გაუშვით Claude Managed Agents სესიები და Claude Code ღრუბლოვანი სესიები (claude.ai, დესკტოპ და მობილური აპები, და claude --cloud) Tuist Sandboxes-ზე, Linux-ზე ან macOS-ზე."
}
---
# Claude {#claude}

Anthropic უზრუნველყოფს Claude-ის აგენტის ციკლს, ხოლო *თვითჰოსტინგის გარემო* წყვეტს, სად გაეშვება Claude-ის ინსტრუმენტები. დააკავშირეთ ის Tuist-თან და მასში ყველა სესიას მიიღებს საკუთარ Tuist <.localized_link href="/guides/features/sandboxes">sandbox-ს</.localized_link>, Linux-ზე ან macOS-ზე. Tuist უზრუნველყოფს worker-ებსა და runner-ებს, რომლებიც ამ გარემოებს სჭირდებათ, ასე რომ თქვენ არაფრის ჰოსტინგი არ გჭირდებათ.

არსებობს გარემოს ორი ტიპი, თითოეული Claude-ის პროდუქტისთვის:

- **[Claude Managed Agents](#managed-agents)**: სესიები, რომლებსაც იწყებთ Claude API-ით ან Tuist-ის agent-sessions API-ით. თქვენ ქმნით გარემოს (`env_…`) [Claude Console](https://platform.claude.com/environments)-ში, და თითოეულ სესიას შეუძლია აირჩიოს Linux ან macOS.
- **[Claude Code](#claude-code)**: ღრუბლოვანი სესიები, რომლებსაც დეველოპერები იწყებენ claude.ai-დან, Claude-ის დესკტოპ და მობილური აპებიდან და `claude --cloud`-დან. Claude Team ან Enterprise Owner ქმნის გარემოებს (`ccpool_…`) claude.ai-ის ადმინისტრატორის პარამეტრებში, თითო თითოეული პლატფორმისთვის, და დეველოპერები ირჩევენ Linux-ს ან macOS-ს გარემოს არჩევით.

ორივე მათგანი დაკავშირებულია Tuist API-ის მეშვეობით ანგარიშის ადმინისტრატორის მიერ. გაიარეთ ავთენტიფიკაცია `tuist auth login`-ით, შემდეგ:

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### გარემოს დაკავშირება {#managed-agents-connect}

დააკავშირეთ თქვენი ანგარიშის **Settings → Integrations → Claude**. ფორმა ითხოვს თვითჰოსტინგის გარემოს და იმ ავთენტიკაციის მონაცემებს, რომლითაც Tuist იწყებს სესიებს:

1. **შექმენით გარემო.** Claude Console-ში, შექმენით თვითჰოსტინგის გარემო [Environments](https://platform.claude.com/environments) გვერდზე, გახსენით ის და დააჭირეთ **Generate environment key**. Anthropic გარემოს გასაღებებს მხოლოდ Console-ში აგენერირებს.
2. **აირჩიეთ ავთენტიკაციის მონაცემები** ფორმის თავში არსებული სელექტორით (იხილეთ ქვემოთ).
3. **ჩასვით გარემოს ID და გასაღები** და აირჩიეთ გარემოს sandbox-ების პლატფორმა და ფორმა.

Tuist იღებს გარემოს ავთენტიკაციის მონაცემებით სანამ რაიმეს შეინახავს, ამიტომ არასწორი ავთენტიკაციის მონაცემები, ID ან სამუშაო სივრცე ფორმაში შეცდომას გამოიწვევს. ის ინახავს გასაღებებს დაშიფრულად და მათ აღარასდროს აჩვენებს. ერთ წუთში, Tuist იწყებს გარემოს სესიების მომსახურებას. ფორმებისთვის იხილეთ <.localized_link href="/guides/features/sandboxes#platforms">Linux და macOS</.localized_link>.

#### API გასაღებით {#managed-agents-connect-api-key}

ნაგულისხმევი და sandbox-ების გამოსაცდელად ყველაზე სწრაფი გზა. ჩასვით API გასაღები დეველოპერის როლით გარემოს სამუშაო სივრცეში. ინტეგრაცია მონიშნავს გარემოებს, რომლებიც იყენებენ API გასაღებს; სანამ ერთს დაეყრდნობით, სჯობს დააკავშიროთ ის ფედერირებული იდენტობით, რათა Tuist-მა არ ინახოს ხანგრძლივი მოქმედების გასაღები.

#### ფედერირებული იდენტობით {#managed-agents-connect-federated}

Tuist ავთენტიფიცირდება Anthropic-ის [Workload Identity Federation](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation), რათა არასდროს მისცეთ მას Anthropic API-ის გასაღები. თქვენ გჭირდებათ ადმინისტრატორის როლი თქვენს Anthropic ორგანიზაციაში.

1. **ენდეთ Tuist-ს.** ფორმა აჩვენებს თქვენი ანგარიშის გამომცემელ URL-ს და სუბიექტის პრეფიქსს. Claude Console-ში გახსენით [Workload identity](https://platform.claude.com/settings/workload-identity-federation), დააჭირეთ **Connect workload**, აირჩიეთ **Custom OIDC**,  და შეიყვანეთ ისინი `workspace:developer` სკოპით. დაამატეთ ვიზარდის მიერ შექმნილი სერვისის ანგარიში გარემოს სამუშაო სივრცეს.
2. **შეიყვანეთ ID-ები.** ორგანიზაციის ID არის **Settings → Organization**  ხოლო სამუშაო სივრცის ID - **Settings → Workspaces**. Connect workload ასრულების შემდეგ აჩვენებს სერვისის ანგარიშისა და ფედერაციის წესის ID-ებს, ხოლო წესის გვერდი Workload identity-ში მათ კიდევ ერთხელ აჩვენებს. არცერთი მათგანი არ არის საიდუმლო. თუ Anthropic უარყოფს Tuist-ის ტოკენს, Console-ის [ავთენტიფიკაციის ისტორია](https://platform.claude.com/settings/workload-identity-federation?tab=history)  აჩვენებს მიზეზს.

#### API-ით {#managed-agents-connect-api}

ავტომატიზაციიდან დასაკავშირებლად, შექმენით საკუთარი ჰოსტინგის მქონე გარემო [Claude Console](https://platform.claude.com/environments), შექმენით მისი გასაღები და გაუგზავნეთ ორივე Tuist-ს:

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

Tuist-ის API-ის მეშვეობით სესიების დასაწყებად, ასევე გაუგზავნეთ ან ოთხივე ფედერაციის ID (იხ. [დაკავშირება API გასაღების გარეშე](#managed-agents-federation)) ან `anthropic_api_key`. გარემო გაეშვება Linux-ზე, თუ არ გადასცემთ `"platform": "darwin"`-ს; `vcpus`, `memory_mb` და `workspace_gb` ცვლიან მისი სენდბოქსების კონფიგურაციას, ხოლო `xcode_version` - [Xcode](#xcode) -ის ვერსიას მისი macOS სენდბოქსებისთვის.

### სესიის დაწყება {#managed-agents-sessions}

თითოეული სესია გაეშვება გარემოს პლატფორმაზე, თუ სესია სხვა პლატფორმას არ მოითხოვს.

**Claude API-ით**, შექმენით სესია ჩვეულებრივად გარემოს ID-ით და დააყენეთ `tuist_platform` სესიის მეტამონაცემებში `macos` ან `linux` მნიშვნელობაზე:

```bash
curl https://api.anthropic.com/v1/sessions \
  -H "x-api-key: $ANTHROPIC_API_KEY" \
  -H "anthropic-version: 2023-06-01" \
  -H "anthropic-beta: managed-agents-2026-04-01" \
  -H "content-type: application/json" \
  -d '{
    "agent": "agent_...",
    "environment_id": "env_...",
    "metadata": {
      "tuist_platform": "macos",
      "repository_url": "https://github.com/my-org/my-app"
    }
  }'
```

`repository_url` და, სურვილისამებრ, `repository_ref` (ბრანჩი ან კომიტი) აიძულებს Tuist-ს, დაკლონოს საჯარო რეპოზიტორია სენდბოქსში აგენტის პირველ სვლამდე.

**Tuist-ის agent-sessions API-ით**, Tuist ქმნის აგენტს და სესიას თქვენთვის და კლონავს კერძო GitHub რეპოზიტორიებს, რომლებიც დაკავშირებულია თქვენს Tuist ანგარიშთან:

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-sessions" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "prompt": "Fix the failing snapshot tests",
    "platform": "darwin",
    "repository_url": "https://github.com/my-org/my-app",
    "repository_ref": "main"
  }'
```

როდესაც ანგარიშს აქვს ერთზე მეტი გარემო, გადაეცით `agent_environment_id`. თქვენ შეგიძლიათ მიყვეთ სესიას `GET /agent-sessions/{id}/events`-ით, უპასუხოთ `POST /agent-sessions/{id}/messages`-ით და დაასრულოთ ის `POST /agent-sessions/{id}/archive`-ით.

რეპოზიტორია განთავსდება `/workspace`-ში Linux-ზე და `/Users/runner/work`-ში macOS-ზე. სესიის სენდბოქსი ჩერდება აგენტის მიერ სვლის დასრულების შემდეგ და განახლდება შემდეგი შეტყობინებისას.

### აირჩიეთ სესიის Xcode {#managed-agents-xcode}

სესიის Mac იტვირთება მანამ, სანამ Claude რაიმე ინსტრუმენტს გაუშვებს, ამიტომ Claude-ს არ შეუძლია აირჩიოს საკუთარი Xcode. ვინც ქმნის სესიას, ის ირჩევს მას, ისევე როგორც macOS-ს. Tuist იყენებს პირველს ამ ჩამონათვალიდან, რომელიც დაყენებულია:

1. `xcode_version` Tuist-ის agent-sessions API-ში, `platform`-ის გვერდით. ვერსია, რომელსაც Tuist არ გთავაზობთ, უარყოფილი იქნება სესიის შექმნისას, ასევე მოგეწოდებათ იმ ვერსიების სია, რომელთა არჩევაც შეგიძლიათ.
2. `tuist_xcode_version` სესიის მეტამონაცემებში, როდესაც სესიას Claude API-ით ქმნით:

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. გარემოს `xcode_version`, როცა სესია გარემოს პლატფორმაზე ეშვება.
4. ნაგულისხმევი Xcode.

Xcode პლატფორმის გარეშე macOS-ს ითხოვს. რაც უნდა იცოდეთ:

- **სესია ინარჩუნებს თავის Xcode-ს.** მისი სენდბოქსი ერთხელ იტვირთება და მოგვიანებით შეტყობინება ან შეცვლილი მეტამონაცემები მას ვერ გადაიტანს. სხვა Xcode-ისთვის გამოიყენეთ ახალი სესია.
- **Tuist ამოწმებს მეტამონაცემებს პირველივე მორიგის მიღებისას.** თუ `tuist_xcode_version` ისეთ Xcode-ს მიუთითებს, რომელსაც Tuist არ გთავაზობთ, Tuist წყვეტს ამ მოთხოვნას სენდბოქსის გაშვების გარეშე და აღრიცხავს ხელმისაწვდომ ვერსიებს. გამოიყენეთ Tuist-ის agent-sessions API შეცდომის მისაღებად სესიის შექმნისას.
- **macOS გარემოში Tuist იცდის ვარაუდის ნაცვლად.** თუ Tuist ვერ კითხულობს ახალი სესიის მეტამონაცემებს, ის აჩერებს მორიგს და ხელახლა ცდის გარემოს Xcode-ის ჩატვირთვის ნაცვლად.

> [!WARNING]
> ნებისმიერს, ვისაც შეუძლია სესიების შექმნა იმ Claude სამუშაო სივრცეში, რომელიც ფლობს გარემოს, შეუძლია გაუშვას სესიები თქვენს Tuist ანგარიშზე და მოითხოვოს macOS და მისი Xcode სესიის მეტამონაცემებით. შესაბამისად შეზღუდეთ წვდომა ამ სამუშაო სივრცეზე.

### დაკავშირება API გასაღების გარეშე {#managed-agents-federation}

პანელი ამას თქვენთვის ასეწყობს. API-ის მეშვეობით, Tuist იგივე პრინციპით მუშაობს: ყველა ანგარიშს აქვს საკუთარი OpenID Connect გამომცემელი Tuist-ში, `https://tuist.dev/oidc/accounts/<account id>`, და ხელს აწერს მოკლევადიან ტოკენს Anthropic-ის ყველა გამოძახებისთვის, რომელსაც შემდეგ ცვლის Anthropic-ის წვდომის ტოკენში, რომელიც რამდენიმე წუთი მოქმედებს. ფედერაციის წესი, რომელიც ენდობა თქვენს გამომცემელს, არასდროს მიიღებს ტოკენებს, რომლებსაც Tuist სხვა ანგარიშებისთვის გასცემს.

- ყველა აგენტის გარემოს პასუხი შეიცავს `federation_issuer_url` და `federation_subject` (`account:123:agent-environment:456`). კონსოლის Custom OIDC ოსტატში, გამოიყენეთ გამომცემელი URL და ან ზუსტად ეს subject, რომ დაუშვათ მხოლოდ ეს გარემო, ან `account:123:*`, რომ დაუშვათ ანგარიშის ყველა გარემო. პანელის დაყენების შემოწმებები იყენებს subject-ს `account:123:setup`, რომელსაც მხოლოდ პრეფიქსი უშვებს. გამოიყენეთ scope `workspace:developer`.
- გააგზავნეთ ორგანიზაციის, სამუშაო სივრცის, სერვისის ანგარიშისა და წესის ID-ები, როგორც `anthropic_organization_id`, `anthropic_workspace_id`, `anthropic_service_account_id` და `anthropic_federation_rule_id`, შექმნისას ან `PATCH /agent-environments/{id}`-ით. როცა გარემოს აქვს ორივე ID და API გასაღები, Tuist იყენებს ფედერაციას.

> [!NOTE]
> Anthropic იღებს გამომცემლის გასაღებებს HTTPS-ით 443 პორტზე საჯარო ჰოსტისგან. თუ თქვენი საკუთარი ჰოსტინგის Tuist სერვერი ინტერნეტიდან მიუწვდომელია, აირჩიეთ **inline** JWKS წყარო კონსოლში და ჩასვით გასაღებების ნაკრები, რომელსაც თქვენი სერვერი გასცემს მისამართზე `<issuer>/jwks.json`. ჩასვით ის ხელახლა ყოველ ჯერზე, როცა Tuist-ის ხელმოწერის გასაღები იცვლება, რაც ხდება მაშინ, როცა სერვერის `TUIST_SECRET_KEY_TOKENS` (ან, თუ ის დაყენებული არ არის, `TUIST_SECRET_KEY_BASE`) იცვლება.

## Claude Code {#claude-code}

Claude Code-ის ღრუბლოვანი სესიები არის ის, რომლებსაც დეველოპერები იწყებენ [claude.ai/code](https://claude.ai/code), Claude-ის დესკტოპ და მობილური აპლიკაციები და `claude --cloud`. ისინი ირჩევენ, სად გაეშვება სესია მისი გარემოს მიხედვით, ამიტომ თქვენ აკავშირებთ ერთ გარემოს თითოეული პლატფორმისთვის, რომლის შეთავაზებაც გსურთ.

### გარემოების დაკავშირება {#claude-code-connect}

1. Claude-ის ორგანიზაციის მფლობელი რთავს **საკუთარი ჰოსტინგის გარემოების დაშვება** გვერდზე [ღრუბლოვანი გარემოები](https://claude.ai/admin-settings/cloud-environments) ადმინისტრატორის გვერდზე. ამას სჭირდება Team ან Enterprise გეგმა; იხილეთ Anthropic-ის [საკუთარი ჰოსტინგის გარემოები](https://code.claude.com/docs/en/self-hosted-environments) სახელმძღვანელოს.
2. იმავე გვერდზე შექმენით საკუთარი ჰოსტინგის გარემო თითოეული პლატფორმისთვის, დეველოპერებისთვის ხილული სახელით, მაგალითად **Tuist Linux** და **Tuist macOS**. დააკოპირეთ თითოეული გარემოს `ccpool_…` ID და მისი გარემოს გასაღები, რომელიც მხოლოდ ერთხელ ჩანს.
3. დააკავშირეთ თითოეული გარემო თქვენს Tuist-ის ანგარიშთან, სადაც `kind` დაყენებულია როგორც `claude_code` და მისი პლატფორმა:

   ```bash
   curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
     -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
     -d '{
       "kind": "claude_code",
       "platform": "darwin",
       "name": "Tuist macOS",
       "anthropic_environment_id": "ccpool_...",
       "environment_key": "<environment key>"
     }'
   ```

   გაიმეორეთ `"platform": "linux"`-ით და მეორე გარემოს ID-ითა და გასაღებით.

წუთში გარემოები მზად იქნება სესიების მისაღებად. არააქტიური სესია თავის სენდბოქსს 30 წუთის განმავლობაში აგრძელებინებს მუშაობას, შემდეგ კი აჩერებს; სესიის შემდეგი შეტყობინება იმავე სენდბოქსს განაახლებს. ლოდინის დრო შეცვალეთ `max_idle_seconds`-ით (3600-მდე).

### აირჩიეთ Linux ან macOS {#claude-code-choose}

დეველოპერები ირჩევენ გარემოს და მასთან ერთად პლატფორმასაც, როდესაც იწყებენ ღრუბლოვან სესიას:

- **claude.ai, დესკტოპისა და მობილური აპები:** აირჩიეთ **Tuist Linux** ან **Tuist macOS** ახალი სესიის გარემოს ამომრჩევში.
- **Claude Code CLI:** გაუშვით `/remote-env` `claude`-ში და აირჩიეთ გარემო სახელით. `claude --cloud "<task>"` შემდეგ გაეშვება მასზე. ერთი სესიისთვის ასარჩევად გადაეცით მისი ID: `claude --cloud "<task>" --environment ccpool_...`.
- **მთელი გუნდის ან რეპოზიტორიისთვის:** დააყენეთ ნაგულისხმევი გარემოს ID Claude Code-ის [პარამეტრებში](https://code.claude.com/docs/en/settings), მაგალითად, რეპოზიტორიის `.claude/settings.json`-ში:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

ამ გარემოებში სესიები თქვენი ორგანიზაციის Claude Code-ის გამოყენებას ჩვეულებრივად იყენებენ და მათი სენდბოქსები თქვენი Tuist-ის ანგარიშში აისახება.

### აირჩიეთ Xcode {#xcode}

თითოეული macOS გარემო ჩატვირთავს ერთ <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link>-ს, ნაგულისხმევად, თუ არ დააკავშირებთ მას `xcode_version`-ით, მაგალითად `"xcode_version": "26.1.1"`. ერთზე მეტის შესათავაზებლად, დააკავშირეთ გარემო თითოეულისთვის და დაარქვით მათი სახელები, მაგალითად **Tuist macOS · Xcode 26.1.1**. დეველოპერები შემდეგ ირჩევენ Xcode-ს გარემოს არჩევით.

გარემოს სხვა Xcode-ზე გადასატანად განაახლეთ ის:

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

ახალი სესიები მიიღებენ ახალ Xcode-ს, ხოლო სესიები, რომლებსაც უკვე აქვთ სენდბოქსი, შეინარჩუნებენ მათს. `null` დააბრუნებს ნაგულისხმევზე. იგივე ეხება Managed Agents გარემოებს, რომელთა სესიებსაც შეუძლიათ [აირჩიონ საკუთარი](#managed-agents-xcode).

### სესიების სწრაფი გაშვება და ბილდები {#claude-code-caching}

- **Tuist ქეში:** სესიები იღებენ `TUIST_URL`-ს და, როცა თქვენს ანგარიშს აქვს ქეში იმავე რეკში, `TUIST_CACHE_ENDPOINT`-ს. Tuist CLI და `tuist_ex` Mix ამოცანები სესიაში ავტომატურად შედიან სესიის იდენტობის ტოკენით. იხილეთ <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code სესიები</.localized_link> ავთენტიფიკაციის სახელმძღვანელოში.
- **ქეშირებული ჩექაუთები:** როდესაც თქვენი ანგარიშის Tuist GitHub აპს შეუძლია წაიკითხოს სესიის რეპოზიტორი, ახალი სესია იწყება იმავე ქეშირებული ჩექაუთიდან, რომელსაც თქვენი Tuist რანერები იყენებენ, ასე რომ ის იღებს მხოლოდ იმ კომიტებს, რომლებიც აკლია, კლონირების ნაცვლად. როდესაც სესია მთავრდება, ის აბრუნებს ნაგულისხმევი ბრენჩის უახლესი კომიტის ობიექტებს, რაც ქეშირებულ ჩექაუთს აქტუალურს ინახავს მაშინაც კი, როცა რეპოზიტორიები CI-ს Tuist-ზე არ უშვებენ. მას განაახლებს მხოლოდ კომიტი, რომელსაც GitHub ანგარიშებს ნაგულისხმევი ბრენჩისთვის; სესიის საკუთარი ბრენჩები მას ვერასდროს განაახლებენ. ამის გასათიშად გამორთეთ სენდბოქსები ან წაშალეთ აპი.
- **macOS:** Mac-ი იზიარებს Claude Code-ის ბილდის სესიებს თითოეულ VM-თან, ასე რომ ახალი სესია მას თავიდან არ ჩამოტვირთავს.

## გამოიყენეთ Mac sidecar ნებისმიერი Claude Code სესიიდან {#remote-mac}

Linux-ზე გაშვებულ Claude Code-ის სესიებს, როგორიცაა ღრუბლოვანი სესიები Anthropic-ის ჰოსტინგ გარემოში, მაინც შეუძლიათ Apple-ის პლატფორმის კოდის კომპილაცია და ტესტირება Tuist-ის macOS სენდბოქსზე, რომელიც Mac sidecar-ად გამოიყენება, როგორც აღწერილია <.localized_link href="/guides/features/sandboxes#coding-agents">Mac sidecar კოდინგ-აგენტებისთვის</.localized_link>-ში. განსხვავებით **Tuist macOS** გარემოსგან, სესია ინარჩუნებს საკუთარ გარემოს.

ერთ **Tuist Linux** გარემოში არაფერია დასაყენებელი: Tuist CLI და Tuist MCP სერვერი უკვე დაინსტალირებულია და სესიის იდენტობით შედის.

Anthropic-ის ჰოსტინგზე არსებულ გარემოში ღრუბლოვანი სესიებისთვის:

1. გახადეთ Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP სერვერი</.localized_link> ხელმისაწვდომი სესიებისთვის: დაამატეთ `https://tuist.dev/mcp` როგორც კონექტორი claude.ai-ში და ჩართეთ ის სესიისთვის, ან განაცხადეთ ის რეპოზიტორიის კომიტირებულ `.mcp.json`-ში.
2. დააინსტალირეთ Tuist CLI გარემოს [setup სკრიპტში](https://code.claude.com/docs/en/cloud-environments#setup-scripts), მაგალითად, `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` ბრძანებით.
3. შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `account:sandboxes:write` სკოუპით და დაამატეთ ის გარემოს [გარემოს ცვლადებში](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) `TUIST_TOKEN` სახელით. გარემოს ყველა მომხმარებელს შეუძლია მისი წაკითხვა, ამიტომ მიანიჭეთ მას სხვა სკოუპი მხოლოდ იმ შემთხვევაში, თუ მათ ასევე შეუძლიათ თქვენი ქეშის გამოყენება: Mac-ის ბრძანებები იღებენ <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">ქეშზე წვდომას</.localized_link> მხოლოდ იმ ფარგლებში, რა ფარგლებშიც ტოკენს აქვს, ამიტომ დაამატეთ `ci`, რომ Mac-ზე ბილდებმა შეძლონ თქვენი ქეშის წაკითხვა და ჩაწერა.
4. მისცით გარემოს Tuist-თან წვდომა. Anthropic-ის ნაგულისხმევი **სანდო** ქსელური წვდომა არ მოიცავს `tuist.dev`-ს, ამიტომ აირჩიეთ **მორგებული**, შეინარჩუნეთ ნაგულისხმევი დომეინები და დაამატეთ `tuist.dev` **დაშვებულ დომეინებში**. CLI ტვირთავს სესიის ფაილებს Mac-ზე `tuist.dev`-ის მეშვეობით, ამიტომ მას სხვა დომეინი არ სჭირდება.

Mac-ს აქვს Tuist CLI და უშვებს პროექტის საკუთარ ვერსიას, როდესაც ის მყარდება mise-ის მეშვეობით; Tuist 4.218.0 და უფრო ახალი ვერსიები ავტომატურად შედიან თქვენი ანგარიშის ქეშში თითოეული ბრძანების დროს.

### მზა Mac-ები {#remote-mac-snapshots}

დააკომიტეთ `[sandbox.macos]` setup-ი რეპოზიტორიაში <.localized_link href="/guides/features/sandboxes#ready-macs">მზა Mac-ებისთვის</.localized_link>, რომლებიც მუშაობს ყველა აგენტისთვის და აქვთ პრიორიტეტი. ალტერნატიულად, **Tuist Linux** გარემოს შეუძლია წინასწარ მოამზადოს ეს Mac-ები. დააყენეთ მისი macOS setup სკრიპტი API-ის მეშვეობით (`macos_setup_script` მისამართზე `PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}`), მაგალითად:

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

როდესაც Claude ქმნის Mac-ს თქვენს ერთ-ერთ Tuist პროექტთან დაკავშირებული რეპოზიტორიისთვის, `create_sandbox` იღებს რეპოზიტორიას და Mac-ი იტვირთება ამ რეპოზიტორიის სნეპშოტიდან Xcode-სთვის: ნაგულისხმევი ბრანჩი კლონირდება `~/work/<name>`-ში, სკრიპტი უკვე გაშვებულია იქ და ბილდის პროდუქტები მზადაა. პირველი `tuist sandbox sync` აგზავნის მხოლოდ იმ ფაილებს, რომლებიც განსხვავდება იმ კომიტისგან, ამიტომ Xcode აკომპილირებს მხოლოდ იმ ნაწილს, რაც მათ შეცვალეს. რეპოზიტორიისა და Xcode-ს პირველი Mac-ი იტვირთება ცარიელად და მისი სნეპშოტი აიგება უქმე Mac-ზე, ერთი საათის განმავლობაში, მის შემდეგ მომდევნო Mac-ებისთვის. სკრიპტის, Xcode-ს ან იმიჯის შეცვლა მას ხელახლა აგებს. სნეპშოტი ინარჩუნებს იმიჯის სიმულატორებს და შლის მათ, რომლებიც სკრიპტმა შექმნა, და ამ Mac-ებიდან თითოეული იწყებს იმიჯის უახლესი Pro iPhone-ის (iPhone 18 Pro Xcode 27.2-ზე) ჩატვირთვას გაშვებისთანავე, ასე რომ ის მზად იქნება პირველი ბილდის დასრულებისთვის; ააგეთ ამ სიმულატორისთვის სკრიპტშიც, რათა სესიის ბილდებმა მისთვის სნეპშოტი ხელახლა გამოიყენონ.

Claude შლის Mac-ს ამოცანის დასრულებისას. უყურადღებოდ მიტოვებული Mac-ი უქმობისას პაუზდება და 30 დღის პაუზის შემდეგ იშლება. ამ გზით შექმნილი Mac-ები ითვლება თქვენი Tuist-ის ანგარიშისთვის, ნებისმიერი სხვა სენდბოქსის მსგავსად.
