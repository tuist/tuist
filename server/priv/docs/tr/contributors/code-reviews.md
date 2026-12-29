---
{
  "title": "Kod incelemeleri",
  "titleTemplate": ":title · Katkıda Bulunanlar · Tuist",
  "description": "Kod inceleyerek Tuist'e nasıl katkıda bulunabileceğinizi öğrenin"
}
---
# Kod incelemeleri {#code-reviews}

Pull request'leri incelemek yaygın bir katkı türüdür. Sürekli entegrasyon (CI) kodun yapması gerekeni yaptığını sağlasa da bu yeterli değildir. Otomatikleştirilemeyen katkı özellikleri vardır: tasarım, kod yapısı ve mimarisi, test kalitesi veya yazım hataları. Aşağıdaki bölümler, kod inceleme sürecinin farklı yönlerini temsil etmektedir.

## Okunabilirlik {#readability}

Kod, niyetini net bir şekilde ifade ediyor mu? **Kodun ne yaptığını anlamak için çok fazla zaman harcamanız gerekiyorsa, kod uygulamasının iyileştirilmesi gerekir.** Kodu, anlaşılması daha kolay küçük soyutlamalara bölmeyi önerin. Alternatif olarak, son çare olarak, yazarın arkasındaki mantığı açıklayan bir yorum eklemesini önerebilirsiniz. Yakın gelecekte, pull request açıklaması gibi herhangi bir bağlam olmadan kodu anlayıp anlayamayacağınızı kendinize sorun.

## Küçük pull request'ler {#small-pull-requests}

Büyük pull request'leri incelemek zordur ve ayrıntıları gözden kaçırmak daha kolaydır. Bir pull request çok büyük ve yönetilemez hale gelirse, yazardan onu parçalara bölmesini isteyin.

> [!NOTE]
> **İstisnalar**
>
> Pull request'i bölmenin mümkün olmadığı birkaç senaryo vardır; örneğin değişiklikler birbirine sıkı sıkıya bağlıysa ve bölünemiyorsa. Bu durumlarda, yazar değişikliklerin ve bunların arkasındaki mantığın net bir açıklamasını sağlamalıdır.


## Tutarlılık {#consistency}

Değişikliklerin projenin geri kalanıyla tutarlı olması önemlidir. Tutarsızlıklar bakımı karmaşıklaştırır, bu nedenle bunlardan kaçınmalıyız. Kullanıcıya mesaj göstermek veya hataları raporlamak için bir yaklaşım varsa, buna bağlı kalmalıyız. Yazar projenin standartlarına katılmıyorsa, onları daha fazla tartışabileceğimiz bir issue açmaya yönlendirin.

## Testler {#tests}

Testler, kodu güvenle değiştirmenizi sağlar. Pull request'lerdeki kod test edilmeli ve tüm testler geçmelidir. İyi bir test, tutarlı bir şekilde aynı sonucu üreten, anlaşılması ve bakımı kolay olan testtir. İnceleyiciler, inceleme süresinin çoğunu uygulama kodunda geçirir, ancak testler de kod oldukları için en az o kadar önemlidir.

## Yıkıcı değişiklikler {#breaking-changes}

Yıkıcı değişiklikler, Tuist kullanıcıları için kötü bir deneyimdir. Katkılar, kesinlikle gerekli olmadıkça yıkıcı değişiklikler getirmekten kaçınmalıdır. Tuist arayüzünü yıkıcı bir değişikliğe başvurmadan geliştirmek için kullanabileceğimiz birçok dil özelliği vardır. Bir değişikliğin yıkıcı olup olmadığı her zaman açık olmayabilir. Değişikliğin yıkıcı olup olmadığını doğrulamanın bir yolu, Tuist'i fixtures dizinindeki fixture projelere karşı çalıştırmaktır. Bu, kendimizi kullanıcının yerine koymayı ve değişikliklerin onları nasıl etkileyeceğini hayal etmeyi gerektirir.
