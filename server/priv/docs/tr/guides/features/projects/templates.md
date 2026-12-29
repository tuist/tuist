---
{
  "title": "Şablonlar",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'te projelerinizde kod oluşturmak için şablonların nasıl oluşturulacağını ve kullanılacağını öğrenin."
}
---
# Şablonlar {#templates}

Mimari yapısı oturmuş projelerde, geliştiriciler projeyle tutarlı yeni bileşenler veya özellikler oluşturmak isteyebilir. `tuist scaffold` ile bir şablondan dosyalar oluşturabilirsiniz. Kendi şablonlarınızı tanımlayabilir veya Tuist ile birlikte gelen şablonları kullanabilirsiniz. Bu işlemin faydalı olabileceği bazı senaryolar şunlardır:

- Belirli bir mimariyi takip eden yeni bir özellik oluşturun: `tuist scaffold viper --name MyFeature`.
- Yeni projeler oluşturun: `tuist scaffold feature-project --name Home`

> [!NOTE]
> **Esnek**
>
> Tuist, şablonlarınızın içeriği ve onları ne için kullandığınız konusunda size bir dayatmada bulunmaz. Tek gereklilik, belirli bir dizinde bulunmalarıdır.


## Şablon tanımlama {#defining-a-template}

Şablonları tanımlamak için <.localized_link href="/guides/features/projects/editing">`tuist edit`</.localized_link> komutunu çalıştırabilir ve ardından şablonunuzu temsil eden `Tuist/Templates` altında `name_of_template` adında bir dizin oluşturabilirsiniz. Şablonların, şablonu tanımlayan `name_of_template.swift` adında bir bildirim dosyasına ihtiyacı vardır. Dolayısıyla, `framework` adında bir şablon oluşturuyorsanız, `Tuist/Templates` altında `framework` adında yeni bir dizin ve şu şekilde görünebilecek `framework.swift` adında bir bildirim dosyası oluşturmalısınız:


```swift
import ProjectDescription

let nameAttribute: Template.Attribute = .required("name")

let template = Template(
    description: "Custom template",
    attributes: [
        nameAttribute,
        .optional("platform", default: "ios"),
    ],
    items: [
        .string(
            path: "Project.swift",
            contents: "My template contents of name \(nameAttribute)"
        ),
        .file(
            path: "generated/Up.swift",
            templatePath: "generate.stencil"
        ),
        .directory(
            path: "destinationFolder",
            sourcePath: "sourceFolder"
        ),
    ]
)
```

## Şablon kullanma {#using-a-template}

Şablonu tanımladıktan sonra, onu `scaffold` komutundan kullanabiliriz:

```bash
tuist scaffold name_of_template --name Name --platform macos
```

> [!NOTE]
> platform isteğe bağlı bir argüman olduğundan, komutu `--platform macos` argümanı olmadan da çağırabiliriz.


`.string` ve `.files` yeterli esnekliği sağlamıyorsa, [Stencil](https://stencil.fuller.li/en/latest/) şablonlama dilini `.file` durumu üzerinden kullanabilirsiniz. Bunun yanı sıra, burada tanımlanan ek filtreleri de kullanabilirsiniz.

Dize interpolasyonu kullanarak, yukarıdaki `\(nameAttribute)` ifadesi `{{ name }}` olarak çözümlenir. Şablon tanımında Stencil filtrelerini kullanmak isterseniz, bu interpolasyonu manuel olarak kullanabilir ve istediğiniz filtreleri ekleyebilirsiniz. Örneğin, name özelliğinin küçük harfli değerini almak için `\(nameAttribute)` yerine `{ { name | lowercase } }` kullanabilirsiniz.

Ayrıca, tüm klasörleri belirli bir yola kopyalama imkanı veren `.directory` seçeneğini de kullanabilirsiniz.

> [!TIP]
> **Proje açıklaması yardımcıları**
>
> Şablonlar, şablonlar arasında kodu yeniden kullanmak için <.localized_link href="/guides/features/projects/code-sharing">proje açıklaması yardımcıları</.localized_link> kullanımını destekler.

