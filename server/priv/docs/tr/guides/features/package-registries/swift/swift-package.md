---
{
  "title": "Swift paketi",
  "titleTemplate": ":title · Swift · Paket Kayıtları · Özellikler · Kılavuzlar · Tuist",
  "description": "Bir Swift paketinde Tuist Registry'nin nasıl kullanılacağını öğrenin."
}
---
# Swift paketi {#swift-package}

Bir Swift paketi üzerinde çalışıyorsanız, bağımlılıkları mevcut olduğunda Registry'den çözmek için `--replace-scm-with-registry` bayrağını kullanabilirsiniz:

```bash
swift package --replace-scm-with-registry resolve
```

Bağımlılıkları her çözdüğünüzde Registry'nin kullanılmasını sağlamak istiyorsanız, bir URL yerine Registry tanımlayıcısını kullanmak için `Package.swift` dosyanızdaki `dependencies` kısmını güncellemeniz gerekir.

<!-- @snippet: ./_registry-identifier -->
