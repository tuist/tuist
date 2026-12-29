---
{
  "title": "Elixir projesi",
  "titleTemplate": ":title · Başlangıç · Kılavuzlar · Tuist",
  "description": "Elixir bağımlılık önbellekleme, derleme ve test içgörüleri, kararsız test algılama ve isteğe bağlı test parçalama için Tuist'i bir kez kurun."
}
---
# Elixir projesi {#elixir-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/elixir-project
```

:::

Tuist'i bir kez kurun, ardından `mix compile` ve `mix test` kullanmaya devam edin. `tuist_ex` Hex paketi desteklenen bağımlılıkları önbelleğe alır ve derlemeleri ile test çalışmalarını panonuza bildirir.

## Ön koşullar

- Elixir 1.18 veya üzeri sürümde, Mix ile oluşturulmuş bir Elixir projesi.
- Bir Tuist hesabı.

## Tuist'i kurma {#set-up-tuist}

Kullanıcı olarak `https://tuist.dev/mcp` adresindeki <.localized_link href="/guides/features/agentic-coding/mcp#configuration">Tuist MCP uç noktasına</.localized_link> bağlanın. `list_accounts` komutunu çağırın ve `can_create_projects: true` olan istenen hesabı seçin; yeni bir ekip hesabı gerekiyorsa, kararlaştırılan `handle` ile `create_organization` komutunu çağırın. Mevcut bir projeyi yeniden kullanmak için `list_projects` veya `account_handle` ile `create_project` komutunu çağırın, `project_handle` ve `build_system: "mix"` parametrelerini ekleyin, ardından `get_project` ile onaylayın. Ne hesap/proje oluşturma ne de Mix entegrasyonu Tuist CLI gerektirir. Pano alternatif olarak kullanılabilir.

MCP kurulumu kullanıcı kimlik doğrulaması ve proje oluşturma izni gerektirir; salt okunur bir çalışma alanı kimliği veya derleme/CI belirteci yeterli değildir. <.localized_link href="/guides/get-started#account-and-project">Hesap kurulum adımları</.localized_link> kullanıcı onayını, başsız kimlik doğrulamayı ve çalışma alanı güvenini açıklar. MCP oturum açma işlemi Mix'i doğrulamaz: aşağıda açıklandığı gibi yetkili bir iş yükü kimliği veya kapsamlı `TUIST_TOKEN` ayrı olarak sağlayın.

Paketi `mix.exs` dosyanızdaki bağımlılıklara ekleyin:

<!-- @snippet: ../_tuist-ex-dependency -->

Paketi çekin ve projenizi yapılandırın:

```bash
mix deps.get
mix tuist.setup --project account/project
```

Kurulum, `mix.exs` dosyasını proje handle'ınızla günceller, bağımlılık önbellekleme özelliğini etkinleştirir ve derleme ile test takma adlarını yükler. Diğer ayarları ve Phoenix'in veritabanı kurulumu gibi standart test hazırlıklarını korur. Özel bir takma adı güvenli bir şekilde entegre edemezse, dosyayı değiştirmeden durur.

Ekibinizin ve CI'ın aynı kurulumu kullanması için güncellenmiş `mix.exs` dosyasını commit edin. Kopyalanacak betik veya değerlendirme kodu yoktur. Yetkili bir `TUIST_TOKEN` veya desteklenen bir OpenID Connect kimliği sağlandığında, oturum açmayı atlayın; derleme ve test işlemleri otomatik olarak kimlik doğrulaması yapar. Sağlanan kimlik bilgileri olmadan etkileşimli kullanım için, varsayılan olarak bir tarayıcı açan `mix tuist.login` komutunu çalıştırın. E-posta/şifre ile oturum açma ve CI kimlik bilgileri için <.localized_link href="/guides/install-hex-package#authenticate">kimlik doğrulama</.localized_link> sayfasına bakın.

Şimdi her zamanki komutlarınızı çalıştırın:

```bash
mix compile
mix test
```

Derlemeler şurada görünür **Derlemeler**, test çalıştırmaları şurada **Testler**, ve bağımlılık önbellek etkinliği şurada **Mix önbelleği**. Bu, üçünün de paylaştığı kurulumdur. Kararsız test algılama bildirilen çalıştırmaları kullanır; yeniden denemeler ve CI parçalama isteğe bağlıdır.

### MCP ile doğrulama {#verify}

`account_handle` ve `project_handle` ile `list_mix_builds` komutunu, ardından döndürülen `build_id` ile `get_mix_build` komutunu çağırın. Aynı hesap/proje için `list_test_runs` ve döndürülen `test_run_id` için `get_test_run` komutunu çağırın. Yeni ID'leri, zaman damgalarını, commit'i ve Mix ortamını bu çalıştırma ile eşleştirin. Raporların okunabilir hale gelmesi zaman alabilir; derlemeleri yeniden göndermek yerine sınırlı bir bekleme süresi içinde okumaları yeniden deneyin. İşlem yapmayan (no-op) bir derleme rapor üretmeyebilir.

Raporlama hata durumunda açık çalışır (fail-open): başarılı bir `mix test`, testlerin geçtiğini kanıtlar, Tuist'in raporlarını kabul ettiğini değil. Eksik raporlar durumunda, `TUIST_DEBUG=1` kullanın ve gizli bilgileri yazdırmadan seçili projeyi ve derleme kimlik bilgilerini kontrol edin. Kasıtlı olarak başarısız olan geçici bir testin başarısız olarak raporlandığını doğrulayın, ardından onu geri yükleyin ve daha yeni başarılı bir çalıştırmayı doğrulayın. Süresi dolmuş veya reddedilmiş bir kimlik bilgisi, tarayıcı otomasyonuna geri dönmeyi değil, yenileme veya uygun izni gerektirir.

Derleme ayrıntıları `local_hits`, `remote_hits` ve `misses` olarak ayırır. Halihazırda güncel olan çıktılar veya yerel anlık görüntüler uzak aktarımı kanıtlamaz; bir ekibin paylaşılan önbelleğini temizlemeden <.localized_link href="/guides/features/cache/elixir#see-your-cache-hits">önbellek doğrulama adımlarını</.localized_link> izleyin. Bu rapor okumaları için MCP yeterlidir;  [HTTP API](https://tuist.dev/api/docs) alternatif olarak kullanılabilir.

## Bağımlılık önbellekleme

Tuist, bir bağımlılık listesine gerek kalmadan desteklenen Hex ve Git bağımlılıklarını otomatik olarak seçer. Önbellek ıskalaması normal şekilde derler ve sonucu kaydeder; isabet durumunda onu geri yükler. Yerel/özel derleme ve yerel bağımlılıklar Mix ile kalır.

Derleme tekrarlanabilir olmalıdır: ekstra derleme zamanı girdilerini bildirin ve modellenmemiş girdilere veya gerekli yan etkilere sahip bağımlılıkları hariç tutun. Desteklenen girdiler, önbellek doğrulama ve özelleştirme için <.localized_link href="/guides/features/cache/elixir">Elixir önbelleği</.localized_link> sayfasına bakın.

## Derleme içgörüleri

Derleme süreleri, dosyalarınız arasındaki bağımlılık grafiği ve her ikisinin zaman içinde nasıl geliştiği, derleme grafiğinizi optimize etmeniz ve derlemenin gerçekleştiği ortamda mevcut olan tüm çekirdeklerden en iyi şekilde yararlanmanız için ihtiyacınız olanı size sağlar.

`compile` takma adı yerinde olduğunda, Tuist her derlemeyi raporlar: ne kadar sürdüğü, uyarıları ve hataları, her dosyanın derlenmesinin ne kadar sürdüğü ve bağımlı olduğu dosyalar. Açın **Derlemeler** panosunu, bir sonraki `mix compile` işleminden sonra inceleyebilirsiniz.

## Test içgörüleri

Tuist, her `mix test` çalıştırmasındaki her testin sonucunu ve süresini kaydeder; böylece test paketinizin zaman içinde nasıl geliştiğini görebilir, yavaş olan veya yavaşlayan testleri bulabilir ve bir çalıştırmanın CI'da neden başarısız olduğunu anlayabilirsiniz. Bunları şurada bulabilirsiniz: **Testler** panoda, modüle, `describe` bloğuna ve teste kadar inen ayrıntılarla.

## Kararsız testler

Kararsız bir test aynı kodla başarılı olur ve başarısız olur. Tuist, bir testi CI'da aynı commit'te hem başarısız olup hem başarılı olduğunda kararsız olarak işaretler. Paketin başarısız olan testleri yeniden denemesini de sağlayabilirsiniz; bu sayede tek bir çalıştırmada tespit edilirler:

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

Yeniden denemede başarılı olan bir test kararsız olarak raporlanır ve çalıştırma başarılı olur.  **Kararsız Testler** sayfası bunları listeler.

## Test parçalama

Test parçalama, test paketinizi CI çalıştırıcıları arasında dağıtır. Tuist, parçaları önceki çalıştırmalarda her test dosyasının ne kadar sürdüğüne göre dengeler, projeyi bir kez derler ve bu derlemeyi her çalıştırıcıyla paylaşır. Tek bir komut parçaları planlar:

```bash
mix tuist.test.build --shard-max 4
```

Her çalıştırıcı ardından `TUIST_SHARD_INDEX` ayarlanmış olarak kendi payını çalıştırır ve sonuçlar panoya tek bir test çalıştırması olarak gelir:

```bash
TUIST_SHARD_INDEX=0 mix test
```

## Ekibi sürece dahil edin

İçgörüler, projeye bağlı kişi sayısıyla birlikte katlanarak artar. Ekip arkadaşlarınızı panodaki hesap ayarlarından kuruluşa davet edin ve <.localized_link href="/guides/integrations/authentication/sso">Tek Oturum Açma</.localized_link> (Google, Okta, Microsoft) kurulumunu yaparak yeni üyelerin katılımının kişi başı `mix tuist.login` yerine tek bir tıklama olmasını sağlayın.

CI için kişisel giriş kullanmayın. GitHub Actions ve CircleCI OpenID Connect üzerinden, Bitrise ise bir <.localized_link href="/guides/server/authentication#bitrise">güven ilkesi</.localized_link> aracılığıyla kimlik doğrulaması yapabilir; diğer sağlayıcılarda kapsamı sınırlanmış bir `TUIST_TOKEN` belirleyin. <.localized_link href="/guides/install-hex-package#authenticate">CI kimlik doğrulama adımlarını</.localized_link> izleyin..
