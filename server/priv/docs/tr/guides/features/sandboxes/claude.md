---
{
  "title": "Claude",
  "titleTemplate": ":title · Sandboxes · Özellikler · Kılavuzlar · Tuist",
  "description": "Claude Managed Agents oturumlarını ve Claude Code bulut oturumlarını (claude.ai, masaüstü ve mobil uygulamalar ve claude --cloud) Tuist Sandboxes üzerinde, Linux veya macOS'ta çalıştırın."
}
---
# Claude {#claude}

Anthropic, Claude'un ajan döngüsünü çalıştırır ve bir *kendi barındırdığınız ortam* Claude'un araçlarının nerede çalışacağına karar verir. Birini Tuist'e bağlayın ve içindeki her oturum, Linux veya macOS üzerinde kendi Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>'una sahip olur. Tuist, bu ortamların ihtiyaç duyduğu worker'ları ve runner'ları çalıştırır, böylece hiçbir şeyi sizin barındırmanız gerekmez.

Her Claude ürünü için bir tane olmak üzere iki tür ortam vardır:

- **[Claude Managed Agents](#managed-agents)**: oturumlarını Claude API veya Tuist'in agent-sessions API'si ile başlatırsınız. Ortamı (`env_…`)  [Claude Console](https://platform.claude.com/environments)'da oluşturursunuz ve her oturum Linux veya macOS seçebilir.
- **[Claude Code](#claude-code)**: bulut oturumlarını geliştiriciler claude.ai, Claude masaüstü ve mobil uygulamaları ve `claude --cloud` üzerinden başlatır. Bir Claude Team veya Enterprise Sahibi, claude.ai yönetici ayarlarında her platform için bir tane olmak üzere ortamları (`ccpool_…`) oluşturur ve geliştiriciler ortamı seçerek Linux veya macOS'u seçer.

Her ikisi de bir hesap yöneticisi tarafından Tuist API üzerinden bağlanır. `tuist auth login` ile kimlik doğrulaması yapın, ardından:

```bash
export TUIST_TOKEN=$(tuist auth token)
```

## Claude Managed Agents {#managed-agents}

### Bir ortam bağlayın {#managed-agents-connect}

Hesabınızın **Ayarlar → Entegrasyonlar → Claude**. Form, kendi barındırdığınız bir ortam ve Tuist'in oturumlarını başlatmak için kullanacağı kimlik bilgilerini ister:

1. **Ortamı oluşturun.** Claude Console'da,  [Ortamlar](https://platform.claude.com/environments) sayfasında kendi barındırdığınız bir ortam oluşturun, açın ve **Ortam anahtarı oluştur**. Anthropic, ortam anahtarlarını yalnızca Console'da oluşturur.
2. **Bir kimlik bilgisi seçin** formun üst kısmındaki seçiciyi kullanarak (aşağıya bakın).
3. **Ortam kimliğini ve anahtarını yapıştırın** ve ortamın sandbox'larının platformunu ve şeklini seçin.

Tuist, herhangi bir şeyi kaydetmeden önce ortamı kimlik bilgisiyle getirir, bu nedenle yanlış bir kimlik bilgisi, kimlik veya çalışma alanı formda hata verir. Anahtarları şifreli olarak saklar ve bir daha asla göstermez. Bir dakika içinde Tuist, ortamın oturumlarını sunmaya başlar. Şekiller için <.localized_link href="/guides/features/sandboxes#platforms">Linux ve macOS</.localized_link> sayfasına bakın.

#### API anahtarı ile {#managed-agents-connect-api-key}

Varsayılan ve sandbox'ları denemenin en hızlı yolu. Ortamın çalışma alanında geliştirici rolüne sahip bir API anahtarı yapıştırın. Entegrasyon, API anahtarı kullanan ortamları işaretler; birine güvenmeden önce, Tuist'in uzun ömürlü bir anahtar tutmaması için bunun yerine bir federe kimlik ile bağlayın.

#### Federe kimlik ile {#managed-agents-connect-federated}

Tuist, Anthropic'in [İş Yükü Kimlik Federasyonu](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation), böylece ona hiçbir zaman bir Anthropic API anahtarı vermezsiniz. Anthropic kuruluşunuzda yönetici rolüne sahip olmanız gerekir.

1. **Tuist'e Güven.** Form, hesabınızın veren URL'sini ve konu önekini gösterir. Claude Console'da [İş yükü kimliği](https://platform.claude.com/settings/workload-identity-federation), tıklayın **İş yükünü bağla**, seçin **Özel OIDC**, ve bunları `workspace:developer` kapsamıyla girin. Sihirbazın oluşturduğu hizmet hesabını ortamın çalışma alanına ekleyin.
2. **Kimlikleri girin.** Kuruluş kimliği **Ayarlar → Kuruluş** ve çalışma alanı kimliği **Ayarlar → Çalışma Alanları**. İş yükünü bağla işlemi bittiğinde hizmet hesabı ve federasyon kuralı kimliklerini gösterir ve İş yükü kimliği sayfasındaki kuralın sayfası bunları tekrar gösterir. Bunların hiçbiri gizli değildir. Anthropic, Tuist'in belirtecini reddederse, Console'un [kimlik doğrulama geçmişi](https://platform.claude.com/settings/workload-identity-federation?tab=history) nedenini gösterir.

#### API ile {#managed-agents-connect-api}

Otomasyondan bağlanmak için [Claude Console](https://platform.claude.com/environments), kendi barındırdığınız bir ortam oluşturun, anahtarını oluşturun ve her ikisini de Tuist'e gönderin:

```bash
curl -X POST "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{
    "anthropic_environment_id": "env_...",
    "environment_key": "<environment key>"
  }'
```

Tuist'in API'si üzerinden oturum başlatmak için ayrıca dört federasyon kimliğini de gönderin (bkz. [Connect without an API key](#managed-agents-federation)) veya bir `anthropic_api_key` gönderin. Ortam, `"platform": "darwin"` geçirmediğiniz sürece Linux üzerinde çalışır.; `vcpus`,  `memory_mb` ve `workspace_gb` alanları sandbox'larının şeklini değiştirir ve `xcode_version` alanı [Xcode](#xcode) sürümünü macOS sandbox'ları için değiştirir.

### Oturum başlatma {#managed-agents-sessions}

Her oturum, oturum başka bir platform istemediği sürece ortamın platformunda çalışır.

**Claude API ile**, oturumu her zamanki gibi ortamın kimliğiyle oluşturun ve oturumun üst verilerindeki `tuist_platform` değerini `macos` veya `linux` olarak ayarlayın:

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

 `repository_url` ve isteğe bağlı olarak `repository_ref` (bir dal veya işleme), Tuist'in aracı ilk turundan önce genel bir depoyu sandbox'a klonlamasını sağlar.

**Tuist'in agent-sessions API'si ile**, Tuist, aracı ve oturumu sizin için oluşturur ve Tuist hesabınıza bağlı olan özel GitHub depolarını klonlar:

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

Hesap birden fazla ortama sahip olduğunda `agent_environment_id` parametresini geçirin. Oturumu `GET /agent-sessions/{id}/events` ile takip edebilir, `POST /agent-sessions/{id}/messages` ile yanıt verebilir ve `POST /agent-sessions/{id}/archive` ile sonlandırabilirsiniz..

Depo, Linux'ta `/workspace` ve macOS'te `/Users/runner/work` dizinine alınır. Bir oturumun sandbox'ı, aracı bir turu bitirdikten sonra duraklar ve bir sonraki mesajda devam eder.

### Oturumun Xcode sürümünü seçme {#managed-agents-xcode}

Oturumun Mac'i, Claude herhangi bir aracı çalıştırmadan önce başlatılır, bu nedenle Claude kendi Xcode sürümünü seçemez. Oturumu oluşturan kişi, macOS'i seçtiği gibi bunu da seçer. Tuist, ayarlanmış olanlardan ilkini kullanır:

1.  Tuist'in agent-sessions API'sinde `platform` yanındaki `xcode_version`. Tuist'in sunmadığı bir sürüm, oturumu oluştururken seçebileceğiniz sürümlerin listesiyle birlikte reddedilir.
2. `tuist_xcode_version` in the session's metadata, when you create the session with the Claude API:

   ```json
   "metadata": { "tuist_platform": "macos", "tuist_xcode_version": "26.1.1" }
   ```

3. The environment's `xcode_version`, when the session runs on the environment's platform.
4. The default Xcode.

An Xcode without a platform asks for macOS. Some things to know:

- **The session keeps its Xcode.** Its sandbox boots once, and a later message or changed metadata doesn't move it. Use a new session for another Xcode.
- **Tuist checks metadata when the first turn arrives.** If `tuist_xcode_version` names an Xcode Tuist doesn't offer, Tuist stops that turn without starting a sandbox and logs the versions you can choose. Use Tuist's agent-sessions API to get the error when you create the session.
- **On a macOS environment, Tuist waits rather than guesses.** If Tuist can't read a new session's metadata, it holds the turn and tries again instead of booting the environment's Xcode.

> [!WARNING]
> Anyone who can create sessions in the Claude workspace that owns the environment can run sessions on your Tuist account, and can ask for macOS, and its Xcode, with session metadata. Limit access to that workspace accordingly.

### Connect without an API key {#managed-agents-federation}

The dashboard sets this up for you. Through the API, Tuist works the same way: every account has its own OpenID Connect issuer at Tuist, `https://tuist.dev/oidc/accounts/<account id>`, and signs a short-lived token for each call to Anthropic, which it exchanges for an Anthropic access token that lasts a few minutes. A federation rule that trusts your issuer never accepts tokens Tuist signs for other accounts.

- Every agent environment response includes `federation_issuer_url` and `federation_subject` (`account:123:agent-environment:456`). In the Console's Custom OIDC wizard, use the issuer URL and either that exact subject, to admit only this environment, or `account:123:*` to admit every environment of the account. The dashboard's setup checks use the subject `account:123:setup`, which only the prefix admits. Use the scope `workspace:developer`.
- Send the organization, workspace, service account and rule IDs as `anthropic_organization_id`, `anthropic_workspace_id`, `anthropic_service_account_id` and `anthropic_federation_rule_id`, on create or with `PATCH /agent-environments/{id}`. When an environment has both the IDs and an API key, Tuist uses federation.

> [!NOTE]
> Anthropic fetches the issuer's keys over HTTPS on port 443 from a public hostname. If your self-hosted Tuist server is not reachable from the internet, choose the **inline** JWKS source in the Console and paste the key set your server serves at `<issuer>/jwks.json`. Paste it again whenever Tuist's signing key changes, which happens when the server's `TUIST_SECRET_KEY_TOKENS` (or, when it is unset, `TUIST_SECRET_KEY_BASE`) changes.

## Claude Code {#claude-code}

Claude Code cloud sessions are the ones developers start from [claude.ai/code](https://claude.ai/code), the Claude desktop and mobile apps, and `claude --cloud`. They pick where a session runs by its environment, so you connect one environment for each platform you want to offer.

### Connect environments {#claude-code-connect}

1. A Claude organization Owner turns on **Allow self-hosted environments** on the [Cloud environments](https://claude.ai/admin-settings/cloud-environments) admin page. This needs a Team or Enterprise plan; see Anthropic's [self-hosted environments](https://code.claude.com/docs/en/self-hosted-environments) guide.
2. On the same page, create a self-hosted environment for each platform, with the name developers will see, for example **Tuist Linux** and **Tuist macOS**. Copy each environment's `ccpool_…` ID and its environment key, which is shown only once.
3. Connect each environment to your Tuist account with `kind` set to `claude_code` and its platform:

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

   `"platform": "linux"` ve diğer ortamın kimliği ve anahtarı ile tekrarlayın.

Bir dakika içinde ortamlar oturumları kabul etmeye hazır hale gelir. Boştaki bir oturum, sandbox'ını 30 dakika boyunca çalışır durumda tutar, ardından duraklatır; oturumun bir sonraki mesajı aynı sandbox'ı devam ettirir. Bekleme süresini `max_idle_seconds` ile değiştirin (en fazla 3600).

### Linux veya macOS seçin {#claude-code-choose}

Geliştiriciler bir bulut oturumu başlattıklarında ortamı ve dolayısıyla platformu seçerler:

- **claude.ai, masaüstü ve mobil uygulamalar:** seçin **Tuist Linux** veya **Tuist macOS** yeni bir oturumun ortam seçicisinde.
- **Claude Code CLI:** `claude` içinde `/remote-env` komutunu çalıştırın ve ortamı ada göre seçin. `claude --cloud "<task>"` ardından bunun üzerinde çalışır. Tek bir oturum için bir tane seçmek üzere kimliğini iletin: `claude --cloud "<task>" --environment ccpool_...`.
- **Tüm bir ekip veya depo için:** Claude Code'da varsayılan ortamın kimliğini ayarlayın [ayarlarında](https://code.claude.com/docs/en/settings), örneğin bir deponun `.claude/settings.json` dosyasında:

  ```json
  { "remote": { "defaultEnvironmentId": "ccpool_..." } }
  ```

Bu ortamlardaki oturumlar kuruluşunuzun Claude Code kullanımını her zamanki gibi kullanır ve sandbox'ları Tuist hesabınıza yansıtılır.

### Bir Xcode seçin {#xcode}

Her macOS ortamı bir <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> başlatır; `xcode_version` ile bağlamadığınız sürece varsayılan olan budur, örneğin `"xcode_version": "26.1.1"`. Birden fazla sunmak için her biri için bir ortam bağlayın ve bunları sürüme göre adlandırın, örneğin **Tuist macOS · Xcode 26.1.1**. Geliştiriciler ardından ortamı seçerek Xcode'u seçerler.

Bir ortamı başka bir Xcode'a taşımak için onu güncelleyin:

```bash
curl -X PATCH "https://tuist.dev/api/accounts/my-org/sandboxes/agent-environments/<id>" \
  -H "Authorization: Bearer $TUIST_TOKEN" -H "Content-Type: application/json" \
  -d '{ "xcode_version": "27.0" }'
```

Yeni oturumlar yeni Xcode'u alır ve halihazırda bir sandbox'a sahip oturumlar kendi sandbox'larını korur. `null` varsayılana geri döner. Aynı durum, oturumlarının ayrıca [kendi Xcode'larını seçebildiği](#managed-agents-xcode).

### Daha hızlı oturum başlangıçları ve derlemeler {#claude-code-caching}

- **Tuist önbelleği:** oturumlar `TUIST_URL` ve hesabınız aynı rafta bir önbelleğe sahipse `TUIST_CACHE_ENDPOINT` alır. Bir oturumdaki Tuist CLI ve `tuist_ex` Mix görevleri, oturumun kimlik belirteciyle kendi kendilerine oturum açar. Kimlik doğrulama kılavuzundaki <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code oturumları</.localized_link> bölümüne bakın.
- **Önbelleğe alınmış checkout'lar:** hesabınızdaki Tuist GitHub uygulaması bir oturumun deposunu okuyabildiğinde, yeni bir oturum Tuist runner'larınızın kullandığı aynı önbelleğe alınmış checkout'tan başlar, böylece klonlamak yerine yalnızca eksik olduğu commit'leri çeker. Oturum sona erdiğinde, varsayılan dalın en son commit'inin nesnelerini geri verir; bu da Tuist üzerinde CI çalıştırmayan depolar için bile önbelleğe alınmış checkout'u güncel tutar. Yalnızca GitHub'ın varsayılan dal için bildirdiği commit onu günceller; bir oturumun kendi dalları asla güncellemez. Bunu durdurmak için sandbox'ları devre dışı bırakın veya uygulamayı kaldırın.
- **macOS:** Mac, Claude Code derleme oturumlarının çalıştırdığı yapıyı her VM ile paylaşır, böylece yeni bir oturum onu indirmez.

## Herhangi bir Claude Code oturumundan Mac sidecar kullanın {#remote-mac}

Anthropic tarafından barındırılan bir ortamdaki bulut oturumları gibi Linux üzerinde çalışan Claude Code oturumları, <.localized_link href="/guides/features/sandboxes#coding-agents">Kodlama ajanları için Mac sidecar</.localized_link> bölümünde açıklandığı gibi, Mac sidecar olarak kullanılan bir Tuist macOS sandbox'ında hâlâ Apple platformu kodunu derleyebilir ve test edebilir. Bir **Tuist macOS** ortamının aksine, oturum kendi ortamını korur.

Bir **Tuist Linux** ortamında kurulması gereken hiçbir şey yoktur: Tuist CLI ve Tuist MCP sunucusu zaten kuruludur ve oturumun kimliği ile oturum açar.

Anthropic tarafından barındırılan bir ortamdaki bulut oturumları için:

1. Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusunu</.localized_link> oturumlar için kullanılabilir hale getirin: claude.ai'da bir bağlayıcı olarak `https://tuist.dev/mcp` ekleyin ve oturum için etkinleştirin veya deponun commit edilmiş `.mcp.json` dosyasında tanımlayın..
2. Tuist CLI'ı ortamın [kurulum betiğine](https://code.claude.com/docs/en/cloud-environments#setup-scripts), örneğin `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` kullanarak.
3. `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve bunu ortamın [ortam değişkenlerine](https://code.claude.com/docs/en/cloud-environments#set-environment-variables) `TUIST_TOKEN` olarak. Ortamı kullanan herkes bunu okuyabilir, bu nedenle önbelleğinizi de kullanabilecekleri durumlar hariç başka bir kapsam vermeyin: Mac komutları, belirtecin sahip olduğu yetkiler dahilinde <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">önbellek erişimi</.localized_link> elde eder; bu nedenle Mac'teki derlemelerin önbelleğinizi okuyup yazabilmesi için `ci` ekleyin.
4. Ortamın Tuist'e erişmesine izin verin. Anthropic'in varsayılan **Güvenilen** ağ erişimi `tuist.dev` içermiyor, bu nedenle **Özel**, , varsayılan alan adlarını koruyun ve `tuist.dev` adresini **İzin verilen alan adları**. CLI, oturum dosyalarını Mac'e `tuist.dev` üzerinden yükler, bu nedenle başka bir alan adına ihtiyaç duymaz.

Mac'te Tuist CLI bulunur ve mise aracılığıyla bir sürüm sabitlendiğinde projenin kendi sürümünü çalıştırır; Tuist 4.218.0 ve sonraki sürümler, her komutta hesabınızın önbelleğine bağımsız olarak oturum açar.

### Hazır Mac'ler {#remote-mac-snapshots}

Her ajan için çalışan ve öncelik taşıyan <.localized_link href="/guides/features/sandboxes#ready-macs">hazır Mac'ler</.localized_link> için depoya bir `[sandbox.macos]` kurulumu commit edin. Alternatif olarak, bir **Tuist Linux** ortamı bu Mac'leri önceden hazırlayabilir. macOS kurulum betiğini API ile (`PATCH /api/accounts/{account}/sandboxes/agent-environments/{id}` üzerinde `macos_setup_script`) şu şekilde ayarlayın:

```bash
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 17'
```

Claude, Tuist projelerinizden birine bağlı bir depo için bir Mac oluşturduğunda, `create_sandbox` depoyu alır ve Mac, Xcode için o deponun anlık görüntüsünden önyükleme yapar: varsayılan dal `~/work/<name>` dizinine klonlanır, betik orada çalıştırılır ve derleme ürünleri yerinde olur. İlk `tuist sandbox sync` yalnızca o commit'ten farklı olan dosyaları gönderir, böylece Xcode yalnızca değiştikleri kadarını yeniden derler. Bir deponun ilk Mac'i ve Xcode'u çıplak olarak önyükleme yapar ve sonraki Mac'ler için anlık görüntüsü boşta bir Mac'te bir saate kadar süreyle oluşturulur. Betiği, Xcode'u veya görüntüyü değiştirmek onu yeniden oluşturur. Anlık görüntü, görüntünün simülatörlerini korur ve betiğin oluşturduklarını atar; bu Mac'lerin her biri çalışmaya başladığında görüntünün en yeni Pro iPhone'unu (Xcode 27.2'de iPhone 18 Pro) önyüklemeye başlar, böylece ilk derleme bitene kadar hazır olur; oturumun bunun için yaptığı derlemelerin anlık görüntüyü yeniden kullanabilmesi için betikte o simülatör için de derleme yapın.

Claude, görev tamamlandığında Mac'i siler. Geride bırakılan bir Mac boşta kaldığında duraklatılır ve 30 gün boyunca duraklatıldıktan sonra silinir. Bu şekilde oluşturulan Mac'ler, diğer tüm sandbox'lar gibi Tuist hesabınıza dahil edilir.
