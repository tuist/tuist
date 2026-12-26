---
{
  "title": "Dizin yapısı",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist projelerinin yapısını ve bunları nasıl düzenleyeceğinizi öğrenin."
}
---
# Dizin yapısı {#directory-structure}

Tuist projeleri genellikle Xcode projelerinin yerini almak için kullanılsa da bu kullanım durumuyla sınırlı değildir. Tuist projeleri aynı zamanda SPM paketleri, şablonlar, eklentiler ve görevler gibi diğer proje türlerini oluşturmak için de kullanılır. Bu belge, Tuist projelerinin yapısını ve bunların nasıl düzenleneceğini açıklar. İlerleyen bölümlerde şablonların, eklentilerin ve görevlerin nasıl tanımlanacağına değineceğiz.

## Standart Tuist projeleri {#standard-tuist-projects}

Tuist projeleri **Tuist tarafından oluşturulan en yaygın proje türüdür.** Bunlar diğerlerinin yanı sıra uygulama, framework ve kütüphane oluşturmak için kullanılır. Xcode projelerinin aksine, Tuist projeleri Swift ile tanımlanır; bu da onları daha esnek ve bakımı daha kolay hale getirir. Tuist projeleri aynı zamanda daha bildirimseldir, bu da anlaşılmasını ve analiz edilmesini kolaylaştırır. Aşağıdaki yapı, bir Xcode projesi oluşturan tipik bir Tuist projesini göstermektedir:

```bash
Tuist.swift
Tuist/
  Package.swift
  ProjectDescriptionHelpers/
Projects/
  App/
    Project.swift
  Feature/
    Project.swift
Workspace.swift
```

- **Tuist dizini:** Bu dizinin iki amacı vardır. İlk olarak,  **projenin kök dizininin nerede bulunduğunu**. Bu, proje kök dizinine göreli yollar oluşturmayı ve ayrıca proje içindeki herhangi bir dizinden Tuist komutlarını çalıştırmayı sağlar. İkinci olarak, aşağıdaki dosyalar için bir kapsayıcıdır:
  - **ProjectDescriptionHelpers:** Bu dizin, tüm manifest dosyaları arasında paylaşılan Swift kodunu içerir. Manifest dosyaları, bu dizinde tanımlanan kodu kullanmak için `import ProjectDescriptionHelpers` kullanabilir. Kod paylaşımı, tekrarları önlemek ve projeler arasında tutarlılığı sağlamak için faydalıdır.
  - **Package.swift:** Bu dosya, Tuist'in bunları Xcode projeleri ve target'ları (şunun gibi [CocoaPods](https://cocoapods.org)) yapılandırılabilir ve optimize edilebilir. Daha fazla bilgi için <.localized_link href="/guides/features/projects/dependencies">buradan</.localized_link>.

- **Kök dizin**: `Tuist` dizinini de içeren proje kök dizini.
  - <.localized_link href="/guides/features/projects/manifests#tuistswift"><strong>Tuist.swift:</strong></.localized_link> Bu dosya, tüm projeler, çalışma alanları ve ortamlar arasında paylaşılan Tuist yapılandırmasını içerir. Örneğin, şemaların otomatik oluşturulmasını devre dışı bırakmak veya projelerin dağıtım hedefini tanımlamak için kullanılabilir.
  - <.localized_link href="/guides/features/projects/manifests#workspaceswift"><strong>Workspace.swift:</strong></.localized_link> Bu manifest bir Xcode çalışma alanını temsil eder. Diğer projeleri gruplamak için kullanılır ve ayrıca ek dosyalar ve şemalar ekleyebilir.
  - <.localized_link href="/guides/features/projects/manifests#projectswift"><strong>Project.swift:</strong></.localized_link> Bu manifest bir Xcode projesini temsil eder. Projenin parçası olan target'ları ve bağımlılıklarını tanımlamak için kullanılır.

Yukarıdaki projeyle etkileşime girerken, komutlar çalışma dizininde veya `--path` bayrağı aracılığıyla belirtilen dizinde bir `Workspace.swift` veya `Project.swift` dosyası bulmayı bekler. Manifest, projenin kök dizinini temsil eden bir `Tuist` dizini içeren bir dizinde veya bu dizinin alt dizininde bulunmalıdır.

> [!TIP]
> Xcode çalışma alanları, birleştirme çakışmalarının olasılığını azaltmak için projeleri birden fazla Xcode projesine bölmeye olanak tanır. Eğer çalışma alanlarını bu amaçla kullanıyorsanız, Tuist'te bunlara ihtiyacınız yok. Tuist, bir projeyi ve bağımlılıklarının projelerini içeren bir çalışma alanını otomatik olarak oluşturur.


## Swift Package <Badge type="warning" text="beta" /> {#swift-package-badge-typewarning-textbeta-}

Tuist ayrıca SPM paket projelerini de destekler. Bir SPM paketi üzerinde çalışıyorsanız, herhangi bir şeyi güncellemenize gerek kalmamalıdır. Tuist, kök `Package.swift` dosyanızı otomatik olarak algılar ve Tuist'in tüm özellikleri sanki bir `Project.swift` manifestiymiş gibi çalışır.

Başlamak için SPM paketinizde `tuist install` ve `tuist generate` komutlarını çalıştırın. Projeniz artık standart Xcode SPM entegrasyonunda göreceğiniz tüm şemalara ve dosyalara sahip olmalıdır. Ancak artık <.localized_link href="/guides/features/cache">`tuist cache`</.localized_link> komutunu da çalıştırabilir ve SPM bağımlılıklarınızın ve modüllerinizin büyük bir kısmını önceden derleterek sonraki derlemeleri son derece hızlı hale getirebilirsiniz.
