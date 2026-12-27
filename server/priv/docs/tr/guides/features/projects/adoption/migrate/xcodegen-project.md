---
{
  "title": "XcodeGen projesini geçirin",
  "titleTemplate": ":title · Geçiş · Benimseme · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Projelerinizi XcodeGen'den Tuist'e nasıl geçireceğinizi öğrenin."
}
---
# XcodeGen projesini geçirin {#migrate-an-xcodegen-project}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) proje oluşturma aracıdır ve YAML'ı [yapılandırma biçimi olarak](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) kullanarak Xcode projelerini tanımlar. Pek çok kuruluş **Xcode projeleriyle çalışırken ortaya çıkan sık Git çakışmalarından kaçmak için onu benimsedi.** Ancak sık Git çakışmaları, kuruluşların yaşadığı pek çok sorundan sadece biridir. Xcode, geliştiricileri ölçekli projeleri sürdürmeyi ve optimize etmeyi zorlaştıran birçok karmaşıklığa ve örtük yapılandırmaya maruz bırakır. XcodeGen, tasarımı gereği bu konuda yetersiz kalır çünkü o bir proje yöneticisi değil, Xcode projeleri üreten bir araçtır. Xcode projeleri oluşturmanın ötesinde size yardımcı olacak bir araca ihtiyacınız varsa, Tuist'i düşünmek isteyebilirsiniz. Tuist'i kullanmak için geçiş yapmanız şart değil: [XcodeGen vs Tuist](https://tuist.dev/compare/xcodegen) Xcode önbelleği ve derleme içgörüleri gibi hangi özelliklerin bir XcodeGen projesiyle çalıştığını ve geçişin ne zaman anlamlı olduğunu açıklar.

> [!TIP]
> **YAML yerine Swift**
>
> Pek çok kuruluş, yapılandırma biçimi olarak Swift kullandığı için Tuist'i de bir proje oluşturma aracı olarak tercih etmektedir. Swift, geliştiricilerin aşina olduğu ve Xcode'un otomatik tamamlama, tür denetimi ve doğrulama özelliklerini kullanma kolaylığı sağlayan bir programlama dilidir.


Aşağıda, projelerinizi XcodeGen'den Tuist'e geçirmenize yardımcı olacak bazı hususlar ve yönergeler bulabilirsiniz.

## Proje oluşturma {#project-generation}

Hem Tuist hem de XcodeGen, proje tanımınızı Xcode projelerine ve çalışma alanlarına dönüştüren bir `generate` komutu sağlar.

::: code-group

```bash [XcodeGen]
xcodegen generate
```

```bash [Tuist]
tuist generate
```
<!-- -->
:::

Fark, düzenleme deneyiminde yatmaktadır. Tuist ile, anında açılıp üzerinde çalışmaya başlayabileceğiniz bir Xcode projesi oluşturan `tuist edit` komutunu çalıştırabilirsiniz. Bu, projenizde hızlı değişiklikler yapmak istediğinizde özellikle kullanışlıdır.

## `project.yaml` {#projectyaml}

XcodeGen'in `project.yaml` açıklama dosyası `Project.swift` olur. Ayrıca, projelerin çalışma alanlarında nasıl gruplandırılacağını özelleştirmek için bir `Workspace.swift` dosyanız olabilir. Diğer projelerden hedeflere referans veren hedeflere sahip bir `Project.swift` projeniz de olabilir. Bu durumlarda Tuist, tüm projeleri içeren bir Xcode Çalışma Alanı oluşturur.

::: code-group

```bash [XcodeGen directory structure]
/
  project.yaml
```

```bash [Tuist directory structure]
/
  Tuist.swift
  Project.swift
  Workspace.swift
```
<!-- -->
:::

> [!TIP]
> **Xcode'un dili**
>
> Hem XcodeGen hem de Tuist Xcode'un dilini ve kavramlarını benimser. Ancak Tuist'in Swift tabanlı yapılandırması, Xcode'un otomatik tamamlama, tür denetimi ve doğrulama özelliklerini kullanma kolaylığını sağlar.


## Tanım şablonları {#spec-templates}

YAML'ın proje yapılandırması için bir dil olarak dezavantajlarından biri, kutudan çıktığı haliyle YAML dosyaları arasında yeniden kullanımı desteklememesidir. Bu, projeleri tanımlarken sıkça karşılaşılan bir ihtiyaçtır ve XcodeGen bunu kendi özel çözümü olan *"şablonlar"*. Tuist'te ise yeniden kullanılabilirlik dilin kendisine, yani Swift'e ve <.localized_link href="/guides/features/projects/code-sharing">proje tanımı yardımcıları</.localized_link> adlı Swift modülü aracılığıyla yerleşiktir ve tüm manifest dosyalarınızda kodu yeniden kullanmanıza olanak tanır.

::: code-group
```swift [Tuist/ProjectDescriptionHelpers/Target+Features.swift]
import ProjectDescription

extension Target {
  /**
    This function is a factory of targets that together represent a feature.
  */
  static func featureTargets(name: String) -> [Target] {
    // ...
  }
}
```
```swift [Project.swift]
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(name: "MyProject",
                      targets: Target.featureTargets(name: "MyFeature"))
```
:::
