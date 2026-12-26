## Özel ağda kimlik bilgisi gerektirmeyen raporlama {#network-trusted-publishing}

Kendi altyapınızda barındırılan bir dağıtım, geliştiricilerin oturum açmadan tamamlanmış raporları yayımlamasına olanak tanıyabilir. Bir operatör `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` örneğinde yapılandırmalı ve <.localized_link href="/guides/server/self-host/server#network-trusted-access">kendi altyapınızda barındırma kılavuzu</.localized_link>. Bu, desteklenen her proje için geçerlidir; pano ayarı yoktur. Kendi altyapınızda barındırılan URL'yi ve projeyi, şemanızın eylem sonrası adımı veya terminal tarafından kullanılan ortamda yapılandırın. CLI, kimlik bilgileri olmadığında örnek politikasını otomatik olarak keşfeder:

```sh
export TUIST_URL="https://tuist.internal.example"
tuist inspect build
# To publish local test results:
tuist inspect test
```

Gerçekten kimlik bilgisi olmadığında, etkinlik günlükleri ve XCResult paketleri yerel olarak ayrıştırılır ve yapılandırılmış raporlar olarak gönderilir. Hiçbir ham arşiv, ek, kapsama/geçmiş yükleme, uzak işleyici, shard başvurusu veya seçici yürütme kanıtı gönderilmez. Raporlar görünür kalır ancak kimliği doğrulanmış test senaryosu durumunu güncelleyemez veya karantina/hata otomasyonlarını tetikleyemez. Panolar ve diğer ayrıcalıklı komutlar hâlâ oturum açma gerektirir. Örnek, ağa güvenilen önbellek erişimini ayrı olarak etkinleştirmediği veya kimlik bilgileri sağlanmadığı sürece önbellek tümleştirmesini devre dışı bırakın.

Mevcut kimlik bilgileri kimliği doğrulanmış olarak kalır. Geçersiz, bozuk, boş veya yenilemesi reddedilmiş kimlik bilgileri güvenli şekilde başarısız olur ve diskte kalır, böylece sonraki komutlar sessizce imzasız hale gelmez. Bilinçli bir kurtarma eylemi olarak tekrar oturum açın veya açıkça oturumu kapatın. Kimlik bilgisi gerektirmeyen istemcileri yükseltmeden önce her sunucu kopyasını keşif yeteneğine sahip bir sürüme yükseltin ve son sunucu URL'sini yönlendirmeler olmadan yapılandırın. Keşif özelliği olmayan eski sunucular, devre dışı bırakılmış örnekler ve keşif hataları hâlâ kimlik doğrulama gerektirir. İstemci tarafında bir katılım tercihi gerekmez. Ayarlayın `TUIST_ACTOR_ID=""` yapılandırılmış aktör talebini atlamak için bağımsız olarak; doğrulanmış kimlik bilgisi kimliği etkilenmez.
