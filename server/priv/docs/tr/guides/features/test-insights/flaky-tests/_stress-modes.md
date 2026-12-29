### Etkinleştirme {#enabling-stress-testing}

Kontrol mekanizması varsayılan olarak devre dışıdır. Bir mod belirleyin:

- **`report`**: Her kararsız test senaryosu için uyarı verir. Çalıştırma yine de kendi sonucuna göre tamamlanır.
- **`enforce`**: Kararsız bir test senaryosu çalıştırmayı başarısız kılar ve başarısız bir testle aynı çıkış kodunu döndürür.

`enforce` modunun neleri engelleyeceğini görmek için birkaç hafta boyunca `report` moduyla başlayın.
