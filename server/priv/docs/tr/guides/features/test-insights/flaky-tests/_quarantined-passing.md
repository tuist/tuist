### Karantinaya alınan testler neden başarılı görünebilir {#quarantined-passing}

- **Susturulmuş testler** hala çalıştırılır. Başarısız olan susturulmuş bir test,  **başarısız**  olarak test senaryosu çalıştırmasına kaydedilir ve kararsız olarak işaretlenir; her bir testin durumu yeniden yazılmaz. Üzerine yazılan şey  **genel test çalıştırmasıdır**: çalıştırmadaki her başarısız test senaryosu susturulmuşsa, çalıştırmanın tamamı başarılı olarak raporlanır, böylece susturulmuş hatalar CI'ı bozmaz.
- **Atlanan testler** hiç çalışmaz, bu nedenle gösterge paneli testin son gerçek çalıştırmasındaki durumu göstermeye devam eder. Bu anlık görüntü haftalar öncesine ait olabilir.
