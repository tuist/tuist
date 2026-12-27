## Kararsız testleri yönetme {#managing-flaky-tests}

Kuruluşunuzun kenar çubuğundaki <.localized_link href="/guides/features/automations#individual-tests">Otomasyonlar</.localized_link> bölümünü açın ve algılama kuralını bulmak için projeye göre filtreleyin. Düzenlemeden önce **Nerede** olduğunu kontrol edin: değişiklikler kuralın kapsadığı her projeye uygulanır.

### Otomatik temizleme {#automatic-clearing}

Tespit ve temizleme işlemleri bir **otomasyon uyarısı** üzerinden projede çalışır. Her proje, varsayılan bir "Kararsız test tespiti" otomasyonuna sahiptir; bu otomasyonun *tetikleyicisi* bir testi kararsız olarak işaretler ve *kurtarma adımı* test yapılandırılmış kurtarma penceresi boyunca (varsayılan **14 gün**) yeniden tetiklenmeden geçtikten sonra işareti kaldırır. Yapılandırmayı **Otomasyonlar** altından düzenleyerek kurtarma penceresini değiştirebilir, kurtarma eylemlerini (örneğin, testi karantinadan da çıkarabilir) değiştirebilir veya kurtarmayı tamamen devre dışı bırakarak testlerin siz manuel olarak temizleyene kadar kararsız olarak işaretli kalmasını sağlayabilirsiniz.

### Manuel yönetim {#manual-management}

Testleri test senaryosu detay sayfasından manuel olarak kararsız olarak işaretleyebilir veya işaretini kaldırabilirsiniz. Bu durum şu durumlarda kullanışlıdır:
- Bir düzeltme üzerinde çalışırken bilinen bir kararsız testi kabul etmek istediğinizde
- Altyapı sorunları nedeniyle bir test yanlışlıkla işaretlendiğinde
