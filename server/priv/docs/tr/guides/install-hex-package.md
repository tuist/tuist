---
{
  "title": "Hex paketini yükle",
  "titleTemplate": ":title · Kılavuzlar · Tuist",
  "description": "Tuist'in Hex paketini Elixir projenize nasıl yükleyeceğinizi ve yapılandıracağınızı öğrenin."
}
---
# Hex paketini yükle {#install-the-hex-package}

Tuist bir [Hex](https://hex.pm/packages/tuist_ex) paketi olan `tuist_ex` ile Elixir projenize entegre olarak <.localized_link href="/guides/features/build-insights/elixir">derleme içgörüleri</.localized_link> ve <.localized_link href="/guides/features/test-insights/elixir">test içgörüleri</.localized_link> gibi özellikleri etkinleştirir. Bu kılavuz, paketi yüklemenize ve yapılandırmanıza adım adım rehberlik eder.

Paket Elixir 1.18 veya sonraki bir sürümünü gerektirir. Tuist komut satırı arayüzüne ihtiyaç duymaz.

## 1. Projeyi oluştur {#create-the-project}

MCP üzerinden projeyi oluşturun veya yeniden kullanın: `list_accounts` yetkili bir hesap seçer, `create_organization` gerektiğinde bir ekip hesabı oluşturur ve `create_project` ile `account_handle`, `project_handle` ve `build_system: "mix"` projeyi oluşturur. Oluşturmadan önce `list_projects` ile kontrol edin ve sonucu `get_project` ile doğrulayın. MCP kimlik doğrulaması ve izinleri için <.localized_link href="/guides/get-started#account-and-project">hesap ve proje kurulumu</.localized_link> kılavuzunu izleyin. Tuist CLI'ya gerek yoktur. Pano alternatif bir seçenektir. `account/project` biçimindeki tanıtıcı, Mix projenizi buna bağlar.

## 2. Paketi ekle {#add-the-package}

`tuist_ex` paketini `mix.exs` dosyasındaki bağımlılıklara ekleyin:

<!-- @snippet: ./_tuist-ex-dependency -->

Ardından paketi çekin:

```bash
mix deps.get
```

`runtime: false` Tuist'i çalışan uygulamanızın dışında tutar. Önbelleğe almayı, derleme içgörülerini ve test içgörülerini birlikte yapılandırmak için <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Elixir ile başlayın</.localized_link> kılavuzuna devam edin. Aşağıdaki bölümler kimlik doğrulama ve yapılandırma ayrıntılarını kapsar.

## 3. Ekibinizi ve sürekli tümleşimi doğrulayın {#authenticate}

Her ekip üyesi, makinelerinde Tuist özelliklerine erişmek için aşağıdakini çalıştırır:

```bash
mix tuist.login
```

Yetkili bir `TUIST_TOKEN` veya desteklenen bir OpenID Connect kimliği zaten sağlanmışsa, oturum açma komutuna gerek yoktur: derleme ve test otomatik olarak kimlik doğrulaması yapar. Tuist MCP bağlantısı, yerel Mix görevlerine kimlik bilgisi sağlamaz.

Kısa bir oturum açma kodu yazdırır, kodu gireceğiniz bir tarayıcı açar ve yetkilendirmenizi bekler. Tarayıcı olmadan oturum açmak için kimlik bilgilerinizi iletin:

```bash
mix tuist.login --email person@example.com --password secret
```

Kendiniz barındırdığınız veya yerel bir Tuist sunucusu kullandığınızda, temel URL'sini `mix.exs` içinde ayarlayın veya `--url` ile iletin:

```bash
mix tuist.login --url http://localhost:8080
```

Ana bilgisayar adının yazımını tutarlı tutun. Örneğin, `localhost` için saklanan bir oturum, `127.0.0.1` için saklanandan ayrıdır..

GitHub Actions ve CircleCI'de ve Bitrise'ta bir <.localized_link href="/guides/server/authentication#bitrise">güven politikası</.localized_link> ve `TUIST_OIDC_ACCOUNT` ile sürekli entegrasyonda bir giriş adımına gerek yoktur. Bir görev ilk kez rapor gönderdiğinde, sağlayıcının OpenID Connect belirtecini bir Tuist belirteciyle değiştirir. GitHub Actions ve CircleCI'de <.localized_link href="/guides/integrations/gitforge/github">GitHub deponuzu</.localized_link> Tuist projenize bağlayın ve GitHub Actions'ta işe `id-token: write` iznini verin:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix test
```

Fly.io Machines gibi başka bir OpenID Connect kimlik sağlayıcısı ile iş yükü kimliği güven ilkesini **İş yükü kimlikleri** bölümünde, hesabınızın **Ayarlar → Kimlik Doğrulama** sayfasında yapılandırın; bu, sürekli tümleşime söz konusu hesaba ait tüm mevcut ve gelecekteki projelere erişim izni verir. Projeye sahip olan Tuist hesabı için `TUIST_OIDC_ACCOUNT` değişkenini ayarlayın ve ilkenin hedef kitlesine sahip yeni oluşturulmuş bir kimlik belirtecini `TUIST_OIDC_TOKEN` üzerinden sağlayın. Tümleşim, kullanılabilir bir hesap belirteci veya geçerli bir saklanmış oturum olmadığında bunu otomatik olarak değiştirir; `mix tuist.login` de bunu CI dışında kabul eder. Otomatik değiştirmeler, süresi dolmamış bir oturumu yalnızca aynı sunucu, hesap ve sağlanan kimlik belirteci için yeniden kullanır. Bu kimliği değiştirmek yeni bir değiştirme tetikler ve boş sağlanan kimlik, önceki bir oturumu yeniden kullanmak yerine başarısız olur. Tuist oturumları yenileme belirteçleri olmadan bir saat sürer, bu nedenle daha uzun süren iş yükleri için oturumun süresi dolmadan önce yeni bir kimlik belirteci oluşturun ve `mix tuist.login` komutunu yeniden çalıştırın. <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">iş yükü kimliği kurulumu</.localized_link> ve <.localized_link href="/guides/server/authentication#flyio-machines">Fly.io örneği</.localized_link> kılavuzlarını izleyin..

Çatal depolardan gelen çekme istekleri OpenID Connect belirteci almaz, bu nedenle çalıştırmaları raporlanmaz ve her zamanki gibi başarılı veya başarısız olurlar. Diğer sağlayıcılarda, `TUIST_TOKEN` ortam değişkenini bir hesap belirtecine ayarlayın. Bir tane oluşturmak için <.localized_link href="/guides/server/authentication#continuous-integration">sürekli tümleşim kimlik doğrulama kılavuzunu</.localized_link> izleyin.

## 4. `mix test` ve `mix compile` kullanmaya devam edin {#aliases}

<.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Paylaşılan kurulum</.localized_link>, derleme ve test takma adlarını sizin için yükler. `mix test test/my_app_test.exs:12 --trace` çalıştırmayı aynı çıktı ve çıkış koduyla raporlar ve derleme tümleşimi `mix test` veya `mix phx.server` tarafından tetiklenen derlemeleri kapsar. Yapılacak bir şey bulamayan bir derleme raporlanmaz.

Görevler, kendi adlarıyla çağırdığınızda da çalışır. Mix, bu şekilde yazılan bir görevi `dev` ortamında başlatır, bu nedenle görevin test ortamı için ikinci bir işlemde yeniden başlaması gerekir. Bunu atlamak için görevleri tercih edilen ortamlara ekleyin:

```elixir
def cli do
  [preferred_envs: ["tuist.test": :test, "tuist.test.build": :test]]
end
```

## Yapılandırma referansı {#configuration-reference}

`mix.exs` dosyasının proje seçeneklerinde `tuist` altında aşağıdaki seçenekler bulunur:

| Seçenek | Tür | Varsayılan | Açıklama |
| --- | --- | --- | --- |
| `project` | `String` | yok (gerekli) | `account/project` formatındaki proje tanımlayıcısı. |
| `url` | `String` | `"https://tuist.dev"` | Tuist sunucusunun temel URL'si. |
| `cache` | `boolean` veya anahtar sözcük listesi | devre dışı | Kurulum, bağımlılık önbelleğe almayı etkinleştirir. Hariç tutmalar ve ek girdiler için <.localized_link href="/guides/features/cache/elixir">Elixir önbelleği</.localized_link> sayfasına bakın. |
| `test_retries` | `integer` | `0` | Başarısız olan testlerin kaç kez yeniden deneneceği; <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">test yeniden denemeleri</.localized_link> sayfasına bakın.. |
| `tags` | `String` listesi | `[]` | Her derlemeye eklenecek etiketler; <.localized_link href="/guides/features/build-insights/elixir#custom-metadata">özel meta veriler</.localized_link> sayfasına bakın.. |
| `values` | map | `%{}` | Her derlemeye eklenecek anahtar-değer verileri. |

Ortam değişkenleri, `mix.exs` içindeki değerlere göre önceliklidir.:

| Değişken | Açıklama |
| --- | --- |
| `TUIST_PROJECT` | `account/project` formatındaki proje tanımlayıcısı. |
| `TUIST_URL` | Tuist sunucusunun temel URL'si. |
| `TUIST_TOKEN` | Kayıtlı oturum açma bilgileri yerine kullanılacak kimlik doğrulama belirteci. |
| `TUIST_OIDC_TOKEN` | Tuist belirteciyle değiştirilmek üzere yeni oluşturulmuş bir OpenID Connect kimlik belirteci. GitHub Actions için hedefi `tuist` olmalı veya diğer sağlayıcılar için hesabın iş yükü kimliğiyle eşleşmelidir. `mix tuist.login` tarafından kullanılır veya bir hesap belirteci ya da geçerli bir kayıtlı oturum bulunmadığında alternatif olarak kullanılır. |
| `TUIST_OIDC_ACCOUNT` | Projeye sahip olan Tuist hesabı tanıtıcısı. Bir hesap iş yükü kimliği aracılığıyla bir belirteci değiştirirken gereklidir. Mevcut iş yükü kimlikleri arasında seçim yapar ve tek başına erişim izni vermez. |
| `TUIST_TEST_RETRIES` | Başarısız olan testlerin kaç kez yeniden deneneceği. |
| `TUIST_TAGS` | Derlemeye eklenecek virgülle ayrılmış etiketler. |
| `TUIST_VALUES` | Derlemeye eklenecek virgülle ayrılmış `key=value` çiftleri. |
| `TUIST_DEBUG` | Bir raporun neden gönderilemediğini yazdırmak için `1` olarak ayarlayın. |

Raporlama, `mix test` veya `mix compile` komutlarının çıkış kodunu hiçbir zaman değiştirmez. Bir rapor gönderilemezse, `TUIST_DEBUG=1` ayarlanmadığı sürece görev hiçbir çıktı vermez.

## Sonraki adımlar {#next-steps}

Paket kurulduktan ve yapılandırıldıktan sonra şunları kullanabilirsiniz:

- Derlenmiş bağımlılıkları yerel olarak ve CI derlemeleri arasında yeniden kullanmak için <.localized_link href="/guides/features/cache/elixir">Bağımlılık önbelleğe alma</.localized_link>.
- Derleme sürelerini, uyarıları ve derlemelerinizi neyin yavaşlattığını takip etmek için <.localized_link href="/guides/features/build-insights/elixir">Derleme içgörüleri</.localized_link>.
- Test performansını her bir teste kadar takip etmek için <.localized_link href="/guides/features/test-insights/elixir">Test içgörüleri</.localized_link>.
- Aralıklı olarak başarısız olan testleri tespit etmek ve takip etmek için <.localized_link href="/guides/features/test-insights/flaky-tests/elixir">Kararsız testler</.localized_link>.
- Testlerinizi sürekli entegrasyon çalıştırıcıları arasında bölmek için <.localized_link href="/guides/features/test-sharding/elixir">Test parçalama</.localized_link>.
