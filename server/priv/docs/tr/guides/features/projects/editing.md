---
{
  "title": "Düzenleme",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist proje manifestlerini Xcode otomatik tamamlama ve derleme doğrulaması ile düzenleyin."
}
---
# Düzenleme {#editing}

Geleneksel Xcode projelerinin veya Swift Paketlerinin aksine,
değişiklikler Xcode arayüzü üzerinden yapılırken,
Tuist tarafından yönetilen projeler, şu dosyalarda bulunan Swift kodu ile tanımlanır **manifest dosyaları**.
Swift Paketlerine ve `Package.swift` dosyasına aşinaysanız,
yaklaşım oldukça benzerdir.

Bu dosyaları herhangi bir metin düzenleyici kullanarak düzenleyebilirsiniz,
ancak bunun için Tuist tarafından sağlanan iş akışını kullanmanızı öneririz,
`tuist edit`.
Bu iş akışı, tüm manifest dosyalarını içeren bir Xcode projesi oluşturur ve bunları düzenlemenize ve derlemenize olanak tanır.
Xcode kullanımı sayesinde,
şu avantajların tümünden yararlanırsınız **kod tamamlama, sözdizimi vurgulama ve hata denetimi**.

## Projeyi düzenleme {#edit-the-project}

Projenizi düzenlemek için bir Tuist proje dizininde veya bir alt dizinde aşağıdaki komutu çalıştırabilirsiniz:

```bash
tuist edit
```

Bu komut, genel bir dizinde bir Xcode projesi oluşturur ve onu Xcode'da açar.
Proje, tüm manifestlerinizin geçerli olduğundan emin olmak için derleyebileceğiniz bir `Manifests` dizini içerir.

> [!NOTE]
> **Glob ile çözümlenen manifestler**
>
> `tuist edit`, projenin kök dizininden (`Tuist.swift` dosyasını içeren dizin) `**/{Manifest}.swift` globunu kullanarak dahil edilecek manifestleri çözümler. Projenin kökünde geçerli bir `Tuist.swift` dosyası olduğundan emin olun.


### Manifest dosyalarını yok sayma {#ignoring-manifest-files}

Projeniz, gerçek Tuist manifesti olmayan alt dizinlerde manifest dosyalarıyla aynı ada sahip (örneğin, `Project.swift`) Swift dosyaları içeriyorsa, bunları düzenleme projesinden hariç tutmak için projenizin kökünde bir `.tuistignore` dosyası oluşturabilirsiniz.

`.tuistignore` dosyası, hangi dosyaların yok sayılması gerektiğini belirtmek için glob desenleri kullanır:

```gitignore
# Ignore all Project.swift files in the Sources directory
Sources/**/Project.swift

# Ignore specific subdirectories
Tests/Fixtures/**/Workspace.swift
```

Bu durum, Tuist manifest dosyalarıyla aynı adlandırma kuralını tesadüfen kullanan test sabitleri veya örnek kodlarınız olduğunda özellikle kullanışlıdır.

## Düzenleme ve oluşturma iş akışı {#edit-and-generate-workflow}

Fark etmiş olabileceğiniz gibi, düzenleme işlemi oluşturulan Xcode projesinden yapılamaz.
Bu, oluşturulan projenin Tuist'e bağımlı olmasını önlemek için tasarlanmıştır,
bu da gelecekte Tuist'ten çok az çabayla geçiş yapabilmenizi sağlar.

Bir proje üzerinde çalışırken, projeyi düzenlemek için bir Xcode projesi almak üzere bir terminal oturumundan `tuist edit` komutunu çalıştırmanızı ve `tuist generate` komutunu çalıştırmak için başka bir terminal oturumu kullanmanızı öneririz.
