---
{
  "title": "Kod Kapsamı",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Test çalıştırmalarınızda her dosya ve commit için satır kapsamını takip edin."
}
---
# Kod Kapsamı {#code-coverage}

Kod kapsamı, testlerinizin kodunuzun hangi satırlarını çalıştırdığını gösterir. Tuist her test çalıştırmasının kapsamını yükler ve bir commit'e ait çalıştırmaları hem dosya bazında hem de tüm proje için tek bir değerde birleştirir, böylece gösterge panelinde her commit için bu durumu takip edebilirsiniz.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Upload the code coverage of Xcode projects tested with tuist xcodebuild test."
    link="/guides/features/test-code-coverage/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Measure code coverage in Tuist generated projects with tuist test, the binary cache, and selective testing."
    link="/guides/features/test-code-coverage/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Upload the line coverage of Elixir projects tested with mix test --cover."
    link="/guides/features/test-code-coverage/elixir"
/>
  <.home_card
    title="Rust"
    details="Upload the line coverage of Rust projects tested with cargo test."
    link="/guides/features/test-code-coverage/rust"
/>
  <.home_card
    title="Gradle"
    details="Upload the code coverage of Gradle projects, with which files each test executed."
    link="/guides/features/test-code-coverage/gradle"
/>
  <.home_card
    title="Struo"
    details="Upload the per-test line coverage of Struo test targets with struo test --coverage-report."
    link="/guides/features/test-code-coverage/struo"
/>
</.home_cards>

## Dallar {#branches}

Sayfa **Kod Kapsamı** varsayılan dalınızda açılır. Dal açılır menüsü ayrıca kapsam verisi bulunan ancak hiç pull request açılmamış dalları ve projenizin uzun ömürlü dallarını, pull request'leri olsun ya da olmasın listeler.

Pull request açtığınız bir release dalı gibi bir dalı listede tutmak için, şuraya ekleyin **Proje ayarları → Test seçimi → Uzun ömürlü dallar**, ada (`develop`) veya bir kalıpla (`release/**`). Kalıplar, dalları <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> gibi eşleştirir: `*` ve `?` eğik çizgiler arasında kalırken `**` eğik çizgileri aşar.

Açılır menü en fazla 100 dal listeler: varsayılan dal, ardından uzun ömürlü dallar, sonra da diğerleri; her grup en son ölçülen en başta olacak şekilde. Diğer tüm dallardaki kapsam verisi toplamaya devam edilir ve ilgili commit ile pull request'lerde gösterilir.

## Pull request yorumları {#pull-request-comments}

Bir proje <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>'a bağlandığında, Tuist'in pull request'lerdeki çalıştırma raporu yorumunda bir Kapsam bölümü yer alır. Bu bölüm, pull request'in en son commit'ine ait tüm test çalıştırmaları raporlandıktan ve pipeline'ınız her derleme sisteminin kılavuzunda açıklandığı şekilde, örneğin `tuist coverage complete` veya `mix tuist.coverage.complete` ile tamamlandığını bildirdikten sonra görünür. O zamana kadar bölüm, kapsam verilerinin hala toplandığını belirtir.

![Bir pull request yorumundaki Kapsam bölümü; toplam ve yama kapsamını ve hiçbir testin kapsamadığı değiştirilen satırları gösterir](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

Bölüm şunları gösterir:

- **Toplam**: İlgili commit'teki proje kapsamı ve pull request'in temel commit'ine göre değişimi. Temel commit'te tamamlanmış bir kapsam verisi yoksa, Tuist temel dal üzerinde bundan önceki tam kapsama sahip en yakın commit ile karşılaştırma yapar ve hangi commit ile karşılaştırdığını belirtir.
- **Yama**: Pull request'in eklediği veya değiştirdiği satırların kapsamı. Yalnızca çalıştırılabilir kod hesaba katılır: yorumlar, boş satırlar ve silinen satırlar hariç tutulur. Değiştirilen satırlar arasında çalıştırılabilir hiçbir satır yoksa, ilgili satırda bu durum belirtilir.
- **Modüller**: Birden fazla modülü olan projelerde her modülün kapsamı, değişimi ve değiştirilen satırlardaki payı. Birden fazla modüle derlenen bir dosya, her bir modül için ayrı ayrı hesaba katılır.
- **Hiçbir testin kapsamadığı değiştirilen satırlar**: Kapsanmayan değiştirilmiş satırlar içeren her değiştirilen dosya ve incelenecek satır numaraları.
- **Kapsamı en çok değişen dosyalar**: Pull request'in değişiklik yapmadığı dosyalar da dahil olmak üzere kapsamı değişen dosyalar.

Yama kapsamı için ek bir kurulum gerekmez: Tuist, değişen satırları zaten bildiği commit'lerden ve GitHub'ın bu iki commit arasındaki karşılaştırmasından hesaplar. Pull request'in dallandığı commit'e göre ölçülür, bu nedenle daha sonra temel dala birleştirilen commit'ler değişiklik olarak sayılmaz. Seçici test, pull request'in önceki bir push'unda çalıştırılan testleri atladığında, bu testlerin kapsadığı değişen satırlar yine de kapsanmış sayılır.

## Kapsam Kapısı Kuralları {#coverage-gate-rules}

Kapsam kapısı kuralları, bu değerleri her çekme isteğinde bir `tuist/coverage` kontrolüne dönüştürür ve bunu bir [zorunlu durum kontrolü](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging) GitHub'da. Şu ayarı açın: **Kod kapsamı kapısı** şurada **Proje Ayarları → Kod Kapsamı**, ardından kuralları belirleyin. Kapalıyken veya kurallar yokken proje hiçbir kontrol almaz. Bu kontrol yalnızca GitHub'daki depolar için kullanılabilir.

Her kural şuna uygulanır: **proje** veya **bir modül**, Kod Kapsamı'nda gösterildiği şekliyle, büyük veya küçük harf duyarlı olmadan adıyla eşleşir. Bir Xcode modülünün adı uzantısıyla veya uzantısı olmadan çalışır, bu nedenle `Core` için bir kural `Core.framework` için de geçerlidir. Projenin ve her modülün bir kuralı olabilir. Bir kural şunlardan herhangi birini kontrol eder:

| Kontrol | Neyle karşılaştırır |
| --- | --- |
| **Asgari kapsam** | Projenin veya modülün kapsama oranı |
| **Kapsama düşüşü** | Projenin veya modülün temel commit'ten bu yana kaybettiği yüzde puanı |
| **Minimum yama kapsama oranı** | Pull request'in değiştirdiği satırların kapsama oranı |

Yama kapsama oranı, pull request'in değiştirdiği çalıştırılabilir satır sayısı belirlediğiniz minimum boyuttan az olduğunda atlanır; böylece küçük bir değişiklikteki tek bir kapsanmamış satır kontrolün başarısız olmasına neden olmaz.

Her kontrolün pull request'i başarısız saydıran bir değeri ve yalnızca uyaran bir değeri vardır ve bunlardan herhangi birini boş bırakabilirsiniz. Uyarı birleştirmeyi engellemez. Örneğin, %75'in altında başarısız saydıran ve %90'ın altında uyaran bir minimum değere sahip bir proje kuralı ve 0 puanın üzerinde uyaran bir düşüş kuralı, yalnızca projeyi %75'in altında bırakan pull request'leri engeller.

Bir modülün kuralı, pull request modüle dokunduğunda, yani modülün dosyalarından birini değiştirdiğinde geçerli olur. Pull request testleri değiştirdiğinde, kapsama oranı değişen modüller de dokunulmuş sayılır, bu nedenle testleri silmek de kontrol edilir. Kuralı olmayan modüller kendi başlarına asla kontrol edilmez. Kontrol, commit'in bir modül için kapsama oranına sahip olmadığını söylerse, kuraldaki adı Kod Kapsama'daki adla karşılaştırın.

Kapatmak **Kod kapsamı kapısı** kurallarınızı daha sonrası için saklar. Kontrol GitHub'da zorunlu kılınmışsa, önce bu zorunluluğu kaldırın: hiçbir zaman rapor vermeyen zorunlu bir kontrol birleştirmeyi engeller.

Kontrol, tıpkı yorumda olduğu gibi, pipeline'ınız tamamlandığını bildirdiğinde veya hiçbir zaman bildirmezse yeni rapor olmadan iki saat sonra rapor verir. Bir kurala karar verilemediğinde, örneğin commit'in kapsama oranı eksikse veya hiçbir temel commit tam kapsama oranına sahip değilse, kontrol bunu belirtir ve birleştirmeyi engellemez. Pipeline tamamlandığını bildirip hiçbir test çalıştırması kapsama oranı bildirmediğinde de aynı durum geçerlidir.

Başarısız bir kurala rağmen birleştirmek için **Kabul Et** GitHub'daki kontrolde düğmesine basın. Bunu depoya yazma erişimi olan herkes veya ayarlarda seçtiğiniz GitHub kullanıcıları yapabilir. Bu, yalnızca o commit için geçerlidir: bir sonraki push tekrar kontrol edilir.

Birden fazla Tuist projesi tek bir depoya bağlandığında, kapısını ilk kuran proje `tuist/coverage` olarak, diğerleri ise `tuist/coverage (project)` olarak rapor verir. Ayarlar sayfası zorunlu kılınacak adı gösterir.

Özel bir depoda, kontrol ve yama kapsamı için Tuist GitHub Uygulamasının salt okunur erişime sahip olması gerekir **İçerik**. Uygulama bu izni istemeden önce kurulduysa, GitHub organizasyonunun bir sahibinin Uygulamanın kurulum ayarlarından bu izni kabul etmesi gerekir. Bu kontrol etkinken, ayarlar sayfası izin eksikse sizi uyarır. İzin onaylandıktan sonra, bir sonraki commit kontrol alır.
