---
{
  "title": "Projeler",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Xcode projelerini Swift ile tanımlayın ve Tuist ile tutarlı bir şekilde oluşturun. Birleştirme çakışmalarını ortadan kaldırın, bağımlılıkları bir grafik olarak modelleyin ve modül önbelleğinin kilidini açın."
}
---
# Oluşturulan projeler {#generated-projects}

Tuist Oluşturulan Projeler, karmaşıklığı ve maliyetleri kabul edilebilir bir düzeyde tutarken bu zorlukların aşılmasına yardımcı olan geçerli bir alternatiftir. Xcode projelerini temel bir unsur olarak ele alır, gelecekteki Xcode güncellemelerine karşı dayanıklılık sağlar ve ekiplere modülerliğe odaklanan bildirimsel bir API sunmak için Xcode proje oluşturmadan yararlanır. Tuist, modülerliğin karmaşıklığını basitleştirmek, çeşitli ortamlarda derleme veya test gibi iş akışlarını optimize etmek ve Xcode projelerinin gelişimini kolaylaştırıp demokratikleştirmek için proje bildirimini kullanır.

## Nasıl çalışır? {#how-does-it-work}

Oluşturulan projelerle başlamak için tek yapmanız gereken projenizi şunu kullanarak tanımlamaktır: **Tuist'in Alana Özgü Dili (DSL)**. Bu, `Workspace.swift` veya `Project.swift` gibi manifest dosyalarının kullanılmasını gerektirir. Daha önce Swift Package Manager ile çalıştıysanız, yaklaşım çok benzerdir.

Projenizi tanımladıktan sonra, Tuist onu yönetmek ve onunla etkileşim kurmak için çeşitli iş akışları sunar:

- **Generate:** Bu temel bir iş akışıdır. Xcode ile uyumlu bir Xcode projesi oluşturmak için kullanın.
- **<.localized_link href="/cli/build">Build</.localized_link>:** Bu iş akışı yalnızca Xcode projesini oluşturmakla kalmaz, aynı zamanda derlemek için `xcodebuild` komutunu da kullanır.
- **<.localized_link href="/cli/test">Test</.localized_link>:** Build iş akışına çok benzer şekilde çalışan bu iş akışı, yalnızca Xcode projesini oluşturmakla kalmaz, aynı zamanda test etmek için `xcodebuild` komutunu da kullanır.

## Xcode projeleriyle ilgili zorluklar {#challenges-with-xcode-projects}

Xcode projeleri büyüdükçe, **kuruluşlar verimlilikte bir düşüşle karşılaşabilir** güvenilmez artımlı derlemeler, sorunlarla karşılaşan geliştiriciler tarafından Xcode'un genel önbelleğinin sık sık temizlenmesi ve kırılgan proje yapılandırmaları dahil olmak üzere çeşitli faktörler nedeniyle. Hızlı özellik geliştirmeyi sürdürmek için kuruluşlar genellikle çeşitli stratejiler keşfederler.

Bazı kuruluşlar, şunun gibi JavaScript tabanlı dinamik çalışma zamanları kullanarak platformu soyutlamayı ve derleyiciyi atlamayı tercih eder: [React Native](https://reactnative.dev/). Bu yaklaşım etkili olsa da [platformun yerel özelliklerine erişimi karmaşıklaştırır](https://shopify.engineering/building-app-clip-react-native). Diğer kuruluşlar ise şunu tercih eder: **kod tabanını modüler hale getirmeyi**, bu da net sınırlar belirlemeye yardımcı olur, kod tabanı ile çalışmayı kolaylaştırır ve derleme sürelerinin güvenilirliğini artırır. Ancak Xcode proje formatı modülerlik için tasarlanmamıştır ve çok az kişinin anladığı dolaylı yapılandırmalara ve sık çakışmalara yol açar. Bu durum düşük bir bus factor'e neden olur ve artımlı derlemeler iyileşse de, derlemeler başarısız olduğunda geliştiriciler yine de Xcode'un derleme önbelleğini (yani türetilmiş verileri) sık sık temizleyebilir. Bunu çözmek için bazı kuruluşlar şunu seçer: **Xcode'un derleme sistemini terk etmeyi** ve şunun gibi alternatifleri benimsemeyi [Buck](https://buck.build/) veya [Bazel](https://bazel.build/). Ancak bu durum [yüksek karmaşıklık ve bakım yükü getirir](https://bazel.build/migrate/xcode).


## Alternatifler {#alternatives}

### Swift Package Manager {#swift-package-manager}

Swift Package Manager (SPM) öncelikli olarak bağımlılıklara odaklanırken, Tuist farklı bir yaklaşım sunar. Tuist ile SPM entegrasyonu için yalnızca paketleri tanımlamazsınız; projeler, çalışma alanları, hedefler ve şemalar gibi tanıdık kavramları kullanarak projelerinizi şekillendirirsiniz.

### XcodeGen {#xcodegen}

[XcodeGen](https://github.com/yonaskolb/XcodeGen) işbirlikçi Xcode projelerindeki çakışmaları azaltmak ve Xcode'un dahili işleyişinin bazı karmaşıklıklarını basitleştirmek için tasarlanmış özel bir proje oluşturucudur. Ancak projeler, şunun gibi serileştirilebilir formatlar kullanılarak tanımlanır: [YAML](https://yaml.org/). Swift'in aksine bu, geliştiricilerin ek araçlar kullanmadan soyutlamalar veya kontroller üzerine inşa yapmasına olanak tanımaz. XcodeGen, bağımlılıkları doğrulama ve optimizasyon için dahili bir temsille eşleştirmenin bir yolunu sunsa da, geliştiricileri yine de Xcode'un inceliklerine maruz bırakır. Bu durum, XcodeGen'i şunun için uygun bir temel haline getirebilir: [yapı araçları](https://github.com/MobileNativeFoundation/rules_xcodeproj), Bazel topluluğunda görüldüğü gibi, ancak sağlıklı ve üretken bir ortamı sürdürmeyi amaçlayan kapsayıcı bir proje gelişimi için en iyi seçenek değildir. Bugün XcodeGen kullanıyorsanız, [XcodeGen ve Tuist](https://tuist.dev/compare/xcodegen) mevcut XcodeGen projenizle hangi Tuist özelliklerinin çalıştığını açıklar; Tuist tarafından oluşturulan projelere geçmek için <.localized_link href="/guides/features/projects/adoption/migrate/xcodegen-project">geçiş kılavuzu</.localized_link>.

### Bazel {#bazel}

[Bazel](https://bazel.build) , uzak önbellekleme özellikleriyle tanınan gelişmiş bir yapı sistemidir ve öncelikle bu yeteneği sayesinde Swift topluluğunda popülerlik kazanmaktadır. Ancak Xcode'un ve onun yapı sisteminin sınırlı genişletilebilirliği göz önüne alındığında, onu Bazel'in sistemiyle değiştirmek önemli bir çaba ve bakım gerektirir. Bu ek yükü yalnızca bol kaynağa sahip birkaç şirket taşıyabilir; bu durum, Bazel'i Xcode ile entegre etmek için büyük yatırımlar yapan seçkin şirketlerin listesinden de açıkça görülmektedir. İlginç bir şekilde, topluluk [araç](https://github.com/MobileNativeFoundation/rules_xcodeproj) , Xcode projesi oluşturmak için Bazel'in XcodeGen'ini kullanmaktadır. Bu durum, karmaşık bir dönüşüm zincirine yol açar: Bazel dosyalarından XcodeGen YAML'ına ve nihayetinde Xcode projelerine. Bu tür katmanlı dolaylılık genellikle sorun gidermeyi karmaşıklaştırarak sorunların teşhis edilmesini ve çözülmesini daha zor hale getirir.
