---
{
  "title": "Struo Kararsız Testler",
  "titleTemplate": ":title · Kararsız Testler · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Bildirilen yeniden deneme girişlerini ve CI geçmişini kullanarak kararsız Struo testlerini tespit edin ve inceleyin."
}
---
# Struo kararsız testler {#struo-flaky-tests}

<a id="once-flaky-tests"></a>

> [!IMPORTANT]
> **Gereksinimler**
>
> - Yapılandırılmış bireysel test sonuçları kullanarak <.localized_link href="/guides/features/test-insights/struo">Struo test içgörülerini</.localized_link> yapılandırın.

<!-- @snippet: ./_intro -->

## Kararsızlık tespiti nasıl çalışır {#how-it-works}

### Test yeniden denemeleri {#test-retries}

Bir runner aynı test için birden fazla giriş bildirdiğinde, Tuist bunları korur. Başarısız olup sonra geçen bir test kararsız olarak bildirilir; başarısız olmaya devam eden bir test ise başarısız kalır. Desteklenen yerlerde temel runner'da yeniden denemeleri etkinleştirin. Struo'yu Tuist'e bağlamak, otomatik olarak her test hedefine yeniden deneme eklemez.

### Çalıştırmalar arası tespit {#cross-run-detection}

Paylaşılan test geçmişi, Tuist'in CI'daki aynı test ve commit için geçen ve başarısız olan sonuçları karşılaştırmasına da olanak tanır. Struo bu karşılaştırma için commit ve CI bağlamını bildirmelidir; yerel çalıştırmalar, otomatik olarak çalıştırmalar arası kararsızlık kanıtı haline gelmeden görünür kalır.

Senaryolar yerel hedef, suite ve senaryo adıyla tanımlanır. Geçmişlerini korumak için bu kimlikleri kararlı tutun ve bir hedefin genel sonucundan güvenilirlik çıkarmak yerine senaryo başına eksiksiz raporlar kullanın.

## Kararsız testleri inceleme {#investigate-flaky-tests}

Girişlerini, başarısızlıklarını ve etkilenen CI commit'lerini karşılaştırmak için Tuist'te test senaryosunun geçmişini açın. Paylaşılan test sorguları <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol araçları</.localized_link> aracılığıyla da kullanılabilir, böylece bir kodlama ajanı aynı bildirilen sonuçları inceleyebilir.

## Kararsız testleri yönetme {#managing-flaky-tests}

Bir başarısızlığı incelerken bir testi detay sayfasından kararsız olarak işaretleyebilir veya işaretini kaldırabilirsiniz. Varsayılan kararsız test tespit otomasyonu, kurtarma penceresi sonunda, genellikle başka bir tetikleyici olmazsa 14 gün sonra, bu işareti kaldırır.

Kuruluşunuzun kenar çubuğunda <.localized_link href="/guides/features/automations#individual-tests">Otomasyonlar</.localized_link> bölümünü açın ve algılamayı düzenlemek ya da bildirim göndermek için Struo projenize göre filtreleyin.

## Karantina {#quarantining}

Tuist bildirilen senaryoları depolanan karantina durumlarına atayabilir, ancak yerel Struo istemcisi şu anda Tuist'in **Sessize Alınmış** veya **Atlanmış** politikalarını çekmez ve uygulamaz. Tuist'te bu durumu değiştirmek Struo'nun testi yürütmesini durdurmaz veya başarısızlığının CI'ı bloklamasını önlemez.

Çalıştırma zamanında karantinaya ihtiyaç duyduğunuzda runner'ınızın kendi filtreleme veya başarısızlık politikasını kullanın. Komutun çıkış kodunu değiştirmek için yalnızca pano durumuna güvenmeyin.

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
