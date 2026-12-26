---
{
  "title": "Elixir Kararsız Testleri",
  "titleTemplate": ":title · Kararsız Testler · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Mix ile oluşturulan Elixir projelerindeki kararsız testleri tespit edin ve yönetin."
}
---
# Elixir kararsız testleri {#elixir-flaky-tests}

> [!IMPORTANT]
> **Gereksinimler**
>
> - Test çalışmalarınızı raporlamak için <.localized_link href="/guides/get-started/elixir-project">paylaşılan Elixir kurulumunu</.localized_link> tamamlayın

<!-- @snippet: ./_intro -->

![Bir Phoenix uygulamasının kararsız testleri](/images/guides/features/elixir/flaky-tests.png)

## Kararsızlık tespiti nasıl çalışır {#how-it-works}

Tuist, kararsız testleri iki şekilde tespit eder:

### Test Yeniden Denemeleri {#test-retries}

ExUnit her testi bir kez çalıştırır, bu nedenle aralıklı olarak başarısız olan bir test, bozuk olanla aynı görünür. Yeniden denemeler etkinleştirildiğinde, Hex paketi başarısız olan testleri belirlediğiniz sayıya kadar yeniden çalıştırır. Yeniden denemede başarılı olan bir test kararsız olarak raporlanır ve başarısız olan her test sonunda başarılı olursa çalıştırma başarılı sayılır.

Yeniden denemeler varsayılan olarak kapalıdır. Bunları etkinleştirmek için `mix.exs` dosyasındaki mevcut Tuist seçeneklerinize `test_retries` ekleyin:

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

Veya tek bir çalıştırma için bayrak veya ortam değişkeni kullanarak:

```bash
mix test --retries 2
TUIST_TEST_RETRIES=2 mix test
```

Bayrak ortam değişkenine, ortam değişkeni ise `mix.exs` dosyasına göre önceliklidir.

Yalnızca başarısız olan testler, `mix test --failed` komutunun onları çalıştırdığı şekilde yeniden çalıştırılır ve gösterge paneli her test denemesini ve ne kadar sürdüğünü gösterir. ExUnit'in `--max-failures` nedeniyle erken durdurduğu bir çalıştırma yeniden denenmez. Başarısız olan tüm testleri zaman aşımına uğrayan bir çalıştırma da yeniden denenmez, çünkü her yeniden deneme her zaman aşımını tekrar beklerdi. Yeniden denemeler, `mix test`'in artık zorunlu kılmayacağı `--warnings-as-errors` ile ve bir şemsiye projesinin kök dizininden de atlanır; bunları yeniden denemek için testleri uygulamalarından birinin içinde çalıştırın.

![Kararsız bir ExUnit testi ve geçmişi](/images/guides/features/elixir/flaky-test-case.png)

### Çalıştırmalar Arası Tespit {#cross-run-detection}

Test yeniden denemeleri olmasa bile, Tuist aynı commit üzerindeki farklı CI çalıştırmalarının sonuçlarını karşılaştırarak kararsız testleri tespit edebilir. Bir test bir CI çalıştırmasında başarılı olur ancak aynı commit ve şema etiketi (`--scheme`) için başka bir çalıştırmada başarısız olursa, başarısız olan yürütme kararsız olarak işaretlenir.

Bu, özellikle yeniden denemelerle tespit edilemeyecek kadar tutarlı bir şekilde başarısız olmayan ancak yine de aralıklı CI hatalarına neden olan kararsız testleri yakalamak için kullanışlıdır.

<!-- @snippet: ./_managing -->

## Kararsız Testleri Karantinaya Alma {#quarantining}

Karantina, siz düzeltirken kararsız bir testin CI'ı engellemesini önler. Gösterge panelindeki bir testin sayfasında, durumunu şu şekilde değiştirin: **Sessize Alınmış** veya **Atlanmış**, veya şu yol altında bir otomasyon yapılandırın: **Otomasyonlar** bu otomasyon, bir test kararsız hale geldiğinde onu sessize alır veya atlar ve iyileştiğinde tekrar etkinleştirir. Testleri çalıştırmadan önce, `mix test` projenin karantinaya alınan her testini okur ve bunları uygular:

- **Sessize Alınmış**: test çalışır ve başarısızlığı hala raporlanır, ancak tek başarısızlığı sessize alınmış testler olan bir çalıştırma başarılı sayılır. Yeniden denemeler, başarısız olan sessize alınmış bir testi hala yeniden çalıştırır, bu nedenle kararsız bir test başarılı olabilir ve kararsız olarak raporlanabilir.
- **Atlanmış**: test çalışmaz. `mix test`, çalıştırma başlamadan önce atlanan testleri listeler.

```text
Tuist: skipping 1 quarantined test:
  MyApp.CheckoutTest: create_order/2 times out
Tuist: 1 muted test run, and their failures do not fail the run.
```

Sessize alınmamış herhangi bir test başarısız olduğunda veya ExUnit `--max-failures` nedeniyle erken durduğunda çalıştırma her zamanki gibi başarısız olur.

> [!WARNING]
> **Sınırlamalar**
>
> - Yalnızca Hex paketinin yeni sürümleri karantinayı uygular. Eski sürümler, sessize alınmış ve atlanmış testleri diğerleri gibi çalıştırır, bu nedenle sessize alınmış bir testin başarısızlığı yine de çalıştırmayı başarısız yapar. Buna güvenmeden önce `tuist_ex` paketini güncelleyin.
> - Sessize alınan testler `--warnings-as-errors` ile veya bir şemsiye projesinin kök dizininden uygulanmaz. Bu durumda başarısızlıkları çalıştırmayı başarısız yapar. Bunun yerine testleri bir şemsiyenin her uygulamasının içinde çalıştırın.
> - Atlama, bir testi modülüne göre değil describe bloğuna ve adına göre eşleştirir. Başka bir modülde aynı describe bloğuna ve adına sahip bir test de atlanır. Bakınız: [atlamanın testleri nasıl seçtiği](#how-skipping-selects-tests).
> - Atlanan bir test, `--only` ile seçtiğinizde yine de çalışır, `--include` veya `path:line` ile seçtiğinizde ya da `test` ile bildirilmediğinde, örneğin bir StreamData `property`'si olduğunda.
> - `mix test` karantinaya alınan testleri okuyamazsa, her testi çalıştırır ve her başarısızlığı sayar.
> - Karantinaya alınmış testleri okumak, herkese açık bir proje için bile kimlik bilgileri gerektirir. Bir `TUIST_TOKEN`, bir `mix tuist.login` oturumu veya sürekli entegrasyon kimlik belirteci olmadan yapılan bir çalıştırma herhangi bir karantina uygulamaz. Buna, genellikle gizli anahtarlar olmadan çalıştırılan çatallardan gelen çekme istekleri de dahildir.
> - `--cover` ile, atlanmış bir test kaldırılmış olarak sayılır: yalnızca onun kapsadığı satırlar kapsanmadı olarak raporlanır.
>
> `mix test`, özetinin ardından bir atlama işleminin yanlışlıkla dışarıda bıraktığı testlerin ve yine de çalıştırılan atlanmış testlerin isimlerini verir.

### Atlama işlemi testleri nasıl seçer {#how-skipping-selects-tests}

Atlanmış bir test, tam adında bir ExUnit filtresi ile dışarıda bırakılır, örneğin `--exclude "test:test create_order/2 times out"`. ExUnit filtreleri modülle de eşleşemez, bu nedenle:

- Başka bir modülde aynı describe bloğuna ve adına sahip bir test de dışarıda bırakılır. `mix test`, çalıştırma sonrasında bu testlerin isimlerini verir.
- `--only` ile seçtiğiniz bir test, `--include` veya `path:line` ile seçilen test, atlanmış olsa bile çalışır çünkü ExUnit hariç tutma filtrelerinden sonra dahil etme filtrelerini uygular. `test` ile tanımlanmayan bir test, örneğin bir StreamData `property`'si de aynı şekilde çalışır.. `mix test`, çalıştırma sonrasında bu testlerin isimlerini verir.

### Karantinaya alınmış testleri yeniden çalıştırma {#running-quarantined-tests-again}

Her testi çalıştırmak ve her hatayı saymak için `--no-quarantine` parametresini iletin, örneğin bir düzeltmeyi kontrol etmek için:

```bash
mix test --no-quarantine
```

Testi **Etkin** sayfasında, sonraki çalıştırmalara dahil etmek için. Atlanmış bir test, tekrar çalıştırılana kadar yeni sonuç üretmez.

`mix test` karantinaya alınmış testleri okuyamazsa, bir uyarı yazdırır ve her testi onlar olmadan çalıştırır. Kimlik bilgileri veya yapılandırılmış bir proje olmadan, uyarı vermeden her testi çalıştırır.

Hex paketi henüz yeni testleri stres testine tabi tutmuyor.

<!-- @snippet: ./_slack -->

## Kararsız durumunu sorgulama {#querying}

Verilere HTTP üzerinden erişilebilir. Tam rota, filtre ve yanıt alanları listesi için API referansındaki [Test Senaryoları uç noktalarına](https://tuist.dev/api/docs#tag/test-cases) bakın. Bir test senaryosunu kararsız olarak işaretlemek veya işaretini kaldırmak için `is_flaky` parametresiyle `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` isteği gönderin veya `update_test_case` Model Context Protocol aracını kullanın.
