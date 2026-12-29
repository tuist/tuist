---
{
  "title": "Diller",
  "titleTemplate": ":title · Katkıda Bulunanlar · Tuist",
  "description": "Tuist'in yeni dilleri desteklemesine ve yerelleştirme bağlamını iyileştirmesine yardımcı olun."
}
---
# Diller {#translate}

Diller anlaşmanın önünde bir engel olabilir. Tuist'in mümkün olduğunca çok kişiye ulaşmasını sağlamak istiyoruz. Tuist'in henüz desteklemediği bir dili konuşuyorsanız, İngilizce kaynağı ve [Glossia](https://glossia.ai) onun çeviri için kullandığı yerelleştirme bağlamını iyileştirerek Tuist'in o dili konuşmasına yardımcı olabilirsiniz.

Dil desteği sürekli bir çaba gerektirdiğinden, dilleri yalnızca onları sürdürmemize yardımcı olmaya istekli katkıda bulunanlar gördükçe ekliyoruz. Şu anda aşağıdaki diller desteklenmektedir:

- İngilizce
- Arapça
- İspanyolca
- Japonca
- Gürcüce
- Korece
- Rusça
- Kantonca
- Basitleştirilmiş Çince
- Geleneksel Çince

> [!TIP]
> **Yeni bir dil talep edin**
>
> Tuist'in yeni bir dili desteklemesinden fayda geleceğine inanıyorsanız, lütfen yeni bir [topluluk forumunda yeni bir konu](https://community.tuist.io/c/general/4) toplulukla tartışmak üzere.


## Nasıl yardımcı olabilirsiniz {#how-to-translate}

Tuist dil desteği depo üzerinden yürütülür. Katkıda bulunanlar İngilizce kaynağı ve çeviri bağlamını günceller ve [Glossia](https://glossia.ai) yerelleştirilmiş dosyaları otomatik olarak oluşturur.

İş akışı şu şekildedir:

1. İngilizce kaynak içeriği güncelleyin.
2. Çevirmenlerin daha fazla yönlendirmeye ihtiyacı varsa ilgili `L10N.md` bağlamı güncelleyin.
3. Bu kaynak değişikliklerini içeren bir çekme isteği açın.
4. Değişiklikler `main`,

> [ üzerine geldikten sonra Glossia değişenleri çevirir ve güncellenmiş yerelleştirilmiş dosyalarla açık bir çeviri çekme isteği tutar.]
> **!WARNING**
>
> Oluşturulan yerelleştirilmiş içeriği değiştirmeyin


## Oluşturulan yerelleştirilmiş içeriği doğrudan düzenlemeyin. Bunun yerine İngilizce kaynağı ve dil bağlamını güncelleyin. {#l10n-md-structure}

`L10N.md` dosyalarına ulaştıktan sonra, Glossia'nın çeviri yaparken kullandığı bağlamı ilgili dosyalar tanımlar. Bunları, farklı dizin seviyelerinde bulunabilen kapsamlı dil talimatları olarak düşünmek en kolay yoldur.

 dosyaları, Glossia'nın çeviri sırasında kullandığı bağlamı tanımlar. Bunları, farklı dizin seviyelerinde bulunabilen kapsamlı dil talimatları olarak düşünmek en kolay yoldur.

```text
.
|-- L10N.md
|-- server
|   |-- L10N.md
|   |-- L10N
|   |   `-- es.md
|   `-- priv
|       `-- gettext
|           `-- marketing.pot
```


## Örneğin: {#directory-context}

Glossia, depo kökünden çevrilen dizine kadar ilerler ve bu yolda bulduğu her `L10N.md` dosyayı birleştirir.

Yukarıdaki örnekte:

- `L10N.md` genel düzeyde uygulanır.
- `server/L10N.md` sunucuya özgü bağlam ekler.
- `server/L10N/es.md` aynı alan için yalnızca İspanyolcaya özgü geçersiz kılmalar ekler.

Bu, bağlamı ait olduğu yere yerleştirebileceğiniz anlamına gelir:

- kök dizinde depo genelinde yönergeler
- alt dizinde alana özgü yönergeler
- için dile özgü yönergeler `L10N/<locale>.md`
