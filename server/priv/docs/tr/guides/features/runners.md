---
{
  "title": "Runner'lar",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Runner'ları, GitHub Actions, Buildkite, GitLab CI ve Bitrise için yönetilen macOS ve Linux runner'larıdır; önbellek, hesaplama kaynaklarıyla aynı konumda bulunur ve yerel makinelerinizle paylaşılır."
}
---
# Runner'lar {#runners}

Tuist Runner'ları, GitHub Actions, Buildkite, GitLab CI ve Bitrise pipeline'larınız için yönetilen macOS ve Linux runner'larıdır. İşleri CI sağlayıcınızın barındırdığı makinelerde çalıştırmak yerine, bir işi bir Tuist <.localized_link href="/guides/features/runners/profiles">profili</.localized_link>ne yönlendirirsiniz ve iş, ekibinizin zaten kullandığı <.localized_link href="/guides/features/cache">önbellek</.localized_link>le aynı konumda bulunan Tuist filosunda çalışır; kurulması gereken bir runner ajanı veya bakımını yapmanız gereken bir altyapı yoktur. Makineleri değiştirmeden önce CI faturanızı neyin oluşturduğunu hesaplamak için bkz. [CI maliyetleri](https://tuist.dev/solutions/ci-costs).

Bunları kullanmaya başlamak genellikle bir işte tek satırlık bir değişikliği gerektirir:

::: code-group

```diff [GitHub Actions]
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

```diff [Buildkite]
 steps:
   - label: "Test"
     command: tuist test
     agents:
-      queue: macos
+      queue: tuist-macos
```
<!-- -->
:::

## Linux'ta Android emülatörleri {#android-emulators}

Linux runner'ları, her profilde `/dev/kvm` üzerinden donanım hızlandırmalı sanallaştırma sağladığından, Gradle Managed Devices dahil x86_64 Android emülatörleri ek kurulum gerektirmeden çalışır. Emülatörü kurmak ve birkaç saniye içinde bir anlık görüntüden başlatmak için <.localized_link href="/guides/features/runners/android-emulators">Android emülatörleri</.localized_link> sayfasına bakın..

## Eşzamanlılık sınırları {#concurrency-limits}

Her hesabın macOS ve Linux için bağımsız vCPU ve bellek eşzamanlılık sınırları vardır. Tuist bir işi kabul etmeden önce, işin <.localized_link href="/guides/features/runners/profiles#machine-shapes">makine şeklini</.localized_link> o platformda şu anda çalışan tüm işlere karşı kontrol eder. İş, yalnızca vCPU'su ve belleği kalan kapasiteye sığdığında başlar; aksi takdirde kapasite kullanılabilir hale gelene kadar kuyrukta bekler. Bir platformdaki işler asla diğer platformun kapasitesini tüketmez.

Air hesaplarının sabit eş zamanlılık sınırları vardır: iki standart macOS işi (16 vCPU / 48 GB) ve Linux'ta 16 vCPU / 64 GB. Pro ve Enterprise hesapları altı standart macOS işi (48 vCPU / 144 GB) ve Linux'ta 64 vCPU / 128 GB ile başlar; Tuist, tekrarlayan kullanıma ve aktif çalıştırıcıların kapasitesine sığmayan yakın zamanlı kuyruk işlerine göre otomatik olarak ek pay ekler. Sınır düşükken (en fazla on iki standart macOS işi veya Linux'ta 128 vCPU / 512 GB), saatte en fazla bir kez artırılabilir; bu artış, hesabınızın son bir saatte aynı anda çalıştırdığı veya kuyruğa aldığı maksimum iş yükünü ve buna ek olarak %25 daha ek payı kapsayacak şekilde yapılır. Bu seviyenin üzerindeyse, günde en fazla bir kez ve seferde en fazla %50 oranında, bir güvenlik tavanına kadar artırılabilir; böylece ani yük artışları sınırsız eş zamanlılık sağlamaz. Otomatik ayarlamalar yalnızca sınırları artırır: mevcut tahsisler ve sözleşmesel minimum kapasite korunur. Daha yüksek bir hesap limiti, makinelerin anında kullanılabilir olacağını garanti etmez.

Runner'lar **Eşzamanlılık** bölümü, her saat için kabul edilen en yüksek vCPU ve bellek kullanımını gösterir ve her saatin başında bilinen sınır için kademeli bir çizgi içerir. Kırmızı çubuklar o geçmiş eşiğe ulaşmıştır; bunlar tek başlarına bir işin beklediğini kanıtlamaz. Bir saat içindeki bir artış, en yüksek değeri zaman aralığı başlangıç çizgisinin üzerine çıkarabilir. Mevcut sınırlar her grafiğin yanında gösterilir. Geçmiş izleme başlamadan önceki dönemlerde, varsayılan bir geçmiş değer yerine sınır çizgisi bulunmaz.

İş akışları güvenlik tavanında kuyruğa alınmaya devam ederse, [bizimle iletişime geçin](mailto:contact@tuist.dev) hesap tanıtıcınız, platformunuz ve beklenen paralel iş yükünüzle birlikte, böylece gerekli kapasiteyi inceleyebiliriz.

## Etkileşimli erişim {#interactive-access}

Bir iş talep edildiğinde veya çalışırken, runner'ında bir kabuk açabilir veya ekranını izleyebilirsiniz; örneğin başarısız olan bir derlemeyi veya takılı kalmış bir simülatörü incelemek için. Her ikisi de runner'lara bağlanabilen bir rol gerektirir; **Görüntüleyici** rolü bağlanamaz.

Tuist'in kendi başlattığı işler daha sıkı kısıtlanmıştır, tıpkı GitLab'daki korumalı dallar gibi. Bir <.localized_link href="/guides/features/workflows">Workflows</.localized_link> çalıştırmasının veya uzak derlemenin işi, yalnızca onu başlatan kişiye açılır; bu nedenle, bir belirteç veya bir insan tarafından değil de bir aracı tarafından başlatılan bir iş başka kimseye açılmaz. Varsayılan dala yapılan bir push'un başlattığı bir çalıştırmanın işi veya gizli anahtarları alan bir iş, yalnızca hesabın gizli anahtarlarını değiştirebilen birine açılır. Gizli anahtarları değiştirebilen kişiler bunların herhangi birini açabilir.

| | Panel | CLI | Platformlar |
| --- | --- | --- | --- |
| Kabuk | **Terminal** iş sayfasındaki sekmesi | `tuist runner ssh <job>` | macOS ve Linux |
| Ekran | **VNC** iş sayfasındaki sekmesi | `tuist runner vnc <job>` | macOS |

Her iki komut da bir Tuist runner iş URL'si, bir GitHub Actions iş URL'si veya bir GitHub Actions iş akışı iş kimliği alır:

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc`, Tuist sunucusu üzerinden işin ekranını `127.0.0.1` üzerinde sunar ve siz Ctrl-C ile durdurana kadar çalışmaya devam eder. VNC görüntüleyiciniz için tek kullanımlık bir parola yazdırır ve macOS'ta ekranı Ekran Paylaşımı'nda açar. Linux'ta TigerVNC veya Remmina gibi başka bir görüntüleyiciyle bağlanmak için `--no-open` ve boşta bir port yerine yerel portu seçmek için `--port` kullanın.

Erişim, iş sona erdiğinde biter. Makineyi hata ayıklama için açık tutmak istiyorsanız, incelemek istediğiniz adımdan sonra `sleep 1800` gibi bekleyen bir adım ekleyin.

## Ağ erişimi {#network-access}

İşler, genel internete giden bağlantılar açabilir. Özel adres aralıkları (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) engellenir ve runner'lar gelen hiçbir bağlantıyı kabul etmez.

| Platform | Giden portlar |
| --- | --- |
| Linux | TCP 22 (SSH), 80 (HTTP) ve 443 (HTTPS), artı DNS |
| macOS | Tüm portlar |

SSH, `git@` bağımlılıklarını, SSH alt modüllerini, dağıtım anahtarlarını ve `ssh` veya `scp` dağıtımlarını kapsar. Bir Linux iş akışının başka bir giden porta ihtiyacı varsa, [bizimle iletişime geçin](mailto:contact@tuist.dev).

<.home_cards>
  <.home_card
    title="GitHub Actions"
    details="Connect GitHub, point runs-on at a Tuist profile, and run your first job on the fleet."
    link="/guides/features/runners/ci-providers/github-actions"
/>
  <.home_card
    title="Buildkite"
    details="Connect your cluster, name a queue after a Tuist profile, and target it from a step."
    link="/guides/features/runners/ci-providers/buildkite"
/>
  <.home_card
    title="GitLab CI"
    details="Connect GitLab once and choose each job’s machine with pipeline tags."
    link="/guides/features/runners/ci-providers/gitlab-ci"
/>
  <.home_card
    title="Bitrise"
    details="Connect your workspace and run builds of your self-hosted runner pools on Tuist profiles."
    link="/guides/features/runners/ci-providers/bitrise"
/>
  <.home_card
    title="API"
    details="Run jobs from your own git forge or orchestrator with one request and follow them with webhooks."
    link="/guides/features/runners/ci-providers/api"
/>
  <.home_card
    title="Profiles"
    details="Choose a platform, size, and Xcode version with named machine profiles you reference from your jobs."
    link="/guides/features/runners/profiles"
/>
  <.home_card
    title="Images"
    details="See what's preinstalled on macOS and Linux runners: Xcode, simulators, the Metal toolchain, Docker, the Android SDK and more."
    link="/guides/features/runners/images"
/>
  <.home_card
    title="Cache volumes"
    details="Keep the Xcode, module and Gradle caches and any other directory between jobs, with a private writable copy for each run."
    link="/guides/features/runners/cache-volumes"
/>
</.home_cards>

## Struo grafik eylemleri {#struo-graph-actions}

<a id="once-graph-actions"></a>

Struo, hesapta uzaktan yürütme etkinleştirildiğinde ve sunucu uyumlu çalışan yeteneklerini duyurduğunda, Tuist'in Linux çalışanlarında uygun grafik komut eylemlerini yürütebilir. Bu, yukarıdaki CI sağlayıcı işlerinden ayrı, eylem düzeyinde bir yürütmedir. Kurulum, imaj gereksinimleri ve uyumluluk kontrolleri için <.localized_link href="/guides/features/runners/struo">Struo uzaktan yürütme</.localized_link> bölümüne bakın.

## Neden Tuist Runner'ları {#why-tuist-runners}

Çoğu CI runner sağlayıcısı, daha güçlü makineler ve kalıcı bir önbellek, genellikle CI çalıştırmalarınıza yeniden bağlanan paylaşımlı bir birim sunarak işleri hızlandırır. Bu işe yarar, ancak bir birim sadece bir disktir: önceki CI çalıştırmalarının üzerinde bıraktığı her şeyi taşır. Yalnızca en yeni yapıları derlemelerin çalıştığı yerlere yakın tutmak için çoğaltılmaz ve kodunuzun derlendiği diğer yerlere asla ulaşmaz.

Derleme artık tek bir yerde gerçekleşmiyor. Aynı kod geliştirici dizüstü bilgisayarlarında, CI ortamlarında ve giderek daha fazla kodlama ajanları ve diğer otomatik ortamlar tarafından derleniyor. Tuist Runner'ları farklıdır çünkü kullandığınız derleme sisteminden bağımsız olarak, bu ortamların halihazırda okuyup yazdığı aynı <.localized_link href="/guides/features/cache">önbelleği</.localized_link> paylaşırlar. Bir ekip arkadaşının dizüstü bilgisayarında hazırladığı, bir ajanın ürettiği veya daha önceki bir derlemenin geride bıraktığı yapılar runner'da bir isabet olur ve bunun tersi de geçerlidir. Isıtılması gereken ayrı bir CI önbelleği yoktur ve hızlandırma yalnızca CI ile sınırlı değildir.

Üstelik önbellek, aynı özel ağ üzerinde runner ile aynı konumdadır, bu sayede önbellek okuma ve yazma işlemleri genel interneti geçmek yerine dahili kalır ve işlem gücüne yakın tutulur.

Özetle:

- **Her ortamda paylaşılır.** Runner, geliştirici makineleriniz, CI ve kodlama ajanlarıyla aynı önbelleği okur ve yazar; bu sayede herhangi bir yerde yapılan iş, önbelleği her yerde hazırlar.
- **İşlem gücüyle aynı konumda.** Önbellek trafiği, genel bir giriş üzerinden değil, runner'ın yanındaki dahili ağ üzerinde kalır.
- **Snapshot'lar, runner'ların depolama alanını kullanır.** <.localized_link href="/guides/features/snapshots">Snapshot</.localized_link> görüntüleri, runner'ların kendi depolama alanına yüklenir ve oradan indirilir.
- **Tek bir sistem, sonradan eklenmiş değil.** Önbelleğe alma, <.localized_link href="/guides/features/selective-testing">seçici test</.localized_link>, <.localized_link href="/guides/features/test-sharding">test parçalama</.localized_link> ve <.localized_link href="/guides/features/build-insights">derleme içgörüleri</.localized_link> aynı proje ve hesap üzerinde çalışır, bu nedenle runner ayrı bir derleme verisi deposu değildir.
