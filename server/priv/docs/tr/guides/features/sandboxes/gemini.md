---
{
  "title": "Gemini",
  "titleTemplate": ":title · Sandboxes · Özellikler · Kılavuzlar · Tuist",
  "description": "Google'ın Gemini Yönetilen Ajanlarını Tuist Sandbox'larında, Linux veya macOS üzerinde Xcode ve iOS Simülatörleri ile çalıştırın."
}
---
# Gemini {#gemini}

Google, Gemini Yönetilen Ajanlarının akıl yürütme döngüsünü ve modelini çalıştırır ve bir [kendi barındırdığınız ortam](https://aistudio.google.com/docs/agent-environment#self-hosted-environments) ajanın kabuk ve dosya araçlarının nerede yürütüleceğine karar verir. Tuist'e kendi barındırdığınız bir ortam bağladığınızda, onu hedefleyen her etkileşim, Xcode ve iOS Simülatörleri dahil olmak üzere Linux veya macOS üzerinde kalıcı bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> içinde çalışır.

Tuist, kontrol düzlemi yoklayıcısını ve konuk tarafı çalışanı sizin için çalıştırır:

- **Etkileşimler arasında otomatik duraklatma.** Tuist, kontrol düzleminden Google'ın `environments:leaseInteractions` uç noktasını yoklar, bir etkileşim geldiğinde ortamın sandbox'ını devam ettirir ve tur sona erdiğinde tekrar duraklatır. Yalnızca bir yoklayıcıyı ayakta tutmak için boşta bir VM'ye ödeme yapmazsınız.
- **Sandbox içinde uzun ömürlü anahtarlar bulunmaz.** Tuist, `environment_key` anahtarınızı kontrol düzleminde şifreli olarak saklar ve konuk tarafı çalışana yalnızca kısa ömürlü, etkileşim kapsamlı bir `lease_token` verir. `GEMINI_API_KEY` veya `GEMINI_ENVIRONMENT_KEY` anahtarlarınızdan hiçbiri VM'ye girmez.
- **Linux ve macOS.** Firecracker microVM'lerinde standart Linux iş yüklerini çalıştırın veya Apple platformu derlemeleri ve testleri için Xcode ve iOS Simülatörlerine sahip bir macOS sandbox'ı bağlayın.

## Bir ortam bağlayın {#connect}

Hesabınızın **Ayarlar → Entegrasyonlar → Gemini**:

1. Tıklayın **Bağlan** ile Gemini iletişim kutusunu açın.
2. Bir [Gemini API anahtarı](https://aistudio.google.com/apikey), bir **Sandbox şekli** (Linux veya macOS) seçin ve **Bağlan**. Tuist, API anahtarını yalnızca Google'ın API'sinde bir `self_hosted` ortamı oluşturmak için bir kez kullanır, yalnızca döndürülen `environment_key` anahtarını şifreli olarak saklar, hemen yoklamaya başlar ve API anahtarınızı asla kalıcı olarak saklamaz.
3. Kopyalayın **Ortam Kimliği** Gemini kartında gösterilen

Gemini API anahtarınızı Tuist'e göndermemeyi tercih ederseniz, iletişim kutusunu **Mevcut ortam**, olarak değiştirin, ortamı Google ile kendiniz oluşturun (`POST https://generativelanguage.googleapis.com/v1beta/environments` ve `{"mode": "self_hosted"}` ile) ve **Ortam Kimliği** ve **Ortam anahtarı**.

### API ile {#connect-api}

Otomasyon üzerinden bağlanmak için bir hesap yöneticisi olarak kimlik doğrulaması yapın (`export TUIST_TOKEN=$(tuist auth token)`) ve agent-environments uç noktasını çağırın:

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

`vcpus`, `memory_mb` ve `workspace_gb` sandbox şeklini yapılandırır ve `pause_grace_seconds` bir etkileşim bittikten sonra sandbox'ın duraklatılmadan önce ne kadar süre uyanık kalacağını kontrol eder. Desteklenen şekiller ve Xcode sürümleri için <.localized_link href="/guides/features/sandboxes#platforms">Linux ve macOS</.localized_link> sayfasına bakın.

## Etkileşimleri çalıştırın {#run-interactions}

Ortam kimliğini, `environment` parametresi olarak [Google GenAI SDK](https://aistudio.google.com/docs/agent-environment) veya `gemini-api` CLI.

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

Ajanın çalışma alanı Linux'ta `/workspace` ve macOS'te `/Users/runner/work` dizinidir. Tüm yerleşik Gemini ortam araçları (`execute_bash`, `view_file`, `write_to_file`, `replace_file_content`, `list_dir`, `grep_search` ve `find_by_name`) sandbox içinde çalışır ve dosya araçları yalnızca çalışma alanı diziniyle sınırlıdır.

## Kalıcı durum ve yaşam döngüsü {#lifecycle}

Aynı ortam kimliğini hedefleyen tüm etkileşimler tek bir kalıcı sandbox'u paylaşır:

1. **İlk etkileşim:** Tuist, ortamın platformu, Xcode sürümü (macOS için) ve kaynak profiliyle bir sandbox başlatır; VM önyüklenirken arka plan heartbeat sinyalleriyle etkileşim kirasını canlı tutar.
2. **Aktif tur:** Konuk sistemdeki `sbx-worker`, yalnızca kısa ömürlü `lease_token`'ı kullanarak giden HTTPS/WebSocket üzerinden Gemini'ye bağlanır, araç çağrılarını yürütür ve tur tamamlandığında çıkar.
3. **Boşta duraklatma:** `pause_grace_seconds` (varsayılan olarak 30 saniye) sonra Tuist, işlem kaynağı tüketimini durdurmak için sandbox'u duraklatır.
4. **Sonraki etkileşimler:** Bir sonraki etkileşim; disk, klonlanmış depolar, kurulu paketler ve DerivedData korunmuş olarak duraklatılmış sandbox'u devam ettirir.

## Bir ortamın bağlantısını kes {#disconnect}

Tıklayın **Bağlantıyı Kes** ortamın yanındaki **Ayarlar → Entegrasyonlar → Gemini** (veya yoklamayı durdurmak ve saklanan anahtarı kaldırmak için `DELETE /api/accounts/{account_handle}/sandboxes/agent-environments/{id}`)
