---
{
  "title": "Swift პაკეტი",
  "titleTemplate": ":title · Swift · Package Registries · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "ისწავლეთ, როგორ გამოიყენოთ Tuist Registry Swift პაკეტში."
}
---
# Swift პაკეტი {#swift-package}

თუ Swift პაკეტზე მუშაობთ, შეგიძლიათ გამოიყენოთ `--replace-scm-with-registry` ფლაგი დამოკიდებულებების რეგისტრიდან ამოსახსნელად, თუ ისინი ხელმისაწვდომია:

```bash
swift package --replace-scm-with-registry resolve
```

თუ გსურთ, რომ დამოკიდებულებების ამოხსნისას ყოველთვის რეგისტრი გამოიყენოს, `Package.swift` ფაილში `dependencies` უნდა განაახლოთ, რათა URL-ის ნაცვლად რეგისტრის იდენტიფიკატორი გამოიყენოთ.

<!-- @snippet: ./_registry-identifier -->
