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

Ajanlar uzak derlemeleri sizinle aynı şekilde, `tuist xcodebuild --remote` veya `tuist gradle --remote` ile başlatır. Bir derlemeyi başlatmak için hesap yöneticisi veya `account:remote_builds:write` kapsamı gerekir. Bu kapsam, çalıştırıcı profillerini, gizli bilgileri veya birimleri yönetmeden hesabın uzak derlemelerini başlatır, takip eder ve iptal eder; yalnızca bazı projelerle sınırlı bir belirteç ise yalnızca bu projelerin derlemelerini takip edip iptal edebilir. Başlattığı derlemeler hesabın [derleme sırları](#secrets). <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link> ve <.localized_link href="/guides/server/authentication#claude-code-sessions">Claude Code oturumları</.localized_link> hesaba bağlı ortamlar oturum açtıklarında bunu alırlar, bu nedenle sizin belirtecinize ihtiyaç duymazlar.

Diğer araçlar CLI'ın kullandığı aynı uç noktaları kullanabilir: `createRemoteBuild` bir derlemeyi kuyruğa alır ve `getRemoteBuild` işini ve Preview'ını döndürür. Şuraya bakın: [API referansı](https://tuist.dev/api/docs).

<.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusu</.localized_link>'nun `start_remote_build` aracı, projenin bağlı deposuna zaten push edilmiş bir commit'i derler veya test eder; commit edilmemiş değişiklikleri gönderemez. Bağlı Amp orb'larındaki ve Claude Code oturumlarındaki ajanlar bunu kendi kimlik token'ları ile çağırabilir. Derlemeyi `get_runner_job` ve `list_runner_job_logs` ile takip edin. Bu şekilde başlatılan bir Gradle derlemesi, APK'sını en yeni Tuist sürümüyle paylaşır.

## Derleme sırları {#secrets}

Özel bağımlılıklar, özel bir paket deposu için bir belirteç gibi kimlik bilgilerine ihtiyaç duyar. Bunları hesabın derleme gizli bilgileri olarak saklayın; uzak derlemeler bunları ortam değişkenleri olarak alır:

```bash
tuist runner secret set GITHUB_TOKEN          # prompts for the value without echoing it
printf %s "$TOKEN" | tuist runner secret set GITHUB_TOKEN
tuist runner secret list                      # names only; values never leave Tuist
tuist runner secret delete GITHUB_TOKEN
```

Bir derleme, sırları ancak bunları yönetme yetkisine sahip olan biri başlattığında alır: bu bir hesap yöneticisi veya `account:runners:write` kapsamına ve tüm projelere erişimi olan bir belirteç olabilir. Sırlar tüm hesaba ait olduğundan, yalnızca belirli projelerle sınırlı bir belirteç bu sırları asla alamaz. Bir derleme, kendisini başlatan kişinin gönderdiği betikleri çalıştırır; bu nedenle sırlarla birlikte bir derlemeyi başlatabilecek herkes bu sırları okuyabilir. Amp orb'ları ve Claude Code oturumları da dahil olmak üzere, aracıların `account:remote_builds:write` yetkisiyle başlattığı derlemeler sırlar olmadan çalışır. Hesap herkese açık olduğunda bile, sır adlarını yalnızca hesabın üyeleri listeleyebilir.

Gizli değerler işin logunda maskelenir. Bir isim bir harf veya alt çizgi ile başlar, yalnızca harf, rakam ve alt çizgi içerir ve Tuist'in kendisinin ayarladığı `TUIST_` ile başlayamaz. Bir değer 32 KB'a kadar tutabilir ve bir hesap 100'e kadar sır tutabilir.
