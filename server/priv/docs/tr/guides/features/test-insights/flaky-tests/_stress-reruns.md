### Her test kaç kez yeniden çalıştırılır {#stress-reruns}

Test senaryosunun ilk çalıştırmada ne kadar sürdüğüne bağlıdır:

| İlk çalıştırma | Yeniden çalıştırmalar |
| --- | --- |
| 5 saniyeye kadar | 10 |
| 10 saniyeye kadar | 5 |
| 30 saniyeye kadar | 3 |
| 5 dakikaya kadar | 2 |
| 5 dakikadan fazla | Yeniden çalıştırılmaz |

Çalıştırma, hangisi önce gerçekleşirse 200 test senaryosunda veya 10 dakikada durur ve hangi sınıra ulaştığını belirtir.
