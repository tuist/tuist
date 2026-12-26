---
{
  "title": "Gemini",
  "titleTemplate": ":title · Sandboxes · ფუნქციები · გზამკვლევები · Tuist",
  "description": "გაუშვით Google-ის Gemini Managed Agents Tuist Sandboxes-ზე, Linux-ზე ან macOS-ზე Xcode-ითა და iOS სიმულატორებით."
}
---
# Gemini {#gemini}

Google ახორციელებს Gemini Managed Agents-ის აზროვნების ციკლსა და მოდელს, ხოლო [self-hosted გარემო](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) წყვეტს, სად შესრულდება აგენტის shell და ფაილური ინსტრუმენტები. მიუერთეთ self-hosted გარემო Tuist-ს და მასზე მიმართული ყველა ინტერაქცია შესრულდება მუდმივ Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>-ში Linux-ზე ან macOS-ზე, Xcode-ისა და iOS სიმულატორების ჩათვლით.

Tuist თქვენთვის უზრუნველყოფს control-plane poller-სა და in-guest worker-ს:

- **ავტომატური პაუზა ინტერაქციებს შორის.** Tuist-ის control plane ახორციელებს Google-ის `environments:leaseInteractions` endpoint-ის გამოკითხვას, აგრძელებს გარემოს sandbox-ის მუშაობას ინტერაქციის მიღებისას და კვლავ აჩერებს მას ციკლის დასრულებისთანავე. თქვენ არ გიწევთ გადახდა უმოქმედო VM-ისთვის მხოლოდ იმისთვის, რომ poller-ი აქტიური დარჩეს.
- **sandbox-ში არ არის ხანგრძლივი მოქმედების გასაღებები.** Tuist ინახავს თქვენს `environment_key`-ს დაშიფრულად control plane-ში და სტუმარ worker-ს გადასცემს მხოლოდ მოკლევადიან, ინტერაქციაზე მორგებულ `lease_token`-ს. არც თქვენი `GEMINI_API_KEY` და არც `GEMINI_ENVIRONMENT_KEY` არასდროს ხვდება VM-ში.
- **Linux და macOS.** გაუშვით სტანდარტული Linux workload-ები Firecracker microVM-ებზე, ან მიუერთეთ macOS sandbox Xcode-ითა და iOS სიმულატორებით Apple-ის პლატფორმების ბილდებისა და ტესტებისთვის.

## გარემოს მიერთება {#connect}

მიუერთეთ თქვენი ანგარიშის **პარამეტრები → ინტეგრაციები → Gemini**:

1. დააწკაპუნეთ **დაკავშირებას** Gemini დიალოგის გასახსნელად.
2. ჩასვით [Gemini API გასაღები](https://aistudio.google.com/apikey), აირჩიეთ **Sandbox-ის ფორმა** (Linux ან macOS) და დააჭირეთ **დაკავშირებას**. Tuist API გასაღებს ერთხელ იყენებს Google-ის API-ზე `self_hosted` გარემოს შესაქმნელად, ინახავს მხოლოდ დაბრუნებულ `environment_key`-ს დაშიფრულად, იწყებს გამოკითხვას დაუყოვნებლივ და არასდროს ინახავს თქვენს API გასაღებს.
3. დააკოპირეთ **Environment ID** რომელიც ნაჩვენებია Gemini ბარათზე.

თუ გირჩევნიათ არ გაუგზავნოთ თქვენი Gemini API გასაღები Tuist-ს, გადაართვით დიალოგი **არსებული გარემო**, შექმენით გარემო თავად Google-ის საშუალებით (`POST https://generativelanguage.googleapis.com/v1beta/environments` პარამეტრით `{"mode": "self_hosted"}`) და ჩასვით მისი **Environment ID** და **Environment key**.

### API გასაღებით {#connect-api}

ავტომატიზაციიდან მისაკავშირებლად, გაიარეთ ავტორიზაცია ანგარიშის ადმინისტრატორის სახელით (`export TUIST_TOKEN=$(tuist auth token)`) და გამოიძახეთ agent-environments endpoint:

```bash
curl -fsSL -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" \
  -H "Content-Type: application/json" \
  -d "{
    \"kind\": \"gemini_managed_agents\",
    \"gemini_api_key\": \"$GEMINI_API_KEY\",
    \"name\": \"Gemini macOS\",
    \"platform\": \"darwin\",
    \"xcode_version\": \"26.1.1\"
  }"
```

`vcpus`, `memory_mb` და `workspace_gb` აკონფიგურირებს sandbox-ის ფორმას, ხოლო `pause_grace_seconds` აკონტროლებს, თუ რა დროით რჩება sandbox გაღვიძებული ინტერაქციის დასრულების შემდეგ პაუზამდე. მხარდაჭერილი ფორმებისა და Xcode-ის ვერსიებისთვის იხილეთ <.localized_link href="/guides/features/sandboxes#platforms">Linux და macOS</.localized_link>.

## ინტერაქციების გაშვება {#run-interactions}

გადაეცით environment ID როგორც `environment` პარამეტრი [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) ან `gemini-api` CLI.

### Python SDK {#python-sdk}

```python
from google import genai

client = genai.Client(http_options={"api_version": "v1beta"})

# First interaction boots the sandbox and runs tools inside it
interaction = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Clone https://github.com/my-org/my-app into the workspace and run the test suite.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
)
print(interaction.output_text)

# Follow-up interaction resumes the same sandbox with all files and build caches intact
follow_up = client.interactions.create(
    agent="antigravity-preview-09-2026",
    input="Fix the failing test and re-run it.",
    environment="YOUR_GEMINI_ENVIRONMENT_ID",
    previous_interaction_id=interaction.id,
)
print(follow_up.output_text)
```

### Gemini API CLI {#gemini-cli}

```bash
gemini-api agent run \
  "Create hello.txt and run uname -a in bash." \
  --agent antigravity-preview-09-2026 \
  --body "{\"environment\": \"$GEMINI_ENVIRONMENT_ID\"}"
```

აგენტის სამუშაო სივრცე არის `/workspace` Linux-ზე და `/Users/runner/work` macOS-ზე. Gemini-ის გარემოს ყველა ჩაშენებული ინსტრუმენტი (`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search` და `find_by_name`) გაშვებულია სენდბოქსის შიგნით, სადაც ფაილურ ინსტრუმენტებს მოქმედება შეზღუდული აქვთ მხოლოდ სამუშაო დირექტორიაში.

## მუდმივი მდგომარეობა და სიცოცხლის ციკლი {#lifecycle}

ერთი და იგივე გარემოს ID-ზე ორიენტირებული ყველა ურთიერთქმედება იყენებს ერთ მუდმივ სენდბოქსს:

1. **პირველი ურთიერთქმედება:** Tuist უშვებს სენდბოქსს გარემოს პლატფორმით, Xcode-ის ვერსიით (macOS-ზე) და რესურსების კონფიგურაციით, რაც ფონური სიგნალებით აგრძელებს ურთიერთქმედების ლიზინგს მანამ, სანამ VM ჩაიტვირთება.
2. **აქტიური სვლა:** VM-ის შიგნით არსებული `sbx-worker` უკავშირდება Gemini-ს გამავალი HTTPS/WebSocket-ით, იყენებს მხოლოდ მოკლევადიან `lease_token`-ს, ასრულებს ინსტრუმენტების გამოძახებებს და ასრულებს მუშაობას სვლის დასრულებისას.
3. **უქმი პაუზა:** `pause_grace_seconds`-ის (ნაგულისხმევად 30 წამი) გასვლის შემდეგ, Tuist აჩერებს სენდბოქსს, რათა შეწყვიტოს გამოთვლითი რესურსების მოხმარება.
4. **შემდგომი ურთიერთქმედებები:** შემდეგი ურთიერთქმედება აღადგენს შეჩერებულ სენდბოქსს შენარჩუნებული დისკით, კლონირებული რეპოზიტორიებით, დაინსტალირებული პაკეტებითა და DerivedData-ით.

## გარემოს გათიშვა {#disconnect}

დააწკაპუნეთ **გათიშვა** გარემოს გვერდით **პარამეტრები → ინტეგრაციები → Gemini** (ან `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`) პოლინგის შესაჩერებლად და მისი შენახული გასაღების წასაშლელად.
