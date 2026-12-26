---
{
  "title": "Gradle Derleme İçgörüleri",
  "titleTemplate": ":title · Derleme İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist panosunda Gradle görev sürelerini ve önbellek davranışını takip edin."
}
---
# Gradle derleme içgörüleri {#gradle-build-insights}

Tuist'in Gradle eklentisi, derleme analizlerini Tuist'e göndererek görev yürütme ve derleme performansı hakkında görünürlük sağlar.

## Yükleme davranışını yapılandırma {#configure-upload-behavior}

Varsayılan olarak:
- Yerel derlemeler için derleme analizleri arka planda yüklenir.
- Kısa ömürlü aracılarla telemetri kaybını önlemek için CI çalıştırmalarında derleme analizleri ön planda yüklenir.

Bu davranışı `uploadInBackground` içindeki `tuist` extension:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

## Yapılandırma başvurusu {#configuration-reference}

The `uploadInBackground` seçeneği `tuist` extension bloğunda bulunur `settings.gradle.kts`:

| Seçenek | Tür | Varsayılan | Açıklama |
| --- | --- | --- | --- |
| `uploadInBackground` | `Boolean?` | `null` (yerel olarak arka planda, CI'da ön planda) | Yerel derlemeler için derleme içgörülerinin arka planda yüklenip yüklenmeyeceği. Şununla çalışan derlemeler: `--no-daemon` her zaman ön planda yükleme yapar, çünkü Gradle biter bitmez sonlanır. |

Bu ayar, `buildCache` bloğundaki uzak önbellek ayarlarını etkilemez.

## Rapor aktörü talebi {#report-actor-claim}

Derleme ve test raporu istekleri, isteğe bağlı `x-tuist-actor-id` başlığını yalnızca açıkça `TUIST_ACTOR_ID` olarak kurumsal kapsamlı bir etikete ayarladığınızda veya `buildInsights.actorId` ayarlarınızda yapılandırırsanız içerir. Varsayılan olarak hiçbir etiket gönderilmez ve eklenti işletim sistemi kullanıcı adlarını algılamaz. Ortam geçersiz kılması önceliklidir. Raporlanan tanımlayıcıyı atlamak için geçersiz kılma değerlerinden birini boş bir dize olarak ayarlayın; bu, bireysel kimlik bilgileriyle belirlenen kimliği kaldırmaz. Geçersiz geçersiz kılmalar, geri dönüş yapmak yerine talebi atlar. Özel bir proxy bilmediği başlıkları reddederse, şununla devre dışı bırakın: `TUIST_ACTOR_ID=""`.

```kotlin
tuist {
    buildInsights {
        actorId = providers.environmentVariable("CORPORATE_ACTOR_ID").getOrElse("")
    }
}
```

Aktör tanımlayıcıları, boşluk içermeyen 1-128 baytlık yazdırılabilir ASCII karakterleridir. Projenin raporlarını görüntüleyebilen herkes tarafından, proje herkese açıksa herkese açık görüntüleyiciler de dahil olmak üzere görülebilirler ve raporlarla birlikte dışa aktarılırlar. Yayınlamak istemediğiniz gizli bilgileri veya kişisel bilgileri eklemeyin. Panoda doğrulanmış bireysel kimlik bilgisi önceliklidir; istemciler tarafından gönderilen tanımlayıcılar aksi takdirde açıkça **Doğrulanmamış**. Bunlar hiçbir zaman izin vermez veya otomatik olarak bir Tuist kullanıcısına bağlanmaz. Eski sunucular atıf başlığını yok sayar ve yeni sunucular eski istemcileri bu başlık olmadan kabul etmeye devam eder. Tanımlayıcısı olmayan yeni paylaşılan belirteç raporları şunu gösterir: **Bilinmiyor**, yayımlayan kuruluş yerine; geçmiş raporlar önceki atıflarını korur. Derleme ve test listeleri, doğrulanmış kullanıcı filtrelerini doğrulanmamış raporlanan tanımlayıcı filtrelerinden ayırır.

## Ağ güvenine dayalı yayımlama {#network-trusted-publishing}

Kendi kendine barındırılan dağıtımlar, geliştirici kimlik bilgileri olmadan güvenilen ağlarından gelen Gradle derleme ve test raporlarına açıkça izin verebilir. Bir operatör, `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` örneğinde yapılandırmalı ve önce yeniden başlatmalıdır. Bu, desteklenen her proje için geçerlidir; pano ayarı yoktur. Şuraya bakın: <.localized_link href="/guides/server/self-host/server#network-trusted-access">kendi kendine barındırma kılavuzu</.localized_link>.

Hedefi depoda bir kez yapılandırın:

```kotlin
tuist {
    project = "organization/project"
    url = "https://tuist.internal.example"
    buildCache { enabled = false }
}
```

Derleme ve test raporlama, kimliği doğrulanmış önbellek uç noktası keşfi gerektirmez. Örnek ayrı olarak ağ güvenine dayalı önbellek erişimini etkinleştirmediği veya geliştiriciler belirteç sağlamadığı sürece önbelleği devre dışı bırakın. İmzasız test raporları, pay ve mevcut derleme başvurularını atlar ve karantina veya kararsızlık otomasyonlarını tetiklemez. Kimlik bilgileri gerçekten olmadığında karantina araması atlanır; geçerli kimlik bilgileriyle mevcut kimliği doğrulanmış davranış korunur. Kimlik bilgileri varsa, yine kullanılırlar ve geçersiz kimlik bilgileri, kimlik bilgisiz yayımlamaya geri dönmek yerine başarısız olur. Kimlik bilgileri olmadığında, eklenti kendi kendine barındırılan sunucunun kimlik bilgisiz raporlamaya izin verip vermediğini otomatik olarak keşfeder. İstemci bayrağı veya `buildInsights` ayarı gerekmez. Kimlik bilgisiz istemcilere yükseltmeden önce her sunucu kopyasını keşif yeteneğine sahip bir sürüme yükseltin. Keşif özelliği olmayan eski sunucular, devre dışı bırakılmış örnekler ve keşif hataları hala kimlik doğrulama gerektirir; kimliği doğrulanmış yayımlama uyumlu kalır. Açıkça boş `TUIST_TOKEN` erişimi kapatarak başarısız olur. Gizli bilgisi olmayan fork veya Dependabot işleri için, bu değişkeni boş bir dize olarak tanımlamak yerine kaldırın.

Sunucu, kimlik bilgisi gerektirmeyen rapor kimlikleri atar. Bir gönderimin tekrarlanması ikinci bir rapor oluşturabilir; bu mod, tekrarlayan denemelerin aynı sonucu vereceğini veya kimliği doğrulanmış test raporlarıyla ilişkilendirilebileceğini garanti etmez. Bu tür raporlar VCS yorumlarını veya otomatik hata aracısı olaylarını tetikleyemez. Yayınlama güven sınırı, bildirilen aktörün kimliğinin kanıtı değil, ağ erişimidir.

## Özel meta veriler {#custom-metadata}

Farklı ekipler, donanımlar veya iş akışlarından gelen çalıştırmaları karşılaştırmak için Gradle derlemelerine etiketler ve anahtar-değer verileri ekleyin. Etiketler pano filtreleri olarak kullanılabilir ve değerler her derlemenin ayrıntı sayfasında, uygulama programlama arayüzünde ve Model Bağlam Protokolü araçlarında görünür.

Meta verileri ortam değişkenleriyle ayarlayın:

```sh
export TUIST_BUILD_TAGS="nightly,android"
export TUIST_BUILD_VALUE_TICKET="TUIST-123"
export TUIST_BUILD_VALUE_RUNNER="macos-14"
```

Meta verileri şurada da yapılandırabilirsiniz: `settings.gradle.kts`:

```kotlin
tuist {
    buildInsights {
        tag("nightly")
        tag("android")
        value("ticket", "TUIST-123")
        value("runner", "macos-14")
    }
}
```

Her iki yerde de aynı değer yapılandırıldığında, ilgili değer `settings.gradle.kts` önceliklidir.

Etiketler yalnızca harf, rakam, tire ve alt çizgi içerebilir. Bir derleme en fazla 50 etiket içerebilir ve her etiket en fazla 50 karakter olabilir. Bir derleme en fazla 20 anahtar-değer girdisi içerebilir; her anahtar en fazla 50 karakter, her değer en fazla 500 karakter olabilir. Bunlar, Xcode derleme meta verileri için kullanılan sunucu tarafı sınırlarla aynıdır. Eklenti, raporu göndermeden önce geçersiz etiketleri ve boyutu aşan veya boş meta veri girdilerini atlar, böylece geçersiz yapılandırma derleme içgörüleri raporunun geri kalanının depolanmasını engelleyemez. Etiket kısıtlamasını karşılamayan değerler için anahtar-değer meta verilerini kullanın.

Özel meta veriler, pano aracılığıyla ve uygulama programlama arayüzü ile Model Bağlam Protokolü araçları kullanılarak proje üyeleri tarafından görülebilir. Kimlik bilgileri, erişim belirteçleri veya diğer hassas veriler için kullanmayın. Tuist, bu meta veriler de dahil olmak üzere Gradle derleme verilerini 90 gün boyunca saklar. Ayrıntılar için <.localized_link href="/guides/server/data-retention">veri saklama politikasına</.localized_link> bakın.

## Hata ayrıntıları {#failure-details}

Bir derleme başarısız olduğunda, eklenti başarısız olan her görevin veya yapılandırma adımının neden başarısız olduğunu bildirir: Gradle konsolunun yazdırdığı şekilde istisna mesajı ve neden zinciri, örneğin başarısız olan bir `compileJava` görevin derleyici hataları veya bir derleme betiğindeki hata. Yığın izleri ve görev çıktıları toplanmaz. Eklenti, raporu göndermeden önce proje içindeki yolları göreli hale getirir ve Tuist, tanıdığı kimlik bilgilerini ve diğer yerel yolları sansürler. Her mesaj 16 KiB ile sınırlıdır ve bir derleme en fazla 32 başarısız adımın mesajlarını saklar.

Hata mesajları, proje üyeleri tarafından uygulama programlama arayüzü, Model Bağlam Protokolü araçları (`get_gradle_build`, `list_gradle_build_tasks` ve `get_gradle_build_step`) ve CLI üzerinden görülebilir:

```bash
tuist build gradle failure list <build-id>
```

Mesajlar kaynak kod parçacıkları ve proje ayrıntıları içerebilir. Kimlik bilgileri olmadan [ağ güvenine dayalı yayınlama](#network-trusted-publishing) yoluyla yayınlanan raporlar bunları içermez. Tuist, bunları Gradle derleme verilerinin geri kalanıyla birlikte 90 gün boyunca saklar.
