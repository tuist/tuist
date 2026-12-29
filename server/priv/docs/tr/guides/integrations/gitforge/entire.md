---
{
  "title": "Entire",
  "titleTemplate": ":title | Git forjları | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Tuist derleme, test, paket ve önizleme içgörülerini Entire Trails üzerinde yayınlayın."
}
---
# Entire entegrasyonu {#entire}

Tuist, derleme, test, önizleme ve paket içgörülerini açık ve taslak [Trails](https://docs.entire.com/guides/trails/overview) içindeki [Entire](https://entire.com) depololarında. Her Trail, çalışma raporu, başarısız ve kararsız testler için tüm değişiklik bulguları ve yeni içgörüler geldikçe Tuist'in her yükleme için yeni bir yorum göndermek yerine güncellediği bir özet yorum içeren bir Tuist geçidi alır.

Eklentiyi yüklemek derlemeleri veya testleri çalıştırmaz. Mevcut iş akışlarınız sonuçları Tuist'e yüklemeye devam eder ve entegrasyon bu sonuçları Trails'lerinize aktarır.

## Kurulum {#setup}

Tuist hesabının yöneticisi eklentiyi yükler, ardından <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link> ve <.localized_link href="/guides/integrations/gitforge/origin">Origin</.localized_link> entegrasyonlarında olduğu gibi depoları Tuist projelerine bağlar.

1. Hesabınızın **Ayarlar → Entegrasyonlar**.
2. Entire kartında **Entire eklentisini yükle**. Tuist ile paylaşmak istediğiniz Entire projesini ve depoları seçin.

   ![Hesap entegrasyonlarından Entire eklentisini yükleyin](/images/guides/integrations/gitforge/entire/integrations.png)

3. Tuist'e geri dönün ve **Yeni proje bağlantısı ekle**. Açılan listede **Bağlanacak depoyu seçin**, Tuist projenizi ve Entire deponuzu seçin, ardından **Bağlantı Oluştur**. Yalnızca bir Tuist projesi varsa otomatik olarak seçilir.

   ![Bir Tuist projesini Entire deposuna bağlayın](/images/guides/integrations/gitforge/entire/add-project-connection.png)

4. Mevcut, kimliği doğrulanmış Tuist komutlarınızla CI'dan sonuç yüklemeye devam edin; örneğin bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanarak. Tuist sonuçları her Trail'in geçerli head commit'iyle eşleştirir, bu nedenle Entire'ye özgü bayraklara gerek yoktur.

Bir Tuist projesi, Entire deposu bir GitHub deposunu yansıttığında faydalı olan Entire'ye yayınlamanın yanı sıra GitHub bağlantısını da koruyabilir. Entegrasyon, Tuist'in CI yürütücüsünü gerektirmez veya CI sağlayıcınızı değiştirmez.

## Raporlar ve izinler {#reports-and-permissions}

Eklentiyi yüklerken, Trails'leri bulmak ve raporları yayınlamak için ihtiyaç duyduğu izinleri verirsiniz:

| İzin | Kullanım amacı |
| --- | --- |
| Depo içerikleri: okuma | Trail olaylarını alın ve head commit'leri ile açık ve taslak Trails'leri bulun. |
| Kontroller: yazma | Tuist geçidini Trail'in head commit'inde yayınlayın. |
| Bulgular: yazma | Başarısız ve kararsız testleri bulgu olarak yayınlayın ve daha yeni bir raporun değiştirdiği bulguları çözün. |
| Tartışmalar: yazma | Özet yorumu gönderin ve güncelleyin. Bu olmadan, Tuist yine de geçidi ve bulguları yayınlar. |

Tuist'in kaynak kodunuza yazma erişimine veya Trails'leri birleştirme iznine ihtiyacı yoktur.

Tuist, her Trail üzerinde üç şey yayınlar:

- **Geçit:** Tuist kontrolü,  **Geçitler** çalıştırma raporu ve Tuist'teki proje bağlantısı ile birlikte görünür. Tuist eklentisi altında, bir GitHub yansımasının  **Kontroller** geçidinden ayrı olarak listelenir. `neutral` bir sonuçla tamamlanır ve Entire bunu geçti olarak gösterir, çünkü yüklenen sonuçlar Tuist'e beklenen her CI işinin tamamlanıp tamamlanmadığını bildirmez. Bulgular olsa bile birleştirmeyi engellemez; bu nedenle geçme/kalma zorunluluğu için CI sağlayıcınızın gerekli kontrollerini kullanmaya devam edin.
- **Bulgular:** başarısız testler ve kararsız testler, Tuist'teki test senaryolarına bağlanan bütün-değişiklik bulguları olarak görünür. Bulgular, Entire'nin Agent inceleme geçidine katkıda bulunmaz.
- **Özet yorum:** GitHub ve Origin'deki çekme isteği yorumu gibi, her proje her Trail için bir Tuist Çalıştırma Raporu yorumu tutar. Silerseniz, bir sonraki rapor bunu yeniden gönderir.

Yeni sonuçlar geldikçe, Tuist Trail'in mevcut head commit'i için güncellenmiş bir rapor yayımlar ve değiştirdiği bulguları çözümler. Yeniden denemeler, Entire'nin bir yayına verdiği yanıtın kaybolması durumunda bile yinelenen incelemeler, bulgular veya yorumlar oluşturmaz. Bir Trail'i açmak veya yeniden açmak, head commit'i için zaten yüklenmiş olan sonuçları alır. Geçerli head commit için hiçbir sonuç yoksa, Tuist yeni bir şey yayımlamaz, bu nedenle daha eski bir commit'in geçidi yeni head'in gereksinimlerini karşılayamaz. Kapatılmış ve birleştirilmiş Trail'ler güncellenmez.

Entire kartı, projeden depoya bağlantıları listeler. Eklentiyi kaldırmadan raporlamasını durdurmak için bir proje bağlantısında  **Yönet → Bağlantıyı kaldır** seçeneğini kullanın. Zaten yayımlanmış raporlar Entire'de kalır ve yeniden bağlanmak yeni raporlar başlatır. Eklentinin depo erişimini değiştirmek veya kaldırmak için Entire'deki projenin  **Eklentiler** ayarlarını kullanın.

## Kendi barındırılan sunucular {#server-configuration}

Kendi Tuist sunucunuzu barındırıyorsanız, önce dağıtımınız için bir Entire eklentisi kaydedin ve yapılandırın. <.localized_link href="/guides/server/self-host/server#platform-entire">Entire kendi sunucunuzda barındırma talimatlarını</.localized_link> izleyin, ardından hesapları ve projeleri bağlamak için yukarıdaki kurulum adımlarına dönün.
