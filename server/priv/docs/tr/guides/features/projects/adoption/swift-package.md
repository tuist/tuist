---
{
  "title": "Tuist'i Swift Package ile Kullanma",
  "titleTemplate": ":title · Benimseme · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'i bir Swift Package ile nasıl kullanacağınızı öğrenin."
}
---
# Tuist'i Swift Package ile Kullanma <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuist, projeleriniz için `Package.swift` dosyasını bir DSL olarak kullanmayı destekler ve paket hedeflerinizi yerel bir Xcode projesine ve hedeflerine dönüştürür.

> [!WARNING]
> Bu özelliğin amacı, geliştiricilere Tuist'i Swift Package'lerinde benimsemenin etkisini değerlendirmeleri için kolay bir yol sunmaktır. Bu nedenle, Swift Package Manager özelliklerinin tamamını desteklemeyi veya <.localized_link href="/guides/features/projects/code-sharing">proje tanımı yardımcıları</.localized_link> gibi Tuist'e özgü tüm özellikleri paketler dünyasına getirmeyi planlamıyoruz.


> [!NOTE]
> **Kök dizin**
>
> Tuist komutları, kök dizini `Tuist` veya `.git` diziniyle belirlenen belirli bir <.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">dizin yapısı</.localized_link> bekler.


## Tuist'i Swift Package ile Kullanma {#using-tuist-with-a-swift-package}

Tuist'i [TootSDK Package](https://github.com/TootSDK/TootSDK)  deposuyla kullanacağız. Bu depo bir Swift Package içeriyor. Yapmamız gereken ilk şey depoyu klonlamak:

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

Depo dizinine girdikten sonra Swift Package Manager bağımlılıklarını kurmamız gerekiyor:

```bash
tuist install
```

Arka planda `tuist install`, paketin bağımlılıklarını çözümlemek ve indirmek için Swift Package Manager'ı kullanır.
Çözümleme tamamlandıktan sonra projeyi oluşturabilirsiniz:

```bash
tuist generate
```

İşte bu kadar! Artık açıp üzerinde çalışmaya başlayabileceğiniz yerel bir Xcode projeniz var.
