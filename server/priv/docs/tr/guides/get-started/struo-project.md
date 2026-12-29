---
{
  "title": "Struo projesi",
  "titleTemplate": ":title · Başlarken · Kılavuzlar · Tuist",
  "description": "Paylaşımlı önbellek, canlı derleme ve test içgörüleri, test parçalama ve uygulama önizlemeleri için Struo'yu Tuist'e bağlayın."
}
---
# Struo projesi {#struo-project}

<a id="once-project"></a>

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/struo-project
```

:::

[Struo](https://struo.run/?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) Önbelleğe alınabilir betikleri ve derleme grafiklerini çalıştırır. Makineler arasında önbelleğe alınmış işleri paylaşmak, çalıştırmaları canlı olarak takip etmek ve ekibinizin denemesi için uygulamalar yayınlamak için onu Tuist'e bağlayın. Mevcut proje kaynaklarınızı ve derleme tanımlarınızı koruyun; entegrasyon `struo.star` dosyasında, deponuzun kök dizininde yer alır.

## Gereksinimler

- [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) veya daha yeni bir sürümün kurulu olması ve bir çalışma alanı veya önbelleklenebilir bir komut dosyası gerekir. Şu kılavuzu izleyin: [kurulum kılavuzu](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started), veya mise ile sabitleyin:

  ```bash
  mise use -g github:tuist/struo@4.4.0
  ```

- Bir Tuist hesabı. Struo entegrasyonu için Tuist CLI gerekli değildir.

## struo.toml dosyasından yükseltme {#upgrading-from-struo-toml}

Struo 4.4.0, `struo.toml` dosyasının yerini deponun kök dizinindeki tek bir `struo.star` dosyasıyla değiştirdi. Uyarı vermeden `struo.toml` dosyalarını yok sayar, bu nedenle hala bu dosyalara sahip olan bir proje güncellendiğinde Tuist bağlantısını kaybeder. Güncelleme yapmadan önce, her `struo.toml` dosyasındaki ayarları ve hedefleri kök dizindeki `struo.star` dosyasına taşıyın. Bkz. [Tüm depo için tek bir struo.star](https://struo.run/changelog/2026-12-24-one-struo-star?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) alt klasörlerde hedeflerin nasıl tanımlanacağını görmek için.

## Once'dan Yükseltme {#upgrading-from-once}

Struo, Once'ın yeni adıdır. `once.toml` dosyalarınızdaki ayarları ve hedefleri deponun kök dizinindeki tek bir `struo.star` dosyasına taşıyın, mise pinlerini `github:tuist/once` yerine `github:tuist/struo` olarak güncelleyin ve `once` komutlarını `struo` ile değiştirin. Betik başlıklarını `# once` yerine `# struo` olarak ve shebang'leri `#!/usr/bin/env -S struo exec -- bash` olarak güncelleyin. `ONCE_*` ortam değişkenlerini `STRUO_CACHE_PROVIDER` gibi `STRUO_*` olarak yeniden adlandırın; Tuist kimlik bilgileri hala `TUIST_TOKEN` kullanır..

Yoksayma dosyalarındaki `.once/` girdilerini `.struo/` olarak değiştirin. Çıktılar artık `.struo/out/` altında bulunur ve paylaşımlı yerel içerik önbelleği `$XDG_CACHE_HOME/struo/cas` (varsayılan olarak `~/.cache/struo/cas`) kullanır. Önbellek anahtarları ve yerel depolama yeni adı kullandığından, eski önbellek girdilerini taşımak yerine yükseltme sonrası boş bir yerel önbellekle karşılaşmayı bekleyin. `struo auth login --provider tuist` komutuyla tekrar oturum açın.

Yeniden adlandırma Tuist'in uyumluluk uç noktalarını değiştirmez: canlı raporlama hala `once.events.v1` kullanır ve mevcut `/api/.../once` rotaları desteklenmeye devam eder. Şu kılavuza bakın: [yukarı akış yeniden adlandırma kılavuzu](https://struo.run/changelog/2026-11-18-once-is-now-struo?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started).

## Projeyi bağlama {#connect-the-project}

Ajan odaklı bir kurulum için <.localized_link href="/guides/get-started#account-and-project">MCP hesap ve proje oluşturma</.localized_link> adımlarını `build_system: "once"` (Struo'nun uyumluluk değeri) ile izleyin, ardından aşağıdaki manuel sağlayıcı bağlamasını kullanın. Yetkili bir `TUIST_TOKEN` veya Struo'nun desteklediği başsız OIDC kimlik doğrulamasını sağlayın. MCP kimlik doğrulaması Struo'da oturum açmaz; derleme kimlik bilgileri zaten mevcutsa tarayıcı veya Tuist CLI gerekmez.

Bunun yerine etkileşimli bir kurulum için depo kök dizininden şu komutu çalıştırın:

```bash
struo connect --provider tuist --create
```

Struo gerektiğinde sizin adınıza oturum açar, kişisel hesabınızın altında bir Tuist projesi oluşturur ve sağlayıcı bağlamasını `struo.star` dosyasına yazar. Bkz. [Bir proje bağlama](https://struo.run/docs/guide/infrastructure/connect?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-get-started) farklı bir hesap veya mevcut bir proje seçmek için.

Mevcut bir Tuist projesi için sağlayıcıyı ve önbellek bağlamasını kendiniz yapılandırın:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    # url = "https://your-tuist-server.example.com",
)

use_infrastructure(cache = {"provider": "tuist"})
```

`acme` ve `app` değerlerini kendi hesap ve proje tanıtıcılarınızla değiştirin. Yetkili derleme kimlik bilgileri sağlanmışsa komutlarınızı doğrudan çalıştırın; aksi takdirde etkileşimli olarak kimlik doğrulaması yapın:

```bash
struo auth login --provider tuist
```

`struo.star` dosyasını commit'leyin, böylece ekip arkadaşlarınız ve CI kimlik bilgilerinizi değil, hedefi paylaşır. Her geliştirici kendi makinesinde oturum açar.

## Paylaşımlı önbellek

Yerel bir önbellek yalnızca onu dolduran makineye yardımcı olur. Tuist yapılandırıldığında, Struo aynı işi tekrar çalıştırmak yerine başka bir geliştirici veya CI tarafından üretilen eşleşen sonuçları geri yükleyebilir.

Önbelleklenebilir komut dosyanızı veya bir grafik hedefini her zamanki gibi çalıştırın:

```bash
struo build MyApplication
```

Açın **Struo Önbelleği** panosunda uzak önbellek etkinliğini incelemek için. Kurulum ve makineler arası yeniden kullanım kontrolü için <.localized_link href="/guides/features/cache/struo">Struo önbelleği</.localized_link> kılavuzuna bakın.

## Derleme içgörüleri

Struo, bir çalıştırma başladığında bir pano bağlantısı yazdırır. Çalıştırma ilerlerken grafiği, eylem durumunu ve önbellek kararlarını takip etmek için bu bağlantıyı açın. Yerel ve CI performansını karşılaştırmak ve başarısız eylemleri incelemek için **Derlemeler** sekmesini kullanın. Tam işlem çıktısı için CI günlüklerini saklayın; ham eylem günlüğü alımı şu anda kullanılamamaktadır.

Nelerin kaydedildiği ve kodlama ajanları veya Grafana üzerinden bunlara nasıl erişileceği hakkında bilgi için <.localized_link href="/guides/features/build-insights/struo">Struo derleme içgörüleri</.localized_link> kılavuzuna bakın.

## Test içgörüleri ve parçalama

Struo test hedeflerinizi çalıştırın:

```bash
struo test
```

Açın **Testler** raporlanan test setlerini, senaryoları, süreleri ve başarısızlıkları incelemek için. Sonuçlar, test hedefinin raporlama yeteneklerine bağlıdır; bir test sürecini çalıştıran eylem, otomatik olarak senaryo bazlı bir test raporu değildir.

Test seti tek bir makinenin kapasitesini aştığında, barındırılan bir parçalama planı oluşturun ve partileri CI çalışanları arasında dağıtın. <.localized_link href="/guides/features/test-insights/struo">Struo test içgörüleri</.localized_link> ve <.localized_link href="/guides/features/test-sharding/struo">Struo test parçalama</.localized_link> sayfalarına bakın..

## Önizlemeler ve paket boyutu

Desteklenen Android, Apple simülatör ve macOS uygulamalarını yayınlamak için aynı sağlayıcıya bir artifact bağlaması ekleyin. Struo tek bir `use_infrastructure` çağrısını kabul eder, bu nedenle mevcut çağrıya `artifacts` ekleyin:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo artifact publish MyApplication --track review
```

Döndürülen bağlantı projenizin önizlemelerini açar; işleme biraz zaman alabilir. İmzalama gereksinimleri ve derlemelerden sonra isteğe bağlı yayınlama için <.localized_link href="/guides/features/previews/struo">Struo önizlemeleri</.localized_link> sayfasına bakın.

Paket boyutunu izlemek için derlenmiş bir `.app` üzerinde Tuist CLI'ı ayrı olarak kullanın, `.ipa`, `.xcarchive`, `.apk` veya `.aab`. <.localized_link href="/guides/features/bundle-insights">Apple veya Android paket içgörüleri kılavuzunu</.localized_link> izleyin; bir Struo yapıtını yayınlamak otomatik olarak bir paket boyutu raporu yüklemez.

## Sürekli entegrasyon

Proje işlemleri için yetkilendirilmiş bir hesap belirtecini `TUIST_TOKEN` değişkeninde kullanın veya desteklenen bir CI sağlayıcısının OpenID Connect kimliği ile kimlik doğrulaması yapın:

```bash
struo auth login --provider tuist --no-browser
struo build MyApplication
struo test
```

GitHub Actions'ta, iş için `id-token: write` ve `contents: read` yetkilerini verin. Örnek için <.localized_link href="/guides/integrations/continuous-integration#struo">Sürekli entegrasyonda Struo</.localized_link> sayfasını izleyin. Kişisel geliştirici oturum açma bilgileri bir CI kimlik bilgisi değildir.

## Uzak yürütme

Uzak yürütme etkinleştirilmiş hesaplar, Tuist'in Linux çalışanlarında uygun grafik komut eylemlerini de çalıştırabilir. Bu, önbelleğe alınmış sonuçları paylaşmaktan ve tüm bir CI iş akışını çalıştırmaktan ayrıdır. Çalışan gereksinimleri ve kurulumu için <.localized_link href="/guides/features/runners/struo">Struo uzak yürütme</.localized_link> sayfasına bakın.
