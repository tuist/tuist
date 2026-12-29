---
{
  "title": "Örtük içe aktarımlar",
  "titleTemplate": ":title · İncele · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist kullanarak örtük içe aktarımları nasıl bulacağınızı öğrenin."
}
---
# Örtük içe aktarımlar {#implicit-imports}

Ham Xcode projeleriyle bir Xcode proje grafiğini yönetmenin karmaşıklığını azaltmak için Apple, derleme sistemini bağımlılıkların örtük olarak tanımlanmasına olanak tanıyacak şekilde tasarladı. Bu, bir ürünün, örneğin bir uygulamanın, bağımlılığı açıkça bildirmese bile bir framework'e bağımlı olabileceği anlamına gelir. Küçük ölçekte bu sorun değildir, ancak proje grafiği karmaşıklaştıkça bu örtüklük, güvenilmez artımlı derlemeler veya önizlemeler ve kod tamamlama gibi düzenleyici tabanlı özelliklerde sorunlara yol açabilir.

Sorun şu ki, örtük bağımlılıkların oluşmasını engelleyemezsiniz. Herhangi bir geliştirici Swift koduna bir `import` ifadesi ekleyebilir ve örtük bağımlılık oluşturulmuş olur. İşte Tuist burada devreye giriyor. Tuist, projenizdeki kodu statik olarak analiz ederek örtük bağımlılıkları incelemenizi sağlayan bir komut sunar. Aşağıdaki komut, projenizin örtük bağımlılıklarını çıktı olarak verecektir:

```bash
tuist inspect dependencies --only implicit
```

Komut herhangi bir örtük içe aktırım tespit ederse, sıfırdan farklı bir çıkış koduyla sonlanır.

> [!TIP]
> **CI'da doğrulayın**
>
> Yeni kod uzak depoya her gönderildiğinde bu komutu <.localized_link href="/guides/integrations/continuous-integration">sürekli entegrasyon</.localized_link> komutunuzun bir parçası olarak çalıştırmanızı şiddetle tavsiye ederiz.


> [!WARNING]
> **Tüm örtük durumlar tespit edilemez**
>
> Tuist, örtük bağımlılıkları tespit etmek için statik kod analizine dayandığından tüm durumları yakalayamayabilir. Örneğin Tuist, koddaki derleyici yönergeleri aracılığıyla yapılan koşullu içe aktarımları anlayamaz.

