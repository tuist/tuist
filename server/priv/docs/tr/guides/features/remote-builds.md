---
{
  "title": "Uzaktan derlemeler",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Uygulamanızı, önce kodu push etmeden, Linux ve bulut ajanları dahil herhangi bir makineden Tuist runner'larında derleyin ve test edin."
}
---
# Uzaktan derlemeler {#remote-builds}

Uzaktan derlemeler, siz kendi makinenizde kalırken derlemenizi veya testlerinizi hesabınızdaki <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link>'lardan birinde çalıştırır. CLI, checkout'unuzu olduğu gibi, commit edilmemiş değişiklikler dahil olmak üzere gönderir, bu nedenle önce hiçbir şeyin push edilmesi gerekmez. Ardından log'u terminalinize aktarır ve derlemenin ürettiği şeyi, örneğin bulut simülatöründe denemek için bir uygulamayı size geri verir.

Şunlar için kullanın:

- **Ajanlar.** Bir Linux konteynerindeki kodlama ajanı, bir Mac'e veya toolchain'e sahip olmadan kodu değiştirir, uygulamayı derler ve dener.
- **Makinenizin çalıştıramayacağı derlemeler.** Linux'tan bir iOS uygulaması derleyin veya yüklü olmayan bir Xcode sürümüyle derleyin.
- **Makinenizi serbest bırakın.** Derleme başka bir yerde çalışırken kendi bilgisayarınızı kullanılabilir durumda tutun.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Build and test an Apple project on macOS runners with tuist xcodebuild --remote, and install the app on a cloud simulator."
    link="/guides/features/remote-builds/xcode"
/>
  <.home_card
    title="Gradle"
    details="Run Gradle tasks of an Android project on Linux runners with tuist gradle --remote, and get the APK back as a Preview."
    link="/guides/features/remote-builds/gradle"
/>
</.home_cards>

Checkout'unuzda `tuist exec -- npm test` gibi başka bir komut çalıştırmak için bunun yerine bir <.localized_link href="/guides/features/sandboxes#cli-run-checkout">sandbox</.localized_link> kullanın.

## Uzaktan derleme nasıl çalışır {#how-it-runs}

Her uzaktan derleme, hesabınızdaki yeni bir runner üzerinde bir iştir:

- **Klon değil, kendi kaynağınız.** CLI, üzerinde bulunduğunuz commit'i ve izlenmeyen dosyalar dahil olmak üzere commit edilmemiş değişikliklerinizin bir yamasını yükler. Runner, depoyu asla klonlamaz, bu nedenle derlemeler özel depolar ve yalnızca makinenizde bulunan commit'ler için çalışır. Yüklenen kaynak, derlemeden yaklaşık bir gün sonra silinir.
- **CI'ın önbellekleri, salt okunur.** İş, CI'ınızın Tuist Runner'larda tuttuğu önbellekleri bağlar, böylece sıcak başlar. Bunları okur ve asla kaydetmez, çünkü değişiklikleriniz henüz incelenmemiştir.
- **Yalnızca üyeler için Previews.** Bir derlemenin oluşturduğu Preview commitlenmemiş değişiklikleri barındırdığından, proje herkese açık olsa bile yalnızca projeye erişimi olan üyeler onu açabilir.
- **Kurulumunuz.** Depodaki bir komut dosyası runner'ı hazırlar ve hesabın [derleme sırları](#secrets) özel bağımlılıklara erişim sağlar.

Bir iş 60 dakikaya kadar çalışabilir ve hesabın Runner'lar panosunda CI işlerinizle birlikte görünür.

## Takip et, ayır ve iptal et {#jobs}

Derleme komutu, işi bitene kadar takip eder ve Ctrl-C onu iptal eder. İşi kuyruğa almak ve hemen pano bağlantısı ve iş kimliği ile geri dönmek için `--detach` parametresini kullanın. Ardından herhangi bir makineden takip edin veya durdurun:

| Komut | Ne yapar |
| --- | --- |
| `tuist runner job show <job>` | İşin durumunu ve sonucunu gösterir |
| `tuist runner job logs <job> --follow` | İşin logunu yazdırır ve bitene kadar yazdırmaya devam eder |
| `tuist runner job cancel <job>` | İşi iptal eder |

## Ajanlar, API ve MCP {#agents}

Ajanlar uzak derlemeleri sizinle aynı şekilde, `tuist xcodebuild --remote` veya `tuist gradle --remote` ile başlatır. Bir derlemeyi başlatmak için hesap yöneticisi veya `account:remote_builds:write` kapsamı gerekir. Bu kapsam, çalıştırıcı profillerini, gizli bilgileri veya birimleri yönetmeden hesabın uzak derlemelerini başlatır, takip eder ve iptal eder; yalnızca bazı projelerle sınırlı bir belirteç ise yalnızca bu projelerin derlemelerini takip edip iptal edebilir. Başlattığı derlemeler hesabın [Gizli anahtarlar](#secrets). <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> ve <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code oturumları</.localized_link> hesaba bağlı ortamlar oturum açtıklarında bunu alırlar, bu nedenle sizin belirtecinize ihtiyaç duymazlar.

Diğer araçlar CLI'ın kullandığı aynı uç noktaları kullanabilir: `createRemoteBuild` bir derlemeyi kuyruğa alır ve `getRemoteBuild` işini ve Preview'ını döndürür. Şuraya bakın: [API referansı](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusu</.localized_link>'nun `start_remote_build` aracı, projenin bağlı deposuna zaten push edilmiş bir commit'i derler veya test eder; commit edilmemiş değişiklikleri gönderemez. Bağlı Amp orb'larındaki ve Claude Code oturumlarındaki ajanlar bunu kendi kimlik token'ları ile çağırabilir. Derlemeyi `get_runner_job` ve `list_runner_job_logs` ile takip edin. Bu şekilde başlatılan bir Gradle derlemesi, APK'sını en yeni Tuist sürümüyle paylaşır.

## Derleme sırları {#secrets}

Özel bağımlılıklar, özel bir paket deposu için bir belirteç gibi kimlik bilgilerine ihtiyaç duyar. Bunları bir kasada gizli anahtar olarak saklayın ve kasayı, uzak derlemelerinin bunları ortam değişkeni olarak aldığı projelere bağlayın. Her ikisini de şuradan yapabilirsiniz: **Ayarlar > Kasalar** veya CLI ile:

```bash
tuist secret vault create ios
tuist secret set GITHUB_TOKEN --vault ios            # prompts for the value without echoing it
printf %s "$TOKEN" | tuist secret set GITHUB_TOKEN --vault ios
tuist secret vault connect ios --project app
tuist secret list                                    # the vaults, their secrets and what receives them
tuist secret delete GITHUB_TOKEN --vault ios --yes
```

Saklanan her gizli anahtar sızıntı riski taşır, bu yüzden mümkün olduğunca az saklayın. Yalnızca derlemenin ihtiyaç duyduğunu okuyabilen ve süresi dolan bir kimlik bilgisini tercih edin ve hiçbir şey onu kullanmadığında silin. **Son kullanım** kasanın sayfasında bunların hangileri olduğunu gösterir.

Bir kasa, siz bağlayana kadar hiçbir şeye ulaşamaz. Komutu yeniden çalıştırarak daha fazla projeye veya `--all-projects` ile daha sonra eklenenler dahil tüm projelere bağlayın. Aynı projeye ulaşan iki kasa, aynı ada sahip gizli anahtarlar barındıramaz.

Bir derleme, çağrıcısının yüklediği kaynağı çalıştırır, bu yüzden onu başlatan herkes aldığı gizli anahtarları okuyabilir. Bu nedenle, yalnızca hesabın gizli anahtarlarını yönetebilen oturum açmış bir kişi tarafından başlatılan derlemeler gizli anahtar alır. Diğer üyelerin, aracıların ve hesap belirteçlerinin başlattığı derlemeler bunlar olmadan çalışır ve günlükleri de bunu belirtir.

Gizli değerler işin günlüğünde maskelenir. Bir ad bir harf veya alt çizgi ile başlar, yalnızca harf, rakam ve alt çizgi içerir ve Tuist'in kendisinin ayarladığı `TUIST_` ile başlayamaz. Bir derlemenin çalıştırdığını değiştirebilen adlar, örneğin `PATH`, `BASH_ENV` ve `LD_` ile başlayanlar da reddedilir. Bir değer en fazla 32 KB tutabilir ve bir hesap en fazla 100 gizli anahtar barındırabilir.

GitHub Actions işleri hesap sırlarını almaz; GitHub'ın kendi sırlarını kullanır. <.localized_link href="/guides/features/workflows#secrets">İş akışları</.localized_link> ise depolarına bağlı kasalardan alabilir.

### Gizli anahtarları güvende tutun {#secrets-reach}

Bir kasanın dışındaki üç şey de kimlerin onun gizli anahtarlarına ulaşabileceğini belirler:

- Bir uzak derleme, deponuzun CI işlerinin kaydettiği <.localized_link href="/guides/features/runners/cache-volumes#choose-which-branches-save">önbellek birimlerini</.localized_link> yükler. Herhangi bir dal bunları kaydedebiliyorsa, bir daldaki kod gizli anahtar içeren bir derlemede son bulabilir. Yalnızca varsayılan dalın kaydetmesine izin verin.
- Makinenizde CLI'yi sizin oturum açma bilgilerinizle kullanan bir aracı sizin gibi görünür ve onun derlemeleri sizinkilerin aldığı gizli anahtarları alır. Aracılara, bağlı bir Amp veya Claude Code ortamı ya da bir hesap belirteci gibi kendilerine ait bir kimlik verin.
- `[remote.linux] profile` bir hesap imajı kullanan bir Linux derlemesi, o imajdakini çalıştırır. İmajı veya profili değiştirebilen herkes, MCP sunucusuna yönetici olarak bağlı bir aracı dahil, içinde çalışan derlemelerin gizli anahtarlarına ulaşabilir.

### Erişim ve etkinlik {#secrets-access}

Yalnızca hesap yöneticileri, **Gizli anahtarları görüntüle** veya **Gizli anahtarları yönet** iznine sahip roller ve `account:secrets:read` veya `account:secrets:write` kapsamına sahip tüm projeler için hesap belirteçleri hesabın kasalarını görebilir veya değiştirebilir. Değerler bir daha asla gösterilmez ve Tuist bunları hesabınıza ait bir anahtarla şifreler.

Yalnızca oturum açmış bir kişi, panoda veya CLI ile bir gizli anahtar ekleyebilir veya bir kasa bağlayabilir. Bir ortam değişkeni bir derlemenin çalıştırdığını değiştirebileceğinden, bir tane ekleyebilen bir aracı veya sızdırılmış bir belirteç, derlemenin diğer gizli anahtarlarını da okuyabilir. Hesap belirteçleri ve MCP istemcileri, mevcut gizli anahtarların değerlerini değiştirebilir, örneğin bunları döndürebilir, bağlantılarını kesebilir veya silebilir.

Bir kasa tüm projelere bağlıysa, onu bir projeden ayırmak reddedilir veya o projenin derlemelerinin onun gizli anahtarlarını almaya devam etmesine neden olur. Onu `--all-projects` ile ayırın, ardından ona ihtiyaç duyan projeleri bağlayın.

**Ayarlar > Kasalar** ayrıca her kasayı kimin değiştirdiğinin, hangi işlerin onun gizli anahtarlarını aldığının ve hangilerinin reddedildiğinin bir günlüğünü tutar. Tuist, iş gizli anahtarı almadan önce bir teslimat kaydeder. Bir kasa veya gizli anahtar silindiğinde günlük kalır ve ayrıca `tuist secret events` (betikler için `--json` ekleyin), `GET /api/accounts/{account_handle}/vault-events` ve MCP sunucusundan da kullanılabilir.

Gizli anahtar almış bir işin terminalini veya ekranını açmak, gizli anahtarları değiştirme izni gerektirir çünkü işte bulunan herkes onları okuyabilir.
