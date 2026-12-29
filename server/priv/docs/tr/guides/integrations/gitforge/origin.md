---
{
  "title": "Origin",
  "titleTemplate": ":title | Git forgları | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Yerel Cursor Origin depolarını Tuist çekme isteği raporlarına bağlayın."
}
---
# Origin entegrasyonu {#origin}

Tuist, yerel [Cursor Origin](https://cursor.com/docs/api/origin) depolarındaki çekme isteklerine derleme, test, önizleme ve paket raporlarını gönderebilir. Her yükleme için yeni bir yorum göndermek yerine, uygulamanın mevcut Tuist Çalıştırma Raporunu günceller.

Uygulamayı yüklemek derleme veya test çalıştırmaz. Mevcut iş akışlarınız sonuçları Tuist'e yüklemeye devam eder ve entegrasyon bu sonuçları çekme isteklerinize getirir.

## Kurulum {#setup}

Tuist hesabının yöneticisi **Ayarlar → Entegrasyonlar**, bölümünü açmalı ve **Origin Uygulamasını Yükle** seçeneğini seçmeli ve Cursor'da erişimi onaylamalıdır. Tuist'in erişmesi gereken Origin hesabını veya ad alanını ve depoları seçin, ardından Tuist'e dönün. Bağlantı tek bir projeye değil, Tuist hesabına aittir.

Uygulamayı doğrudan Origin'den de yükleyebilirsiniz. Erişimi onayladıktan sonra gerekirse Tuist'e giriş yapın ve bağlanacak kuruluşu seçin. Yalnızca yöneticisi olduğunuz kuruluşlar ve kişisel hesabınız kullanılabilir. Tuist, kişisel hesabınız tek seçenek olsa bile her zaman sorar. Ekibinizin Tuist kuruluşu listelenmemişse, **Kuruluş oluştur**, seçeneğini seçin veya yöneticilerden birinden sizi yönetici yapmasını isteyin. Sayfa açıkken liste güncellenir, böylece Tuist'e döndükten sonraki on dakika içinde seçtiğiniz sürece, kuruluş sıfırdan başlamadan listede görünür. Tuist'ten başlarsanız kuruluş zaten seçilmiş olur ve bu adım atlanır.

Seçin **Yeni proje bağlantısı ekle** seçeneğini seçerek depo seçim iletişim kutusunu açın. Bağlantısı olmayan bir Tuist projesi ve bağlı Origin hesabından keşfedilen depolardan birini seçin, ardından **Bağlantı Oluştur**. Birden fazla Origin hesabı bağlıysa önce hesabı seçin. Bağlantı için yalnızca yerel Origin depoları kullanılabilir. Tuist, projeyi bağlamadan önce çekme isteği erişimini yeniden doğrular ve deponun varsayılan dalını benimser.

Kullanın **Entegrasyonu yönet** seçeneğini kullanarak Cursor'ın onay akışını yeni bir sekmede açın ve depo erişimini ayarlayın veya başka bir Origin hesabı bağlayın. Depo yükleme hataları, **Yeniden Dene**, seçeneğini, başarılı ancak boş bir depo listesinden ayrı olarak gösterir.

Sonuç yüklemelerinin kimliğini doğrulamak için bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanın.

## Raporlar ve izinler {#reports-and-permissions}

Uygulamayı onaylarken, depoları bağlamak ve raporları yayınlamak için gereken izinleri verirsiniz:

| İzin | Kullanım amacı |
| --- | --- |
| Çekme istekleri: okuma | Raporlanan commit için açık çekme isteğini bul. |
| Çekme isteği incelemeleri: okuma ve yazma | Tuist Çalıştırma Raporu yorumunu oku, gönder ve güncelle. |
| Depo meta verileri: okuma | Depoları ve varsayılan dallarını keşfet. Origin tarafından otomatik olarak dahil edilir. |

Tuist'in kaynak kodunuza erişmesine veya çekme isteklerini birleştirme iznine ihtiyacı yoktur.

Sonuçları bir çekme isteğiyle ilişkilendirmek için yüklemeler, deponun Origin klon URL'sini, Git referansını ve tam commit SHA'sını içermelidir. Tuist, raporu yalnızca bunlar mevcut head commit'te tek bir açık çekme isteğini tanımladığında gönderir. Önceki commit'lerin sonuçları mevcut raporun üzerine yazmaz.

Origin kartı projeden depoya bağlantıları listeler. **Yönet → Bağlantıyı kaldır** uygulamayı kaldırmadan bir proje bağlantısında raporlamayı durdurmak için. Erişimini iptal etmek için uygulamayı Cursor'dan kaldırın; Tuist, kurulum bildirimini işlediğinde kurulumu ve proje bağlantılarını kaldırır.

## Kendi sunucunuzda barındırılan sunucular {#server-configuration}

Kendi Tuist sunucunuzu barındırıyorsanız, önce dağıtımınız için bir Origin uygulaması kaydedin ve yapılandırın. <.localized_link href="/guides/server/self-host/server#platform-origin">Origin kendi sunucunuzda barındırma talimatlarını</.localized_link> izleyin, ardından hesapları ve projeleri bağlamak için yukarıdaki kurulum adımlarına geri dönün.
