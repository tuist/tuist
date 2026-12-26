---
{
  "title": "Günlüğe Kayıt",
  "titleTemplate": ":title · CLI · Katkıda Bulunanlar · Tuist",
  "description": "Tuist CLI'da günlüğe kaydetmenin nasıl çalıştığı ve katkıda bulunanlar için yönergeler."
}
---
# Günlüğe Kayıt {#logging}

CLI,  [swift-log](https://github.com/apple/swift-log) günlük kaydı arayüzünü benimsiyor. Paket, günlük kaydının uygulama ayrıntılarını soyutlayarak CLI'nin günlük kaydı arka ucundan bağımsız olmasını sağlar. Günlük kaydedici, görev yerelleri kullanılarak bağımlılık enjeksiyonu ile eklenir ve şu kullanılarak her yerden erişilebilir:

```bash
Logger.current
```

> [!NOTE]
> Görev yerelleri,  `Dispatch` veya ayrık görevler kullanıldığında değeri yaymaz, bu nedenle bunları kullanırsanız değeri alıp asenkron işleme aktarmanız gerekir.


## Neler günlüğe kaydedilmeli {#what-to-log}

Günlükler CLI'ın kullanıcı arayüzü değildir. Ortaya çıkan sorunları teşhis etmek için bir araçtır.
Bu nedenle, ne kadar çok bilgi sağlarsanız, o kadar iyi olur.
Yeni özellikler geliştirirken, beklenmedik bir davranışla karşılaşan bir geliştiricinin yerine kendinizi koyun ve onlara hangi bilgilerin yardımcı olacağını düşünün.
Doğru  [günlük seviyesini](https://www.swift.org/documentation/server/guides/libraries/log-levels.html) kullandığınızdan emin olun. Aksi takdirde geliştiriciler gürültüyü filtreleyemez.
