---
{
  "title": "Seçici test",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Seçici Test ile yalnızca son değişikliklerinizden etkilenen testleri çalıştırın, böylece sürekli entegrasyon geri bildirimleri saniyeler içinde sunar."
}
---
# Seçici test {#selective-testing}

Projeler büyüdükçe her push'ta tüm testleri çalıştırmak sürdürülebilir olmaktan çıkar. Tuist Seçici Test, yalnızca değişikliğinizin etkileyebileceği testleri çalıştırır, böylece sürekli entegrasyon geri bildirimleri saniyeler içinde sunar. Test süresini kısaltmak için parçalara ayırma ve yavaş testleri düzeltme gibi diğer yöntemler için bkz. [Yavaş testler](https://tuist.dev/solutions/slow-tests).

Tuist, bir değişikliğin neleri etkileyebileceğine iki yoldan biriyle karar verir:

- **Hash'leyerek.** Oluşturulan Xcode projelerinde Tuist, her test hedefini ve bağımlılıklarını <.localized_link href="/guides/features/projects/hashing">hash algoritması</.localized_link> ile hash'ler ve hash'i daha önce başarılı olan hedefleri atlar.
- **Kapsam ile.** Tuist, her testin önceki çalıştırmalarda hangi dosyaları yürüttüğünü kaydeder ve yalnızca son tam çalıştırmadan bu yana değişikliğin etkilediği koda sahip testleri çalıştırır. Hiçbir testin yürütmediği değiştirilmiş bir dosya, örneğin bir README, hiçbir test seçmez.

<.home_cards>
  <.home_card
    title="Xcode projects"
    details="Select tests by coverage in Xcode projects Tuist doesn't generate, with tuist xcodebuild test."
    link="/guides/features/selective-testing/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Skip test targets whose hash already passed, or select tests by coverage, in Tuist generated projects with tuist test."
    link="/guides/features/selective-testing/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Run only the tests a change can affect in Elixir projects tested with mix test --cover."
    link="/guides/features/selective-testing/elixir"
/>
  <.home_card
    title="Gradle"
    details="Skip the tests a change can't affect in Gradle projects, with the coverage each test recorded."
    link="/guides/features/selective-testing/gradle"
/>
  <.home_card
    title="Rust"
    details="Skip the Cargo tests a change can't affect, with the coverage each test recorded under tuist cargo test."
    link="/guides/features/selective-testing/rust"
/>
  <.home_card
    title="Struo"
    details="Narrow Struo's graph-selected tests to the ones a change can affect, with struo test --coverage-selection."
    link="/guides/features/selective-testing/struo"
/>
</.home_cards>

## Dal kuralları {#branch-rules}

Kapsam tabanlı seçim tam çalıştırmalar gerektirir: her testin bir çalıştırması, sonraki çalıştırmaların karşılaştırdığı temel haline gelir ve her testin neleri yürüttüğünü kaydeder. Dal kuralları, Tuist'in her CI çalıştırmasında testleri seçip seçmeyeceğine veya hepsini çalıştırıp bu kanıtı kaydedip kaydetmeyeceğine karar vermesini sağlar. Bunları proje başına yalnızca bir kez,  **Proje ayarları → Test seçimi** panosunda ayarlarsınız ve CI'ınız her dalda aynı komutu çalıştırır.

> [!IMPORTANT]
> **Dal kuralları güncel bir istemci gerektirir**
>
> Çalıştırmalar, projenin dal kurallarını şu sürümlerden itibaren takip eder:
>
> | İstemci | Sürüm |
> | --- | --- |
> | Tuist CLI (`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1 veya üzeri |
> | Hex paketi (`tuist_ex`) | 1.8.0 veya üzeri |
> | Gradle eklentisi | 0.33.0 veya üzeri |
> | Struo | 4.1.0 veya üzeri |
>
> Xcode projelerinde, Swift Testing suite'leri her testin çalıştırdıklarını TestCoverageAttribution 0.6.0 veya sonraki sürümlerinin `.coverageAttribution` özelliği ile kaydeder. Daha eski bir istemci kurallara tam olarak uymaz: seçilen kapsama düzeyini yok sayar ve oluşturulmuş bir Xcode projesinde, kurallar tam bir test çalıştırması istese bile hash değeri zaten geçmiş olan hedefleri atlamaya devam eder. Böyle bir çalıştırmanın **"Seçici Test"** sekmesinde "Tüm testleri çalıştırmaya ayarlı, ancak değiştirilmemiş modüller atlandı" yazar. İstemciyi güncelleyin veya her proje türü kılavuzunun manuel kurulum bölümünde açıklandığı gibi tam çalıştırmaları kendiniz yapılandırın.

### Kurallar nasıl karar verir {#how-rules-decide}

Her kural, dalları bir kalıpla eşleştirir ve bir mod seçer. Bir çalıştırmanın dalıyla eşleşen ilk kural karar verir. Son kural olan **Diğer tüm dallar**, her dalla eşleşir, her zaman en sonda kalır ve silinemez.

| Mod | Çalıştırmanın ne yaptığı |
| --- | --- |
| **Tüm testleri çalıştır** | Her test çalışır, her kaynak dosya için temel kapsam sağlanır. Test başına hiçbir şey kaydedilmez. |
| **Tüm testleri çalıştır, gerektiğinde kanıt kaydet** | Her test çalışır. Kanıt seçimi için kullanılan verilerin yenilenmesi gerektiğinde, çalıştırma her testin neleri yürüttüğünü de kaydeder. |
| **Testleri seç** | Yalnızca değişikliğin etkileyebileceği testler çalışır, her kaynak dosya için temel kapsam sağlanır. |
| **Kararı Tuist'e bırak** | Kanıtın yenilenmesi gerektiğinde her test çalışır ve neleri yürüttüğünü kaydeder. Aksi takdirde yalnızca etkilenen testler çalışır. |

Tuist, çalıştırmanın kapsadığı testler için aşağıdaki durumlardan herhangi biri geçerli olduğunda kanıtı yeniler, örneğin tek bir platformdaki bir Xcode şeması için:

- Henüz bir temel yok.
- Temelden bu yana izlenen bir dosya değişti.
- Temelin ölçtüğü dosyaların %10'undan fazlası temelden bu yana değişti. Bunların dışındaki dosyalar, örneğin bir monorepo'daki başka bir projeye ait olanlar, hesaba katılmaz.
- Son 24 saat içinde hiçbir çalıştırma her testin neleri yürüttüğünü kaydetmedi.
- Değişen bir dosya, temel testlerinin %25'inden fazlası tarafından yürütüldü, bu nedenle her seçici çalıştırma bu testleri tekrar çalıştırırdı.

Bu eşikler Tuist'e aittir. Yapılandırılabilir değildirler ve değişebilirler. Kapsamın kendisi projenizin yapılandırmasını takip eder: kurallar yalnızca kapsam açıkken bir çalıştırmanın test başına mı yoksa kaynak dosya başına mı kayıt yapacağına ve kapsam kapalıyken bir çalıştırmanın hiçbir şey kaydetmeyeceğine karar verir.

Kalıplar glob'lardır: `**` eğik çizgileri geçer, `*` ve `?` ise dal adının tek bir bölümü içinde kalır. İki belirteç Tuist'in bildiği dalları temsil eder:

- `{default_branch}` projenin varsayılan dalıdır.
- `{long_lived_branches}` projenin uzun ömürlü dallarından herhangi biridir.

**"Uzun ömürlü dallar"** "Git geçmişi, kod kapsamı ve test seçimi için varsayılan dal gibi davranır: çalıştırmaları temel haline gelir ve diğer dallar bunlara karşı seçim yapabilir. Varsayılan dal her zaman bunlardan biridir."

"Bir dal adı yazın" **"Bir dalı kontrol et"** "hangi kuralın çalıştırmalarına karar verdiğini ve ne yaptıklarını görmek için."

### "Varsayılan kurulum" {#default-setup}

"Herhangi bir değişiklik yapılmadan, varsayılan dal her testi çalıştırır ve ihtiyaç duyulduğunda kanıt kaydeder, diğer tüm dallar ise seçim yapar. Bu, çekme isteklerini tek bir varsayılan dala birleştiren bir ekip için uygundur."

!["Varsayılan dal tüm testleri çalıştıracak ve ihtiyaç duyulduğunda kanıt kaydedecek şekilde ayarlanmış, diğer tüm dallar ise testleri seçecek şekilde ayarlanmış dal kuralları"](/images/guides/features/selective-testing/branch-rules-default.png)

### "Doğrudan varsayılan dala gönderim yapan bir ekip" {#push-to-default-branch-setup}

"Çekme istekleri olmadan doğrudan varsayılan dala commit gönderen bir ekip, şununla burada da hızlı geri bildirim alır:" **Kararı Tuist'e bırak**. "Çoğu gönderim seçim yapar ve Tuist her testi çalıştırarak kanıtın ne zaman yenilenmesi gerektiğini kaydeder. Bir monorepo'da, depodaki diğer projelere yapılan commit'ler %10 eşiğine dahil edilmez, bu nedenle tam çalıştırmaları tetiklemezler."

!["Varsayılan dal kararı Tuist'e bırakacak şekilde ayarlanmış, diğer tüm dallar ise testleri seçecek şekilde ayarlanmış dal kuralları"](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### "Yayın dalları" {#release-branches-setup}

"Yayın dallarının kendi temellerini koruması için `release/**` dalını uzun ömürlü bir dal olarak ekleyin, ardından bir kuralı `{long_lived_branches}` dalına yönlendirin. Tek bir kural hem varsayılan dalı hem de her yayın dalını kapsar."

!["release/ içeren dal kuralları"** "uzun ömürlü bir dal olarak, her uzun ömürlü dalda tüm testleri çalıştıran ve kanıt kaydeden tek bir kuralı olan ve Bir dalı kontrol et'in release/6.2'nin bununla eşleştiğini gösteren"](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### "Birleştirme kuyruğu" {#merge-queue-setup}

"Birleştirme kuyruğu, her değişikliği birleştirilmeden önce test eder, bu nedenle çalıştırmaları her testi çalıştırmalıdır. Dalları kısa ömürlüdür, bu nedenle kanıt kaydetmeleri veya uzun ömürlü olmaları gerekmez. GitHub'ın birleştirme kuyruğu için, şu şekilde ayarlanmış `gh-readonly-queue/**` için bir kural ekleyin:" **Tüm testleri çalıştır**:

!["gh-readonly-queue/ kuralını içeren dal kuralları"** "tüm testleri çalıştıracak şekilde ayarlanmış ve Bir dalı kontrol et'in bir birleştirme kuyruğu dalının bununla eşleştiğini gösteren"](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### "Bir çalıştırmanın kararı" {#what-a-run-decided}

"Bir çalıştırma, kurallar karar verdiğinde çıktısında bunu belirtir, örneğin \"Her test çalışır, çünkü projenin dal kuralları bu dal için böyle karar verir.\" Panoda, bir test çalıştırmasının" **"Seçici Test"** "sekmesi, çalıştırmanın seçim rakamlarının altında kuralların neye karar verdiğini ve nedenini belirtir:"

!["Bir test çalıştırmasının Seçici Test sekmesi, izlenen bir dosya temelden bu yana değiştiği için çalıştırmanın her testi çalıştırdığını ve her birinin ne yürüttüğünü kaydettiğini belirtiyor; ayrıca bir Dal kuralını görüntüle düğmesi içeriyor"](/images/guides/features/selective-testing/run-decision.png)

**"Dal kuralını görüntüle"** "düğmesi sekmenin" **"Yapılandırma"** "bölümünü açar; bu bölüm, çalıştırma sorduğunda kuralları oldukları gibi listeler ve dalıyla eşleşen kuralı işaretler:"

!["Bir test çalıştırmasının Seçici Test sekmesinin Yapılandırma bölümü, varsayılan dal kuralı eşleşmiş olarak işaretlenmiş şekilde dal kurallarını listeler"](/images/guides/features/selective-testing/run-config.png)

### "Kuralları geçersiz kılma" {#overriding-the-rules}

> ["!WARNING"]
> **"Açık ayarlar dal kurallarına göre önceliklidir"**
>
> "Bir çalıştırma için seçimi kapatmak (`--no-selective-testing` veya `TUIST_TEST_SELECTIVE_TESTING=0`), kurallar ne derse desin her testi çalıştırır. `TUIST_TEST_COVERAGE_SCOPE` veya projenizin yapılandırmasındaki bir `scope` ile kapsamı kendiniz ayarlamak, o kapsamı korur. Kuralların karar vermesine izin vermek için her ikisini de ayarlanmamış bırakın."

"Her proje türü kılavuzu bu ayarları açıklar; bu ayarlar aynı zamanda yukarıdaki sürümlerden daha eski bir istemciyle tam çalıştırmaları nasıl ayarlayacağınızı da gösterir."
