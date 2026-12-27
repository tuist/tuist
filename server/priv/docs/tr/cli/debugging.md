---
{
  "title": "Hata Ayıklama",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Günlükler ve ağ kayıtlarını kullanarak Tuist'teki sorunlarda nasıl hata ayıklayacağınızı öğrenin."
}
---
# Hata Ayıklama {#debugging}

Tuist, komutlar beklenildiği gibi davranmadığında sorunları teşhis etmenize yardımcı olacak çeşitli araçlar sunar.

> [!WARNING]
> Oturum verileri, dosya yolları, proje adları ve istek/yanıt gövdeleri gibi hassas bilgiler içerebilir. Hassas başlıklar (Authorization gibi) sansürlenmiş olsa da, oturum verilerini başkalarıyla paylaşırken dikkatli olun.


## Oturum verileri {#session-data}

Bir komut çağrısı beklenen sonuçları vermezse, oturum verilerini inceleyerek sorunu teşhis edebilirsiniz. CLI, günlükleri [OSLog](https://developer.apple.com/documentation/os/oslog) ve dosya sistemine iletir.

Her çalıştırmada, şu konumda bir oturum dizini oluşturur: `$XDG_STATE_HOME/tuist/sessions/{uuid}/` burada `$XDG_STATE_HOME` değerini alır `~/.local/state` ortam değişkeni ayarlanmamışsa. Ayrıca `$TUIST_XDG_STATE_HOME` Tuist'e özgü bir durum dizini ayarlamak için kullanabilirsiniz; bu, şu değişkene göre önceliklidir: `$XDG_STATE_HOME`.

Her oturum dizini şunları içerir:
- **`logs.txt`** - CLI oturumundan metin günlükleri
- **`network.har`** - [HTTP Archive (HAR)](https://w3c.github.io/web-performance/specs/HAR/Overview.html) oturum sırasında yapılan tüm ağ isteklerini ve yanıtlarını içeren dosya

### HAR dosyalarını görselleştirme {#visualizing-har-files}

HAR dosyası, oturum sırasında yapılan tüm HTTP isteklerini ve yanıtlarını kaydeder; bu, sunucu iletişim sorunlarını ayıklamak için faydalıdır. HAR dosyalarını çeşitli araçlarla açabilirsiniz:

- **[Proxyman](https://proxyman.io/)**: HTTP trafiğini görüntülemek ve analiz etmek için yerel bir macOS uygulaması. HAR dosyasını Dosya > İçe Aktar menüsünden içe aktarın.
- **Tarayıcı Geliştirici Araçları**: Chrome, Firefox ve Safari, Ağ sekmelerinde HAR dosyalarını içe aktarmayı destekler.
- **[HAR Viewer](http://www.softwareishard.com/har/viewer/)**: Web tabanlı bir HAR dosyası görüntüleyicisi.

> [!TIP]
> Tuist'in dizin yapısı ve özel dizinlerin nasıl yapılandırılacağı hakkında daha fazla bilgiyi <.localized_link href="/cli/directories">Dizinler dokümantasyonu</.localized_link>.


> [!TIP]
> **Ham xcodebuild çıktısı**
>
> Çalıştıran komutlar `xcodebuild` çıktısını xcbeautify ile biçimlendirir. Biçimlendirilmemiş çıktıyı görmek için `--verbose` parametresini iletin. Bkz. <.localized_link href="/guides/integrations/continuous-integration#xcodebuild-output-formatting">xcodebuild çıktı biçimlendirme</.localized_link>.

Varsayılan olarak, CLI, yürütme beklenmedik bir şekilde sonlandığında oturum yolunu çıktılar. Eğer çıktılamazsa, oturum verilerini yukarıda belirtilen yolda (yani en son oturum dizininde) bulabilirsiniz.

5 günden eski oturum dizinleri otomatik olarak temizlenir. Tuist ayrıca varsayılan olarak en fazla 50 etkin olmayan oturum dizinini saklar ve o anda çalışan Tuist süreçlerine ait oturumları korur. Aynı durum diziniyle birçok Tuist komutu çalıştıran CI ortamlarında, etkin olmayan oturum üst sınırını şu parametreyle yükseltebilirsiniz: `TUIST_SESSION_MAX_SESSIONS`, örneğin `TUIST_SESSION_MAX_SESSIONS=200`. Geçersiz değerler, sıfır ve negatif değerler yok sayılır ve Tuist varsayılan 50 değerine geri döner.

### Sürekli entegrasyon {#diagnose-issues-using-logs-ci}

Geçici ortamların kullanıldığı CI sistemlerinde, CI hattınızı Tuist oturum verilerini dışa aktaracak şekilde yapılandırmak isteyebilirsiniz.
Yapı çıktılarını dışa aktarmak CI servislerinde yaygın bir özelliktir ve yapılandırma kullandığınız servise göre değişir.
Örneğin, GitHub Actions'ta `actions/upload-artifact` aksiyonunu kullanarak oturum verilerini bir artefakt olarak yükleyebilirsiniz:

```yaml
name: Node CI

on: [push]

env:
  TUIST_XDG_STATE_HOME: /tmp

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4
      # ... other steps
      - run: tuist generate
      # ... do something with the project
      - name: Export Tuist session data
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-sessions
          path: /tmp/tuist/sessions/
```

### Xcode önbelleğinde hata ayıklama {#cache-daemon-debugging}

Xcode önbellek sorunlarını ayıklamak için `TUIST_CAS_LOG` hem çalıştırırken `tuist setup cache` hem de derlerken bir dosya yoluna ayarlayın. Tuist, o dosyaya önbellek istatistiklerini ve hataları ekler:

```bash
export TUIST_CAS_LOG=$HOME/.local/state/tuist/cas.log
tuist setup cache
xcodebuild build -scheme YourScheme
```

CI ortamlarında Tuist, bu günlüğü `~/.local/state/tuist/cas.log` herhangi bir yapılandırma olmadan yazar.

Xcode önbelleği, Tuist önbelleğine post-kuantum anahtar değişimi (X25519MLKEM768) ile bağlanır; bu, ilk TLS mesajını yaklaşık 1,5 KB yapar. Ağınızdaki bir güvenlik duvarı veya proxy bu mesajı düşürürse ve önbellek bağlanamazsa, onu kapatın ve `tuist setup cache` komutunu tekrar çalıştırın:

```bash
export TUIST_CAS_CLASSICAL_KEY_EXCHANGE=1
tuist setup cache
```

Değişkenin ayarını kaldırın ve `tuist setup cache` komutunu tekrar çalıştırarak yeniden etkinleştirin.

## Ağ zaman aşımlarını ve yeniden denemeleri ayarlama {#tuning-network-timeouts}

Tuist'in [Hiper Metin Aktarım Protokolü (HTTP)](https://developer.mozilla.org/en-US/docs/Web/HTTP) trafiği, sunucu çağrıları, kayıt defteri, önizlemeler ve önbellek yapı transferleri dahil olmak üzere, paylaşılan bir `URLSession` makul varsayılan değerlere sahip yapıdan geçer. Yavaş veya yoğun ağ yollarında (örneğin, kurumsal bir proxy üzerinden nesne depolamaya erişen kendi barındırılan bir kurulum), tek bir istek zaman aşımına uğrayabilir ve tamamlanmadan önce kaynak zaman aşımına takılabilir. Özellikle önbellek indirmelerinde, zaman aşımına uğramak Tuist'in modülü kaynaktan derlemeye geri dönmesine neden olur; bu, önbelleğe alınmış ikili dosya için biraz daha beklemekten çok daha maliyetlidir. Temel ayarları ortam değişkenleri aracılığıyla yapabilirsiniz; değişkenler ayarlanmadığında veya geçersiz bir değere ayarlandığında varsayılan değerler uygulanır:

```bash
# Maximum time (in seconds) a single resource transfer can take before it's cancelled
# (default: 90, or 600 for whole-file transfers such as test-product shard artifacts)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE=600

# Maximum time (in seconds) to wait for new data on an existing request (default: 120)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST=300

# Maximum number of simultaneous connections per host (default: 20)
export TUIST_HTTP_MAXIMUM_CONNECTIONS_PER_HOST=40

# Maximum retries after the initial attempt (default: 3, maximum: 10)
export TUIST_HTTP_MAXIMUM_RETRY_COUNT=1

# Initial exponential backoff delay in milliseconds (default: 100, maximum: 30000)
export TUIST_HTTP_RETRY_BASE_DELAY_IN_MILLISECONDS=250
```

Kaynak zaman aşımı, tüm aktarım için bir duvar saati sınırıdır, bir takılma koruması değildir; bu nedenle taşıdığınız en büyük yapı için yeterince büyük olmalıdır. Bir parçanın indirdiği test ürünleri gibi tüm dosya aktarımları bu nedenle 90 saniye yerine varsayılan olarak 10 dakika olarak ayarlanır ve takılı kalan bir aktarım yine de `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST` yeni veri olmadan başarısız olur. Bu aktarımlar `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` değerini yalnızca üst sınırlarını yükseltmek için okur, asla 10 dakikanın altına düşürmek için okumaz; böylece önbellek isteklerinin hızlı başarısız olmasını sağlamak için seçilen bir değer, bir parçanın test ürünlerini indirmesini de iptal etmez. Değerini yükseltmek `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` zaman aşımına uğramak yerine kurtarılabilir ancak yavaş bir indirmenin tamamlanmasına olanak tanır. Önbellek indirmeleri için bu, kaynaktan derlemeye geri dönmek yerine bir önbellek isabeti elde etmek anlamına gelir; bu nedenle bunu bilinçli bir şekilde yükseltin: yavaş bir önbellek indirmesini canlı tutan aynı değer, kaynaktan derlemeye geri dönüşü de geciktirir. Değerini düşürmek `TUIST_HTTP_MAXIMUM_RETRY_COUNT` daha uzun bir zaman aşımının, birden fazla deneme boyunca en kötü durum bekleme süresini katlamasını engelleyebilir. Yeniden deneme gecikmeleri her başarısızlıktan sonra iki katına çıkar, rastgele gecikme (jitter) içeren en fazla bir temel gecikme barındırır ve hiçbir zaman 30 saniyeyi aşmaz.

## Özel bir CA sertifikasına güvenme {#trusting-a-custom-ca-certificate}

Varsayılan olarak Tuist, TLS sertifikalarını işletim sisteminin kök deposuna karşı doğrular. Özel bir sertifika yetkilisi kullanan kendi sunucunuzda barındırdığınız bir Tuist veya Kura sunucusu çalıştırdığınızda, Tuist'in bu CA'ye de güvenmesi gerekir. Kök sertifikayı Sistem anahtar zincirine yüklemek (ve SSL için güvenilen olarak işaretlemek) standart yaklaşımdır, ancak bu genellikle grafik arayüz oturumu veya güven bayrağını ayarlamak için mobil cihaz yönetimi (MDM) bulunmayan başsız CI ana bilgisayarlarında pratik değildir.

Bu durumlarda Tuist'i doğrudan bir CA sertifika demetine yönlendirebilirsiniz. Demet PEM (bir veya daha fazla birleştirilmiş `-----BEGIN CERTIFICATE-----` bloğu) veya tek bir DER dosyası olabilir. Sistem kök deposu bununla birlikte güvenilmeye devam eder, böylece genel sertifikalar normal şekilde doğrulanmaya devam eder ve sertifika değerlendirmesi hiçbir zaman atlanmaz.

```bash
# Path to a PEM/DER CA bundle to trust on top of the system root store (default: unset)
export TUIST_CA_CERTIFICATE=/etc/ssl/certs/self-hosted-ca.pem
```

Bunu ayrıca <.localized_link href="/references/tuist-toml">yapılandırma dosyası</.localized_link>:

```toml
[network]
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"
```

The `TUIST_CA_CERTIFICATE` ortam değişkeni yapılandırma dosyasına göre önceliklidir; bu da onu, commit edilmiş manifestoyu değiştirmeden bir CI sırrı olarak sağlamayı kolaylaştırır.
