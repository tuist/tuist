---
{
  "title": "Meta veri etiketleri",
  "titleTemplate": ":title · Projeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Projenizi düzenlemek ve belirli bölümlerine odaklanmak için hedef meta veri etiketlerini nasıl kullanacağınızı öğrenin"
}
---
# Meta veri etiketleri {#metadata-tags}

Projeler boyut ve karmaşıklık açısından büyüdükçe, tüm kod tabanıyla aynı anda çalışmak verimsiz hale gelebilir. Tuist,  **meta veri etiketlerini** hedefleri mantıksal gruplar halinde düzenlemenin ve geliştirme sırasında projenizin belirli bölümlerine odaklanmanın bir yolu olarak sunar.

## Meta veri etiketleri nedir? {#what-are-metadata-tags}

Meta veri etiketleri, projenizdeki hedeflere ekleyebileceğiniz dize etiketleridir. Şunları yapmanıza olanak tanıyan işaretleyiciler olarak işlev görürler:

- **İlgili hedefleri gruplama** - Aynı özelliğe, ekibe veya mimari katmana ait hedefleri etiketleme
- **Çalışma alanınıza odaklanma** - Yalnızca belirli etiketlere sahip hedefleri içeren projeler oluşturma
- **İş akışınızı optimize etme** - Kod tabanınızın ilgisiz bölümlerini yüklemeden belirli özellikler üzerinde çalışma
- **Kaynak olarak tutulacak hedefleri seçme** - Önbelleğe alırken kaynak olarak tutmak istediğiniz hedef grubunu seçme

Etiketler, hedeflerdeki `metadata` özelliği kullanılarak tanımlanır ve bir dize dizisi olarak saklanır.

## Meta veri etiketlerini tanımlama {#defining-metadata-tags}

Proje manifestosundaki herhangi bir hedefe etiket ekleyebilirsiniz:

```swift
import ProjectDescription

let project = Project(
    name: "MyApp",
    targets: [
        .target(
            name: "Authentication",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.authentication",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:auth", "team:identity"])
        ),
        .target(
            name: "Payment",
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.payment",
            sources: ["Sources/**"],
            metadata: .metadata(tags: ["feature:payment", "team:commerce"])
        ),
        .target(
            name: "App",
            destinations: .iOS,
            product: .app,
            bundleId: "com.example.app",
            sources: ["Sources/**"],
            dependencies: [
                .target(name: "Authentication"),
                .target(name: "Payment")
            ]
        )
    ]
)
```

## Etiketli hedeflere odaklanma {#focusing-on-tagged-targets}

Hedeflerinizi etiketledikten sonra, yalnızca belirli hedefleri içeren odaklanmış bir proje oluşturmak için `tuist generate` komutunu kullanabilirsiniz:

### Etikete göre odaklanma

Belirli bir etiketle eşleşen tüm hedefleri içeren bir proje oluşturmak için `tag:` önekini kullanın:

```bash
# Generate project with all authentication-related targets
tuist generate tag:feature:auth

# Generate project with all targets owned by the identity team
tuist generate tag:team:identity
```

### İsme göre odaklanma

Ayrıca belirli hedeflere isme göre de odaklanabilirsiniz:

```bash
# Generate project with the Authentication target
tuist generate Authentication
```

### Odaklanma nasıl çalışır

Hedeflere odaklandığınızda:

1. **Dahil edilen hedefler** - Sorgunuzla eşleşen hedefler oluşturulan projeye dahil edilir
2. **Bağımlılıklar** - Odaklanılan hedeflerin tüm bağımlılıkları otomatik olarak dahil edilir
3. **Test hedefleri** - Odaklanılan hedeflerin test hedefleri dahil edilir
4. **Hariç tutma** - Diğer tüm hedefler çalışma alanından hariç tutulur

Bu, özelliğiniz üzerinde çalışmak için ihtiyaç duyduğunuz her şeyi içeren daha küçük ve daha yönetilebilir bir çalışma alanına sahip olacağınız anlamına gelir.

## Etiket adlandırma kuralları {#tag-naming-conventions}

Etiket olarak herhangi bir dizeyi kullanabilmenize rağmen, tutarlı bir adlandırma kuralı izlemek etiketlerinizi düzenli tutmanıza yardımcı olur:

```swift
// Organize by feature
metadata: .metadata(tags: ["feature:authentication", "feature:payment"])

// Organize by team ownership
metadata: .metadata(tags: ["team:identity", "team:commerce"])

// Organize by architectural layer
metadata: .metadata(tags: ["layer:ui", "layer:business", "layer:data"])

// Organize by platform
metadata: .metadata(tags: ["platform:ios", "platform:macos"])

// Combine multiple dimensions
metadata: .metadata(tags: ["feature:auth", "team:identity", "layer:ui"])
```

`feature:` gibi önekler, , `team:` veya `layer:` kullanmak her etiketin amacını anlamayı ve adlandırma çakışmalarını önlemeyi kolaylaştırır.

## Sistem etiketleri {#system-tags}

Tuist, sistem tarafından yönetilen etiketler için `tuist:` önekini kullanır. Bu etiketler Tuist tarafından otomatik olarak uygulanır ve oluşturulan içeriğin belirli türlerini hedeflemek için önbellek profillerinde kullanılabilir.

### Kullanılabilir sistem etiketleri

| Etiket | Açıklama |
| --- | --- |
| `tuist:synthesized` | Tuist'in statik kütüphanelerde ve statik framework'lerde kaynak işleme için oluşturduğu sentezlenmiş bundle hedeflerine uygulanır. Bu bundle'lar, kaynak erişim API'leri sağlamak için tarihsel nedenlerle mevcuttur. |

### Sistem etiketlerini önbellek profilleriyle kullanma

Sentezlenmiş hedefleri dahil etmek veya hariç tutmak için önbellek profillerinde sistem etiketlerini kullanabilirsiniz:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        cacheOptions: .options(
            profiles: .profiles(
                [
                    "development": .profile(
                        .onlyExternal,
                        and: ["tag:tuist:synthesized"]  // Also cache synthesized bundles
                    )
                ],
                default: .onlyExternal
            )
        )
    )
)
```

> [!TIP]
> **Sentezlenmiş bundle'lar üst hedef etiketlerini devralır**
>
> Sentezlenmiş bundle hedefleri, `tuist:synthesized` etiketini almanın yanı sıra üst hedeflerinden tüm etiketleri devralır. Bu, statik bir kütüphaneyi `feature:auth` ile etiketlerseniz, sentezlenmiş kaynak bundle'ının hem `feature:auth` hem de `tuist:synthesized` etiketlerine sahip olacağı anlamına gelir.


## Etiketleri proje açıklama yardımcılarıyla kullanma {#using-tags-with-helpers}

Projeniz genelinde etiketlerin nasıl uygulandığını standartlaştırmak için <.localized_link href="/guides/features/projects/code-sharing">proje açıklama yardımcılarından</.localized_link> yararlanabilirsiniz:

```swift
// Tuist/ProjectDescriptionHelpers/Project+Templates.swift
import ProjectDescription

extension Target {
    public static func feature(
        name: String,
        team: String,
        dependencies: [TargetDependency] = []
    ) -> Target {
        .target(
            name: name,
            destinations: .iOS,
            product: .framework,
            bundleId: "com.example.\(name.lowercased())",
            sources: ["Sources/**"],
            dependencies: dependencies,
            metadata: .metadata(tags: [
                "feature:\(name.lowercased())",
                "team:\(team.lowercased())"
            ])
        )
    }
}
```

Ardından manifestolarınızda kullanın:

```swift
import ProjectDescription
import ProjectDescriptionHelpers

let project = Project(
    name: "Features",
    targets: [
        .feature(name: "Authentication", team: "Identity"),
        .feature(name: "Payment", team: "Commerce"),
    ]
)
```

## Meta veri etiketlerini kullanmanın faydaları {#benefits}

### Geliştirilmiş geliştirme deneyimi

Projenizin belirli bölümlerine odaklanarak şunları yapabilirsiniz:

- **Xcode proje boyutunu küçültme** - Açılması ve gezinilmesi daha hızlı olan daha küçük projelerle çalışma
- **Derlemeleri hızlandırma** - Yalnızca mevcut işiniz için ihtiyaç duyduğunuz şeyi derleme
- **Odaklanmayı iyileştirme** - İlgisiz koddan kaynaklanan dikkat dağıtıcı unsurlardan kaçınma
- **Dizinlemeyi optimize etme** - Xcode daha az kodu dizinleyerek otomatik tamamlamayı hızlandırır

### Daha iyi proje organizasyonu

Etiketler, kod tabanınızı organize etmek için esnek bir yol sunar:

- **Çoklu boyutlar** - Hedefleri özelliğe, ekibe, katmana, platforma veya başka herhangi bir boyuta göre etiketleme
- **Yapısal değişiklik yok** - Dizin düzenini değiştirmeden organizasyonel yapı ekleme
- **Kesişen konular** - Tek bir hedef birden fazla mantıksal gruba ait olabilir

### Önbellekleme ile entegrasyon

Meta veri etiketleri <.localized_link href="/guides/features/cache">Tuist'in önbellekleme özellikleriyle</.localized_link> sorunsuz bir şekilde çalışır.:

```bash
# Cache all targets
tuist cache

# Focus on targets with a specific tag and use cached dependencies
tuist generate tag:feature:payment
```

## En iyi uygulamalar {#best-practices}

1. **Basit başlayın** - Tek bir etiketleme boyutuyla (örn. özellikler) başlayın ve ihtiyaç duydukça genişletin
2. **Tutarlı olun** - Tüm manifestolarınızda aynı adlandırma kurallarını kullanın
3. **Etiketlerinizi belgeleyin** - Projenizin dokümantasyonunda mevcut etiketlerin ve anlamlarının bir listesini tutun
4. **Yardımcıları kullanın** - Etiket uygulamalarını standartlaştırmak için proje tanım yardımcılarını kullanın
5. **Düzenli olarak gözden geçirin** - Projeniz geliştikçe etiketleme stratejinizi gözden geçirin ve güncelleyin

## İlgili özellikler {#related-features}

- <.localized_link href="/guides/features/projects/code-sharing">Kod paylaşımı</.localized_link> - Etiket kullanımını standartlaştırmak için proje tanım yardımcılarını kullanın
- <.localized_link href="/guides/features/cache">Önbellek</.localized_link> - En iyi derleme performansı için etiketleri önbellekleme ile birleştirin
- <.localized_link href="/guides/features/selective-testing">Seçici test</.localized_link> - Testleri yalnızca değişen hedefler için çalıştırın
