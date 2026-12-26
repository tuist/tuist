---
{
  "title": "XcodeProj tabanlı paket bütünleştirmesiyle oluşturulan proje",
  "titleTemplate": ":title · Swift · Paket Kayıt Defterleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Oluşturulan projelerde XcodeProj tabanlı paket bütünleştirmesiyle Tuist Registry'yi kullanın."
}
---
# XcodeProj tabanlı paket bütünleştirmesiyle oluşturulan proje {#generated-project-with-xcodeproj-based-integration}

<.localized_link href="/guides/features/projects/dependencies#tuists-xcodeprojbased-integration">XcodeProj tabanlı entegrasyonu</.localized_link> kullanırken, bağımlılıklar mevcutsa bunları Registry'den çözümlemek için `--replace-scm-with-registry` bayrağını kullanabilirsiniz. Bunu `Tuist.swift` dosyanızdaki `installOptions` içine ekleyin:
```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    project: .tuist(
        installOptions: .options(passthroughSwiftPackageManagerArguments: ["--replace-scm-with-registry"])
    )
)
```

Bağımlılıkları her çözdüğünüzde kayıt defterinin kullanılmasını sağlamak istiyorsanız, bir URL yerine kayıt defteri tanımlayıcısını kullanması için `Tuist/Package.swift` dosyanızdaki `dependencies` kısmını güncellemeniz gerekir.

<!-- @snippet: ./_registry-identifier -->
