---
{
  "title": "Sorun bildirimi",
  "titleTemplate": ":title · Katkıda Bulunanlar · Tuist",
  "description": "Hataları bildirerek Tuist'e nasıl katkıda bulunabileceğinizi öğrenin"
}
---
# Sorun bildirimi {#issue-reporting}

Tuist kullanıcısı olarak hatalarla veya beklenmeyen davranışlarla karşılaşabilirsiniz.
Bu durumlarla karşılaşırsanız, düzeltebilmemiz için bize bildirmenizi öneririz.

## GitHub Issues, bilet takip platformumuzdur {#github-issues-is-our-ticketing-platform}

Sorunlar GitHub üzerinde [GitHub Issues](https://github.com/tuist/tuist/issues) Slack veya diğer platformlarda değil. GitHub, sorunları izlemek ve yönetmek için daha elverişlidir, kod tabanına daha yakındır ve sorunun durumunu takip etmemize olanak tanır. Ayrıca, sorunun detaylı bir şekilde açıklanmasını teşvik ederek raporlayan kişiyi sorun üzerinde düşünmeye ve daha fazla bağlam sunmaya yönlendirir.

## Bağlam çok önemlidir {#context-is-crucial}

Yeterli bağlam içermeyen bir sorun eksik kabul edilir ve yazardan ek bağlam istenir. Sağlanmazsa sorun kapatılır. Şöyle düşünün: ne kadar çok bağlam sağlarsanız, sorunu anlamamız ve düzeltmemiz o kadar kolay olur. Sorununuzun düzeltilmesini istiyorsanız mümkün olduğunca çok bağlam sağlayın. Aşağıdaki soruları yanıtlamayı deneyin:

- Ne yapmaya çalışıyordunuz?
- Grafiğiniz nasıl görünüyor?
- Hangi Tuist sürümünü kullanıyorsunuz?
- Bu durum sizi engelliyor mu?

Ayrıca minimal bir  **yeniden üretilebilir proje**.

## Yeniden üretilebilir proje {#reproducible-project}

### Yeniden üretilebilir proje nedir? {#what-is-a-reproducible-project}

Yeniden üretilebilir proje, bir sorunu göstermek için kullanılan küçük bir Tuist projesidir - genellikle bu sorun Tuist'teki bir hatadan kaynaklanır. Yeniden üretilebilir projeniz, hatayı net bir şekilde göstermek için gereken asgari özellikleri içermelidir.

### Neden yeniden üretilebilir bir test senaryosu oluşturmalısınız? {#why-should-you-create-a-reproducible-test-case}

Yeniden üretilebilir bir proje, bir sorunun nedenini yalıtmamıza olanak tanır; bu da düzeltmeye giden yoldaki ilk adımdır! Herhangi bir hata raporunun en önemli kısmı, hatayı yeniden üretmek için gereken kesin adımları açıklamaktır.

Yeniden üretilebilir proje, hataya neden olan belirli bir ortamı paylaşmak için harika bir yoldur. Yeniden üretilebilir projeniz, size yardım etmek isteyen insanlara yardım etmenin en iyi yoludur.

### Yeniden üretilebilir bir proje oluşturma adımları {#steps-to-create-a-reproducible-project}

- Yeni bir git deposu oluşturun.
- kullanarak bir proje başlatın `tuist init` depo dizininde.
- Karşılaştığınız hatayı yeniden oluşturmak için gereken kodu ekleyin.
- Kodu yayınlayın (bunun için GitHub hesabınız iyi bir yerdir) ve ardından bir sorun oluştururken ona bağlantı verin.

### Yeniden üretilebilir projelerin faydaları {#benefits-of-reproducible-projects}

- **Daha dar kapsam:** Hata dışındaki her şeyi kaldırarak, hatayı bulmak için detaylarda arama yapmanıza gerek kalmaz.
- **Gizli kodu yayınlamaya gerek yok:** Ana sitenizi yayınlayamayabilirsiniz (çeşitli nedenlerle). Küçük bir bölümünü yeniden üretilebilir bir test senaryosu olarak yeniden oluşturmak, gizli kodların herhangi birini açığa çıkarmadan bir sorunu herkese açık olarak göstermenize olanak tanır.
- **Hatanın kanıtı:** Bazen bir hata, makinenizdeki bazı ayarların birleşiminden kaynaklanır. Yeniden üretilebilir bir test senaryosu, katkıda bulunanların derlemenizi indirip kendi makinelerinde de test etmelerine olanak tanır. Bu, bir sorunun nedenini doğrulamaya ve daraltmaya yardımcı olur.
- **Hatanızı düzeltmek için yardım alın:** Başka biri sorunuzu yeniden üretebilirse, sorunu çözme olasılıkları oldukça yüksektir. Bir hatayı, önce onu yeniden üretemeden düzeltmek neredeyse imkansızdır.
