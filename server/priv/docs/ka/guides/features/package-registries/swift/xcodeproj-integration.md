---
{
  "title": "გენერირებული პროექტი XcodeProj-ზე დაფუძნებული პაკეტების ინტეგრაციით",
  "titleTemplate": ":title · Swift · Package Registries · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გენერირებულ პროექტებში გამოიყენეთ Tuist Registry XcodeProj-ზე დაფუძნებული პაკეტების ინტეგრაციისთვის."
}
---
# გენერირებული პროექტი XcodeProj-ზე დაფუძნებული პაკეტების ინტეგრაციით {#generated-project-with-xcodeproj-based-integration}

როდესაც იყენებთ <.localized_link href="/guides/features/projects/dependencies#tuists-xcodeprojbased-integration">XcodeProj-ზე დაფუძნებულ ინტეგრაციას</.localized_link>, შეგიძლიათ გამოიყენოთ `--replace-scm-with-registry` ფლაგი დამოკიდებულებების რეესტრიდან ამოსაღებად, თუ ისინი იქ ხელმისაწვდომია. დაამატეთ იგი `installOptions`-ში თქვენს `Tuist.swift` ფაილში:
```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    project: .tuist(
        installOptions: .options(passthroughSwiftPackageManagerArguments: ["--replace-scm-with-registry"])
    )
)
```

თუ გსურთ, რომ რეესტრი დამოკიდებულებების ამოხსნისას ყოველ ჯერზე გამოიყენოს, თქვენს `Tuist/Package.swift` ფაილში `dependencies` უნდა განაახლოთ, რათა URL-ის ნაცვლად რეესტრის იდენტიფიკატორი გამოიყენოთ.

<!-- @snippet: ./_registry-identifier -->
