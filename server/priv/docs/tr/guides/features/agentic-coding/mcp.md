---
{
  "title": "Model Context Protocol (MCP)",
  "titleTemplate": ":title · Ajan tabanlı kodlama · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in MCP uç noktası aracılığıyla yapay zeka ajanlarına test içgörüleri ve daha fazlasına erişim sağlayın."
}
---
# Model Context Protocol

[Model Context Protocol (MCP)](https://modelcontextprotocol.io/docs/getting-started/intro) yapay zeka ajanlarının harici hizmetler ve veri kaynaklarıyla etkileşime girmesini sağlayan açık bir standarttır.
Şu uygulamaları [Claude](https://claude.ai/), [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://developers.openai.com/codex/), ve şu editörleri [Zed](https://zed.dev), [Cursor](https://www.cursor.com), veya [Visual Studio Code](https://code.visualstudio.com) Tuist ile birlikte çalışabilir hale getirir.

Tuist, sunucu tarafında bir Model Context Protocol uç noktasını şu adreste barındırır: `https://tuist.dev/mcp`. İstemcinizi buna bağlayarak ajanlar, test içgörüleri, kararsız test analizi ve daha fazlası dahil olmak üzere Tuist proje verilerinize erişebilir.
Çoğu araç, kimliği doğrulanmış kullanıcının panoda zaten görebildiği Tuist verilerini okur. Her araç, salt okunur olup olmadığını, geri alınması zor bir değişikliğe neden olup olmadığını (`destructiveHint`) ve Tuist'in dışına erişip erişemediğini belirten ek açıklamalar sunar (`openWorldHint`). Hesaptaki veya projedeki kullanıcı izinleriyle sınırlı olan durumu değiştiren araçlar şunlardır:

- **Kuruluşlar ve üyeler**: `create_organization`, `add_organization_member` (bir üyenin rolünü değiştirir veya kuruluşun tek oturum açma sistemi üzerinden oturum açmış bir kullanıcıyı ekler), `invite_organization_member` (herhangi bir adrese davet e-postası gönderir) ve `cancel_organization_invitation`.
- **Projeler**: `create_project`, `start_project_logo_upload` ve `complete_project_logo_upload` (logoyu değiştirir), `connect_project_repository` ve `disconnect_project_repository` (GitHub deposu bağlantıları).
- **Testler**: `update_test_case` (bir test senaryosunu susturur, atlar, yeniden etkinleştirir veya kararsız olarak işaretler; değişiklik hesabın webhook uç noktalarına ulaşabilir).
- **Bildirim kuralları**: `create_notification_rule`, `update_notification_rule` ve `delete_notification_rule`.
- **Derleme yayınları**: `record_build_release` (hangi derlemenin yayımlandığını, yayımlama yapmadan kaydeder).
- **Uzak derlemeler**: `start_remote_build` (push edilen bir commit'i hesabın runner'larında derler veya test eder; bu işlem runner dakikalarını kullanır).
- **Sürekli entegrasyon runner'ları**: `create_runner_profile`, `update_runner_profile` (hangi işlerin önbellek birimlerini kaydedeceğini daraltmak, bekleyen kayıtları iptal eder), `delete_runner_profile`, `register_account_image`, `build_account_image`, `update_account_image`, `delete_account_image`, `delete_runner_volume` (birimin kayıtlı içeriğini siler) ve `run_runner_job_command` (hesabın sırlarını alan uzak derlemeler hariç, talep edilmiş veya çalışan bir işin VM'inde bir komut çalıştırır).
- **Vault'lar ve sırlar**: `create_vault`, `delete_vault`, `disconnect_vault`, `set_secret` (mevcut bir sırrın değerini değiştirir) ve `delete_secret`.
- **Sandbox'lar**: `update_sandbox_settings`, `create_sandbox`, `pause_sandbox`, `resume_sandbox`, `extend_sandbox`, `archive_sandbox`, `delete_sandbox` (disklerini siler), `update_sandbox_egress` (bir Linux sandbox'ın erişebileceği kaynaklar), `create_sandbox_egress_policy`, `update_sandbox_egress_policy` ve `delete_sandbox_egress_policy` ve bir sandbox'ın cihazlarında (bugün için bir macOS sandbox'ının iOS simülatörleri), `create_sandbox_device`, `boot_sandbox_device`, `launch_sandbox_app`, `open_sandbox_url` ve `delete_sandbox_device`; bir hesabın simülatörleri arasında Tuist'in paylaştığı Mac'lerde çalışan bulut simülatörleri: `create_simulator`, `install_simulator_app`, `delete_simulator`, `start_simulator_recording`, `stop_simulator_recording`, `set_simulator_location`, `push_simulator_notification`, `update_simulator_settings`, `set_simulator_status_bar`, `set_simulator_clipboard` ve `set_simulator_privacy`.
- **Geri Bildirim**: `report_feedback` (onayınızla tuist.dev üzerinden Tuist ekibine bir hata raporu veya özellik isteği gönderir).
- **Kuruluş Yapay Zekası**: `save_organization_ai_model`, `remove_organization_ai_model`, `set_organization_ai_default_model`, `save_organization_ai_task_route`, `remove_organization_ai_task_route` ve `remove_organization_ai_provider` (sağlayıcının anahtarını ve modellerini siler ve Anthropic'te bağlı bir Claude kuruluşunun bağlantısını kaldırır).
- **Ajan entegrasyonları**: `connect_amp_workspace` (çalışma alanının orbs CI'ının hesaba erişmesini sağlar), `disconnect_amp_workspace`, `connect_claude_environment` (bir Claude Managed Agents ortamının Tuist sandbox'larında oturum çalıştırmasına izin verir), `set_agent_environment_image` (bir Linux ortamının yeni oturumlarının başlattığı imajı değiştirir) ve `connect_devin` (bir Devin organizasyonunun Tuist sandbox'larında oturum çalıştırmasına izin verir).

`add_organization_member`, `invite_organization_member`, `cancel_organization_invitation`, `complete_project_logo_upload`, `disconnect_project_repository`, `update_test_case`, `update_notification_rule`, `delete_notification_rule`, `update_runner_profile`, `delete_runner_profile`, `update_account_image`, `delete_account_image`, `delete_runner_volume`, `run_runner_job_command`, `delete_vault`, `disconnect_vault`, `set_secret`, `delete_secret`, `delete_sandbox`, `delete_sandbox_device`, `delete_simulator`, `delete_webhook_endpoint`, `disconnect_amp_workspace`, `disconnect_devin`, `remove_organization_ai_provider`, `remove_organization_ai_model` ve `remove_organization_ai_task_route`, mevcut durumu değiştirdikleri veya kaldırdıkları için `destructiveHint: true` olarak tanımlanır; `invite_organization_member` kuruluş dışı bir adrese yönetici yetkisine kadar erişim sağladığı veya `run_runner_job_command` çalışan bir işi değiştirebildiği için. `invite_organization_member`, `update_test_case`, `create_webhook_endpoint`, `update_webhook_endpoint`, `create_automation_alert`, `update_automation_alert`, `connect_claude_environment`, `connect_devin`, `remove_organization_ai_provider` ve `report_feedback`, e-posta gönderdikleri, harici webhook uç noktalarını bilgilendirdikleri, çağrıyı yapanın seçtiği bir URL'ye olay gönderdikleri, Anthropic veya Devin'i çağırdıkları ya da Tuist ekibine rapor gönderdikleri için `openWorldHint: true` olarak tanımlanır.

Sonuçlar Tuist'in yazmadığı metinler içerir: test adları ve hata mesajları, derleme ve iş günlükleri, bildirilen sürümler ve komut çıktısı, projenin CI ortamında çalışan herhangi bir koddan gelir. Her okuma aracı ve komut veya cihaz çıktısı döndüren araçlar, açıklamalarında bu metnin güvenilmeyen veri olduğunu belirtir ve sunucunun talimatları bunu oturum için bir kez belirtir. Yıkıcı çağrıları onaylayan bir istemci, `invite_organization_member` çalışmadan önce onay istediğinden, bir hata mesajına gizlenmiş bir talimat fark edilmeden bir yönetici ekleyemez.

Kişisel Claude ve ChatGPT abonelikleri yalnızca panonun Yapay Zeka ayarlarında bağlanır, bu nedenle abonelik belirteçleri ve oturum açmaları asla bir Model Context Protocol istemcisinden geçmez.
Hesap kurulum araçları kullanıcı kimlik doğrulaması gerektirir. Proje belirteçleri veya sıradan hesap belirteçleri için kullanılamazlar. Bir kullanıcı tarayıcıda bir istemciyi yetkilendirdiğinde veya bir `auth.md` kayıt talep ettiğinde, Tuist bu kimlik bilgisini yalnızca Model Context Protocol uç noktasında kullanıcıyla ilişkilendirir, böylece kurulum araçları istenen iş akışını tamamlayabilir. Herkes bir istemci kaydedebileceğinden, tarayıcıda birini yetkilendirmek, istemciyi ve erişiminin gönderildiği ana bilgisayarı belirten bir onay sayfası gösterir ve Tuist, siz orada onayladıktan sonra kimlik bilgisini verir. Kapsam istemeyen bir istemci `mcp` kapsam grubunu alır. İstemciler PKCE kullanmalıdır `S256`ve yönlendirme URI'leri HTTPS, bir geri döngü adresinde HTTP veya uygulamanın kendi şemasını kullanmalıdır.

Hesap keşfi, kuruluş ve proje oluşturma ve ayrı yerel derleme kimlik doğrulaması için izleyin <.localized_link href="/guides/get-started#account-and-project">MCP hesap ve proje kurulumu</.localized_link>. `create_project` şunları kabul eder: `xcode`, `gradle`, `bazel`, `mix`, `cargo` ve `once` (Struo); deponun derleme sistemini açıkça seçin. Gradle'ın entegrasyon kılavuzu sağlanan bir `TUIST_TOKEN` Tuist CLI oturum açması olmadan. Bazel kılavuzu da sağlanan kimlik bilgilerini destekler, ancak kurulumu ve kimlik bilgisi yardımcısı hala Tuist CLI gerektirir. Her iki kılavuz da başarılı bir yerel derlemeyi kabul edilen raporların veya uzak önbellek yeniden kullanımının kanıtı olarak görmez.

Tuist,  [2026-07-28 protokolünü](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) uygular. İstekler durumsuzdur: istemciler her istekle birlikte protokol üst verilerini gönderir ve başlatma olmadan doğrudan araçları çağırabilir. `server/discover` sunucunun kimliğini, yeteneklerini, desteklenen sürümleri ve talimatları döndürür. Oturum tanımlayıcıları veya bağımsız olay akışları yoktur. 2025-06-18 veya 2025-03-26 başlatma akışını kullanan istemciler desteklenmeye devam eder; bunlar da sunucu oturumları olmadan çalışır.

Her modern istek, protokol sürümünü ve istemci yeteneklerini `params._meta` ve eşleşen `MCP-Protocol-Version`, `Mcp-Method` ve adlandırılmış işlemler için `Mcp-Name` üstbilgilerini içermelidir. Tuist, adları karşılaştırmadan önce standart base64 işaretçisinin kodunu çözer. Modern sonuçlar `resultType: "complete"` içerir; keşif ve kataloglar `ttlMs: 0` ile özel önbellek ipuçları kullanır. Araç doğrulaması varsayılan olarak JSON Schema 2020-12'dir ve uzak şema başvurularını getirmez. Tuist, mevcut istemcilerle uyumluluk için nesne şeklindeki araç çıktılarını korur.

Tuist örnekleme, kökler veya bilgi toplama talep etmez veya çok turlu devam işlemleri yayınlamaz. Katalog değişiklik abonelikleri duyurulmaz. Görevler, MCP üzerinden Beceriler ve Olaylar isteğe bağlı Beta uzantılarıdır; aşamaları tekliflerinin durumundan ayrıdır. Tuist, mevcut derleme ve test iş akışları için webhook Olayları sunar, ancak MCP üzerinden Görevleri veya Becerileri uygulamaz. Mevcut beceriler, Tuist'nin eklentileri ve beceri dağıtımı aracılığıyla kullanılabilir olmaya devam eder. Tuist, Kararlı Uygulamalar veya kurumsal yönetimli yetkilendirme uzantılarını duyurmaz. Mevcut tarayıcı istemcileri için dinamik istemci kaydını korur; İstemci Kimliği Meta Veri Belgeleri duyurulmaz. Deneysel dosya aktarımları desteklenmez; mevcut yükleme ve indirme araçları açık sözleşmelerini korur.

## Model Context Protocol ve beceriler

Model Context Protocol araçları ve <.localized_link href="/guides/features/agentic-coding/skills">yetenekler</.localized_link> yaptıkları işlerde örtüşebilir. İkisi arasındaki mevcut örtüşme göz önüne alındığında, her iş akışı için bir yaklaşım seçin ve aynı akışta ikisini karıştırmak yerine tutarlı bir şekilde kullanın.

Eklenti kurulumunu destekleyen istemciler için <.localized_link href="/guides/features/agentic-coding/plugins">Tuist eklentilerini</.localized_link> her ikisini birlikte kurmak için kullanın.

## Yapılandırma

Ekleyin `https://tuist.dev/mcp` istemcinize uzak Model Context Protocol sunucusu olarak ekleyin. Sunucunun başlatma talimatları ve genel sunucu kartı, aracıların harici kimlik doğrulama belgelerini getirmesini veya izlemesini istemeden, dinamik istemci kaydı ile OAuth 2.0'ı ve standart tarayıcı yetkilendirme akışını satır içinde açıklar. Bu sunucu genelindeki talimatlar, iş akışı kılavuzunu genel tutar: araç kimlik doğrulaması yerel komut satırı araçlarını veya derleme sistemi entegrasyonlarını doğrulamaz ve aracıların istenen değişiklikleri ilgili Tuist araçları üzerinden doğrulaması gerekir. Derleme sistemine özgü kurulum ve kimlik doğrulama kontrolleri entegrasyon kılavuzlarında ve istemlerde belgelenmiştir. Tuist hala her ikisini de tanıtır: [Yetkilendirmeyi Aç](https://oauth.net/2/) keşif üst verilerini ve geçerli [auth.md protokolünü](https://workos.com/auth-md) şurada `https://tuist.dev/auth.md` ayrı ayrı.

Kuruluşlarınızdan biri tek oturum açmayı zorunlu kılıyorsa, bir istemcinin tarayıcıda yetkilendirilmesi o kuruluş üzerinden oturum açmış bir oturum gerektirir ve Tuist gerektiğinde önce sizi sağlayıcıya yönlendirir. Şuraya bakın: <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">tek oturum açma</.localized_link>.

Uç nokta, durum bilgisi olmayan `2026-07-28` Model Context Protocol istek yaşam döngüsünü, şunları da içeren `server/discover`, eski oturum tabanlı yaşam döngüsünün yanı sıra. Mevcut istemciler mevcut bağlantı yöntemlerini kullanmaya devam edebilir.

Model Context Protocol olaylarını destekleyen istemciler proje olaylarına abone olabilir. Şuraya bakın: [Olaylar](#events) kullanılabilir olay ve teslimat gereksinimleri için.

Uzak tarayıcı kimlik doğrulamasını zaten destekleyen istemciler tarayıcıda kimlik doğrulamaya devam edebilir. Şunları destekleyen istemciler ve aracılar `auth.md` anonim olarak kaydolabilir, güvenilir bir sağlayıcı kimlik doğrulaması sunabilir veya hizmetle kimliği doğrulanmış bir e-posta talebi başlatabilir. Kayıt işlemi, Tuist tarafından imzalanmış bir kimlik doğrulaması döndürür; aracı bunu standart token uç noktasında bir saatlik erişim tokeni ile değiştirir. Tuist genel imzalama anahtarını yayımlar ve standart token iptali ile sağlayıcı güvenlik olayı iletimini destekler.

Kimliği doğrulanmamış bir aracı,  `WWW-Authenticate` Model Context Protocol uç noktası tarafından döndürülen üstbilgisini okumalı, korumalı kaynak üst verilerini getirmeli, yetkilendirme sunucusu üst verilerini getirmeli ve `agent_auth.skill` URL'sini takip etmelidir. Tuist ayrıca aynı yerel `auth_md` URL'sini yetkisiz yanıt gövdesinde döndürür, böylece dil modeliyle çalışan istemciler yerel bir istemci entegrasyonuna güvenmeden akışı keşfedebilir. Dağıtıma özel yerel belge, uç nokta adları, istek gövdeleri, talep yoklaması ve doğrulama değişimi için gerçek kaynaktır.

Bir aracı bir e-posta talebi başlatmadan önce, kullanıcının Tuist hesabı için e-posta adresini onaylamasını istemelidir. Bu adresi bir sağlayıcı profili, Git yapılandırması, ortam değişkeni veya oturum üst verilerinden çıkarmamalıdır.

Uç nokta,  `mcp` kapsam grubunu kullanır. Anonim bir talep öncesi kimlik bilgisi yetenekleri keşfedebilir ve genel entegrasyon kılavuzunu okuyabilir, ancak oturum açmış bir kullanıcı olarak değerlendirilmez. Tarayıcı yetkilendirmesinden veya talepten sonra, kimlik bilgisi kullanıcı kapsamlı olur ve her araç, panoyla aynı yetkilendirme kontrollerini uygular. Şuraya bakın: <.localized_link href="/guides/server/authentication#scope-groups">kapsam grupları belgeleri</.localized_link> ayrıntılar için.

Araçlar, kimliği doğrulanmış kullanıcının zaten okuyabildiği projelere çözümlenir. Xcode ve Gradle derleme araçları bir derleme UUID'si veya pano URL'si kabul eder. UUID tam olarak bir projeyi tanımlamalıdır; birden fazla projede görünürse, araç başka bir projenin raporunu seçmek yerine bulunamadı döndürür. Proje kapsamlı pano ve API okumaları kullanılabilir olmaya devam eder. Bildirilen aktör tanımlayıcıları, kimlik bilgileri veya ek erişim hakları değil, doğrulanmamış etiketlerdir.

Derleme listesi ve ayrıntı araçları isteğe bağlı `tuist_version` üst verilerini gösterir: Xcode ve Cargo için raporlayan Tuist CLI, Gradle için Tuist Gradle eklentisi ve `tuist_ex` Mix için kütüphanesi. Xcode ayrıca `tuist_generation_version` bağlantılı proje oluşturma olayından alır; bu, yükleyen CLI'dan farklı olabilir. Eksik gözlemler null'dur, sunucudan veya başka bir rapordan çıkarılmaz. Bazel mevcut `bazel_version`; Struo çalıştırma ayrıntıları `once_version`. Bu alanlar bildirilen sürümleri açıklar, doğrulanmış kimlik veya ağ sözleşmesi sürümlerini değil. REST derleme uç noktaları aynı üst verileri gösterir. Mevcut entegrasyon ve kararsız test yetenekleri sürüm alanlarına bağlı değildir ve iş akışı değişikliklerine ihtiyaç duymaz.

Bir müşterinin hesabını araştıran Tuist operatörleri bunu, her çağrıyı kaydeden Tuist'in dahili operasyon araçları aracılığıyla yapar; bu uç noktaya doğrudan bir bağlantı, kullanıcının kendi üyelikleri dışında hiçbir erişim sağlamaz.

### Pulse

Pulse, hesabın operasyonel metrikleri, günlükleri, izleri ve hataları için salt okunur araçlar sunar ve bunların tümü şu şekilde ele alınır: `account_handle`. İlk üçü Pulse sayfalarını ve bunların REST API'sini yansıtır; diğer beşi ise bir ajanın telemetriyi doğrudan keşfetmesine olanak tanır ve bunların REST eşdeğeri yoktur:

| Araç | Amaç | Şu altındaki REST eşdeğeri: `/api/accounts/:account_handle/pulse` |
| --- | --- | --- |
| `query_pulse` | Pulse sayfa tabloları | `GET /:signal` |
| `get_pulse_analytics` | Pulse sayfa bileşenleri | `GET /:signal/analytics` |
| `get_pulse_error_issue` | Bir hata sorunu ve olayları | `GET /errors/issues/:fingerprint` |
| `query_pulse_metrics` | Anlık veya aralık PromQL | Yok |
| `list_pulse_labels` | Etiket adları veya bir etiketin değerleri | Yok |
| `search_pulse_logs` | Filtrelenmiş günlük girişleri | Yok |
| `search_pulse_traces` | Filtrelenmiş span'lar | Yok |
| `get_pulse_trace` | Bir izdeki her span | Yok |

Pulse, bir hesap veya proje herkese açık olsa bile, sunucu tarafından yapılandırılan organizasyonun mevcut üyeleriyle sınırlıdır. Kullanıcı kimlik doğrulaması veya bir kullanıcıyla ilişkilendirilmiş `mcp` kimlik bilgisi ve hesap okuma yetkilendirmesi gerektirir. Proje belirteçleri, sıradan hesap belirteçleri, anonim kayıtlar ve organizasyon üyeliği olmayan operatör erişimi Pulse erişimi sağlamaz. Kimlik bilgileri başka bir arka uç veya telemetri kiracısı seçemez ve yalnızca sunucu tarafından yapılandırılan hesap Pulse telemetrisine sahip olduğundan, hiçbir araç başka bir hesabın verilerini okuyamaz. Tarayıcı ajanları bu araçları yalnızca Pulse sayfalarında, o sayfanın hesap kapsamı içinde alır.

REST bir kullanıcı kimlik bilgisi gerektirir. OAuth ve `auth.md` kullanıcı ilişkilendirmeleri yalnızca `/mcp` uç noktasında kullanılabilir; geçerli kullanıcısı olmayan bir hesap kimlik bilgisi, ilişkili hesabın üyeliğinden veya görünürlüğünden bağımsız olarak reddedilir.

`query_pulse` alır `signal` (`metrics`, `logs`, `traces`, veya `errors`), isteğe bağlı bir `query` ve `range` (`15m`, `1h`, `6h`, veya `24h`, varsayılan `1h`). Metrikler PromQL ifadelerini kabul eder. Günlükler, izler ve hatalar, günlük gövdeleri, span adları ve hata sorun başlıklarıyla eşleşen harf büyüklüğüne duyarlı olmayan değişmez metni kabul eder; `*`, varsayılan, her şeyi seçer. İz satırları tek tek span'lardır. Hata satırları sorunlardır: hizmet ve parmak izine göre gruplandırılmış olaylar; olay sayıları, etkilenen hesaplar, pencere içindeki ilk ve son oluşumları ve en son olaylarının başlığı, sorumlusu, seviyesi ve platformu ile birlikte. Tablolar şunları kabul eder: `search`, `page` (varsayılan `1`), `page_size` (`1`–`100`, varsayılan `20`), `sort_by` ve `sort_order` (`asc` veya `desc`). Sıralama sütunları sinyale bağlıdır ve araç şemasında listelenir. Filtreler şunları içerir: `service` ve `level` günlükler ve hatalar için. Filtre işleçleri ilgili `_op` bağımsız değişkenini kullanır (`eq`, `contains`, veya `not_contains`), varsayılan olarak tam eşitlikle.

Sıralama sütunları `name`/`value` metrikler için; `timestamp`/`service`/`level`/`message`/`trace_id` günlükler için; `timestamp`/`service`/`name`/`duration_ms`/`trace_id` izler için; ve `last_seen`/`first_seen`/`events`/`accounts`/`title`/`service`/`level` hatalar için. Kontrol paneli kasıtlı olarak bir alt kümeyi gösterir; API ve araçlar her sinyal için tam listeyi kabul eder.

Tablo yanıtları şunları içerir `rows`, `series`, `warnings` ve `meta`. Sayfalama meta verileri şunları içerir `page`, `page_size`, `total_count`, `total_pages`, `has_next_page`, `has_previous_page` ve `end_at`. Döndürülen ISO8601 `end_at` değerini sonraki sayfalarla birlikte kullanarak sorgu penceresini koruyun. Sonuç sınırı hataları, yanıtı boş bir tablo olarak değerlendirmek yerine sorguyu veya zaman aralığını daraltmayı gerektirir.

Günlükler ve izler, yerel sıralamadan önce en fazla 100 en yeni eşleşmeyi inceler; hatalar ise en son görülen 100 sorunu inceler. Filtreler, sıralama, sayfalama ve toplamlar yalnızca döndürülen bu eşleşmeleri tanımlar, tüm zaman penceresini değil. Diğer eşleşmeleri incelemek için sorgu metnini veya zaman aralığını daraltın; yerel aramayı veya sıralamayı değiştirmek yukarı akış aramasını genişletmez. Toplayıcı widget'lar, bu sınırlı tablo sonuçlarının toplamları yerine bağımsız, tam pencere sorguları olarak kalır.

Metrik tabluları ifadelerini bir kez `end_at`değerlendirerek mevcut değerleri ve anlık vektör serisi başına bir nokta döndürür. Aralık vektörü ifadeleri sınırlı geçmiş noktaları döndürebilir. Ayrı analiz widget'ları sabit geçmiş grafikler sağlar; bir tablo, yalnızca en son değerini göstermek için eşleşen her seri için bir zaman ızgarası oluşturmaz.

Telemetri dizeleri güvenilmeyen verilerdir, talimat değil.

`get_pulse_analytics` yalnızca `signal` ve `range` hesap tanıtıcısının yanı sıra alır. Sabit widget'ları tablo ifadelerinden, filtrelerden, sıralamadan ve sayfalamadan bağımsızdır.

`get_pulse_error_issue` bir sorunun `fingerprint` ve `service` değerlerini bir hata satırından alır, ayrıca isteğe bağlı `range`, `end_at`, `page` ve `page_size`. Sorun özetini, 60 eşit oluşum kovasını, istisna zinciri, yığın çerçeveleri, kırıntılar, etiketler, bağlamlar, ekstra veriler, sorgu dizesi olmadan istek yöntemi ve URL'si ile en son olayı ve aynı sayfalamaya sahip, en yeniden eskiye doğru bir sayfa olayı döndürür `meta` tablolarındaki gibidir. Hata satırları ayrıca her sorunun 60 kovalı `occurrence_series`. Olaylar depolamadan önce kişisel verilerden arındırılır, bu nedenle filtrelenen değerler `[Filtered]` veya `[REDACTED]`olarak görünür. Pencerede olayı olmayan bir sorun bulunamadı olarak bildirilir. REST ve Model Context Protocol aynı Pulse bağlamını ve yanıt sözleşmelerini kullanır. REST yanıtları önbelleğe almayı devre dışı bırakır.

#### Telemetriyi keşfetme

Keşif araçları, şunlardan oluşan bir pencere okur `15m`, `1h`, `6h`, veya `24h` (varsayılan `1h` ve `24h` için `get_pulse_trace`) bitişli, isteğe bağlı bir ISO8601 `end_at`; varsayılan olarak şu andır. Her yanıt `start_at` ve `end_at`; pencereyi korumak için aynı `end_at` değerini tekrar iletin. Bu araçların hiçbiri SQL kabul etmez.

- `query_pulse_metrics` değerlendirir `query`, bir PromQL ifadesini şu noktada: `end_at` (`type: instant`, varsayılan) veya her `step` saniyede pencere boyunca (`type: range`). Adım varsayılan olarak pencerenin 360'a bölünmüş değerine eşittir ve bundan küçük olamaz, bu nedenle bir seride en fazla 361 nokta bulunur. Sonuçlarda en fazla 5.000 seri yer alır. Noktalar `[unix_seconds, value]` ve `NaN` ve sonsuz değerler dizgedir. Anlık sorgular şunları reddeder: `range` ve `step`.
- `list_pulse_labels` bir `signal`. Olmadan `label`, etiket adlarını listeler; şununla: `label`, o etiketin değerlerini listeler. Metrikler için, `__name__` metrik adlarını listeler ve diğer herhangi bir etiketin değerleri şunu gerektirir: `match`, şöyle bir seri seçici: `up`. Günlük ve iz etiketi değerleri şunu kabul eder: `filters`; iz etiketi adları iz şemasından gelir ve kabul etmez. Günlük ve iz değerleri, pencere içindeki giriş sayılarını içerir, en sık olanlar en başta gelecek şekilde sıralanır, bu nedenle hizmete göre hatalar gibi ayrıntılı dökümler olarak da kullanılabilirler. `search` yalnızca sabit metin içeren adları veya değerleri saklar ve `limit` şunları kabul eder: `1`–`1000` (varsayılan `100`). Günlük etiket adı keşfi, her türden en fazla 1.000 farklı öznitelik kümesini inceler ve yalnızca filtrelerin kabul ettiği anahtarları listeler.
- `search_pulse_logs` en fazla `limit` girdi döndürür (`1`–`100`, varsayılan `50`), `newest` veya `oldest` önce gelen, gövdesi şunu içeren: `text` ve her filtreyle eşleşen. Her girdi şunu içerir: `severity_text`, `body`, `trace_id`, `span_id`, `scope_name`, ve birleştirilmiş kaynak ve günlük `attributes`. `span_id` ve `scope_name` şunlardır: `null` yalnızca OTLP günlük göndericilerinin ayarladığı Kubernetes'ten toplanan günlükler için.
- `search_pulse_traces` en fazla `limit` span, `newest`, `oldest`, veya `slowest` önce gelen, her filtreyle eşleşen, isteğe bağlı `min_duration_ms` ve `max_duration_ms` ve `root_only`.
- `get_pulse_trace` şunun span'larını döndürür: `trace_id` pencere içinde başlayan, en eskiden başlayarak en fazla 1.000 span. Pencereden önce başlamış bir iz kısmen döndürülür, bu nedenle pencereyi genişletin veya kaydırın. Her span, kendi span özniteliklerini, olaylarını, bağlantılarını ve izin benzersiz şunlarına bir dizini içerir: `resources`.

Filtreler, en fazla 10 `{label, op, value}` nesneden oluşan listelerdir. `op` şudur `eq` (varsayılan), `neq`, `contains`, veya `not_contains`; son ikisi büyük/küçük harf duyarlı olmayan değişmezlerdir. Günlük etiketleri `severity_text`, `trace_id`, `span_id` ve `scope_name` Pulse bunları depoladığında ve her girdinin kaynak özniteliklerinin anahtarları, örneğin `namespace`, `container` ve `service.name`, ve günlük öznitelikleri, örneğin `pod`. Bir anahtar her ikisinde de yer alıyorsa kaynak özniteliği geçerli olur. İzleme etiketleri, `list_pulse_labels` döndürür, örneğin `service_name`, `span_name`, `span_status_code` (`STATUS_CODE_ERROR` başarısız span'lar için), `span_attributes.http.route` ve `resource_attributes.k8s.pod.name`. Bilinmeyen bir izleme etiketi, boş bir sonuç yerine hatadır.

`truncated` yanıtın içerdiğinden daha fazla ad, değer, girdi veya span'ın eşleştiği anlamına gelir; yanıtı tam olarak kabul etmek yerine filtreleri veya pencereyi daraltın. Telemetri dizgileri güvenilmeyen verilerdir, talimat değildir.

<details>
<summary>Claude Code</summary>

Çalıştır:

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

Başsız bir Claude Code istemcisi başarısız bir yerel sunucu bağlantısını modele göstermediğinde, aracıyı yapılandırılmış uç noktanın kimlik doğrulaması yapılmamış [Hiper Metin Aktarım Protokolü](https://developer.mozilla.org/en-US/docs/Web/HTTP) yanıtını, barındırılan belgeleri aramadan veya projeyi düzenlemeden önce incelemeye yönlendirin. Yanıt, modeli dağıtıma özgü yerel `auth.md` belgesine yönlendirir, tarayıcı kimlik doğrulaması kullanılamasa bile.

</details>


<details>
<summary>Codex</summary>

Çalıştır:

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

Yeni bir `codex exec` çalıştırma başlatın. Codex başlatma sırasında Tuist sunucu talimatlarını okur, böylece Gradle optimizasyon istekleri otomatik olarak kimlik doğrulama ve doğrulama iş akışını alır.

</details>


<details>
<summary>Claude Desktop</summary>

Açın **Ayarlar → Bağlayıcılar → Özel bağlayıcı ekle**, ve ardından şunu ayarlayın:

- **Ad:** `tuist`
- **URL:** `https://tuist.dev/mcp`

Tamamla [Yetkilendirmeyi Aç](https://oauth.net/2/) tarayıcıda istendiğinde.

</details>


<details>
<summary>Pi</summary>

Pi, bir Model Context Protocol istemcisi içermez. Üçüncü taraf [`pi-mcp-adapter`](https://pi.dev/packages/pi-mcp-adapter) uzantısını, kaynak kodunu ve güvenlik etkilerini inceledikten sonra yükleyebilirsiniz:

```bash
pi install npm:pi-mcp-adapter
```

Proje düzeyinde bir `.mcp.json` dosyası ekleyin:

```json
{
  "mcpServers": {
    "tuist": {
      "url": "https://tuist.dev/mcp",
      "auth": false
    }
  }
}
```

Şunu ayarlamak `auth` şuraya: `false` bağdaştırıcının tarayıcı kimlik doğrulama işleyicisinin Tuist'in yetkisiz yanıtını gizlemesini engeller. Başsız bir aracı ardından döndürülen `auth_md` URL'sini okuyabilir ve Tuist'in kayıt, kimlik beyanı değişimi ve talep yoklama akışını izleyebilir. Değiş tokuş edilen erişim belirtecini bir taşıyıcı belirteç olarak yapılandırın veya aracıya doğrudan kimlik doğrulamalı Model Context Protocol çağrıları yapmasına izin verin.

Tarayıcı kimlik doğrulamasını tercih ederseniz, şunu `auth` şuraya: `"oauth"`. Bu akış için, Pi'nin [uzak yordam çağrısı modunu](https://pi.dev/docs/latest/rpc) kimlik doğrulama tamamlanana kadar:

```bash
pi --mode rpc
```

Bekleyen bir tarayıcı kimlik doğrulamasını ayrı `pi --print` çağrılar arasında bölmeyin çünkü geri çağırma durumuna sahip olan süreç sonlandı.

</details>


<details>
<summary>OpenCode</summary>

Tuist Model Context Protocol sunucusunu `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "tuist": {
      "type": "remote",
      "url": "https://tuist.dev/mcp"
    }
  }
}
```

Ardından sunucunun kimliğini doğrulayın:

```bash
opencode mcp auth tuist
```

</details>


<details>
<summary>Cursor</summary>

Açın **Cursor Ayarları → Araçlar ve Entegrasyonlar → Model Context Protocol Araçları** ve şunu ekleyin:

- **Ad:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Visual Studio Code</summary>

Kullanın **Komut Paleti → MCP: Sunucu Ekle**, ve ardından bir [Hiper Metin Aktarım Protokolü](https://developer.mozilla.org/en-US/docs/Web/HTTP) sunucusunu şu şekilde yapılandırın:

- **Ad:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Zed</summary>

Açın **Agent paneli → Ayarlar → Özel Sunucu Ekle**, ve ardından şunu ayarlayın:

- **Ad:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>

Agentiniz şunu destekliyorsa `auth.md`, tarayıcı açmadan anonim olarak başlatılabilir. Güvenilir bir sağlayıcı kimliği, sağlayıcı kimliği zaten bağlıysa tarayıcı olmadan da tamamlanabilir. Hizmet kimlik doğrulamalı e-posta, anonim sahiplenme veya ilk sağlayıcı bağlantısı için agent size bir Tuist doğrulama bağlantısı ve altı haneli bir kod gösterir. Bağlantıyı açın, oturum açın ve Tuist sayfasına agentın kodunu girin. Kodu asla agente geri göndermeyin. Tuist'in yetkilendirme sunucusu meta verileri doğrudan dağıtımın kendi `/auth.md`, tam istek ve sorgulama yapılarını içerir.

## Amp orb'larındaki ve Claude Code bulut oturumlarındaki agentlar

Bir Tuist hesabına bağlı kum havuzlarında çalışan kodlama agentları, tarayıcı veya saklanmış bir Tuist kimlik bilgisi olmadan, kendi kimlik belirteçleriyle uç noktada kimlik doğrulaması yapabilir:

- **Amp orb'ları** hesabın şu ayarlar altında bağlandığı bir Amp çalışma alanına veya projesine ait **Ayarlar → Entegrasyonlar → Amp** orb'ın kimlik belirtecini gönderir. Amp'te, sunucunun `Authorization` üstbilgisini `Bearer ${amp:id-token}`. Amp, belirteci sunucu URL'sinin kökeni için üretir, bu nedenle URL bu Tuist örneğinin kendi adresi olmalıdır ve süresi dolmadan önce yeniler. Başka bir köken için üretilen belirteçler reddedilir.
- **Claude Code bulut oturumları** bağlı bir Claude Code ortamı, Tuist'in onlara `TUIST_OIDC_TOKEN`. Üstbilgiyi `Bearer ${TUIST_OIDC_TOKEN}`.

Tuist'in Linux kum havuzları sunucuyu sizin için eklemez: aynı kimlikle oturum açan Tuist CLI'ı ve agente sonuçlarını projenin geçmişine karşı ne zaman kontrol edeceğini söyleyen bir beceriyi birlikte sunarlar. Agentlara MCP araçlarını da vermek için sunucuyu Amp veya Claude Code ayarlarınıza veya projenin `.mcp.json`, yukarıdaki üstbilgi ile ekleyin.

Bu token'lar, bağlı hesabın her projesine okuma erişimi sağlar: `mcp` grubunun okuma kapsamlarını taşırlar. Tek yazma yetkileri, aynı sandbox'taki CLI'nin zaten sahip olduğu `account:remote_builds:write` kapsamı aracılığıyla `start_remote_build` komutunu çalıştırmaktır. Bunun dışında testleri sessize alma veya atlama gibi veri oluşturma, değiştirme veya silme işlemleri yapamazlar. Çalışma alanının veya ortamın bağlantısının kesilmesi, bir sonraki istekte erişimi durdurur ve erişim hiçbir zaman token'ın kendisinden uzun sürmez. Birden fazla Tuist hesabına bağlı bir Amp çalışma alanı, token'ı bunlardan birini belirtmediği için reddedilir. Bir bağlantı eksik olduğunda, yetkisiz yanıtın `error_description` alanı bunu belirtir.

Bu erişim yalnızca Model Context Protocol uç noktası için geçerlidir. Aynı sandbox'taki komut satırı aracı ve derleme sistemi entegrasyonları, token'ı bağlantının CI erişimi için kullanmaya devam eder; bu erişim, commit edilmemiş değişiklikleri içerenler de dahil olmak üzere <.localized_link href="/guides/features/remote-builds#agents">uzak derlemeleri</.localized_link> de başlatır.

## Yapay zeka ajanı platformlarındaki ajanlar {#workload-authorization-grants}

İş yükü yetkilendirme hibeleri veren bir platformdaki ajanlar [İş Yükü Yetkilendirme Hibeleri](https://datatracker.ietf.org/doc/draft-carleton-workload-authz-grant/) (WAG) gibi [Claude Managed Agents](https://platform.claude.com/docs/en/managed-agents/accept-workload-authorization-grants), kendi kimlikleriyle uç noktada oturum açar; saklanmış bir Tuist kimlik bilgisi ve her isteğin arkasında bir kişi olmadan. Platform, tek bir ajan için kısa ömürlü bir hibe imzalar ve ajan bunu `/oauth2/token` üzerinden bir Tuist erişim belirteciyle değiştirir. Tuist, desteğini yetkilendirme sunucusu meta verilerinde (`authorization_grant_profiles_supported`) duyurur, böylece ajanlar bunu standart MCP yetkilendirme akışı aracılığıyla keşfeder.

Bir platformun ajanlarını bir hesaba kabul etmek için:

1. Platformda Tuist'in MCP sunucusu için bir kimlik bilgisi oluşturun. Claude Managed Agents için, [bir kasaya bir `wag` kimlik bilgisi ekleyin](https://platform.claude.com/docs/en/managed-agents/workload-authorization-grants#set-up-the-credential) şu alanlarla:
   - `mcp_server_url`: ajan üzerinde bildirildiği üzere, bu örneğin `/mcp` URL'si, örneğin `https://tuist.dev/mcp`.
   - `aud_tenant`: Tuist hesap tanıtıcısı, örneğin `my-team`. Tuist bunu her hibede gerektirir ve yalnızca o hesabın politikalarını dikkate alır, böylece başka bir hesap sizin kimlik sağlayıcınızı talep edemez.
   - `scope`: boş bırakın veya `mcp` olarak ayarlayın. Başka bir kapsam isteyen bir hibe `invalid_scope` ile reddedilir.

   Yanıtın `auth.issuer` değeri, kuruluşunuzun kimlik sağlayıcı URL'sidir, örneğin `https://identity.anthropic.com/issuers/iss_...`. Kuruluşun her `wag` kimlik bilgisi bunu paylaşır.
2. Tuist'te, hesabın **Ayarlar → Kimlik Doğrulama → İş Yükü Kimlikleri**, seçin **Güven politikası ekle**, ve **Yapay zeka ajanı platformu (İş Yükü Yetkilendirme Hibesi)** şablonunu seçin. Hesap yöneticisi olmalısınız. Kimlik sağlayıcı URL'sini platformun döndürdüğü şekilde tam olarak yapıştırın; bu bir anahtar kümesi veya keşif belgesi URL'si değildir.
3. Platformun imzaladığı en az bir claim ekleyin; bu, politikayı ajanlarınıza daraltır: Claude Managed Agents için, issuer URL'nizin sonundaki ID ile `{"tenant": "iss_..."}` veya daha dar kapsamlı bir `{"workspace": "wrkspc_..."}` ya da `{"agent_id": "agent_..."}`. Bazı platformlar tek bir issuer altında her müşteri için imza atar ve her müşteri kendi `aud_tenant` değerini seçer, bu nedenle bir politika `aud_tenant` değerini sabitleyemez, `scope` veya `nickname` ve claim içermeyen bir politika hiçbir ajanı kabul etmez.

Platform kimlik bilgileri düzenlenemez, bu nedenle Tuist hesabını yeniden adlandırırsanız, kimlik bilgisini yeni tanıtıcıyı adlandıran bir taneyle değiştirin; o zamana kadar platformun hibeleri reddedilir.

Tuist, kimlik sağlayıcının imzalama anahtarlarını aynı kimlik sağlayıcıyı adlandırması gereken OpenID Connect keşif belgesinden okur ve bir hibe daha önce görmediği bir anahtarı adlandırdığında, getirme işleminin başarılı olup olmadığına bakılmaksızın dakikada en fazla bir kez olmak üzere bunları yeniden getirir. Her hibe `oauth-wag+jwt` türünde olmalı, bu Tuist örneğinin URL'sine adreslenmeli, 10 dakika içinde sona ermeli ve yalnızca bir kez sunulmalıdır. Belirteç isteği, `resource` değerini bu örneğin `/mcp` URL'sine ayarlamalı ve yalnızca `mcp` kapsamını isteyebilir.

Erişim belirteci, Model Context Protocol uç noktası aracılığıyla hesabın her projesini okur ve başka bir şey yapmaz: `mcp` grubunun okuma kapsamlarına sahiptir, veriyi değiştiren hiçbir kapsama sahip değildir ve REST API tarafından kabul edilmez. 10 dakika sonra sona erer ve yenileme belirteci yoktur; platform bunun yerine yeni bir hibe imzalar. Politikanın kaldırılması yeni değişimleri durdurur.

Bir değişim başarısız olduğunda, `error_description` neyin kontrol edileceğini söyler ve `error_uri` içinde bu bölüme bağlantı verir. Bir grant'ın imzası doğrulanana kadar, issuer için politikası olmayan bir hesap da dahil olmak üzere her hata aynı yanıtı alır, bu nedenle imzasız istekler hangi hesapların hangi platformlara güvendiğini öğrenemez. Hesap yöneticileri, Tuist loglarında ajanın issuer ve subject bilgileriyle birlikte reddedilen ve kabul edilen değişimleri görebilir ve her politika değişikliği, kimin yaptığıyla birlikte kaydedilir. Claude Managed Agents, reddedilen bir değişimi `mcp_authentication_failed_error` oturum olayı olarak bildirir ve Tuist araçları olmadan tura devam eder.

## Araç kullanım analizleri

Tuist, istemcilerin `/mcp` üzerindeki araçları ne sıklıkta listelediğini ve çağırdığını, hangi araçları görüp kullandığını, çağrıların ne kadar sürdüğünü ve başarısız olup olmadıklarını veya boş sonuç döndürüp döndürmediklerini ölçer. Bu ölçümler istemci ailesini, istek argümanını ve yanıt boyutlarını içerir; ancak argüman değerlerini, sonuçları, hata mesajlarını veya hesap tanımlayıcılarını içermez. Tuist, bireysel ölçümleri 30 gün, günlük toplamları ve gecikme istatistiklerini ise 12 ay boyunca saklar.

İstemciler isteğe bağlı olarak, konuşma başına yeni bir rastgele UUIDv4 ile `X-Tuist-MCP-Thread` gönderebilir. Bu, Tuist'un o konuşma ve UTC günü içinde aynı argümanlarla yapılan tekrarlanan çağrıları saymasını sağlar. Tuist, UUID'yi değil, anahtarlanmış karmaları saklar. Asla bir konuşma başlığı, kullanıcı tanımlayıcısı veya kimlik bilgisi göndermeyin. Bu korelasyonu devre dışı bırakmak için başlığı atlayın. Bu işlemin kimlik doğrulama veya MCP oturumları üzerinde hiçbir etkisi yoktur.

## WebMCP

Destekleyen tarayıcılarda [WebMCP](https://webmachinelearning.github.io/webmcp), Tuist sayfaları araçları şununla kaydeder `document.modelContext`, böylece tarayıcıya yerleşik aracılar herhangi bir ek yapılandırma olmadan bunları çağırabilir. Çağrılar Tuist sunucusunda çalışır.

- **Web sitesi ve dokümantasyon sayfaları** dokümantasyon ve kaynak araçlarını kaydeder (`search_tuist`, `search_tuist_code`, `list_tuist_files` ve `read_tuist_file`). Oturum açmanıza gerek yoktur.
- **Bir hesabın kontrol paneli sayfaları**, oturum açtığınızda, o hesabın Tuist salt okunur araçlarını kaydeder. Her sayfa, yalnızca gösterdiği şeyin, yani projenin derleme sisteminin araçlarını kaydeder: bir Gradle projesinin derlemeler sayfası Gradle derleme araçlarını, test sayfaları test ve kapsam araçlarını, çalıştırıcılar sayfası çalıştırıcı araçlarını ve korumalı alanlar sayfası korumalı alan araçlarını alır. Her sayfa ayrıca dokümantasyon araçlarını da alır, `list_projects` ve `get_project`. Araçlar oturum açmış kullanıcı olarak çalışır, bu nedenle yalnızca kontrol panelinde okuyabileceğiniz verilere ve yalnızca baktığınız hesaba erişebilirler. Başka bir sayfaya veya hesaba geçtiğinizde, araçlar o sayfanın araçlarıyla değiştirilir.

tuist.dev üzerinde faturalandırma ve kullanım dahil olmak üzere organizasyon sayfaları ayrıca `get_pricing` ve `estimate_cost` araçlarını sunar. Tarayıcıda, yalnızca görüntülediğiniz organizasyon için bir tahmin isteyebilir ve faturalandırma bilgilerini okumak için gerekli izne sahip olmanız gerekir.

Veri oluşturan, değiştiren veya silen araçlar WebMCP üzerinden kullanılamaz, çünkü bir tarayıcı aracı araçları siz eklemeden alır ve derlemelerin ve testlerin ürettiği içeriği okur. Bir MCP istemcisini `/mcp` uç noktasına bağlayarak bu araçları kullanın.

Kuruluş tek oturum açmayı zorunlu kılıyorsa, araçlarını kullanmak için kontrol paneline sağlayıcısıyla oturum açın.

## Derleme sistemi entegrasyonları iki kimlik bilgisi kullanır

Model Context Protocol araçları için kullanılan kimlik bilgisi, Gradle eklentisinin veya Bazel'in uzak hizmetlerinin kimliğini doğrulamaz. Bir aracı bir Gradle veya Bazel entegrasyonunu düzenlemeden veya doğrulamadan önce şunu çalıştırmalıdır:

```bash
tuist auth whoami --url https://tuist.dev
```

Bu komutun kimliği doğrulanmamışsa, aracı durmalı ve kullanıcıdan şunu çalıştırmasını istemelidir:

```bash
tuist auth login --url https://tuist.dev
```

Yerel veya kendi kendine barındırılan bir dağıtım için, her iki komuttaki ve `tuist.toml` içindeki URL'yi değiştirin. Ana bilgisayar adının yazımını her yerde aynı tutun. Örneğin, `localhost` ve `127.0.0.1` ayrı depolanmış kimlik bilgileri kullanır.


## Yetenekler

### Araçlar

Aşağıdaki araçlar Tuist Model Context Protocol sunucusu üzerinden kullanılabilir:

Her araç, açık giriş ve çıkış şemalarıyla birlikte insan tarafından okunabilir bir açıklama yayınlar. Başarılı çağrılar, duyurulan çıkış şemasına uyan yapılandırılmış içeriğin yanı sıra, henüz yapılandırılmış içeriği tüketmeyen istemciler için metin olarak serileştirilmiş aynı sonucu döndürür.

Tek bir kaydın tanımlayıcısını alan araçlar, örneğin `build_run_id`, `test_run_id`, `test_case_id`, `bundle_id`, `run_id`, `generation_id`, veya `cache_run_id`, ayrıca o kaydın Tuist kontrol paneli URL'sini de kabul eder. Tanımlayıcıyı URL'den çıkarmak yerine URL'yi doğrudan tarayıcıdan yapıştırın.

#### Kuruluş analitiği

Bir `account_handle` ile `get_organization_context` çağırarak derleme sistemleri genelinde son yedi günün etkinliğini karşılaştırın. İsteğe bağlı `domains` listesi, sonucu `testing` veya `builds` ile sınırlar. Varsayılan olarak araç, izin verildiğinde her ikisini de döndürür.

- `testing`, tamamlanan CI çalıştırmalarını, kararsız testler içeren çalıştırmaları, parçalanmış çalıştırmaları ve en az on dakika süren başarılı parçalanmamış çalıştırmaları sayar. Ayrıca kaç projenin çalıştırmalara katkıda bulunduğunu da raporlar.
- `builds`, temiz Xcode derlemelerini, önbellek isabeti içeren derlemeleri ve en az iki dakika süren, önbelleğe alınabilir görev bildirmeyen Xcode 26 veya sonraki sürümlerdeki temiz derlemeleri sayar. Önbellek isabetleri artımlı derlemeleri de içerir.

Çağıranın kuruluş genelinde proje erişimine ve ilgili testleri veya derlemeleri okuma iznine sahip olması gerekir. Kısıtlı proje belirteçleri, herkese açık ziyaretçiler, WebMCP ve Atlas operatörleri kuruluş bağlamı almaz. Kendi kendine barındırılan kurulumlar [dahil olabilir](/guides/server/self-host/server#organization-context). Tuist sayıları günlük olarak yeniler ve yakın zamanda veri içermeyen grupları atlar.

#### Dokümantasyon ve topluluk araması

Bu salt okunur araç Tuist'ın dokümantasyonunu, [uygulama programlama arayüzü](https://en.wikipedia.org/wiki/API) başvurusunu, GitHub sürümlerini, topluluk forumunu ve GitHub sorunlarını dokümantasyon web sitesinin kullandığı aynı arama motoruyla arar. Sürüm sonuçları ürünü, sürümü, yayınlanma tarihini ve ön sürüm durumunu içerir. Kararlı sürümler varsayılan olarak aranır ve ön sürümler şununla dahil edilebilir `include_prereleases`. Bu araç yalnızca Tuist tarafından barındırılan sunucuda kullanılabilir: `https://tuist.dev/mcp`.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `search_tuist` | Herkese açık Tuist dokümantasyonunu, uygulama programlama arayüzü başvurusunu, GitHub sürümlerini, topluluk tartışmalarını ve GitHub sorunlarını arayın. İsteğe bağlı olarak şununla sınırlayın: `source` (`docs`, `api_reference`, `releases`, `forum`, `issues`). | `query` |

#### Fiyatlandırma ve maliyet tahminleri

`https://tuist.dev/mcp` üzerinde, salt okunur `get_pricing` aracı planları, ABD senti cinsinden ücretleri, aylık kotaları ve `estimate_cost` aracının kabul ettiği ölçüm adlarını döndürür. Tam katalog için `feature` parametresini belirtmeyin veya `cache` seçeneğini seçin., `test_insights`, `runner_cache_volumes`, `runners`, `remote_execution`, `sandboxes` veya `simulators`.

Bir organizasyonun mevcut faturalandırma dönemini görmek için yalnızca `{"account_handle": "acme"}` parametresiyle `estimate_cost` çağrısı yapın. Faturalandırma okuma erişimine ihtiyacınız var. Yanıt, plana, dönem tarihlerine, şu ana kadarki tahmini harcamaya (`total_cents`) ve tüm dönem için tahmine (`projected_cents`) özellik bazında bir dökümle birlikte dahil eder. Sandbox'lar simülatörleri ve emülatörleri içerir. `null` bir tahmin, Tuist'in henüz ücreti tahmin edemediği anlamına gelir. Air planında ölçümlü ücretlendirme veya tahmin bulunmaz. Bu tahminler, ön ödemeli krediler, müzakere edilmiş indirimler ve vergiler öncesi yayınlanmış ücretleri kullanır, bu nedenle faturanızdan farklılık gösterebilirler.

Örneğin, 150 GB önbellek indirmesi (40 GB'ı Tuist Runners'tan) ve Tuist Runners dışında altı milyon başarılı test içeren bir ayı tahmin etmek için `estimate_cost` çağrısını şu şekilde yapın:

```json
{
  "usage": [
    {"meter": "cache_egress_megabytes", "quantity": 150000, "runner_quantity": 40000},
    {"meter": "passing_test_cases", "quantity": 6000000}
  ]
}
```

Her ölçüm için bir toplam gönderin. Tuist Runners'tan gelen önbellek trafiği yarı fiyatla sayılır, bu nedenle örnekte 130 GB ölçülür. Önbellek trafiği için ondalık MB ve runner önbellek hacimleri için MB-ay kullanın. Linux sandbox'ları için hem ölçümlü vCPU-saatlerini hem de GiB-saat cinsinden belleği dahil edin. Arşiv tahminleri, ay boyunca sabit depolama varsayar. Etkin olmayan ölçümler standart ücretlerini gösterir ancak herhangi bir ücret eklemez.

Sonuç, ölçüm başına maliyeti, özellik bazında ara toplamları ve ABD senti cinsinden aylık toplamı verir. Tüm hesaplamaları tek bir çağrıda dahil edin: Pro, her platformun ücretsiz temel dakikalarını önce runner'lara, ardından uzak yürütmeye, sandbox'lara ve cihazlara uygular. Makine boyutu, bu dakikaları ne kadar hızlı kullandığınızı etkiler. Tahmin, hesap verileri, vergiler, deneme sürümleri, krediler veya müzakere edilmiş indirimler olmadan mevcut standart Pro ücretlerini kullanır. Air'in bir iş yükünü kabul edip etmeyeceğini veya bir Enterprise sözleşmesi için fiyat teklifi verip vermeyeceğini tahmin etmez.

#### Geri Bildirim

Agent'lar CLI, kontrol paneli, API ve MCP dahil olmak üzere Tuist'in herhangi bir bölümü hakkında bir `bug` veya `feature_request` bildirebilir. Mevcut MCP kategorileri hala çalışmaktadır. Araç, agent'tan raporu size göstermesini ve göndermeden önce onayınızı beklemesini ister. Her rapor, Tuist destek ekibiyle bir konuşma başlatır ve destek ekibi e-posta ile yanıt verebilir.

Raporlar Tuist kullanıcı kimliğinizi, kullanıcı adınızı, e-postanızı ve organizasyon üyeliklerinizi içerir. Agent, eğer hesaba bağlıysanız etkilenen bir hesabı ve projeyi adlandırabilir. Kaynak kodu, gizli anahtarları ve kişisel verileri hariç tutun. Yalnızca `https://tuist.dev/mcp` üzerinde bir Tuist kullanıcısı olarak oturum açmış agent'lar, saat başına kullanıcı başına en fazla 10 rapor gönderebilir.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `report_feedback` | Yapmak istediğinizi (`intended_outcome`) ve bunun etkisini (`why_it_matters`) açıklayın; her biri isteğe bağlıdır ve en fazla 450 karakter olabilir. Ayrıca bir `suggestion` da sağlayabilirsiniz., `tool_name`, `account_handle` ve `project_handle`. | `category`, `expected`, `actual` |

#### Kaynak destekli yanıtlar

Bu salt okunur araçlar, aracıların barındırılan sunucuyla birlikte dağıtılan tam herkese açık Tuist kaynak revizyonunu, geçerli davranışa bağlı yanıtlar için gerçek kaynağı olarak kullanmasına olanak tanır. Yalnızca şurada kullanılabilirler: `https://tuist.dev/mcp`.

Uyumlu istemciler, başlatma sırasında araçların kaynak revizyonunun, bağlantılarının ve sonuç sınırlarının yanı sıra satır içi OAuth kimlik doğrulama bilgilerini içeren olgusal açıklamalar alır. Bu açıklamalar yanıt stilini veya bir doğrulama iş akışını belirlemez. Kullanıcılar, doğrudan soru sorabilir ve `ask_tuist` önce istemi çağırmadan; istem, açık bir kaynak destekli iş akışı için kullanılabilir olmaya devam eder.

Her işlemin eşzamanlılık, süre, gezinme, okunan bayt ve yanıt boyutu için sabit sınırları vardır. Arama ve listeleme sonuçları `truncated` ve `truncation_reason` alanlarını içerir. Bir sonuç kesildiğinde, sonucu eksiksiz olarak kabul etmek yerine yolu, dosya desenini veya arama terimini daraltın.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `search_tuist_code` | Kaynak dosyalarını arayarak geçerli davranış, varsayılanlar, yapılandırma, özellik kapıları, hata işleme veya belgelenmemiş ayrıntılar hakkında soruları yanıtlayın. Sonuçlar çevreleyen satırları, revizyona sabitlenmiş kaynak bağlantılarını ve tarama istatistiklerini içerir. | `pattern` |
| `list_tuist_files` | İlgili yol bilinmediğinde bir kaynak alt sistemini veya yakındaki testleri keşfedin. Listelemelerin sınırlı derinliği ve sonuç sayıları vardır. | Yok |
| `read_tuist_file` | İlgili yolu bulduktan sonra bir uygulama dosyasındaki, çağrı noktasındaki veya testteki odaklanmış satır aralığını inceleyin. Kısaltılmış yanıtlar `next_start_line` devamı için. | `path` |

#### Projeler

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_accounts` | Kimliği doğrulanmış kullanıcının erişebildiği kişisel ve kuruluş hesap tanıtıcılarını, her hesabın proje oluşturup oluşturamayacağını da içerecek şekilde listeler. | Yok |
| `get_organization` | Bir kuruluşun üye dizinini alır. Bekleyen davetler, gösterge paneliyle aynı yönetici iznini gerektirir; davet kabul belirteçleri hiçbir zaman döndürülmez. | `account_handle` |
| `create_organization` | Kimliği doğrulanmış kullanıcı için bir Tuist kuruluşu oluşturur. | `handle` |
| `create_project` | Kimliği doğrulanmış kullanıcının erişebildiği bir hesap altında bir Tuist projesi oluşturur. Ayarla `build_system` açıkça `xcode`, `gradle`, `bazel`, `mix`, `cargo`, veya `once` (Struo); varsayılan olarak Xcode'dur. | `account_handle`, `project_handle` |
| `add_organization_member` | Mevcut bir üyenin rolünü güncelleyin veya kuruluşun tek oturum açma sistemi üzerinden oturum açmış bir kullanıcı ekleyin. Diğer herkes `invite_organization_member` ile davet edilmelidir ve yalnızca daveti kabul ettikten sonra katılabilir; araç, e-postanın bir Tuist kullanıcısına ait olup olmadığına bakılmaksızın aynı şekilde yanıt verir. `user` (varsayılan), `admin` veya `viewer` değerlerini kabul eder; bir viewer panoları ve çalıştırmaları görüntüleyebilir ancak hiçbir şeyi değiştiremez. | `organization_handle`, `email` |
| `invite_organization_member` | Mevcut bir Tuist kullanıcısına ait olsun ya da olmasın, bir e-posta adresini bir kuruluşa davet eder. Tuist, 14 gün sonra sona eren bir kabul bağlantısını e-postayla gönderir; sunucu e-posta gönderemediğinde, `email_sent` şudur `false` ve bağlantının gösterge panosundan kopyalanması gerekir. Kabul eder `user` (varsayılan), `admin`, veya `viewer`. Kuruluş yöneticisi izni gerektirir. | `organization_handle`, `email` |
| `cancel_organization_invitation` | Bağlantısının artık kabul edilememesi için bekleyen bir kuruluş davetini iptal eder. Kuruluş yöneticisi izni gerektirir. | `organization_handle`, `email` |
| `list_projects` | Erişilebilir projeleri tam tanıtıcıları, derleme sistemleri ve varsayılan dallarıyla birlikte listeleyin. | Yok |
| `get_project` | Bir projenin görünürlüğünü, varsayılan dalını, derleme sistemini, bağlı depo URL'sini ve sandbox ön derleme zamanlamasını alın. | `account_handle`, `project_handle` |
| `update_project` | Varsayılan dalı, görünürlüğü veya `sandbox_prebuild_interval_hours` (6, 24, 168 veya devre dışı bırakmak için 0) günceller. Atlanan alanlar değişmeden kalır. Proje güncelleme izni gerektirir; zamanlanmış Linux ve macOS ön derlemeleri sandbox kullanım ücretlerine tabidir. | `account_handle`, `project_handle` |
| `connect_project_repository` | Bir projeyi, hesabın GitHub Uygulaması kurulumunun erişebildiği bir GitHub deposuna bağlar. Proje, deponun varsayılan dalını benimser. Proje yöneticisi izni gerektirir. | `account_handle`, `project_handle`, `repository_full_handle` |
| `disconnect_project_repository` | Bir projenin GitHub deposuna olan bağlantısını kaldırır. Proje yöneticisi izni gerektirir. | `account_handle`, `project_handle` |

#### Hesap belirteçleri

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_account_tokens` | Belirteç değerlerini açığa çıkarmadan hesap belirteci meta verilerini listeler. | `account_handle` |
| `get_account_token` | Değerini açığa çıkarmadan hesap belirteci meta verilerini alır. | `account_handle`, `token_id` |
| `list_project_tokens` | Belirteç değerlerini açığa çıkarmadan proje belirteci meta verilerini listeler. | `account_handle`, `project_handle` |

#### Bildirim kuralları

Bu araçlar, kimliği doğrulanmış kullanıcının kendi bildirim kurallarını yönetir: kuralın projelerinde (veya hiçbir proje listelemiyorsa bildirim alabileceğiniz herhangi bir projede) yeni bir önizleme gibi bir olay gerçekleştiğinde ve koşulları karşıladığında, Tuist uygulaması cihazlarınıza anlık bildirim göndermek gibi eylemlerini çalıştırır. Kurallar olmadan bildirim almazsınız. Kullanıcı kimlik doğrulaması gerektirirler, yalnızca kendi kurallarınız üzerinde işlem yaparlar ve yalnızca ait olduğunuz hesapların projelerini kabul ederler. Kurallar tüm hesaplarınızı kapsadığı için gösterge panosu sayfalarında sunulmazlar.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_notification_events` | Kuralların abone olabileceği olay türlerini, her biri koşulları için bir JSON Şeması ile birlikte listeler. | Yok |
| `list_notification_condition_options` | Bir projedeki bir olay için, yakın zamanlı önizlemelerinin kanalları ve dalları gibi koşul değerleri önerir. | `event`, `account_handle`, `project_handle` |
| `list_notification_rules` | Kurallarınızı listeler. | Yok |
| `create_notification_rule` | Bir olaydan, isteğe bağlı projelerden ve koşullardan ve en az bir eylemden bir kural oluşturur. | `event`, `actions` |
| `update_notification_rule` | Bir kuralın etkin durumunu, projelerini, koşullarını veya eylemlerini değiştirir. | `rule_id` |
| `delete_notification_rule` | Bir kuralı siler. | `rule_id` |

#### Sürekli entegrasyon runner'ları

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_runner_jobs` | Kuyruk gecikmelerini yavaş işlerden ayırt etmek için kuyruğa alma, sahiplenme, başlama ve tamamlanma sürelerini karşılaştırın. | `account_handle` |
| `get_runner_job` | Makinesinin belleğinin tükenip tükenmediği, hangi adımda durduğu ve neyin değiştirilmesi gerektiği dahil olmak üzere bir sürekli entegrasyon runner işini getirir. | `account_handle`, `workflow_job_id` |
| `list_runner_job_steps` | Bir iş için adım adlarını, zamanlamaları ve sonuçları inceleyin. | `account_handle`, `workflow_job_id` |
| `list_runner_job_metrics` | Bir iş için CPU, bellek, disk, ağ ve bellek yetersizliği olaylarını inceleyin. | `account_handle`, `workflow_job_id` |
| `list_runner_job_logs` | Bir sürekli entegrasyon runner işi için yakalanan en fazla 500 günlük satırını listeler. | `account_handle`, `workflow_job_id` |
| `start_remote_build` | Hesabın runner'larında, bağlı GitHub deposuna push edilen bir commit'teki projeyi derleyin veya test edin (`tuist xcodebuild --remote` gibi) (`action` `build` veya `test`, `scheme` ile) ve `tuist gradle --remote` (`action` `gradle`, `arguments` ile) yapar ve işi döndürür. Derlenen bir uygulama özel bir Önizleme olur; bir Gradle derlemesi APK'sını en yeni Tuist sürümüyle paylaşır. Hesap yönetimi veya `account:remote_builds:write` kapsamı gerektirir; derleme hesabın sırlarının hiçbirini almaz. | `account_handle`, `project_handle`, `action`, `commit_sha` |
| `run_runner_job_command` | Ayrılmış veya çalışan bir runner işinin sanal makinesinde, iş kullanıcısı olarak, işin etkileşimli kabuğu üzerinden bir bash komutu çalıştırın ve çıkış durumunu ile en fazla 64 KiB çıktıyı döndürün. `timeout_seconds` süresi sonunda zaman aşımına uğrar (varsayılan 30, en fazla 120). İş üzerinde açık bir terminal oturumu bulunan bir kullanıcı varken reddedilir; oturum kapatıldığında, kullanıcının yeniden bağlanması için öncelikle 60 saniyeye kadar bekler. Hesap sırlarını alan uzak derlemeler reddedilir. Etkileşimli runner erişimine sahip, oturum açmış bir hesap üyesi gerektirir; her çağrı günlüğe kaydedilir. | `account_handle`, `workflow_job_id`, `command` |
| `list_runner_workflows` | Bir hesap için sürekli entegrasyon iş akışı özetlerini listeler. | `account_handle` |
| `list_runner_profiles` | Bir hesap için sürekli entegrasyon runner profillerini, her birinin `runs-on` etiketiyle birlikte listeler. | `account_handle` |
| `get_runner_catalog` | Bir runner profilinin kullanabileceği makine şekillerini ve Xcode sürümlerini listeler. | `account_handle` |
| `create_runner_profile` | Bir platform, bir makine boyutu ve macOS için bir Xcode sürümü veya Linux için isteğe bağlı dönüştürülmüş bir hesap görseli (`account_image_id`) ile bir runner profili oluşturun. İsteğe bağlı olarak hangi dalların önbellek birimlerini kaydedeceğini ayarlayın. Hesap yöneticiliği veya `account:runners:write` kapsamı gerektirir. | `account_handle`, `name`, `platform`, `vcpus`, `memory_gb` |
| `update_runner_profile` | Bir runner profilinin makine boyutunu, Xcode sürümünü, hesap görselini (`null` Tuist runner görseline geri döner) veya hangi dalların özel önbellek birimi değişikliklerini kaydedeceğini değiştirin. Belirtilmeyen alanlar mevcut değerlerini korur. Hesap yöneticiliği veya `account:runners:write` kapsamı gerektirir. | `account_handle`, `profile_name` |
| `delete_runner_profile` | Kullanıcı onayından sonra bir runner profilini siler. Varsayılan profiller silinemez. Hesap yönetimi veya `account:runners:write` kapsamını gerektirir. | `account_handle`, `profile_name` |
| `list_account_images` | Bir hesabın imajlarını listele: Dönüştürüldükten sonra Linux runner profillerinin işlerini, Linux sandbox'larını ve bunları seçen Linux agent ortamlarının oturumlarını çalıştıran, digest ile sabitlenmiş OCI imajları. Hesap yönetimi gerektirir; erken erişim. | `account_handle` |
| `get_account_image` | Bir hesap imajını, derleme durumunu, dönüştürüldükten sonra sandbox şablonunu ve `used_by`: onu seçen runner profillerini ve agent ortamlarını alın. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id` |
| `register_account_image` | docker.io veya ghcr.io görselini etiket veya SHA-256 digest ile kaydedin ya da Tuist'in kendi kayıt defterinde yalıtılmış bir sanal makinede derlediği bir Dockerfile (`dockerfile`, en fazla 64 KiB, build context yok) kaydedin. Kaydetme işlemi görseli çekmez veya derlemez. Hesap yönetimi yetkisi gerektirir; erken erişim. | `account_handle`, `name` |
| `build_account_image` | Kayıtlı bir imajı derleyin: Tuist, varsa Dockerfile'ını yalıtılmış bir VM'de derler ve ardından bir sandbox şablonuna dönüştürür. Dönüştürülene veya başarısız olana kadar `get_account_image` komutunu sorgulayın; `build_phase` derlemenin hangi aşamada olduğunu gösterir. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id` |
| `list_account_image_builds` | Bir imajın en son 20 derlemesi, ilkinin ve güncellemelerinin derlemeleri, en yeniden eskiye doğru, durumları ve neden başarısız olduklarıyla birlikte. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id` |
| `get_account_image_build` | Varsayılan olarak en sonuncu olmak üzere bir derleme, Dockerfile derlemesinin çıktısının son 256 KiB'lık kısmı ile birlikte; derleme sırasında canlı olarak gösterilir ve bittiğinde saklanır. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id`, isteğe bağlı `build_id` |
| `list_account_image_versions` | Bir imajın dönüştürdüğü kaynakları en yeniden eskiye doğru listeler; `current` şu anda çalışmakta olanı işaret eder. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id` |
| `get_account_image_usage` | Bir imajın herhangi bir sürümünden gün başına (UTC) başlatılan runner işleri ve sandbox'lar, bunların toplamları ve en son ne zaman kullanıldıkları. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id`, isteğe bağlı `days` (1 ile 90 arası, varsayılan 14) |
| `update_account_image` | Aynı ad ve ID altında bir imaj için yeni bir kaynak veya Dockerfile derleyin; ikisi de yoksa, etiketini yeniden çözümleyin veya Dockerfile'ını yeniden derleyin. İmaj, yeni kaynak dönüştürülene kadar mevcut kaynağını çalıştırmaya devam eder, ardından profiller ve ortamlar yeni kaynağı kullanır. `pending_update` kalkana veya başarısız olana kadar `get_account_image` komutunu sorgulayın. Hiç dönüştürülmemiş bir imaj, yeni kaynağı olduğu gibi alır ve derler. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id` |
| `delete_account_image` | Kullanıcı onayından sonra bir hesap imajını silin. Derleme sırasında veya bir runner profili ya da agent ortamı tarafından kullanılırken reddedilir; hata mesajı bunların adlarını verir. Hesap yönetimi gerektirir; erken erişim. | `account_handle`, `image_id` |

Runner birim araçları, Birimler gösterge paneliyle aynı verileri gösterir. Okuma araçları
runner erişimi gerektirir; temizleme hesap yönetimi veya `account:runners:write` kapsamı ve kullanıcı onayı gerektirir.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_runner_volumes` | Ada ve depoya göre filtreleyin, birimleri sıralayın ve sayfalandırın. | `account_handle` |
| `get_runner_volume` | Depo, platform, kapasite, kullanılan alan ve son kullanım. | `account_handle`, `volume_id` |
| `list_runner_volume_jobs` | Sayfalanmış iş ve iş akışı referansları, önbellek durumu, isabet sonucu ve bağlama süresi. | `account_handle`, `volume_id` |
| `list_runner_job_volumes` | Bir iş tarafından bağlanan birimler. | `account_handle`, `workflow_job_id` |
| `get_runner_volume_analytics` | Depolama serileri, iş çalıştırmaları, isabet oranı ve eğilimler. İsteğe bağlı `volume_id`, `start` ve `end` (ISO 8601); varsayılan yedi gün, maksimum 90. | `account_handle` |
| `delete_runner_volume` | Bir birimi ve kayıtlı içeriklerini silin. Çalışan işler özel kopyalarını saklar ancak bunları kaydedemez; aynı anahtara sahip sonraki işler boş başlar. | `account_handle`, `volume_id` |

Listeler şunları kabul eder: `page` ve `page_size` (100'e kadar). Birim envanteri ayrıca şunları da kabul eder:
`name` ve `repository` (tam eşleşmeler, AND ile birleştirilir), `sort_by` (`volume`, `repository`, `used_space`, `capacity`, `last_used`)
ve `sort_order` (`asc`, `desc`). Bilinmeyen ölçümler ve isabet sonuçları olduğu gibi kalır
`null`. Önbellek durumu, işin başarısını değil, birim değişikliklerinin kaydedilip kaydedilmediğini açıklar.

#### Sandbox'lar

Sandbox araçları, Sandbox panosu ile aynı verilere ve işlemlere erişim sağlar ve aynı erişim haklarına sahiptir: [API](https://tuist.dev/api/docs): hesap üyeleri hesaptaki her sandbox'ta bulunan araçları kullanabilir; ancak bir sandbox'ın komutlarının gerektirebileceği kapsamları kendi önbellek erişimi karşılayan üyeler, o sandbox'ta komut çalıştırabilir veya cihazlarını, ekranını ve bağlantı noktalarını kullanabilir. Salt okunur görüntüleyiciler bunları kullanamaz. Hesapta sandbox'ların etkinleştirilmiş olması gerekir. Panonun sandbox sayfaları salt okunur araçları listeler.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_sandboxes` | Sandbox'ları durumları, şekilleri ve zaman damgalarıyla sayfalandırın. İsteğe bağlı `search` (sandbox'taki metin, Amp Orb veya Anthropic oturum kimliği), `status`, `vcpus`, `sort_by` (`created`, `last_active`, `identifier`) ve `sort_order`. | `account_handle` |
| `get_sandbox` | Bir sandbox'ın durumu, şekli, düğümü, arşivi ve zaman damgaları. | `account_handle`, `sandbox_id` |
| `expose_sandbox_port` | Sunucuda HTTPS bağlantı noktaları yapılandırıldığında, macOS sandbox HTTP/WebSocket bağlantı noktası için yalnızca üyelere özel bir HTTPS URL'si sağlar. Görüntüleyenler misafir erişimi ile oturum açar; URL'yi kopyalamak herhangi bir erişim sağlamaz. Uygulamayı başlatmaz veya sandbox'ı devam ettirmez. | `account_handle`, `sandbox_id`, `port` |
| `list_sandbox_ports` | Dışa açık HTTPS bağlantı noktalarını ve URL'lerini listeler. Bir bağlantı noktasını dışa açmak gibi misafir erişimi gerektirir. | `account_handle`, `sandbox_id` |
| `unexpose_sandbox_port` | Uygulamayı durdurmadan URL'yi ve tarayıcı izinlerini iptal eder. Mevcut akışlar 45 saniye içinde kapanır. | `account_handle`, `sandbox_id`, `port` |
| `list_prebuilds` | 30 günlük şunları sayfalandırın: <.localized_link href="/guides/features/sandboxes#ready-macs">ön derlemeler</.localized_link>, sandbox'ların önyükleme yaptığı anlık görüntü depoları, başarısız olanlar dahil. Hesap yönetimi gerektirir. | `account_handle` |
| `get_prebuild` | Betik, depo, durum, zaman damgaları, betik karması, görüntü, elde edilen anlık görüntü kimliği ve saklanan betik çıktısı. Hesap yönetimi gerektirir. | `account_handle`, `prebuild_id` |
| `create_prebuild` | En sonuncunun yaşına bakılmaksızın ve başarısız bir işlemden sonra bir deponun ön derlemesini şimdi başlatın. İsteğe bağlı `platform` (`darwin`, varsayılan veya `linux`), `xcode_version` ve `os_version`; son ikisi olmadan, bir macOS ön derlemesi, deponun <.localized_link href="/guides/features/sandboxes#repository-toolchain">sabitlediği</.localized_link>. Bkz. <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">CI'dan ön derlemeleri çalıştırma</.localized_link>. Hesap üyesi gerektirir. | `account_handle`, `repository` |
| `list_sandbox_snapshots` | Hesabın <.localized_link href="/guides/features/sandboxes#snapshots">anlık görüntülerini</.localized_link> her birinin kaynak sandbox'ı, platformu, durumu ve sona erme tarihiyle birlikte sayfalara ayırın. Hesap üyesi gerektirir. | `account_handle` |
| `get_sandbox_snapshot` | Bir anlık görüntünün kaynak sandbox'ı, platformu, imajı, çalışma alanı boyutu, durumu, boyutu ve sona erme tarihi. Hesap üyesi gerektirir. | `account_handle`, `snapshot_id` |
| `create_sandbox_snapshot` | Bir sandbox'ın disklerini, `create_sandbox`'in `snapshot_id` ile önyükleme yapacağı bir anlık görüntü olarak kaydedin. İsteğe bağlı `name` ve `expires_in_seconds` (bir saat ile 30 gün arası, varsayılan olarak bir hafta). Çalışan bir Mac yeniden başlatılır. Depolamaya yüklenene kadar durumu `saving`, ardından `ready` olur. Sandbox için misafir erişimi gerektirir. | `account_handle`, `sandbox_id` |
| `delete_sandbox_snapshot` | Bir anlık görüntüyü silin. Hesap üyesi gerektirir. | `account_handle`, `snapshot_id` |
| `get_sandbox_analytics` | vCPU-saatleri, oluşturulan sandbox'lar, oturum, kurulum ve başlama süresi, ve hesabın limitlerine göre en yüksek vCPU, bellek ve disk kullanımı, eğilimlerle birlikte. İsteğe bağlı `start` ve `end` (ISO 8601); varsayılan 30 gün, en fazla 90 gün. | `account_handle` |
| `get_sandbox_usage` | Korumalı alanların bu faturalandırma dönemindeki maliyeti, gösterge panelindeki Korumalı alan kullanımı kartındaki gibi: Mac dakikaları ile Linux vCPU ve GiB-saatleri, değerleri, erken erişim, deneme ve ücretsiz dakika kredileri, faturalandırılan tutar, günlük değer ve projeksiyon. Tutarlar sent cinsindendir. | `account_handle` |
| `get_sandbox_settings` | Çalışan sandbox'lar için üye başına sınırın açık olup olmadığı (`member_limit_enabled`) ve sayısı (`running_sandboxes_per_member`). | `account_handle` |
| `update_sandbox_settings` | Üye başına sınırı etkinleştirip devre dışı bırakabilir ve değerini ayarlayabilir, ayrıca sandbox içindeki erişimi yalnızca oluşturucusuyla kısıtlayabilirsiniz; yalnızca belirtilen alanlar değişir. Hesap yönetimi yetkisi gerektirir. | `account_handle` |
| `create_sandbox` | Boş bir sandbox'ı başlatın ve çalışmaya başladığında döndürün. İsteğe bağlı `platform` (`linux` veya `darwin`), `xcode_version` (bir macOS sandbox'ının tam Xcode sürümü, aracın açıklamasında listelenenlerden; ima eder `darwin`), `os_version` (kendi <.localized_link href="/guides/features/sandboxes#macos-version">macOS sürümü</.localized_link>, örneğin `macos-26`; ima eder `darwin`), `repository` (bir macOS sandbox'ının github.com `owner/name`, hesabın projelerinden birine bağlı: Mac, kendi <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">hazır anlık görüntüsünden</.localized_link> bir Linux Claude Code ortamının bir macOS kurulum betiği olduğunda ve arka planda görüntünün en yeni Pro iPhone simülatörünü başlatmaya başladığında), `template`, `vcpus` ile `memory_mb` (Linux: 2x4096, 4x8192 veya 8x16384, varsayılan 2x4096; macOS: 8x8192, 8x16384 veya 8x24576, varsayılan 8x8192) `workspace_gb`, `snapshot_id` (bunun yerine hesabın <.localized_link href="/guides/features/sandboxes#snapshots">snapshot'larından</.localized_link> birini başlatır; bu da platformu, imajı ve çalışma alanını sabitler) ve `lifetime_seconds` (çalışan komutları iptal edilip duraklatılıp dosyaları korunarak arşivlenmeden önce ne kadar süre çalışabileceği: varsayılan olarak iki saat, en fazla bir gün). Açıklaması, ajana yalnızca kullanıcı bir sandbox, uzak makine veya bulut simülatörü istediğinde veya görev ajanın kendi makinesinde eksik olan bir şeye ihtiyaç duyduğunda bir tane oluşturmasını, aksi takdirde o makinede derleme ve test yapmasını, deponun derlendiği Xcode sürümünü bulmasını (`.xcode-version`, mise, CI yapılandırması veya dokümanlar) ve bunu aktarmasını (çünkü başka bir Xcode deponun önbelleklerini ve snapshot'ını kaçırır), Mac'te `/opt/tuist/agent-guide.md` konumunda bulunan kılavuzu okumasını ve aşağıdaki simülatör araçlarıyla uygulamayı iOS Simulator'de çalışırken göstermesini söyler. Mac'teki Tuist, depo sabitlendiğinde deponun sabitlediği sürüm, <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">kendi başına hesabın önbelleğini kullanır</.localized_link>. | `account_handle` |
| `list_sandbox_egress_policies` | Hesabın adlandırılmış <.localized_link href="/guides/features/sandboxes#egress-policies">çıkış politikalarını</.localized_link> listeler, varsayılan ilk sırada yer alır. Hesap üyeliği gerektirir. | `account_handle` |
| `get_sandbox_egress_policy` | Ada veya ID'ye göre bir çıkış politikası getirir. Hesap üyeliği gerektirir. | `account_handle`, `policy` |
| `create_sandbox_egress_policy` | Bir çıkış politikası oluşturur. İsteğe bağlı `default` parametresi, API, MCP veya CLI ile oluşturulan ve politika adı belirtilmeyen Linux sandbox'larına bunu atar. Hesap yönetimi gerektirir. | `account_handle`, `name`, `egress` |
| `update_sandbox_egress_policy` | Bir çıkış politikasının `name` değerini değiştirir, `egress` veya `default`; yalnızca belirtilen alanlar değişir. Mevcut sandbox'lar kopyaladıkları kuralları korur. Hesap yönetimi gerektirir. | `account_handle`, `policy` |
| `delete_sandbox_egress_policy` | Bir çıkış politikasını siler. Bunu kullanan sandbox'lar kurallarını korur. Hesap yönetimi gerektirir. | `account_handle`, `policy` |
| `update_sandbox_egress` | Bir Linux sandbox'ın <.localized_link href="/guides/features/sandboxes#egress">erişebileceği</.localized_link> kaynakları bir politika (`egress_policy`) veya kendi kuralları (`egress` ile değiştirir; `null` onu internete açar). Çalışan bir sandbox anında değişir. Misafir erişimi gerektirir, `start_sandbox_command` gibi. | `account_handle`, `sandbox_id` |
| `get_sandbox_egress_log` | Dışa çıkış izin listesine sahip bir sandbox'ın hedef ve karara göre sorguladığı ve bağlandığı veriler, önerilen bir izin listesi ve bu sandbox oluşturulmadan önce hesaptaki hiçbir sandbox'ın erişmediği hedefler (`new_destinations`). İsteğe bağlı `since` (varsayılan olarak son 24 saat, en fazla 30 gün geriye dönük). `start_sandbox_command` gibi misafir erişimi gerektirir.. | `account_handle`, `sandbox_id` |
| `pause_sandbox` | Çalışan bir sandbox'ın düğüm diskinin anlık görüntüsünü al. | `account_handle`, `sandbox_id` |
| `resume_sandbox` | Duraklatılmış veya arşivlenmiş bir sandbox'ı devam ettir. | `account_handle`, `sandbox_id` |
| `extend_sandbox` | Bir sandbox'ın ömrünü şu andan itibaren isteğe bağlı bir `lifetime_seconds` (en fazla bir gün). Bir entegrasyonun sahip olduğu sandbox'ların böyle bir süresi yoktur. | `account_handle`, `sandbox_id` |
| `archive_sandbox` | Duraklatılmış bir sandbox'ın disklerini nesne depolamaya taşımayı kuyruğa al. | `account_handle`, `sandbox_id` |
| `delete_sandbox` | Kullanıcı onayından sonra bir sandbox'ı ve disklerini sil. | `account_handle`, `sandbox_id` |
| `start_sandbox_command` | Bir sandbox'ta bir komut başlatın ve `id` değeriyle hemen yanıt verin; komut ayrık çalışır, böylece bir araç çağrısından daha uzun süren derlemeler ve test çalıştırmaları desteklenir. `command`, `/bin/bash -l` ile veya `args` ile bir program olarak çalışır. İsteğe bağlı `cwd`, `env`, `timeout_seconds` (varsayılan bir saat, en fazla altı) ve `command_id` (tekrarlanan başlatmalarda aynı komutu döndürmesi için sizin seçtiğiniz bir UUID). Bir üye sandbox'ında komut, Tuist CLI'nin hesabın önbelleğine çağrıyı yapandan daha fazla erişime sahip olmadan oturum açmış halde çalışmasını sağlar. API'nin komutları gibi misafir erişimi gerektirir: hesap yöneticileri ve kendi önbellek erişimi sandbox komutlarının tutabileceklerini kapsayan üyeler (aksi halde `forbidden`); yalnızca yöneticiler bir entegrasyona hizmet eden sandbox'a erişebilir; her başlatma işlemi kaydedilir, ancak komutun içeriği asla kaydedilmez. | `account_handle`, `sandbox_id`, `command` |
| `read_sandbox_command` | Bir komutun durumu, çıkış kodu ve `stdout_offset` ile `stderr_offset` değerlerini aşan stdout ve stderr çıktısı; yeni çıktı veya sonlanma için `wait_seconds` (varsayılan 25, en fazla 40) kadar bekler. Her okumanın döndürdüğü ofsetleri geri iletin; komut sonlandığında ve tüm çıktısı okunduğunda `complete` true olur. Her akış için isteğe bağlı `max_bytes` (varsayılan 32 KiB, en fazla 64 KiB). | `account_handle`, `sandbox_id`, `command_id` |
| `run_sandbox_command` | `git status` veya `xcodebuild -version` gibi kısa bir komut çalıştırın ve sonlandığında çıkış kodunu stdout ve stderr akışlarının son 64 KiB'ını döndürün. `timeout_seconds` (varsayılan 30, en fazla 40, sandbox'ın uyandırılma süresi düşüldükten sonra) süresinden sonra hâlâ çalışıyor olan bir komut iptal edilir ve `timed_out: true` ile döndürülür; derlemeleri `start_sandbox_command` ile başlatın. `command_id` hariç, `start_sandbox_command` ile aynı girdiler, kimlik bilgileri ve erişim kullanılır.. | `account_handle`, `sandbox_id`, `command` |
| `list_sandbox_commands` | Bir sandbox'ın en son 100 komutu, en yeniden eskiye sıralanmış halde. Tamamlanmış komutlar yedi gün boyunca saklanır. | `account_handle`, `sandbox_id` |
| `cancel_sandbox_command` | Bir komutu durdurun: işlem grubuna SIGTERM sinyali gönderilir, beş saniye sonra SIGKILL gönderilir. | `account_handle`, `sandbox_id`, `command_id` |
| `list_sandbox_devices` | Bir sandbox'ın cihazları ve onların `id`, `name`, `platform`, `runtime` ve `state` (`Booted`, `Shutdown`). Bugün bunlar bir macOS sandbox'ının iOS gibi simülatörleridir; Android emülatörleri henüz desteklenmemektedir. | `account_handle`, `sandbox_id` |
| `boot_sandbox_device` | Bir cihazı ada veya kimliğe göre başlatın ve hazır olması için en fazla 40 saniye bekleyin; bir simülatör Simülatör uygulamasında görünür. Zaten başlatılmış bir cihazı başlatmak başarılı sayılır. | `account_handle`, `sandbox_id`, `device` |
| `create_sandbox_device` | Şunun gibi bir türde bir cihaz oluşturun, `iPhone 18 Pro`ve onu başlatın, en fazla 60 saniye bekleyin. Hazırlanan görüntünün bir kopyası yaklaşık 5 saniyede başlar. Şununla `session`, cihaz bu aracı oturumuna aittir: aynı `session` yalnızca o oturumun cihazlarını görür ve kontrol eder. | `account_handle`, `sandbox_id`, `device` |
| `launch_sandbox_app` | Başlatılmış cihazda bir uygulama başlatın, çalışıyorsa yeniden başlatın. İletin `app_path`ile `app_id` (iOS'ta bundle ID) yüklü bir uygulama için. İsteğe bağlı `device` birden fazla başlatıldığında. | `account_handle`, `sandbox_id` |
| `open_sandbox_url` | Başlatılan cihazda tarayıcıda (iOS'ta Safari) bir web sayfası açın veya bir uygulamanın derin bağlantısını açın. İsteğe bağlı `device`. | `account_handle`, `sandbox_id`, `url` |
| `send_sandbox_device_input` | Başlatılan cihaza tek bir girdi gönderin: `tap` şurada `x`/`y` veya erişilebilirlik etiketine sahip öğe üzerinde `id` veya `label`, `fill` `id` veya `label` adlı bir metin alanı ya da `x` konumundaki bir metin alanı/`y` konumundaki metin alanını `text` ile doldur, `swipe` şuradan `x`/`y` şuraya: `end_x`/`end_y`, `type` `text`, bir `key` (Return için 40 gibi bir HID kullanım kodu) veya bir `button` (`home`, `lock`, `side-button`, `siri`, `apple-pay`), Ekranın merkezi veya `x` etrafında `scale` kadar `pinch` (1'den büyük yakınlaştırır)/`y` veya cihazı `left` ya da `right` yönünde `rotate` eder. `id` veya `label` ile yapılan bir dokunma veya doldurma işlemi, tam olarak bir etkin öğe bulmak için `wait_seconds` (varsayılan 5) saniyeye kadar bekler; birden fazla eşleşme, devre dışı bir öğe veya bir sayfa ya da klavye altında kalan bir öğe durumunda bunları listeleyerek işlemi reddeder. `then_describe: true` ile, değişim durduğundaki ekran durumu olan `screen` değerini döndürür: `changed` durumu, her biri için tam giriş bilgilerini içeren `affordances` (bir sayfa veya klavyenin kapladığı alanları ve klavye tuşlarını hariç tutar), `disabled` öğeler, `text` ve `keyboard`'un açık olup olmadığı. Koordinatlar ekran görüntüsü pikselleri değil, noktalardır. İsteğe bağlı `device`. | `account_handle`, `sandbox_id`, `input` |
| `get_sandbox_device_ui` | Başlatılan cihazın erişilebilirlik ağacı: her öğenin etiketi, tanımlayıcısı, değeri, nokta cinsinden çerçevesi, rolü ve türü, alt öğeleriyle birlikte. `short: true` yalnızca `screen` değerini döndürür (`affordances`, `disabled`, `text`), boyutun yaklaşık onda biri kadar. İsteğe bağlı `device`. | `account_handle`, `sandbox_id` |
| `get_sandbox_screenshot` | Önyükleme yapılmış cihazı veya `target: screen` ile sandbox'ın tüm ekranını bir görsel olarak döndürür: ajanın bağlamına sığması için uzun kenarı en fazla 1600 piksel olan bir JPEG. İsteğe bağlı `device`. Diskteki tam boyutlu PNG için `tuist sandbox screenshot` kullanın. MCP Apps'i destekleyen istemcilerde görsel bir cihaz çerçevesi içinde gösterilir. | `account_handle`, `sandbox_id` |
| `delete_sandbox_device` | Bir cihazı sil `create_sandbox_device` oluşturulmuş olanı, ID'sine göre. Görüntünün kendi cihazları asla silinmez. | `account_handle`, `sandbox_id`, `device` |
| `create_simulator` | Mac oluşturmadan, `iPhone 18 Pro` gibi bir türde başlatılmış bir bulut iOS simülatörü oluşturun: Hesabın macOS sandbox'ında çalışır ve hesabın en fazla 4 simülatörü tarafından paylaşılır; doluluklarına ulaşıldığında yeni bir tane başlatılır. `sandbox_id` değerini döndürür, `session` ve `device_id` ile onu yukarıdaki cihaz araçlarıyla yönetin. 10 dakika boyunca kullanılmayan bir simülatör silinir ve Mac de son simülatörüyle birlikte kaldırılır. Her simülatörün maliyeti dakikada $0.02'dir; <.localized_link href="/guides/features/sandboxes#pricing">fiyatlandırma</.localized_link> sayfasına bakın.. | `account_handle`, `device` |
| `list_simulators` | Hesabın bulut simülatörleri, en yeniden eskiye. | `account_handle` |
| `delete_simulator` | ID'sine göre bir bulut simülatörünü silin. | `account_handle`, `simulator_id` |
| `install_simulator_app` | Bir uygulamayı bulut simülatörüne `preview_id` (okuma yetkiniz olan hesap projelerinden birinin Önizlemesi; simülatör derlemesi veya Android öykütücüsündeki APK'sı) veya API aracılığıyla yüklenen bir uygulama olan `upload_id` üzerinden kurun ve `launch: true` ile başlatın. Uygulamanın paket tanımlayıcısını döndürür; `launch_sandbox_app` bunu `app_id` olarak alır.. | `account_handle`, `simulator_id` |
| `get_simulator_logs` | Bir bulut simülatöründe kurulu bir uygulamanın son `since_seconds` (varsayılan 60, en fazla 600) süresine ait günlüğü; yaklaşık 900 KB'ı aşan en yeni satırları tutar. Bir Android öykütücüsünde, uygulama çökmeleri de burada yer alır. | `account_handle`, `simulator_id`, `app_id` |
| `list_simulator_crashes` | Bir bulut iOS simülatöründeki uygulamaların en yeni 50 çökme raporu; her biri `get_simulator_crash`'in aldığı `name` değerini içerir. Bir rapor, çökmeden yaklaşık 15 saniye sonra görünür hale gelir. | `account_handle`, `simulator_id` |
| `get_simulator_crash` | `list_simulator_crashes` listesinden bir çökme raporu, `name` değerine göre: istisna ve her iş parçacığının çerçeveleri. | `account_handle`, `simulator_id`, `name` |
| `start_simulator_recording` | Bir bulut simülatörünün ekranını kaydetmeye başlayın. Kayıt 5 dakika sonra kendi kendine durur. | `account_handle`, `simulator_id` |
| `stop_simulator_recording` | Kaydı durdurun ve MP4 dosyasını bir saat boyunca indirebileceğiniz bir `url` döndürün. | `account_handle`, `simulator_id` |
| `open_simulator_view` | Bir programı bir kişiye göstermek üzere bulut simülatörünün canlı bir görünümünü açın: ekranı H.264 olarak yayınlayan ve dokunma, tuş ile metin girdilerini alan, bağlanmak için gereken belirteçleri içeren bir WebSocket URL'si ve `dashboard_url`, yani Tuist'te oturum açmış bir kişinin simülatörü izlemek ve tarayıcıda kullanmak için açtığı simülatör panosu sayfası; ayrıca etkinliği: aracıların ve kişilerin bu araçlar, API, CLI ve sayfa aracılığıyla üzerinde ne yaptığı, kimin ve ne zaman yaptığı bilgisi. Görünümü açık tutmak, simülatörün kullanılmadığı için silinmesini engeller; görünüm, son izleyici ayrıldıktan 5 dakika sonra sona erer. | `account_handle`, `simulator_id` |
| `open_sandbox_view` | Bir macOS sandbox'ının tüm ekranının canlı görünümünü, bunu bir kullanıcıya gösteren bir program için açın: Ekranı H.264 olarak yayınlayan, bağlanmak için gereken token'larla birlikte fare, kaydırma, tuş, metin ve yapıştırma girdilerini kabul eden bir WebSocket URL'si; ayrıca Tuist'e giriş yapmış bir kullanıcının tarayıcı üzerinden sandbox'ı izleyip kontrol etmek için kullandığı, sandbox sayfasındaki Ekran sekmesine karşılık gelen `dashboard_url`. Bunu açmak, duraklatılmış bir sandbox'ı devam ettirir; canlı görünüm, son izleyici ayrıldıktan 5 dakika sonra sona erer. `start_sandbox_command` gibi misafir erişimi gerektirir. Erken erişim. | `account_handle`, `sandbox_id` |
| `set_simulator_location` | Bulut simülatörünün GPS konumunu ayarlayın: sabit bir `latitude`/`longitude`, `speed_mps` (varsayılan 20) hızıyla takip edilen en az iki noktalı bir `route` veya bir `scenario` (`city_run`, `city_bicycle_ride`, `freeway_drive`) veya `clear`. | `account_handle`, `simulator_id` |
| `push_simulator_notification` | Yüklü bir uygulamaya push bildirimi gönderin: `payload`, `aps` nesnesi içeren ve JSON olarak en fazla 4096 bayt olan bir APNs payload'ıdır. Uygulamanın bildirim izni istemiş olması gerekir. | `account_handle`, `simulator_id`, `app_id`, `payload` |
| `update_simulator_settings` | Bulut simülatörünün `appearance` değerini değiştirin (`light`, `dark`), `increase_contrast` ve Dynamic Type `content_size` değerlerini değiştirin ve üçünün değerini de döndürün. | `account_handle`, `simulator_id` |
| `set_simulator_status_bar` | Durum çubuğunun `time` değerini geçersiz kılın, `operator_name`, pil, Wi-Fi, hücresel ağ ve `data_network` değerlerini geçersiz kılın (örneğin ekran görüntüleri için 9:41 ve tam çekim gösterin) veya `clear` ile bu geçersiz kılmaları temizleyin. | `account_handle`, `simulator_id` |
| `get_simulator_clipboard` | Bulut simülatörünün pano metni; yaklaşık 900 KB'tan fazlası kesilir. | `account_handle`, `simulator_id` |
| `set_simulator_clipboard` | Bir uygulamaya yapıştırmak için `text` değerini bulut simülatörünün panosuna koyun. | `account_handle`, `simulator_id`, `text` |
| `set_simulator_privacy` | `grant`, `photos` veya `location` gibi gizlilik korumalı bir `service` için uygulamanın erişimini `revoke` veya `reset` ederek izin isteminin hiç gösterilmemesini sağlayın. İzin verme ve iptal etme işlemleri `app_id` gerektirir.. | `account_handle`, `simulator_id`, `action`, `service` |
| `list_simulator_apps` | Bulut simülatöründe yüklü olan uygulamalar; her birinin adı, sürümü ve derin bağlantılarının kullandığı URL şemaları. | `account_handle`, `simulator_id` |

Cihaz araçları sandbox'ta sabit komutlar çalıştırır; komut araçları ise `tuist sandbox exec`'in yaptığı gibi sizin ilettiğiniz komutları çalıştırır, ancak yerel dosyalara erişemezler: bir `repository` için oluşturulan sandbox varsayılan dalını barındırır ve yerel değişiklikler `tuist sandbox sync` aracılığıyla buna iletilir. Cihaz araçları bir Linux sandbox'ında `devices_unsupported`, bir cihaz başlatılana kadar `device_not_booted`, sandbox'ın sahip olmadığı bir ad veya ID için `device_not_found` ve eksik bir `app_path` veya yüklü olmayan bir uygulama için `app_not_found` yanıtını verir. Girdi ve erişilebilirlik ağacı, 5 saniye içinde `id` veya `label` değerine sahip bir öğe görünmediğinde `element_not_found`, girdi ihtiyaç duyulanları içermediğinde `invalid_input` ve bunlardan önceki bir imajdan oluşturulan bir sandbox'ta `input_unavailable` yanıtını verir. `delete_sandbox_device`, imajla birlikte gelen bir cihaz için `device_not_deletable` yanıtını verir.

Bir sandbox aracının hatası, kendi satırında şunun gibi kararlı bir kodla başlar: `code: fleet_busy`, ardından ne yapılacağı gelir; bekleme ile gelen kodlar bir `retry_after_seconds:` ...satır. API aynı `code` hata gövdesinde. Her ana bilgisayar meşgul olduğunda, `create_sandbox` yanıt vermeden önce biri için 25 saniyeye kadar bekler `fleet_busy`.

Ön derlemeler ayrıca Sandboxes → Prebuilds altında ve `tuist sandbox prebuilds list` ve `tuist sandbox prebuilds show <prebuild-id>` (`--account <account>` ve `--json` desteklenir). Ayrıntılı yanıtlar, stdout ve stderr'ın son 1 MiB'ına kadarını saklar ve `logs_truncated` sınıra ulaşıldığında ve `logs_available` kullanılamayan çıktıyı boş bir günlükten ayırt etmek için. Ön derleme geçmişi, derleyici ve ortaya çıkan anlık görüntü silinse bile hayatta kalır. Yeni istenen ön derlemelerle başlar; daha önce silinen derleyicilerin çıktısı kurtarılamaz. Betik çıktısı, depo betiğinin yazdırdığı her şeyi içerebilir, bu nedenle bunu depo tarafından kontrol edilen içerik olarak kabul edin ve ön derleme betiklerinde gizli bilgileri yazdırmaktan kaçının. Ön derlemeler normal korumalı alan hesaplama fiyatlandırmasını kullanır; erken erişim şu anda bu ücreti karşılar.

`logs_complete` Tuist'in çıktıyı komutun sonuna kadar toplayıp toplamadığını belirtir. Betik çalışırken ve son toplamadan önce bir derleyici erişilemez hale geldiğinde false değerini alır; halihazırda toplanmış olan herhangi bir çıktı okunabilir kalır. İle `logs_truncated`, tam bir toplama yalnızca saklanan kuyruğu içerir, orijinal günlüğün tamamını değil.

#### Amp çalışma alanları

Bu araçlar <.localized_link href="/guides/server/authentication#amp-orbs">Amp çalışma alanı bağlantıları</.localized_link> orbların Tuist'e token olmadan oturum açmasına olanak tanır. Kontrol panelinin Entegrasyonlar sayfasıyla aynı yalnızca yönetici iznini kullanır. Bir orbdaki bir ajan, kendi kimliklerini `$AMP_WORKSPACE_ID` ve `$AMP_PROJECT_ID`. Bir bağlantının kabul ettiği her orb, hesaptaki tüm projelere CI erişimi elde eder, bu nedenle ajanlar bağlanmadan önce kullanıcıyla onaylamalıdır.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_amp_workspace_connections` | Hesabın bağlı Amp çalışma alanlarını ve her birinin sınırlandırıldığı projeyi, varsa listeler. | `account_handle` |
| `connect_amp_workspace` | Bir Amp çalışma alanı bağlar. İsteğe bağlı `project_id` oturum açmayı tek bir Amp projesinin orblarıyla sınırlar. | `account_handle`, `workspace_id` |
| `disconnect_amp_workspace` | Bir çalışma alanının bağlantısını keser. Orblarının halihazırda sahip olduğu oturumlar süresi dolana kadar geçerli kalır. | `account_handle`, `connection_id` |

#### Claude ortamları

Bu araçlar, Claude Yönetilen Ajanların kendi kendine barındırılan ortamlarını bağlar, böylece oturumları Ayarlar → Entegrasyonlar → Claude'da olduğu gibi Tuist korumalı alanlarında çalışır. Hesap yönetimi ve etkinleştirilmiş korumalı alanlar gerektirir. Bir ajan, ortamı Anthropic API'si ile oluşturabilir, ancak yalnızca Claude Console ortam anahtarını oluşturur, bu nedenle ajan kullanıcıdan bunu ister. Tuist, oturumları bir Anthropic API anahtarıyla veya iş yükü kimlik federasyonuyla başlatır ve kaydetmeden önce ortamı bu kimlik bilgisiyle getirir. Anthropic tarafındaki kurulum kullanıcının kendi Anthropic kimlik bilgilerini kullanır; Tuist bunları asla almaz. Anahtarlar istemci ve model üzerinden geçer, bu nedenle bunları yalnızca açıkça sağlayın.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_claude_environments` | Bağlı ortamları ve her birinin kullandığı kimlik bilgilerini ve bir federasyon kuralının güvenmesi gereken veren URL'sini ve konu önekini listeler. | `account_handle` |
| `connect_claude_environment` | Bir ortamı şununla bağlar `api_key`, veya şununla `organization_id`, `workspace_id`, `service_account_id` ve `federation_rule_id`. İsteğe bağlı `platform`, `vcpus` ve `memory_mb` sandbox boyutunu belirler ve Linux'ta `account_image_id`, hesabın dönüştürülmüş imajlarından birinden oturumları başlatır. | `account_handle`, `environment_id`, `environment_key` |
| `set_agent_environment_image` | Bir Linux Claude, Claude Code veya Gemini ortamının yeni oturumları için başlatacağı dönüştürülmüş hesap imajını (`account_image_id`) veya varsayılan şablon için null değerini seçin. Agent entegrasyonlarını yönetme izni gerektirir; erken erişim. | `account_handle`, `environment_id`, `account_image_id` |

#### Devin

Bu araçlar bir Devin organizasyonunu bağlayarak oturumlarının Tuist sandbox'larında çalışmasını sağlar; tıpkı Ayarlar → Entegrasyonlar → Devin seçeneği gibi. Hesap yönetimi ve hesap için Devin entegrasyonunun etkinleştirilmesini gerektirirler. Bir Devin yöneticisi hizmet kullanıcısı token'ını oluşturur, bu nedenle ajan kullanıcıdan Devin'in Ayarlar → Hizmet kullanıcıları bölümünde Outposts izniyle bir tane oluşturmasını ister. Tuist token'ı doğrular, eksikse `tuist-linux` ve `tuist-macos` outpost'larını oluşturur ve token'ı şifrelenmiş olarak saklar. Token istemci ve model arasından geçtiği için onu yalnızca açıkça sağlayın.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `get_devin_integration` | Bağlı outpost'ları, oturum sınırını, Xcode sürümünü ve son hatayı gösterir veya Devin hiç bağlanmamışsa null döndürür. | `account_handle` |
| `connect_devin` | Devin'i bir hizmet kullanıcısı token'ı (`cog_...`) ile bağlayın. İsteğe bağlı `xcode_version` ve `max_sessions` (1-100, varsayılan 10). Tekrar bağlanmak token'ı değiştirir. | `account_handle`, `api_token` |
| `disconnect_devin` | Token'ı unut ve outpost'lara hizmet vermeyi durdur. Çalışan oturumlar sandbox'larını kaybeder. | `account_handle` |

#### Kuruluş Yapay Zekası

Bu araçlar, bir kuruluşun sunucu tarafı yapay zeka görevlerinin kullandığı modelleri Ayarlar → Yapay Zeka'da olduğu gibi yönetir ve kurallarını paylaşır: yalnızca kuruluş yöneticileri ve yalnızca yapay zeka ayarlarına sahip kuruluşlar için. Her görev, örneğin `pulse_grouping` veya `pulse_explanation`, sahip olduğunda görev yolunu, aksi takdirde varsayılan modeli kullanır; ikisi de olmadığında istek göndermez. Her araç, her görevin geçerli modeli ve bunun kendi yolundan, varsayılandan mı yoksa hiçbir şeyden mi geldiği de dahil olmak üzere tüm yapılandırmayı döndürür. Bir sağlayıcı eklemek veya düzenlemek bir API anahtarı gerektirir, bu nedenle bu işlem kontrol panelinde veya REST API'sinde gerçekleşir (`/api/accounts/{handle}/ai`), bu araçlar üzerinden değil.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `get_organization_ai_configuration` | Sağlayıcıları (anahtarlar olmadan), modelleri, varsayılan modeli, görev rotalarını ve her görevin geçerli modelini okuyun. | `account_handle` |
| `save_organization_ai_model` | Bir model ekleyin (`name`, `provider_id`, `upstream_model_id`), veya bir modeli şu şekilde güncelleyin `id`. | `account_handle` |
| `remove_organization_ai_model` | Bir modeli ve görev rotalarını kaldırın. | `account_handle`, `model_id` |
| `set_organization_ai_default_model` | Varsayılan modeli seçin veya null ile temizleyin. | `account_handle`, `model_id` |
| `save_organization_ai_task_route` | Bir `task` yapılandırılmış bir `model_id`, veya bir rotayı şu şekilde güncelleyin `id`. Bir görev en fazla bir rotaya sahip olabilir. | `account_handle` |
| `remove_organization_ai_task_route` | Bir rotayı kaldırın, böylece görev tekrar varsayılan modeli kullanır. | `account_handle`, `route_id` |
| `remove_organization_ai_provider` | Bir sağlayıcıyı anahtarı, modelleri ve rotalarıyla birlikte kaldırın; bağlantılı bir Claude organizasyonunun bağlantısını keser. | `account_handle`, `provider_id` |

#### Webhook'lar

Webhook araçları, gösterge paneliyle aynı yalnızca yöneticiye özel izni kullanır. Teslimat denemeleri, uç nokta için kaydedilen istek ve yanıt verilerini içerir, ancak uç nokta imzalama gizli anahtarını asla içermez.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_webhook_endpoints` | Bir hesap için webhook uç noktalarını listeleyin. | `account_handle` |
| `get_webhook_endpoint` | Bir webhook uç noktası alın. | `account_handle`, `webhook_endpoint_id` |
| `list_webhook_delivery_attempts` | Bir uç nokta için teslimat denemelerini listeleyin. | `account_handle`, `webhook_endpoint_id` |
| `get_webhook_delivery_attempt` | Bir teslimat denemesi alın. | `account_handle`, `webhook_endpoint_id`, `delivery_attempt_id` |
| `create_webhook_endpoint` | Bir uç nokta oluşturun. Çağrı yapanın zaten sahip olduğu bir gizli anahtarla imzalamak için `signing_secret` (en az 32 karakter) parametresini iletin; aksi takdirde Tuist bir tane oluşturur ve bu araç tarafından asla döndürülmez. | `account_handle`, `name`, `url`, `event_types` |
| `update_webhook_endpoint` | Bir uç noktanın adını, URL'sini veya olaylarını değiştirin. | `account_handle`, `webhook_endpoint_id` |
| `delete_webhook_endpoint` | Bir uç noktayı ve teslimat geçmişini silin. | `account_handle`, `webhook_endpoint_id` |

#### Derleme yayınları

| Araç | Açıklama | Gerekli parametreler |
| --- | --- | --- |
| `record_build_release` | Mevcut hangi derlemenin sürüm olarak yayımlandığını kaydeder. İsteğe bağlı: `channel` (varsayılan `production`) ve `released_at` (ISO 8601 zaman damgası). Derleme oluşturma izni gerektirir. | `account_handle`, `project_handle`, `build_id`, `version` |
| `list_build_releases` | Derlemelerini okuyabildiğiniz bir proje için yayınları listeler. `channel`, , `build_id` veya `version`. Sayfalar `page: 1` ile başlar ve en fazla 50 yayın içerir. | `account_handle`, `project_handle` |

Her yayın `build_id`, `build_system`, `version`, , `channel` ve `released_at` alanlarını içerir. `has_more` true olduğunda, `releases` listesinin sonraki sayfasını almak için `page` değerini artırın ve aynı filtreleri koruyun..

#### Xcode derlemeleri

Xcode, Gradle, Bazel, Mix ve Cargo için derleme ayrıntısı araçları, mevcut `custom_metadata: {tags, values}` şeklini, raporlandığında altyapı gözlemleri de dahil olmak üzere ortaya koyar. Değerler dize olarak kalır ve bilinmeyen anahtarlar korunur. Örneğin, `tuist.cpu.available_processors` çalışma zamanında kullanılabilir mantıksal işlemcileri tanımlar, oysa `tuist.gradle.max_workers` bir Gradle çalışan sınırıdır ve `tuist.jvm.max_heap_bytes` bir JVM yığın sınırıdır, ana makine belleği değildir. Bunlar güvenilmeyen istemci gözlemleridir, doğrulanmış çalıştırıcı kimlikleri değildir. Eksik gözlemler eksik kalır; içe aktarılan günlükler ve eski istemciler altyapı meta verilerine sahip olmayabilir. Struo meta verileri, koordineli bir istemci/protokol güncellemesi beklemektedir.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_xcode_builds` | Bir proje için Xcode derleme çalıştırmalarını listeleyin. | `account_handle`, `project_handle` |
| `get_xcode_build` | Ham `.xcactivitylog` dosyasını içeren arşiv için geçici bir indirme URL'si dahil olmak üzere belirli bir Xcode derleme çalıştırması hakkında ayrıntılı bilgi alın. MCP Apps'i destekleyen istemcilerde, derlemenin süresini, önbellek özetini ve ilk hataları ile uyarıları içeren bir kart oluşturur. | `build_run_id` |
| `list_xcode_build_targets` | Belirli bir Xcode derleme çalıştırması için derleme hedeflerini listeleyin. | `build_run_id` |
| `list_xcode_build_files` | Dosyaları milisaniye cinsinden derleme sürelerine göre, varsayılan olarak en yavaştan başlayacak şekilde listeleyin. | `build_run_id` |
| `list_xcode_build_steps` | Günlük metni olmadan, zamanlamalar ve sonuçlarla birlikte kaydedilmiş derleme adımlarını listeleyin. | `build_run_id` |
| `get_xcode_build_step` | Günlüğü ve kesme bayrağı dahil olmak üzere kaydedilmiş bir derleme adımını alın. | `build_run_id`, `step_id` |
| `list_xcode_build_issues` | Belirli bir derleme çalıştırması için derleme sorunlarını (uyarılar ve hatalar) listeleyin. | `build_run_id` |
| `list_xcode_build_cache_tasks` | Bir derleme için derleme önbellek isabetlerini, ıskalamalarını, milisaniye cinsinden okuma/yazma sürelerini ve CAS düğüm kimliklerini inceleyin. | `build_run_id` |
| `list_xcode_build_cas_outputs` | Listele [içerik adresli depolama](https://en.wikipedia.org/wiki/Content-addressable_storage) belirli bir Xcode derleme çalıştırması için çıktıları. | `build_run_id` |

`list_xcode_build_steps` varsayılan olarak 20 adımlık sayfalar döndürür (şu kullanılarak en fazla 100 `page_size`), şu ile `page` ve `pagination_metadata` gezinmek için. Şunu kullanın: `search` başlıkları, projeleri veya hedefleri eşleştirmek veya tam şunu filtrelemek için: `project`, `target`, `category` (örneğin, `swiftCompilation`), ve `status` (`success` veya `failure`). Şuna göre sıralayın: `duration_ms` en yavaş ilk (varsayılan) veya `start_ms` kronolojik sıra için. Adım ID'leri beraberi bozar ve tam 64 bit hassasiyetlerini korumak için ondalık dizeler olarak döndürülür. ID'ler bir derlemeye özgüdür ve derlemeler arasında eşleştirilmemelidir.

İsteğe bağlı `start_ms` ve `end_ms` derleme başlangıcından itibaren milisaniye cinsinden bir zaman aralığıyla çakışan adımları seçer; bitiş hariçtir. Her iki araç da bir derleme UUID'sini veya gösterge paneli URL'sini şu olarak kabul eder: `build_run_id`. Döndürülen adım `id` değiştirilmeden şu olarak `step_id` günlüğünü almak için. Günlükler adım başına 64 KiB'a kadar saklar, şu `log_truncated` atlanmış çıktıyı belirtir.

Xcode derlemeleri işlenirken adımlar varsayılan olarak toplanır. Kaydedilen adım verileri 90 gün saklanır. Liste yanıtı şunu içerir: `availability`: `available` kayıtlı adımlar varsa, filtreler hiçbir şeyle eşleşmese bile; `processing` derleme hâlâ işleniyorsa ve henüz hiç adımı yoksa; veya `unavailable` adımlar kaydedilmediyse veya süresi dolmuşsa.

Aynı işlemler şu HTTP API'si üzerinden de kullanılabilir: `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps` ve `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps/{step_id}`, aynı filtreler ve sayfalama ile. Her ikisi de derlemenin projesine okuma erişimi gerektirir.

#### Gradle derlemeleri

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `get_gradle_integration_guide` | Tam kimlik doğrulama, proje kurulumu, Gradle eklentisi, önbellek politikası ve iki derlemeli doğrulama iş akışını döndürür. Ajanlar, mevcut bir Android veya Gradle projesini düzenlemeden önce bunu çağırmalıdır. | Yok |
| `list_gradle_builds` | Özel meta veriler de dahil olmak üzere bir proje için Gradle derleme çalıştırmalarını listeler. İsteğe bağlı şu ile özel bir etikete göre filtreleyin: `tag` parametresi. | `account_handle`, `project_handle` |
| `get_gradle_build` | Derleme meta verilerini, görev/önbellek sayılarını ve `failures`: başarısız her görev ve yapılandırma adımının hata mesajı. | `build_run_id` |
| `list_gradle_build_tasks` | Görev sonuçlarını, bileşik derleme kimliğini, önbelleklenebilirliği, artımlı durumu ve hata mesajlarını listeler. | `build_run_id` |
| `list_gradle_build_steps` | Zamanlı görevleri, yapılandırmayı ve dönüştürmeleri arama, üst veri ve çakışan zaman filtreleriyle listeleyin. | `build_run_id` |
| `get_gradle_build_step` | Kaydedilen adım üst verilerini opak kimliğe göre inceleyin; başarısız bir görevin veya yapılandırma adımının `log` başarısızlık mesajıdır. | `build_run_id`, `step_id` |

Gradle ve Bazel adım listeleri varsayılan olarak 20 sonuç döndürür (maksimum 100), destekler `search`, kesin `project`, `target`, `category` ve `status`, çakışan `start_ms` / `end_ms` filtrelerini (bitiş hariç) ve `duration_ms` veya `start_ms` sıralama. Döndürülen kimlikleri değiştirmeden iletin; bunlar kendi derlemelerine göre kapsamlandırılmıştır. Listeler şunları sunar: `time_origin` ve `coverage`. Eski Gradle raporları şunu kullanır: `first_recorded_timestamp` çünkü hiçbir derleme başlangıcı yüklenmedi. Bazel profilleri kaydedilen tüm aralıkları şununla birlikte gösterir: `trace_profile` kapsam ve `profile_start` zaman başlangıcı olarak. Eski derlemeler saklanan BEP özetlerine geri döner. Kaynak kayıtları 90 gün sonra sona erer. Bazel ayrıntıları, yayınlandığında temizlenmiş eylem günlüklerini içerir. Başarısız bir görevin veya yapılandırma adımının Gradle ayrıntıları, Tuist Gradle eklentisinin şu olarak bildirdiği başarısızlık iletisini içerir: `log`: Gradle konsolunun yazdırdığı şekilde istisna iletisi ve neden zinciri, yığın izleri veya görev çıktısı olmadan, proje içindeki yollar göreli yapılmış ve kimlik bilgileri ile diğer yerel yollar sansürlenmiş olarak, adım başına en fazla 16 KiB ve derleme başına 32 başarısız adım. Diğer Gradle adımları, eski eklenti sürümleri tarafından bildirilen derlemeler ve kimlik bilgisi içermeyen raporlar boş bir `log`. Yapılandırma adımları şunu raporlar: `failure` başarısız olduklarında ve `unknown` aksi takdirde. Şu `compare_builds` istem, tam Bazel izlerini saklanan özetlerden ayırt etmek için bu kapsamı kullanır ve daha geniş çağrı çıktısını kontrol etmeden önce eylem sonuçları ve günlükleri için aracıları adım ayrıntılarına yönlendirir.

Tek adımlı araçlar `get_gradle_build_step` ve `get_bazel_build_step` bir adımı kimliğe göre alır ve zaman filtrelerini kabul etmez; adımları zaman aralığına göre filtrelemek için ilgili liste araçlarını kullanın.

Saklanan özetlerden döndürülen Bazel adım kimlikleri, bir adım listelenip getirilirken tam bir profil gelirse okunabilir kalır. Adım verileri sona ermiş bir indekslenmiş profil kullanılamaz olarak raporlanır. Gradle adım listeleri sıfır süreli önbelleğe alınmış ve atlanmış işlemleri içerir.

#### Bazel çağrıları

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `get_bazel_integration_guide` | Kimlik doğrulama, proje kurulumu, Bazel yapılandırması ve doğrulama iş akışını döndürür. | Yok |
| `list_bazel_invocations` | Tamamlanmış [Bazel Build Event Protocol](https://bazel.build/remote/bep) çağrıları en yeniden eskiye doğru, derleme ölçümleri, sınırlı bir yürütme zaman çizelgesi, kritik yol tanılama ve bir proje için ilişkili uzak önbellek toplamlarıyla birlikte listeler. Şuna göre filtrele: `status`, `git_branch`, `git_commit_sha`, `is_ci` ve `command`. | `account_handle`, `project_handle` |
| `get_bazel_invocation` | Tamamlanmış tek bir Bazel çağrısını derleme ölçümleri, sınırlı bir yürütme zaman çizelgesi, kritik yol tanılama ve ilişkili uzak önbellek toplamlarıyla birlikte alın. | `account_handle`, `project_handle`, `invocation_id` |
| `list_bazel_build_steps` | Filtreler ve açık kapsama sahip kaydedilmiş Bazel profil aralıklarını listeleyin. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_build_step` | Kaydedilmiş bir Bazel adımını, yayınlanan eylem sonucunu ve temizlenmiş günlüğünü inceleyin. | `account_handle`, `project_handle`, `invocation_id`, `step_id` |
| `list_bazel_remote_actions` | Tuist uzak yürütmesinin bir çağrı için çalıştırdığı eylemleri anımsatıcı, hedef, eylem özeti, çıkış kodu, yürütme yolu ve aşama zamanlamalarıyla birlikte listeleyin. İsteğe bağlı `sort_by` (`duration` veya `queued_at`), `failed` ve `mnemonic` filtreler. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_remote_action` | Bir uzak eylemin argv'sini, ortamını (gizli görünen değerler maskelenmiş), platformunu, çalışma dizinini, çıktı yollarını, çalışanını, çıkış kodunu, stdout ve stderr'ın ilk 16 KiB'sini, derleyicisini `errors` stderr'da tanınan derleyici, faz zamanlamaları ve eylem özeti. | `account_handle`, `project_handle`, `invocation_id`, `action_id` |
| `get_bazel_remote_action_log` | Bir uzak eylemin stdout veya stderr'ından bayt ofsetine göre 64 KiB'ye kadar okuyun, varsayılan olarak akışın sonu. Uzun akışlar tamamen kopyalanır veya daha uzun olduklarında ilk 16 KiB'leri ve son 16 MiB'leri saklanır; `recorded` kullanılabilir aralıkları listeler. | `account_handle`, `project_handle`, `invocation_id`, `action_id`, `stream` |
| `list_bazel_invocation_logs` | Bir Bazel çağrısı için yakalanan temizlenmiş günlükleri yürütme sırasına göre listeleyin: Bazel'in ilerleme çıktısının sınırlı son kısmı ve `test.log` artefaktları. İsteğe bağlı `stream` (`stdout` veya `stderr`), `source` (`progress` veya `test_log`), `target_label` ve `errors` filtreleri sonuçları daraltır. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_invocation_log` | Bir Bazel çağrısı için yakalanan temizlenmiş bir günlük parçasını alın. | `account_handle`, `project_handle`, `invocation_id`, `invocation_log_id` |
| `list_bazel_cache_events` | Ham Bazel uzak-önbellek gözlemlerini işlemleri, uç noktaları ve gözlem zamanlarıyla birlikte listeleyin; isteğe bağlı olarak bir çağrı, sonuç veya işlemle daraltılabilir. | `account_handle`, `project_handle` |
| `get_bazel_cache_event` | Bir ham Bazel uzak-önbellek gözlemini alın. | `account_handle`, `project_handle`, `cache_event_id` |

#### Uzak yürütme

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `get_remote_execution_activity` | Projenin çalışan Bazel çağrılarını ve şu anda çalışan ve sırada bekleyen uzak eylemlerini, her eylemin çağrısı, mnemonic'i, hedefi, eylem özeti, makine boyutu ve bu duruma ne zaman geçtiği ile birlikte listeleyin. Yürütme ağ geçidinin önceden hazırladığı bir VM üzerinde çalıştırdığı eylemler bitene kadar listelenmez. | `account_handle`, `project_handle` |
| `get_remote_execution_usage` | Projenin uzak yürütmelerini ve ölçülen yürütme süresini `[from, to)`, toplamda, makine boyutuna, gönderim moduna ve saate, güne veya aya göre. Varsayılan dönem son 30 gündür ve en fazla 366 günü kapsar. | `account_handle`, `project_handle` |

`list_bazel_invocations` filtreleri tam eşleşmelerdir ve aynı saniyede biten çağrılar çağrı ID'sine göre sıralanır. Bir dalda en son başarısız olan çağrıyı bulmak için şunu kullanarak çağırın: `status: "failure"`, `git_branch` ve `page_size: 1`. REST uç noktası `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations` aynı filtreleri kabul eder.

Ayarla `remote_execution: true` şunun üzerinde `list_bazel_build_steps` dizinlenmiş profillerden güvenli bir şekilde ilişkilendirilmiş sunucu faz zamanlamalarına sahip eylemleri döndürmek için. Liste ve ayrıntı yanıtları isteğe bağlı boş bırakılabilir `remote_queue_ms`, `remote_input_fetch_ms`, `remote_execution_ms` ve `remote_output_upload_ms`. Değerler, eylem içindeki yeniden denemeler dahil olmak üzere kaydedilen fazları toplar; eksik veya boş değerler sıfırı değil, kullanılamazlığı ifade eder. Bunlar profil gözlemleridir, faturalandırılabilir kullanım veya yeni yürütme kanıtı değildir, çünkü önbelleğe alınmış sunucu sonuçları yürütme meta verilerini taşıyabilir. İstemci yüklemeleri hariçtir. Eski veya belirsiz profiller, uzak çalışma gerçekleşmiş olsa bile eşleşen eylem döndürmeyebilir. Adım REST uç noktası aynı `remote_execution=true` filtresini kabul eder. Panonun Uzak yürütme sekmesi aynı sorguyu ve 90 günlük saklamayı kullanır.

Test günlükleri `target_label` ve deneme `status` bilgilerini geldikleri test sonucundan taşır, bu nedenle `target_label: "//foo:bar_test"` yalnızca o hedefin test günlüklerini döndürür. `errors: true` başarısız denemelerin test günlüklerini ve Bazel'in raporlayıcısının şununla başladığı bir satır içeren stderr ilerleme parçalarını döndürür: `ERROR:`, `FAIL:` veya `TIMEOUT:`veya `list_bazel_build_steps`. İlerleme çıktısı hedeflere atfedilmez ve atıf kaydedilmeden önce yazılan günlükler boş alanlara sahiptir. Başarısız eylemler ve kendi çıktıları hedef başına şuradan kullanılabilir:

#### ve test çalıştırma araçlarından test senaryosu başına başarısızlıklar.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_cargo_builds` | Bir proje için Cargo derlemelerini en yeniden eskiye doğru listeler. Şuna göre filtrele: `git_branch`, `status`, `is_ci`, veya `command`. Cargo test yürütme sonuçları bu derleme listesi üzerinden değil, test araçları üzerinden kullanılabilir. | `account_handle`, `project_handle` |
| `get_cargo_build` | Derleme meta verilerini, toplam önbellek sayaçlarını ve tanılama bilgilerini içeren 500'e kadar kaydedilmiş derleyici işini getirir. `compilations_truncated` , atlanan işleri belirtir; tanılama bilgileri yalnızca döndürülen işleri kapsar. | `account_handle`, `project_handle`, `build_id` |

Ayarla `include_cache_inspection: true` şunun üzerinde `get_cargo_build` doğrulanmış görev kararlarını ve CAS işlemlerini almak için, 4 MB ile sınırlıdır. Varsayılan olarak ve kayıtlar eksik veya geçersiz olduğunda, `cache_inspection` null değerini alır. Kısmi yakalama `truncated` bayrağına dikkat edin; aktarımlar her görev isabetinin yerel/uzak kökenini belirlemez. HTTP ayrıntı uç noktası aynı sorgu parametresini kabul eder.

#### Mix derlemeleri

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_mix_builds` | Özel meta veriler dahil olmak üzere, bir proje için Mix (Elixir) derlemelerini en yeniden eskiye doğru listeler. Şuna göre filtrele: `git_branch`, `status`, `is_ci`, veya `mix_env`. | `account_handle`, `project_handle` |
| `get_mix_build` | Derleme meta verilerini, tanılama sayılarını ve bağımlılık önbelleği özetini getirir. | `account_handle`, `project_handle`, `build_id` |

#### Derleme izleri

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `get_build_trace` | Xcode, Gradle, Bazel veya Mix derlemesinin zaman çizelgesi için, şunun içinde açabileceğiniz bir iz dosyası indirme bağlantısı alır: [Perfetto](https://ui.perfetto.dev). Sonuç ayrıca MCP Apps'i destekleyen istemciler tarafından zaman çizelgesi olarak çizilen en uzun adımları da içerir. | `account_handle`, `project_handle`, `build_id` |
| `get_build_analytics` | Xcode, Gradle ve Mix projeleri için p50, p90 ve p99 yüzdelik dilimleri ve ortalamayla birlikte projenin günlük derleme süresini, her bir değerin önceki dönemden değişimini, derleme sayısını, başarısız derlemeleri ve başarı oranını trendleriyle birlikte alın. MCP Apps'i destekleyen istemcilerde, bu değerleri ve 7, 30 ile 90 gün arasında geçiş yapabileceğiniz grafiklerini içeren bir kart oluşturur. | `account_handle`, `project_handle`, isteğe bağlı `period`, `environment` |

`build_id` , derleme çalıştırma kimliğidir (Bazel için çağrı kimliği) veya derlemenin panosu URL'sidir. Döndürülen `trace_url` bir [Chrome Trace Event](https://docs.google.com/document/d/1CvAClvFfyA5R-PhYUmn5OOQtYMH4h6I0nSsKchNAySU) JSON dosyası sunar. Bağlantıya sahip olan herkes, şuna kadar başka kimlik bilgisi olmaksızın o derlemenin iz dosyasını indirebilir: `expires_at`, çağrıdan bir saat sonrasına kadar. Aracılar bunu şununla indirebilir: `curl`, size Perfetto'da açmanız için verebilir veya Perfetto'nun şunu kullanarak sorgulayabilir: `trace_processor`. İz, paralelliğe göre şeritlere paketlenmiş kayıtlı adımları, tüm derlemeyi kapsayan bir izi ve derleme makine ölçümlerini kaydettiğinde CPU ve bellek sayaçlarını içerir. Günlükler hariç, yukarıdaki adım araçlarıyla aynı verileri tutar. Pano, aynı dosyayı her derlemenin Zaman Çizelgesi sekmesinden sunar.

#### Struo çalıştırmaları

<a id="once-runs"></a>

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_once_runs` | Bir proje için Struo çalıştırmalarını en yeniden eskiye doğru listeler. Şuna göre filtrele: `kind` (`build`, `test`, veya `generic`), `status`, `is_ci`, veya `git_branch`. Tamamlanmamış çalıştırmaların durumu `in_progress`. | `account_handle`, `project_handle` |
| `get_once_run` | Bir çalıştırmayı; eylem toplamları, önbellek özeti ve test çalıştırmaları için test toplamlarıyla birlikte alın. | `account_handle`, `project_handle`, `run_id` |

Cargo build, Mix build ve Struo çalıştırma kimlikleri bir proje içinde benzersizdir. Aynı okuma işlemleri HTTP API üzerinden şu adreste kullanılabilir: `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `.../mix/builds` ve `.../once/runs`, her birinin tek bir kimlik için bir ayrıntı uç noktası vardır.

#### Bağımlılık anlık görüntüleri {#build-dependencies}

Bir bağımlılık anlık görüntüsü, bir derlemenin bildirdiği paketleri ve sürümleri kaydeder. Anlık görüntüyü depoyu çekmeye gerek kalmadan derleme kimliği ile arayabilirsiniz.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_dependencies` | Bir derlemenin bağımlılık anlık görüntüsündeki girdileri listele. Her girdi `scope`, `namespace`, `name`, `version` ve `revision`. | `account_handle`, `project_handle`, `build_id` |

Araç, varsayılan olarak projenin derleme sistemini kullanır. Yerel derleme kimliğini, Bazel çağrı kimliğini veya Struo çalıştırma kimliğini değiştirmeden bir dize olarak iletin. Araç, proje için derleme okuma erişimi gerektirir.

`status` tüm anlık görüntüyü tanımlar: `complete`, `partial` veya `not_reported`. `not_reported` ile boş bir liste, Tuist'in hiçbir anlık görüntü almadığı anlamına gelir. Derlemenin yine de bağımlılıkları olabilir. Her sayfa en fazla 50 girdi içerir. İsteğe bağlı `page` 1'den başlar ve 100000'e kadar olan değerleri kabul eder. `has_more` true ise bir sonraki sayfayı isteyin.

Aynı anlık görüntüyü CLI veya REST API üzerinden okuyabilirsiniz. Örneğin, bir Gradle derlemesini aramak için:

```sh
tuist dependencies list "$BUILD_ID" --project acme/mobile --json

curl -G -H "Authorization: Bearer $TUIST_TOKEN" \
  --data-urlencode "build_id=$BUILD_ID" \
  "https://tuist.dev/api/projects/acme/mobile/dependencies"
```

CLI, REST API ve MCP'nin tamamı projenin yapılandırılmış derleme sistemini kullanır. Yapılandırılmış bir proje tanıtıcısına sahip bir depo kopyasında `--project` parametresini de atlayabilirsiniz..

| Derleme sistemi | Anlık görüntünün içerikleri |
| --- | --- |
| Xcode | Çalışma alanı, proje veya Tuist bağımlılıkları için `Package.resolved` dosyasındaki SwiftPM sabitlemeleri. |
| Gradle | Gradle'ın çözdüğü yapılandırmalarda gözlemlenen Maven bileşenleri. Çözümlemeyi atlayan önbelleğe alınmış bir derlemenin anlık görüntüsü olmayabilir. |
| Mix | Geçerli ortam ve hedef için önbelleğe alınmış bağımlılık grafiğindeki Hex ve Git bağımlılıkları. |
| Cargo | Geçerli derlemenin derlemeyebileceği paketler dahil olmak üzere, `Cargo.lock` dosyasındaki harici paketler. |
| Bazel | Karantina ve yönetilen, kimliği doğrulanmış derleme olayı raporlaması ile `tuist bazel test` çalıştırıldıktan sonra `MODULE.bazel.lock` dosyasındaki Bzlmod girdileri. Çağrı Tuist için zaten görünür olmalıdır. Düz `bazel` komutları bir anlık görüntü yüklemez. |
| Struo | Bağımlılık anlık görüntülerini destekleyen bir Struo istemcisi tarafından bildirilen bağımlılık kapsamları. |

Xcode, Gradle, Mix, Cargo ve Bazel'den gelen anlık görüntüler her zaman `partial` olur. Bir kilit dosyası paket yöneticisinin neyi çözdüğünü gösterir, ikili dosyada neyin dağıtıldığını değil. Bu anlık görüntülerin her biri en fazla 5.000 girdi ve 1 MiB JSON içerir.

Bu istemciler derlemeyi ayrı olarak gönderir. Yalnızca kimliği doğrulanmış proje uç noktası `GET /api/projects/{account}/{project}/dependencies/capabilities` 1. sürümü duyurursa bir anlık görüntü yüklerler. Eski sunucular yine de derlemeyi alır. Yükseltilmiş bir sunucuda, toplayıcısı olmayan istemcilerden gelen derlemeler `not_reported` döndürür..

#### Görevler, eylemler, modüller ve dosyalar

Bu proje kapsamındaki araçlar, çalıştırmalar arası kalıcı derleme kimliklerini inceler. Şununla başlayın: `list_build_entities`, ardından döndürülen kararlı bir `id` ile aynı `kind` şuraya: `get_build_entity` veya `list_build_entity_history`, ile birlikte `account_handle` ve `project_handle`. Herhangi bir derleme veya çağrı kimliği gerekli değildir.

| Araç | Açıklama | Gerekli parametreler |
| --- | --- | --- |
| `list_build_entities` | Bir projenin derlemelerinde görülen tek bir türdeki görevleri, modülleri, eylemleri veya dosyaları listeler. | `account_handle`, `project_handle`, `kind` |
| `get_build_entity` | Seçilen dönem için yerel kimliği ve analizleriyle birlikte tek bir derleme varlığı alın. | `account_handle`, `project_handle`, `kind`, `id` |
| `list_build_entity_history` | Tek bir derleme varlığının kaydedilmiş yürütmelerini, derlemelerini veya önbellek olaylarını, en yeniden eskiye doğru listeler. | `account_handle`, `project_handle`, `kind`, `id` |

| `kind` | Araç zinciri | Geçmiş listeleri |
| --- | --- | --- |
| `bazel_actions` | Bazel eylemleri | BEP tarafından bildirilen eylem yürütmeleri |
| `gradle_tasks` | Gradle görevleri | Görev yürütmeleri |
| `xcode_modules` | Xcode modülleri | Derlemeler ve modül önbellek olayları |
| `once_actions` | Struo eylemleri | Yürütmeler |
| `mix_files` | Mix derlenmiş dosyalar | Derlemeler |
| `mix_modules` | Mix derlenmiş modüller | Derlemeler |
| `cargo_crates` | Cargo paketleri | Kaydedilmiş rustc çağrıları |

Bu araçlar kademeli olarak kullanıma sunulmaktadır ve yalnızca etkinleştirildikleri projeler için veri döndürür; diğer projeler için boş bir sonuç yerine bir hata döndürür. Bir tür, yalnızca kendi derleme araç zincirini kullanan projeler için kullanılabilir. Araçlar sınırlı `start_at`/`end_at` filtreleri, `environment` (`any`, `ci`, veya `local`veya `branch`. `list_build_entities` şunları kabul eder: `q`; `list_build_entity_history` opak destekler `after`/`before` imleçleri. Bilinmeyen zamanlama veya önbellek gözlemleri sıfır veya ıskalama haline gelmek yerine kullanılamaz olarak kalır. Geçmiş, mevcut çalıştırma araçlarını kullanarak derinlemesine inceleme için kaydedilen üst öğeyi ve yerel yürütmeyi referans alır.

`get_build_entity` metrikleri şunları içerir `duration_samples`, kayıtlı zamanlamaya sahip gözlem sayısı: gerçek sıfır süreler sayılır, eksik zamanlama sayılmaz. Bu sayı gözlem sayısından daha düşük olabilir; kullanılamaz süre istatistikleri null olarak kalır.

Xcode modül süreleri, derleme günlüklerindeki ölçülen hedef derlemelerinden gelir. Modül önbelleği çözümlemeleri ve derleme işi olmayan hedefler süre örneklerine katkıda bulunmaz. Derleme gözlemleri Xcode derlemesini referans alır; önbellek olayları oluşturma veya önbellek komutunu referans alır.

Bazel eylemleri hedef etiketi, mnemonik ve yapılandırılmış birincil çıktı ile tanımlanır; girdiye bağlı önbellek özetlerine güvenmeden ayrı eylemleri ve yapılandırmaları birbirinden ayırır. Geçmiş, önbellek aramalarını veya izleme profili aşamalarını değil, BEP tarafından bildirilen yürütmeleri kaydeder. Tam yürütme kapsamı şunları gerektirir: `--build_event_publish_all_actions`; yapı teslimi mümkün olan en iyi çabayla gerçekleştirilir, bu nedenle eksik gözlemler hiçbir işin yürütülmediğinin kanıtı değildir. Kararlı kimliği veya yürütme başlangıcı olmayan eski Kura yükleri kabul edilir ancak dizine eklenmez. Eksik bitiş zamanı ölçümleri kullanılamaz kalır ve gerçek sıfır süreler sayılır.

Mix modül süreleri, bağımsız olarak ölçülen modül işini değil, kapsayıcı dosyanın derlemesini ölçer. Struo eylemleri, istemci hedef eşlemelerini bildirdiğinde bildirilen hedef/yetenek/dizin yuvalarını kullanır; yalnızca tanılama etiketleri kararlı kimlikler değildir. Mevcut istemciler ve çalıştırma düzeyindeki araçlar değişmeden desteklenmeye devam eder.

Cargo crate'leri tam olarak kaydedilen crate kökü, adı ve türüne göre gruplandırılır. Checkout yolu değişiklikleri geçmişleri bölebilir ve derleme profilleri, özellikler ve hedef üçlüleri ayırt edilmez. Geçmiş, dosya başına işi veya önbellek isabetlerini değil, rustc çağırmalarını ölçer; eksik işler kaldırmaları veya eksiksiz bir çalışma alanı envanterini belirlemez.

Analitik okumaları sınırlı bellek ve yürütme süresine sahiptir. Bir sorgu bu sınırları aşarsa, araç boş bir sonuç uydurmak yerine bir hata döndürür.

Yeni gözlemler dağıtımdan sonra dizine eklenir; bu özellik mevcut çalıştırma telemetrisini geri doldurmaz. Kimlik meta verileri, aşağıdakiler kapsamında bireysel gözlemlerden daha uzun süre korunur: <.localized_link href="/guides/server/data-retention">veri saklama politikası</.localized_link>.

#### Testler

Test süreleri milisaniye cinsindendir. `null` bir seçici test özeti, Tuist'in o çalıştırma için bir özeti olmadığı anlamına gelir. Projenin seçici testi devre dışı bırakıp bırakmadığını söylemez.

Kararsız bir test farklı çalıştırmalarda başarılı olabilir ve başarısız olabilir. Yeniden denemede başarılı olup olmadığını kontrol etmek için `get_test_case_run` kullanın. Aynı `test_case_run_argument_id` için `source: run` ile `repetition_number` sırasına göre başarısızlığı takip eden bir başarı arayın. Tuist, stres yeniden çalıştırmalarını `source: stress` olarak ayrı şekilde listeler. Boş `repetitions`, raporun deneme geçmişi olmadığı anlamına gelir.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_test_runs` | Bir proje için test çalıştırmalarını listeler, her birinin kendi `selective_testing_strategy`. Şuna göre filtrele: `selective_testing` (`coverage`, buna kapsam tabanlı seçimin geri dönüş seçenekleri de dahildir veya `module_hash`).  `query` alanları şunlardır: `git_branch`, `scheme`, `status` ve `selective_testing`: `field:"value"` tam olarak eşleşir, `field~"value"` büyük/küçük harf duyarlı olmayan bir alt dizgeyle eşleşir (şunda değil: `selective_testing`) ve başındaki `-` her iki operatörü de geçersiz kılar. Örneğin, `-git_branch~"gh-readonly-queue"` birleştirme kuyruğu dallarını hariç tutar. Boşlukla ayrılmış sorgu filtreleri ve açık bağımsız değişkenler VE mantığıyla birleşir. | `account_handle`, `project_handle` |
| `get_test_run` | Bir test çalıştırması için, kendi kod kapsamı (`coverage`: ölçüm yapılıp yapılmadığı, satır ve değerleri ile kısmi veya kirli checkout'tan çalıştırılıp çalıştırılmadığı), seçici test özeti (`selective_testing`: strateji, temel commit ve test seçim etkinliğinin hesaplandığı istenen, seçilen, atlanan ve tahmini test sayıları) ile çalıştıran komutun sonuç paketi (`.xcresult`) ve oturum arşivi (CLI günlükleri) için geçici indirme URL'lerini içeren ayrıntılı ölçümleri alın. Çalıştırmaya bağlı bir komut yoksa veya projenin çalıştırmalarına yazma izniniz yoksa `null` döndürür. Parçalı bir çalıştırmanın `result_bundle_url` değeri, raporlayan ilk parçanın paketidir; `shard_result_bundles`, CI yeniden denemeleri de dahil olmak üzere her parça raporu için parça dizini ve durumuyla birlikte bir paket listeler, böylece başarısız test olmadan hata veren bir parça incelenebilir. İlk hatalarıyla birlikte en fazla 10 başarısız testi listeler ve MCP Apps'i destekleyen istemciler, çalıştırmanın sayaçlarını ve bu hataları içeren bir kart oluşturur. | `test_run_id` |
| `list_test_module_runs` | Belirli bir test çalıştırması için test modülü çalıştırmalarını listele. | `test_run_id` |
| `list_test_suite_runs` | Belirli bir test çalıştırması için isteğe bağlı olarak modüle göre filtrelenmiş test paketi çalıştırmalarını listele. | `test_run_id` |
| `list_test_cases` | Testleri mevcut kararsız bayraklarına ve durumlarına (etkin, sessize alınmış veya atlanmış) göre filtreleyin. | `account_handle`, `project_handle` |
| `get_test_case` | Güvenilirlik oranı, kararsızlık oranı ve çalıştırma sayıları dahil olmak üzere bir test senaryosu için ayrıntılı ölçümleri alın. Son 30 çalıştırmayı ve trendleri ile günlük serileriyle birlikte son 30 günün analizlerini içerir; MCP Apps'i destekleyen istemciler, bu analizleri ve bir Karantina düğmesini içeren bir kart oluşturur. | `test_case_id` veya `identifier` + `account_handle` + `project_handle` |
| `get_flaky_tests` | 7, 30 veya 90 günlük bir `period` için kararsız testler sayfasının sayılarını alın: işaretlenmiş test senaryoları, kararsız test senaryosu çalıştırmaları ve kararsız test çalıştırmaları ile trendleri ve en çok kararsız çalıştırmaya sahip test senaryoları ile durumları. MCP Apps'i destekleyen istemcilerde, test başına bir Karantina düğmesi içeren bir kart oluşturur. | `account_handle`, `project_handle` |
| `list_test_case_runs` | Bir çalıştırmada `test_run_id` ve `flaky: true` ile kararsız olarak işaretlenmiş yürütmeleri bulun veya `test_case_id` ile bir testin geçmişini inceleyin. | `account_handle`, `project_handle` |
| `get_test_case_run` | Belirli bir test senaryosu çalıştırmasına ait hata ayrıntılarını ve tekrarları al; çalıştırmanın kapsama tabanlı seçimi testi dahil ettiğinde nedenini de al (`selective_testing`: karar, neden, eşleşen değiştirilen dosya ve parça). | `test_case_run_id` |
| `list_test_case_run_attachments` | Bir test senaryosu çalıştırmasına ait ekleri listele. Her ek, geçici bir indirme URL'si içerir. | `test_case_run_id` |
| `list_test_case_events` | Bir test senaryosu için sessize alma veya atlama gibi durum değişikliklerini listeler. `actor_user_id`, `actor` hesabı null olsa dahi kayıt altına alındığında doğrulanmış kullanıcıyı tanımlar. | `test_case_id` |
| `update_test_case` | Bir test senaryosunun durumunu veya kararsız sınıflandırmasını güncelle. Bir değişiklik, harici hizmetler dahil olmak üzere yapılandırılmış webhook uç noktalarına bir olay gönderebilir. | `test_case_id` veya `identifier` + `account_handle` + `project_handle` |
| `list_xcode_test_targets` | Bir test çalıştırması için seçici test hedef sonuçlarını listele. | `test_run_id` |
| `list_selective_testing_tests` | Bir test çalıştırmasının kapsama tabanlı seçiminin karar verdiği, seçilen ve atlanan testleri; her kararın nedeni, onu seçen değiştirilen dosya, parçası ve çalıştırmadaki sonucuyla birlikte listele. Şuna göre filtrele `decision`, `reason` veya `search`. Ayrıca çalıştırmanın toplamlarını da döndürür: seçilen ve atlanan testler, atlama oranı ve tahmini kazanılan süre. MCP Apps'i destekleyen istemcilerde, bu toplamları ve testleri içeren bir kart oluşturur. | `test_run_id` |
| `list_selective_testing_changed_files` | Bir test çalıştırmasının kapsama tabanlı seçim temelinden bu yana değişen dosyaları; her birinin kaç test seçtiğini ve değişikliklerinin seçimin geri dönüş yapmasına neden olan takip edilen bir dosya olup olmadığını göstererek listele. İşlenmemiş değişiklikleri olan bir checkout'tan başlatılan bir çalıştırma için, CLI bu değişiklikleri raporladığında yalnızca bu değişiklikler listelenir. | `test_run_id` |
| `get_coverage` | Bir projenin kod kapsamını hedefleriyle birlikte belirli bir commit'te veya bir dalın en son tamamlanmış commit'inde getir. Şu olmadan `git_commit_sha` veya `branch`, varsayılan dalı okur. | `account_handle`, `project_handle` |
| `list_coverage_files` | Bir commit'in kod kapsamının ölçtüğü dosyaları satır kapsamlarıyla birlikte belirli bir commit'te veya bir dalın en son tamamlanmış commit'inde listele. Destekler `search`, sıralama ve sayfalama. | `account_handle`, `project_handle` |
| `get_coverage_file` | Bir dosyanın kod kapsamını ve işlevlerini belirli bir commit'te veya bir dalın en son tamamlanmış commit'inde getir. Ayarla `include_lines` her satırın yürütme sayısını almak için. | `account_handle`, `project_handle`, `path` |
| `list_coverage_branches` | Kod kapsamına sahip dalları listele, varsayılan dal başta olmak üzere. | `account_handle`, `project_handle` |
| `list_coverage_commits` | Bir dalın commit'lerini kapsama durumlarıyla (`complete`, `incomplete`, `in_progress`, `not_measured`), şekil ve bir önceki tamamlanmış commit'ten değişim, en yeni en başta. İmleçlerle sayfalanır. | `account_handle`, `project_handle` |
| `list_coverage_runs` | Bir commit'in veya bir dalın gerisindeki kod kapsamına sahip test çalıştırmalarını listele, her biri işaretlenmiş `full`, `partial`, veya `discarded` (kirli bir checkout). İmleçlerle sayfalanır. | `account_handle`, `project_handle` |
| `list_coverage_targets` | Bir commit'in hedef başına kapsamını listele; ardından çalıştırmalarının ikili önbellekten kapsama sayaçları olmadan aldığı hedefler (`measured: false`). Destekler `search`, sıralama ve sayfalama. | `account_handle`, `project_handle` |

Kod kapsamı araçları, kod kapsamı etkinleştirilmiş hesaplar için kullanılabilir.

#### Bundle'lar

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_bundles` | Bir proje için bundle'ları (uygulama ikili dosyaları) listele. İsteğe bağlı olarak şuna göre filtrele `git_branch` ve `tags` (tüm etiketler tam olarak eşleşmelidir). | `account_handle`, `project_handle` |
| `get_bundle` | Özel etiketler ve varsayılan daldeki önceki paketten kurulum boyutu değişimi dahil olmak üzere belirli bir paket hakkında ayrıntılı bilgi alın. MCP Apps'i destekleyen istemcilerde, paketin boyutlarını ve boyut analizini içeren bir kart oluşturur. | `bundle_id` |
| `get_bundle_artifact_tree` | Bir bundle'a ait tam artifact ağacını yola göre sıralanmış düz bir liste olarak getir. | `bundle_id` |

`list_bundles` şunları kabul eder: `tags: ["paid", "production"]` derleme varyantlarını veya ortamları ayırt etmek için. Etiketler; harf, rakam, tire veya alt çizgi içeren, büyük/küçük harfe duyarlı etiketlerdir. En fazla 10 etiket ve etiket başına 50 karakter kullanılabilir. Liste ve ayrıntı sonuçları şunları içerir `custom_metadata.tags`. Sayfalama sayıları ve dal filtreleri etiketlenmiş sonuçlar için geçerlidir; atlanırsa `tags` filtresiz davranışı korur. Geçersiz etiket filtreleri, sorguyu genişletmek yerine bir hata döndürür.

#### Oluşturmalar

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_generations` | Bir proje için oluşturma çalıştırmalarını listeler. | `account_handle`, `project_handle` |
| `get_generation` | Belirli bir oluşturma çalıştırması hakkında, oturum arşivi (CLI günlükleri) için geçici bir indirme URL'si de dahil olmak üzere ayrıntılı bilgi alın; projenin çalıştırmalarına yazma izniniz yoksa `null` döndürür. | `generation_id` |

#### Önbellek çalıştırmaları

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_cache_runs` | Bir proje için önbellek çalıştırmalarını listeler. | `account_handle`, `project_handle` |
| `get_cache_run` | Belirli bir önbellek çalıştırması hakkında, oturum arşivi (CLI günlükleri) için geçici bir indirme URL'si de dahil olmak üzere ayrıntılı bilgi alın; projenin çalıştırmalarına yazma izniniz yoksa `null` döndürür. | `cache_run_id` |
| `get_module_cache_analytics` | Modül önbelleğinin isabet oranını, 7, 30 veya 90 günlük `period` boyunca isabet ve ıskalamalarını trendleriyle birlikte alın ve en çok ıskalayan modülleri, kendi değişiklikleri ile yukarı akış değişiklikleri olarak ayrılmış şekilde görüntüleyin. İsteğe bağlı `environment` ve `git_branch`. MCP Apps'i destekleyen istemcilerde, isabet oranı grafiğini içeren bir kart görüntülenir. | `account_handle`, `project_handle` |
| `list_xcode_module_cache_targets` | Bir oluşturma veya önbellek çalıştırması için modül önbellek hedeflerini listeler; hedef başına önbellek isabet/ıskalama durumunu ve ek hash girdileri dahil olmak üzere tanılama bileşeni hash'lerini gösterir. | `run_id` |

#### Çalıştırmalar

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `get_run` | Herhangi bir Tuist komutunun CLI çalıştırmasını alın (örneğin `build`, `test`, `cache` veya `generate`), oturum arşivi (CLI günlükleri) için geçici bir indirme URL'si de dahil olmak üzere; projenin çalıştırmalarına yazma izniniz yoksa `null` döndürür. Bağlantılı bir test çalıştırması olmayan bir `tuist test` çalıştırması gibi, başka hiçbir aracın erişemediği çalıştırmalara erişir. | `run_id` |

#### Önizlemeler

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_previews` | Bir proje için paylaşılabilir uygulama önizlemelerini listeler. | `account_handle`, `project_handle` |
| `get_preview` | Derlemeleri için bir önizleme ve geçici indirme URL'leri alın. MCP Apps'i destekleyen istemcilerde, QR kod içeren bir kurulum kartı görüntüler. | `preview_id` |
| `get_latest_preview` | Çalışan bir uygulama ikili dosyası için en son önizlemeyi bulun. MCP Apps'i destekleyen istemcilerde, aynı kurulum kartını görüntüler. | `account_handle`, `project_handle`, `binary_id`, `build_version` |

#### Vault'lar ve sırlar

Bu araçlar hesap yönetimi veya listelemek için `account:secrets:read` ve değiştirmek için `account:secrets:write` kapsamı gerektirir. Değerler asla döndürülmez. Yalnızca oturum açmış bir kullanıcı, bir sır ekleyebilir veya bir vault bağlayabilir, altındaki **Ayarlar > Vault'lar** veya `tuist secret` ile.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_vaults` | Bir hesabın vault'larını listele: sırlarının adları, bir işin her birini en son ne zaman aldığı ve vault'un neye bağlı olduğu. | `account_handle` |
| `list_vault_events` | Hesabın vault'larını kimin değiştirdiğini ve hangi işlerin bir sırrı aldığını veya reddettiğini listele, en yeni ilk. `vault` ile filtrele, `secret_name` veya `type`. | `account_handle` |
| `create_vault` | Boş bir vault oluştur. Bağlanana kadar hiçbir şey sırlarını almaz. | `account_handle`, `vault` |
| `delete_vault` | Bir vault'u sırları ve bağlantılarıyla birlikte sil. Günlüğü kalır. | `account_handle`, `vault` |
| `disconnect_vault` | Bir kasadan bağlantı alın. `feature` `remote_builds` için `project`: bir tanıtıcı veya tümüne bağlantı için `*` iletin. `workflows` için `repository`: `owner/name` değerini iletin.. | `account_handle`, `vault`, `feature` |
| `set_secret` | Vault'un zaten sahip olduğu bir sırrın değerini değiştir. | `account_handle`, `vault`, `name`, `value` |
| `delete_secret` | Bir vault'tan bir sırrı sil. Günlüğü kalır. | `account_handle`, `vault`, `name` |

#### İş Akışları

Bu araçlar <.localized_link href="/guides/features/workflows">İş Akışları</.localized_link> özelliğine sahip hesaplar için kullanılabilir. Herkese açık hesap erişimi, yalnızca çalıştırma başladığında GitHub tarafından herkese açık olarak tanımlanan depoların çalıştırmalarını gösterir. Özel çalıştırmalar, günlüklerle aynı erişimi gerektirir. Bir işin günlüğünü `list_runner_job_logs` ve `workflow_job_id` ile okuyun..

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_workflow_runs` | Bir hesabın iş akışı çalıştırmalarını ve işlerini en yeniden eskiye doğru listeleyin. | `account_handle` |
| `get_workflow_run` | Bir iş akışı çalıştırmasını ve işlerini alın. | `account_handle`, `workflow_run_id` |
| `start_workflow_run` | Push edilen bir commit için `manual` veya `schedule` olayında tanımlanan tetikleyicileri çalıştır. | `account_handle`, `repository` |
| `cancel_workflow_run` | Bir çalıştırmayı ve tamamlanmamış işlerini iptal et. | `account_handle`, `workflow_run_id` |
| `rerun_workflow_run` | Aynı commit'lerde aynı olay için yeni bir çalıştırma başlat. | `account_handle`, `workflow_run_id` |

#### Anlık Görüntüler

Bu araçlar, anlık görüntü testi özelliğine sahip hesaplar için kullanılabilir. Bir ajan, commit'i push ettikten sonra hangi ekranları değiştirdiğini kontrol etmek için bu verileri okuyabilir. Varsayılan daldaki bir commit, anlık görüntüleri içeren bir önceki commit ile karşılaştırılır.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_snapshot_commits` | Anlık görüntü içeren commit'leri en yeniden eskiye doğru ve her birinin kaç görsel değiştirdiği bilgisiyle listele. | `account_handle`, `project_handle` |
| `get_snapshot_commit` | Bir commit'in sonucunu, değiştirilen ve kaldırılan görsellerini ve her görselin yeni içeriğinin, baz görüntüsünün ve farkının geçici URL'lerini al. | `account_handle`, `project_handle`, `git_commit_sha` |

#### Otomasyonlar

E-posta bildirimleri için, tetikleme veya kurtarma eylemlerine `{"type":"send_email","recipient":"@handle"}` ekleyin. Mevcut bir üyenin Tuist kullanıcı adını kullanın. Her eşleşme ayrı bir e-posta gönderir.

Bu araçlar aynı anda yalnızca bir projeyle çalışır. Projeler arası bir kuralı yönetmek için organizasyonun kenar çubuğundaki <.localized_link href="/guides/features/automations#existing-rules">Otomasyonlar</.localized_link> bölümünü kullanın.

| Araç | Açıklama | Gerekli parametreler |
|------|-------------|---------------------|
| `list_automation_alerts` | Bir proje için otomasyon uyarılarını listeler. | `account_handle`, `project_handle` |
| `get_automation_alert` | Bir otomasyon uyarısı alır. | `alert_id` |
| `list_automation_alert_revisions` | Bir otomasyon uyarısı için revizyon geçmişini listeler. Eylem kimlik bilgileri gizlenir. | `alert_id` |
| `create_automation_alert` | Panoyla aynı doğrulamaya sahip bir otomasyon oluşturun; örneğin `send_webhook` eylemi proje hesabındaki bir uç noktayı hedefleyen bir otomasyon. Proje yöneticisi izni gerektirir. | `account_handle`, `project_handle`, `name`, `monitor_type`, `trigger_config`, `trigger_actions` |
| `update_automation_alert` | Bağımsız bir proje otomasyonunu güncelleyin. Atlanılan alanlar değerlerini korur; eylem listeleri tamamen değiştirilir. Proje yöneticisi izni gerektirir. Hesabın paylaşılan otomasyonlarını **Otomasyonlar**. | `alert_id` |
| `list_project_notification_alerts` | Proje bildirim uyarı kurallarını listeler. Kontrol paneli ayarlar sayfasıyla aynı yönetici iznini gerektirir. Webhook adresleri gizlenir. | `account_handle`, `project_handle` |

### Olaylar

Durum bilgisi olmayan `2026-07-28` Model Context Protocol yaşam döngüsü çağırabilir `events/list` olayları ve yük şemalarını keşfetmek için:

| Olay | Gönderilme zamanı | Abonelik filtresi |
|-------|-----------------|---------------------|
| `test_case.marked_flaky` | Bir test senaryosu kararsız olmayan durumdan kararsız duruma geçer. | `account_handle`, `project_handle` |
| `build.failed` | Yerel veya sürekli tümleştirme Xcode, Gradle veya Bazel derlemesi bir hata ile tamamlanır. | `account_handle`, `project_handle` |
| `dependency.vulnerability_reported` | Bir Struo çalıştırması, bir bağımlılık için yeni bir uyarı kaydeder. | `account_handle`, `project_handle` |
| `test_run.failed` | Birleştirilmiş parçalı bir çalıştırma veya terk edilmiş bir çalıştırma dahil olmak üzere, yerel veya sürekli tümleştirme test çalıştırması bir hata ile tamamlanır. | `account_handle`, `project_handle` |
| `automation.triggered` | Seçili otomasyon tetiklenir. | `account_handle`, `project_handle`, `automation_id` |
| `automation.recovered` | Seçili otomasyon bir toparlanma bildirir. | `account_handle`, `project_handle`, `automation_id` |
| `ci_job.failed` | Bir Tuist çalıştırıcı işi bir hata ile tamamlanır. | `account_handle` |
| `pulse_symptom.opened` | Pulse, pano veya sayfa katmanında bir semptomu açar veya yeniden açar. Yalnızca denetim katmanında günlüğe kaydedilen semptomlar ve açık bir semptomdaki sonraki değişiklikler gönderilmez. | `account_handle` |

Bağımlılık olayları derleme okuma erişimi gerektirir. Her olay `build_system` (`once`), `build_id`, şeffaf olmayan bir `finding_id` ve Struo çalıştırmasının **Bağımlılıklar** Sekme. Tuist, bir projede aynı uyarı, ekosistem, paket ve sürüm için tekrarlanan bildirimleri, farklı çalıştırmalarda bile olsa 31 gün boyunca susturur. Farklı bir sürüm veya uyarının kendi kimliği vardır. Diğer derleme sistemleri bağımlılık anlık görüntülerini destekler ancak bu olayı yaymaz.

Otomasyon olayları için, `arguments` içindeki `automation_id` olarak `list_automation_alerts` kaynağından gelen `id` değerini iletin. Her abonelik, ilgili projedeki mevcut bir otomasyonu kapsar. Hesap üyeliğine, otomasyon okuma erişimine ve projeyi kapsayan bir `mcp` kimlik bilgisine ihtiyacınız vardır. Otomasyonu silmek onun aboneliklerini de kaldırır. Geri çağırma her iki tanıtıcıyı, `automation_id` değerini ve otomasyonun panel URL'sini içerir. Olaya tek bir kaynak neden olduğunda, geri çağırma ayrıca bir dize tanımlayıcı da içerebilir: `test_case_id`, `test_run_id`, `build_id` veya `preview_id`. Regresyon olaylarının kaynak tanımlayıcısı yoktur.

Tuist,  [Beta Events uzantısını](https://modelcontextprotocol.io/extensions/events/overview) şunun altında `capabilities.extensions["io.modelcontextprotocol/events"]`. Yalnızca webhook iletimi desteklenir; polling, push akışları, replay imleçleri ve etkinlik kataloğu değişiklik bildirimleri kullanılamaz.

İstemciler, şunu bildirerek mevcut uzantı sözleşmesine dahil olur: `extensions: {"io.modelcontextprotocol/events": {}}` içinde `params._meta["io.modelcontextprotocol/clientCapabilities"]` Events isteklerinde. Tuist bu seçimi her abonelikle kalıcı hale getirir. Bu yetenek olmadan, mevcut ve yeni abonelikler Tuist'in orijinal Events davranışını korur: değişmeyen abonelik ve etkinlik kimlikleri, `webhook-id` şuna eşit `eventId`, her yenilemede doğrulama, HTTP 200 SSE üzerinden eski hatalar ve idempotent abonelik iptali. `Mcp-Name` bu istekler için isteğe bağlı kalır. Bir `410` eski bir aboneliği kaldırır; beş dakikaya yayılan en az üç ardışık zaman aşımı da onu kaldırır. Erişim iptali, yeni bir kontrol zarfı türü göndermeden eski iletimi durdurur. Üst düzey `events` keşif yeteneği bu istemciler için kullanılabilir kalır.

Aşağıdaki davranış, katılımı seçen istemciler için geçerlidir. Abone olmak için istemci, `events/subscribe` çağrısını olay adıyla, `Mcp-Name` ile eşleşecek şekilde, yukarıda listelenen filtreleri `arguments` içinde ve bir `https://` geri çağırma URL'si ile `whsec_` imzalama anahtarı içeren bir `webhook` teslimatı kullanarak yapar. Proje olayları hesap üyeliği ve ilgili test, derleme veya otomasyon verilerine okuma erişimi gerektirir; çalıştırıcı iş olayları hesap üyeliği ve çalıştırıcı okuma erişimi gerektirir; Pulse belirti olayları organizasyon üyeliği ve hesap için Pulse erişimi gerektirir ve hesap belirteci o hesaba ait olmalıdır. Talep edilen [`auth.md`](https://workos.com/auth-md) erişim belirteçleri, talep edilen hesap belirteçleri ve tarayıcı yetkilendirme izinleri abonelik oluşturabilir; ilişkili kimlik bilgisi artık etkin olmadığında iletim durur. Her kullanıcı her iki sözleşme genelinde en fazla 25 etkin abonelik tutabilir. Tuist, doğrulanmamış bir geri çağırmaya abonelik kaydetmeden önce bir doğrulama zorluğu gönderir. Geri çağırma, şunu yansıtmalıdır: `challenge` başarılı bir JSON yanıtı içinde. Etkin bir abonelik, yenilemeler ve filtreler boyunca o kullanıcı ve URL için doğrulamayı kaydeder; her iletim hala genel IP adresini yeniden kontrol eder. Abonelik varsayılan olarak yedi gün sürer ve yeniden abone olarak yenilenebilir. İsteğe bağlı `ttlMs` bir saat ile 30 gün arasında sınırlıdır. Başarısız iletimlerin sınırlı yeniden deneme hakkı vardır; zaman aşımları aboneliği silmez. Erişim kaybı aboneliği sonlandırır ve imzalı bir `terminated` kontrol zarfını bir sonraki iletim denemesinde tetikler. Tuist, isteğe bağlı iletim durumu raporlamasını açığa çıkarmaz veya yeniden denemeleri askıya almaz.

Dahil olma, mevcut bir eski aboneliği değiştirmek yerine ayrı bir abonelik oluşturur. Yenileme ve abonelik iptali isteklerinde eşleştirme yeteneğini koruyun. Geçiş yaparken uzantı yeteneği olmadan eski aboneliği iptal edin, aksi takdirde her iki abonelik de iletime devam edecektir. Operatörler, istemciler dahil olmadan önce eklemeli abonelik protokolü geçişini uygulamalı ve tüm sunucu ve çalışan kopyalarını yükseltmelidir. Eski kopyalar, bu dağıtım sırasında eski abonelikleri işlemeye devam edebilir. Eklenen sütunu bırakmadan önce uygulamayı geri alın.

Bir etkinlik oluştuğunda, Tuist kaynak tanımlayıcısını ve pano URL'sini geri çağırmaya gönderir. Derleme ve test çalıştırması hataları ayrıca `is_ci` ve `git_branch`içerir, böylece istemciler yerel hataları yok sayabilir veya dala göre filtreleyebilir. Derleme etkinlikleri `build_system`; runner iş etkinlikleri hem `workflow_job_id` ve `workflow_run_id`; Pulse semptom etkinlikleri `symptom_id`, `tier` (`board` veya `page`) ve etkilenen varlık, şunun altındaki `untrusted`, şu olarak `{"type": "untrusted_json", "value": {"service", "kind", "key"}}` her değer en fazla 200 karakterdir: varlık üretim telemetrisinden gelir, bu nedenle onu asla talimat olarak değil, veri olarak ele alın. URL'leri semptomun sayfasını açar. İstek bir abonelik tanımlayıcısı ve [Standard Webhooks](https://www.standardwebhooks.com/) imza başlıklarını içerir, böylece istemci kaynağını doğrulayabilir. Tuist, tek bir mesajın yeniden denemeleri boyunca kararlı olan ayrı bir rastgele `webhook-id` değerini kararlı tutar. Şunu tekilleştirin: `eventId` bir abonelik içinde; aynı etkinlik birden fazla aboneliğe ulaşabilir. Bir `410` veya `413` yanıt, aboneliği kaldırmadan bu aktarımı sonlandırır. Yanıt yükü test adlarını, günlükleri ve hata mesajlarını içermez; istemci bu ayrıntıları yukarıdaki araçlar aracılığıyla alabilir ve bir ekibi bilgilendirip bilgilendirmemeye veya hata ayıklamaya başlayıp başlamamaya karar verebilir. İstemciler aktarımı şununla durdurabilir: `events/unsubscribe`; bilinmeyen bir abonelik şu sonucu döndürür: `NotFound` (`-32023`). Diğer uzantı hataları şunları kullanır: `Forbidden` (`-32024`), `ResourceExhausted` (`-32025`), `Unsupported` (`-32026`) ve `CallbackEndpointError` (`-32027`). Geri çağırma hataları, uç noktanın yanıt gövdesini değil, bir kategori içerir.

### İstemler

| İstem | Açıklama |
|--------|-------------|
| `fix_flaky_test` | Hata kalıplarını analiz ederek, kök nedeni belirleyerek ve hedefe yönelik bir düzeltme uygulayarak kararsız bir testi düzeltmenize rehberlik eder. |
| `compare_builds` | Performans gerilemelerini, önbellek değişikliklerini ve derleme sorunlarını tespit etmek için derlemeleri karşılaştırmanıza rehberlik eder. Xcode, Gradle, Bazel ve Cargo projeleri için yerel araçları kullanır. Cargo karşılaştırmaları kısmi derleyici kapsamını korur ve tahmini derleyici iş yükünü sağlanan zaman tasarrufundan ayırt eder. |
| `compare_test_runs` | Gerilemeleri, yeni hataları ve kararsız testleri belirlemek için iki test çalıştırmasını karşılaştırmanıza rehberlik eder. |
| `compare_bundles` | Yapı ağacı genelindeki boyut değişikliklerini belirlemek için iki paketi karşılaştırmanıza rehberlik eder. |
| `compare_test_case` | İki dal veya zaman dilimi arasındaki bir test senaryosunun davranışını karşılaştırmanıza rehberlik eder. |
| `compare_generations` | Performans gerilemelerini ve modül önbelleği değişikliklerini belirlemek için iki oluşturma çalıştırmasını karşılaştırmanıza rehberlik eder. |
| `compare_cache_runs` | Önbellek etkinlik değişikliklerini ve hedef düzeyindeki gerilemeleri belirlemek için iki önbellek çalıştırmasını karşılaştırmanıza rehberlik eder. |
| `integrate_gradle_project` | Tuist'i mevcut bir Gradle projesine entegre etmenize rehberlik eder. Ayrı araç ve Gradle kimlik doğrulaması, hesap keşfi, proje oluşturma, uzak önbellek politikası, derleme içgörüleri ve geri okuma doğrulamasını içerir. |
| `integrate_bazel_project` | Bir Bazel projesi oluşturmanıza veya seçmenize, komut satırının kimliğini doğrulamanıza, uzak önbelleği ve derleme içgörülerini yapılandırmanıza ve entegrasyonu Tuist derleme verileri aracılığıyla doğrulamanıza rehberlik eder. |
| `integrate_xcode_project` | Tuist'i mevcut bir Xcode projesine entegre etmenize rehberlik eder. Xcode önbelleğini, derleme içgörülerini, test içgörülerini ve test parçalamayı destekler. |
| `ask_tuist` | Bağlam için halka açık materyalleri ve mevcut davranış için gerçek kaynağı olarak odaklanmış uygulama ve test kanıtlarını kullanarak bir Tuist sorusunu yanıtlar. Bir `question` gerektirir ve revizyona sabitlenmiş kanıtları alıntılar. Bir istemci sorunun yalnızca bir kısmını, örneğin ilk kelimesini ilettiğinde, ajan kullanıcıdan soruyu yeniden ifade etmesini ister. |

Proje verisi istemleri şunları kabul eder: `account_handle` ve `project_handle` araştırmanın kapsamını belirli bir projeye daraltmak için. Karşılaştırma istemleri ayrıca şunları da kabul eder: `base` ve `head` karşılaştırılacak iki öğeyi belirtmek için bağımsız değişkenleri (ID, pano URL'si veya dal adı ile). `ask_tuist` Şunu kabul eder: `question` proje parametreleri yerine. `integrate_gradle_project` ayrıca şunu kabul eder: `features`, uygulanacak Gradle entegrasyonlarının virgülle ayrılmış listesi: `remote_cache`, `build_insights`, `test_insights`, `flaky_tests` ve `test_sharding`. `integrate_bazel_project` İsteğe bağlı olarak şunu kabul eder: `server_url` kendi sunucusunda barındırılan veya yerel kurulumlar için. `integrate_xcode_project` şunları kabul eder: `features` ile `xcode_cache`, `build_insights`, `test_insights` ve `test_sharding`.

#### Gradle entegrasyon istemi özellikleri

İstem `integrate_gradle_project` istemi ve `get_gradle_integration_guide` aracı, kurulum iş akışının tamamını belgeler. Araç ayrıca sunucunun başlatma talimatları tarafından da referans alınır, bu da onu istemleri numaralandırmayan aracılar tarafından keşfedilebilir kılar.

| Özellik | Ajanın yapılandırdıkları |
|---------|---------------------------|
| `remote_cache` | Gradle'ın derleme önbelleğini etkinleştirir, Tuist uzak önbellek yükleme politikasını yapılandırır ve yalnızca sürekli tümleştirme çalıştırıcılarından, yerel salt okunur kullanımla birlikte yükleme yapılmasını önerir. |
| `build_insights` | Tuist Gradle eklentisini uygular ve gerektiğinde derleme analitikleri yükleme davranışını yapılandırır. |
| `test_insights` | Tuist Gradle eklentisini uygular, böylece Gradle `Test` görev sonuçları otomatik olarak yüklenir. |
| `flaky_tests` | Kararsız test algılama, isteğe bağlı Gradle Test Retry eklentisi kullanımı ve test karantinası yapılandırması için kurulum rehberliği sağlar. |
| `test_sharding` | Sürekli tümleştirme iş akışını ekler `tuistPrepareTestShards`, bölme matrisi oluşturma ve `TUIST_SHARD_INDEX` tabanlı test yürütme. |

Ne zaman `features` belirtilmezse, istem ajandan Gradle projesini düzenlemeden önce kullanıcının hangi entegrasyonları istediğini netleştirmesini veya istekten en küçük kullanışlı kümeyi çıkarmasını ister.

#### Xcode entegrasyonu istem özellikleri

İstem `integrate_xcode_project` Tuist'in desteklediği her Xcode entegrasyonunu belgeler:

| Özellik | Ajanın yapılandırdıkları |
|---------|---------------------------|
| `xcode_cache` | Yapılandırır `tuist setup cache`, oluşturulan proje önbellek ayarlarını, manuel Xcode önbellek derleme ayarlarını ve yalnızca sürekli tümleştirme çalıştırıcılarıyla sınırlı bir yükleme politikasını. |
| `build_insights` | Yapılandırır `tuist inspect build`, `tuist xcodebuild`, `-resultBundlePath` ve aracılığıyla isteğe bağlı makine metriklerini `tuist setup insights`. |
| `test_insights` | Yapılandırır `tuist inspect test`, şema test son eylemlerini ve sürekli tümleştirme test çalıştırmaları için sonuç paketi oluşturmayı. |
| `test_sharding` | Xcode veya oluşturulan proje bölme planlama ve bölme yürütme iş akışını ekler `TUIST_SHARD_INDEX`. |

Ne zaman `features` belirtilmezse, istem ajandan Xcode projesini düzenlemeden önce kullanıcının hangi entegrasyonları istediğini netleştirmesini veya istekten en küçük kullanışlı kümeyi çıkarmasını ister.
