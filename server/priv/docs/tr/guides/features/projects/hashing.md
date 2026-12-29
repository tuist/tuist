---
{
  "title": "Hashing",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist hashing'in ikili önbellekleme ve seçici testi nasıl mümkün kıldığı."
}
---
# Hashing {#hashing}

gibi özellikler <.localized_link href="/guides/features/cache">önbellekleme</.localized_link> veya seçici test çalıştırma, bir hedefin değişip değişmediğini belirlemek için bir yol gerektirir. Tuist, bir hedefin değişip değişmediğini belirlemek için bağımlılık grafiğindeki her hedef için bir hash hesaplar. Hash, aşağıdaki özniteliklere göre hesaplanır:

- Hedefin öznitelikleri (örn. ad, platform, ürün vb.)
- Hedefin dosyaları
- Hedefin bağımlılıklarının hash'i

## Önbellek öznitelikleri {#cache-attributes}

Ayrıca, şunun için hash hesaplanırken <.localized_link href="/guides/features/cache">önbellekleme</.localized_link>, aşağıdaki özniteliklerin de hash'i hesaplanır.

### Swift sürümü {#swift-version}

Hedefler ve ikili dosyalar arasındaki Swift sürümü uyuşmazlıklarından kaynaklanan derleme hatalarını önlemek için `/usr/bin/xcrun swift --version` komutu çalıştırılarak elde edilen Swift sürümünün hash'ini hesaplıyoruz.

> [!NOTE]
> **Modül kararlılığı**
>
> İkili önbelleklemenin önceki sürümleri, şunu etkinleştirmek için `BUILD_LIBRARY_FOR_DISTRIBUTION` derleme ayarını kullanıyordu: [modül kararlılığını](https://www.swift.org/blog/library-evolution#enabling-library-evolution-support) ve ikili dosyaların herhangi bir derleyici sürümüyle kullanılmasını sağlıyordu. Ancak, modül kararlılığını desteklemeyen hedefleri olan projelerde derleme sorunlarına yol açıyordu. Oluşturulan ikili dosyalar, kendilerini derlemek için kullanılan Swift sürümüne bağlıdır ve Swift sürümü, projeyi derlemek için kullanılan sürümle eşleşmelidir.


### Yapılandırma {#configuration}

Önbellek hash'lerini hesaplarken Tuist, her projenin ve hedefin ayarlarını çözümlenmiş derleme yapılandırmasına göre kapsar. Bu, `--configuration` ile adlandırılan yapılandırmadır; aksi takdirde projenin `defaultConfiguration` değeri, o da değilse ilk hata ayıklama yapılandırmasıdır. Tuist, bu yapılandırmanın adını, varyantını, derleme ayarlarını ve yapılandırma dosyası içeriklerini, ona uygulanan paylaşılan temel ayarlarla birlikte hash'ler. Başka bir yapılandırma eklemek, kaldırmak veya değiştirmek, çözümlenmiş yapılandırmanın önbellek hash'lerini etkilemez. Yalnızca çözümlenmiş yapılandırma önemli olduğundan, açık bir `--configuration` ile doldurulan bir önbellek, bayrağı geçirmeden aynı yapılandırmaya çözümlenen bir komut tarafından okunabilir.

## Hata ayıklama {#debugging}

Önbellekleme kullanırken ortamlar arası veya çağrılar arası deterministik olmayan davranışlar fark ederseniz, bu durum ortamlar arasındaki farklılıklardan veya hash mantığındaki bir hatadan kaynaklanıyor olabilir. Sorunu hata ayıklamak için aşağıdaki adımları izlemenizi öneririz:

1. `tuist hash cache` veya `tuist hash selective-testing` (<.localized_link href="/guides/features/cache">Binary Caching</.localized_link> veya <.localized_link href="/guides/features/selective-testing">seçici test</.localized_link> için karmalar) komutlarını çalıştırın, karmaları kopyalayın, proje dizinini yeniden adlandırın ve komutu tekrar çalıştırın. Karmalar eşleşmelidir.
2. Hash'ler eşleşmiyorsa, oluşturulan proje büyük olasılıkla ortama bağımlıdır. Her iki durumda da `tuist graph --format json` çalıştırın ve grafikleri karşılaştırın. Alternatif olarak, projeleri oluşturun ve `project.pbxproj` dosyalarını şu gibi bir diff aracıyla karşılaştırın: [Diffchecker](https://www.diffchecker.com).
3. Hash'ler aynıysa ancak ortamlar arasında farklılık gösteriyorsa (örneğin, CI ve yerel), aynı [yapılandırma](#configuration) ve [Swift sürümü](#swift-version) değerlerinin her yerde kullanıldığından emin olun. Swift sürümü Xcode sürümüne bağlıdır, bu nedenle Xcode sürümlerinin eşleştiğini doğrulayın.

Hash'ler hala deterministik değilse bize bildirin, hata ayıklamada yardımcı olabiliriz.


> [!NOTE]
> **Daha iyi bir hata ayıklama deneyimi planlanıyor**
>
> Hata ayıklama deneyimimizi iyileştirmek yol haritamızda yer alıyor. Farklılıkları anlamak için bağlamdan yoksun olan print-hashes komutunun yerini, hash'ler arasındaki farklılıkları göstermek için ağaç benzeri bir yapı kullanan daha kullanıcı dostu bir komut alacak.
