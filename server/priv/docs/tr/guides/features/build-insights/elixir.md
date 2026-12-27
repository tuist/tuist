---
{
  "title": "Elixir Derleme İçgörüleri",
  "titleTemplate": ":title · Derleme İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Elixir projenizin Mix ile derlenmesinin ne kadar sürdüğünü, uyarılarını ve derlemelerinizi yavaşlatan dosyaları takip edin."
}
---
# Elixir derleme içgörüleri {#elixir-build-insights}

Tuist'in Hex paketi, derleme analizlerini Tuist'e gönderebilir. Derleme süreleri, dosyalarınız arasındaki bağımlılık grafiği ve her ikisinin zaman içinde nasıl geliştiği, derleme grafiğinizi optimize etmeniz ve derlemenin gerçekleştiği ortamda kullanılabilir tüm çekirdeklerden en iyi şekilde yararlanmanız için size gerekenleri sağlar.

> [!IMPORTANT]
> **Gereksinimler**
>
> - Tamamla <.localized_link href="/guides/get-started/elixir-project">Elixir ile başlayın</.localized_link>

## Derlemelerinizi raporlayın {#report-your-builds}

Paylaşılan kurulum, derleme entegrasyonunu yükler. Olağan komutlarınızı kullanmaya devam edin:

```bash
mix compile
```

Entegrasyon şunları kapsar: `mix compile` ve başka bir görevin tetiklediği her derleme, örneğin `mix test` veya `mix phx.server`. Yapılacak bir şey bulamayan bir derleme raporlanmaz, bu nedenle gösterge tablosu yalnızca iş yapan derlemeleri listeler.

## Rapor aktörü talebi {#report-actor-claim}

Mix derleme ve test rapor istekleri, isteğe bağlı `x-tuist-actor-id` başlığını yalnızca açıkça bir etiket yapılandırdığınızda içerir. Şunu ayarlayın: `TUIST_ACTOR_ID` kuruluş kapsamlı bir etikete ayarlayın veya şunu ekleyin: `actor_id: "developer-label"` şunu projenin `tuist` yapılandırmasına ekleyin. Çözümleme ortam değişkenini, ardından çalışma zamanı `:actor_id` seçeneklerini ve ardından proje yapılandırmasını tercih eder. Varsayılan olarak hiçbir etiket gönderilmez ve paket işletim sistemi kullanıcı adlarını algılamaz. Sabit bir proje etiketi, bu yapılandırmayı kullanan herkes için geçerlidir. Boş veya geçersiz geçersiz kılmalar, geri dönüş yapmak yerine talebi atlar; bu, kimlik bilgilerine dayalı doğrulanmış kimliği kaldırmaz. Özel bir proxy tanıdık olmayan başlıkları reddederse, şunu kullanarak devre dışı bırakın: `TUIST_ACTOR_ID=""`.

Tanımlayıcılar, boşluk içermeyen yazdırılabilir ASCII karakterlerinden oluşan 1-128 bayt olmalıdır. Geçersiz geçersiz kılmalar geri dönüş yapılmadan atlanır. Doğrulanmış bireysel kimlik bilgileri önceliklidir; istemci tarafından bildirilen diğer tanımlayıcılar şu şekilde görüntülenir: **Doğrulanmamış**, erişimi asla yetkilendirmez ve kullanıcılara otomatik olarak bağlanmaz. Projenin raporlarını görüntüleyebilen herkes, proje herkese açıksa herkese açık görüntüleyiciler de dahil olmak üzere bu tanımlayıcıları görebilir ve bunlar veri dışa aktarmalarına dahil edildiğinden gizli bilgi içermemelidir. Eski sunucular isteğe bağlı başlığı yok sayar ve yeni sunucular bunu içermeyen eski istemcileri kabul eder. Tanımlayıcısı olmayan yeni paylaşılan belirteç raporları şunu gösterir: **Bilinmiyor**, yayımlayan kuruluş yerine; geçmiş raporlar önceki atıflarını korur. Derleme ve test raporlaması varsayılan olarak kimlik doğrulaması gerektirir. Kendinden barındırılan kurulumlar, aşağıda açıklandığı gibi kimlik bilgisi gerektirmeyen raporlamayı açıkça etkinleştirebilir.

## Özel ağda kimlik bilgisi gerektirmeyen raporlama {#network-trusted-publishing}

Bir operatör şunu yapılandırdıktan sonra: `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` örnekte ve bunu şu kılavuzda açıklandığı gibi yeniden başlattıktan sonra: <.localized_link href="/guides/server/self-host/server#network-trusted-access">kendi sunucusunda barındırma kılavuzu</.localized_link>, hedefinizi yapılandırın. SDK, kimlik bilgileri olmadığında örneğin kimlik bilgisi gerektirmeyen raporlamaya izin verip vermediğini otomatik olarak keşfeder. Örnek ayarı desteklenen her projeyi kapsar ve gösterge tablosunda geçiş anahtarı yoktur:

```elixir
tuist: [
  url: "https://tuist.internal.example",
  project: "account/project"
]
```

`mix tuist.compile` Hatalar `mix tuist.test` kimlik bilgileri gerçekten olmadığında ve keşif sunucunun buna izin verdiğini onayladığında oturum açmadan yapılandırılmış raporlar yayımlar. İstemci bayrağı veya proje katılımı gerekmez. Sağlanan CI OIDC kimliği de dahil olmak üzere mevcut kimlik bilgileri kullanılır veya reddedilir, imzasız raporlamaya düşürmek için asla yok sayılmaz. Yalnızca boşluk içeren `TUIST_TOKEN` bir hatadır. Boş bir `TUIST_TOKEN` geçerli saklanan kimlik bilgilerine veya sağlanan OIDC'ye geri dönebilir ve eski saklanan kimlik bilgileri sağlanan OIDC'ye geri dönebilir; her iki yol da kimliği doğrulanmış kalır ve asla imzasız raporlamayı etkinleştirmez. Kullanılamayan kimlik bilgileri korunur ve kimliği doğrulanmış bir geri dönüş başarılı olmadığında başarısız olur. Kimlik bilgisi gerektirmeyen istemcileri yükseltmeden önce her sunucu çoğaltmasını keşif yeteneğine sahip bir sürüme yükseltin; keşif özelliği olmayan eski sunucular, devre dışı bırakılmış örnekler ve keşif hataları hala kimlik doğrulaması gerektirir.

İmzasız çalıştırmalar telemetridir, güvenilir kararsızlık, karantina, kapsam veya seçici yürütme kanıtı değildir. Parça planlama, derleme arşivleri ve kapsam/yapı uç noktaları hala kimlik bilgisi gerektirir. Şunu ayarlayın: `TUIST_ACTOR_ID=""` yapılandırılmış aktör talebini atlamak için bağımsız olarak; doğrulanmış kimlik bilgisi kimliği etkilenmez.

## Neler takip edilir {#what-is-tracked}

Her derleme için paket şunları toplar:
- Süresi, başarılı olup olmadığı ve çalıştığı Elixir, Erlang/OTP ve Mix ortamı
- Dosyası ve satırıyla birlikte her uyarı ve hata
- Her dosyanın derlenmesinin ne kadar sürdüğü ve tanımladığı modüller
- Her dosyanın bağımlı olduğu dosyalar ve bunlara derleme zamanında mı yoksa yalnızca çalışma zamanında mı ihtiyaç duyduğu
- Derlemenin dosyaları derlemenin yanı sıra yaptığı işlemler; tür denetimi, diske yazma ve diğer Mix derleyicileri gibi
- Derleme sırasında makinenin işlemci, bellek, ağ ve disk kullanımı
- Dal ve işleme ve sürekli tümleştirmede sağlayıcı ile çalıştırma

## Derlemeyi yavaşlatan şeyi bulun {#find-what-slows-a-build-down}

Şuradan bir derleme açın: **Derlemeler → Derleme Çalıştırmaları** panosunda. Derlemeler, tanılama sayıları ve bağımlılık önbellek özetleri şu yollarla da kullanılabilir: `tuist build mix list` Hatalar `tuist build mix show`, `GET /api/projects/{account_handle}/{project_handle}/mix/builds`, ve `list_mix_builds` Hatalar `get_mix_build` <.localized_link href="/guides/features/agentic-coding/mcp">Bu</.localized_link>.

Uyarılar **sekmesi, derlemenin derlediği dosyaları listeler. Bunları modüle göre gruplayabilir, arayabilir ve şu ölçütlere göre sıralayabilirsiniz:** Derleme süresi
- **kendi başına yavaş olan dosyaları bulmak için.**, Derleme zamanı bağımlıları
- **bu dosya derlenene kadar derlenemeyen dosya sayısı. Çok sayıda bağımlısı olan yavaş bir dosya, derlemenin geri kalanını bekletir ve bu dosyada yapılan değişiklik tüm bağımlı dosyaların yeniden derlenmesine neden olur.**, Derleme zamanı bağımlılıkları
- **bu dosyanın beklediği dosya sayısı.**, Bir Phoenix uygulamasının Mix derlemesinin genel görünümü

![Bu](/images/guides/features/elixir/build.png)

Uyarılar **sekmesi, aynı derlemeyi zaman içinde gösterir: hangi dosyaların paralel derlendiği, derlemenin tür denetimi yapıp diske yazdığı noktalar ve makinenin her an nasıl performans gösterdiği. Tek bir çubukla gösterilen bir aralık, derlemenin sahip olduğu çekirdekleri kullanamadığı bir aralıktır.** Bir Phoenix uygulamasının tam bir Mix derlemesinin zaman çizelgesi

![Bu](/images/guides/features/elixir/build-timeline.png)

Uyarılar **ve** Hatalar **sekmeleri, derlemenin tanılama bilgilerini listeler.** Özel meta veriler

## Farklı ekiplerden, donanımlardan veya iş akışlarından gelen çalıştırmaları ayırt etmek için Mix derlemelerine etiketler ve anahtar-değer verileri ekleyin. Her ikisi de her derlemenin ayrıntı sayfasında görünür. {#custom-metadata}

Ortam değişkenleriyle meta verileri ayarlayın:

Meta verileri şurada da yapılandırabilirsiniz:

```sh
export TUIST_TAGS="nightly,release"
export TUIST_VALUES="ticket=TUIST-123,runner=linux-arm64"
```

Her iki yerden gelen etiketler birleştirilir. Aynı anahtar her iki yerde de yapılandırıldığında, ortam değişkenindeki değer öncelikli olur. `mix.exs`:

```elixir
tuist: [
  project: "account/project",
  tags: ["nightly", "release"],
  values: %{"ticket" => "TUIST-123", "runner" => "linux-arm64"}
]
```

Etiketler yalnızca harf, rakam, tire ve alt çizgi içerebilir. Bir derleme en fazla 50 etikete sahip olabilir ve her etiket en fazla 50 karakter içerebilir. Bir derleme en fazla 20 anahtar-değer girişine sahip olabilir, her anahtar en fazla 50 karakter ve her değer en fazla 500 karakter içerebilir. Bunlar, Xcode derleme meta verileri için kullanılan sunucu tarafı sınırlarıyla aynıdır. Paket, raporu göndermeden önce geçersiz etiketleri ve aşırı büyük veya boş meta veri girişlerini atlar, bu nedenle geçersiz yapılandırma derleme içgörüleri raporunun geri kalanının depolanmasını engelleyemez. Etiket kısıtlamasını karşılamayan değerler için anahtar-değer meta verilerini kullanın.

Özel meta veriler test çalıştırmalarına değil, derlemelere eklenir.

Özel meta veriler, panodaki proje üyeleri tarafından görülebilir. Kimlik bilgileri, erişim belirteçleri veya diğer hassas veriler için kullanmayın. Tuist, bu meta veriler de dahil olmak üzere Mix derleme verilerini 90 gün boyunca saklar. Şuraya bakın:

MCP araçları <.localized_link href="/guides/server/data-retention">veri saklama politikası</.localized_link> ayrıntılar için.

## Sorun Giderme {#troubleshooting}

Raporlama, derlemenizin sonucunu asla değiştirmez: rapor gönderilemezse, derleme normal seyrinde tamamlanır ve hiçbir şey yazdırılmaz. Raporun neden gönderilmediğini görmek için şunu ayarlayın `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix compile --force
```
