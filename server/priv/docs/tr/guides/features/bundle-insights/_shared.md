## Etiketler {#tags}

Bir paketi yüklerken derleme varyantlarını, ortamları veya dağıtım kanallarını ayırt etmek için etiketler ekleyin. Paket etiketleri, Build Insights etiketleriyle aynı kuralları izler:

```bash
tuist inspect bundle App.ipa --tags paid production
```

CI ortamında, virgülle ayrılmış etiketleri şununla da ayarlayabilirsiniz: `TUIST_BUNDLE_TAGS`:

```bash
TUIST_BUNDLE_TAGS="paid,production" tuist inspect bundle App.ipa
```

Açık `--tags` ortam değişkeninin etiketlerinin yerini alır. Etiketler harf, rakam, tire ve alt çizgi içerebilir; paket başına en fazla 10 etiket ve etiket başına en fazla 50 karakter kullanılabilir. Aynı seçenekler Android paketleri için de geçerlidir. `--json` yalnızca yerel olarak kalır ve etiketleri veya paketi yüklemez.

Etiketler, paket adlarının yanında ve paket ayrıntılarında görünür. Panonun **Etiketler** filtresini kullanın ve paket listesinde dahil etmek veya hariç tutmak için bir etiket girin. Eşleşme tam ve büyük/küçük harfe duyarlıdır, filtre operatörleri **içerir** ve **içermez**: `paid` eşleşmez `paid-extra`. CLI'dan filtrelemek için:

```bash
tuist bundle list --tags paid production
```

CLI, API (`?tags=paid,production`) ve MCP `list_bundles` aracı (`tags: ["paid", "production"]`) içeren paketleri döndürür: **tüm** belirtilen etiketleri. API yüklemeleri şunları kabul eder: `bundle.custom_metadata.tags`; liste ve ayrıntı yanıtları şunları döndürür: `custom_metadata.tags`. Etiketleri olmayan mevcut paketler eskisi gibi kullanılabilir olmaya devam eder. Etiketler paket listesini filtreler; boyut grafiklerini veya otomatik karşılaştırma ve eşik temel çizgilerini değiştirmezler.

Mevcut istemciler etiketsiz paket yüklemeye ve okumaya devam edebilir. Güncellenmiş istemciler, şunları atlayan eski sunuculardan gelen yanıtları da okuyabilir: `custom_metadata`. Etiketleri depolamak ve filtrelemek, paket etiketlerini destekleyen bir sunucu sürümü gerektirir: eski sunucular yükleme meta verilerini yok sayar ve etiket filtrelerini reddeder. Güncellenmiş istemciler, hiçbir etiket sağlanmadığında hem yükleme meta verilerini hem de etiket sorgu parametrelerini atlar.

## Paket boyutlarını anlama {#understanding-sizes}

Tuist, analiz edilen her paket için iki değer raporlar:

- **Yükleme boyutu**: uygulamanın bir cihaza kurulduktan sonra kapladığı alan.
- **İndirme boyutu**: kullanıcıların indirdiği sıkıştırılmış boyut. Apple paketleri için bu yalnızca şunlar için raporlanır: `.ipa` (arşivin boyutu); şunlar için `.xcarchive` veya `.app` girdileri için kullanılamaz.

Boyutlar bayt cinsinden saklanır ve ondalık gösterim kullanılarak görüntülenir; burada 1 MB 1.000.000 bayt ve 1 GB 1.000.000.000 bayttır - Apple'ın depolama ve uygulama boyutlarını raporlamak için kullandığı gösterimle aynıdır (bkz. [Apple cihazlarında depolama kapasitesinin nasıl ölçüldüğü](https://support.apple.com/en-us/102119)). 733.446.863 baytlık bir kurulum boyutu 733,4 MB olarak gösterilir.

## Sürekli entegrasyon {#continuous-integration}

Paket boyutunu zaman içinde takip etmek için paketi CI ortamında analiz edin. Öncelikle CI ortamınızın <.localized_link href="/guides/server/authentication#continuous-integration">kimliği doğrulanmış</.localized_link>.

Tuist'un ayrıca paketi hangi projeye raporlayacağını bilmesi gerekir. Projeyi henüz bağlamadıysanız şunu çalıştırın: `tuist init`, veya handle'ı kendiniz tanımlayın:

::: code-group
```swift [Tuist.swift]
let tuist = Tuist(fullHandle: "my-account/my-project")
```
```toml [tuist.toml]
project = "my-account/my-project"
```
<!-- -->
:::

Kullanın <.localized_link href="/references/tuist-toml">`tuist.toml`</.localized_link> Swift manifest'i olmayan Gradle projeleri gibi projeler için. Her iki dosya da mevcut olduğunda, `Tuist.swift` öncelik alır.

Örnek bir GitHub Actions iş akışı:

::: code-group
```yaml [Apple]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        run: tuist inspect bundle App.ipa
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
```yaml [Android]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        # .aab is recommended over .apk for more accurate size analysis
        run: tuist inspect bundle App.aab
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
<!-- -->
:::

Kurulum tamamlandıktan sonra, paket boyutunuzun zaman içinde nasıl değiştiğini görebilirsiniz:

![Paket boyutu grafiği](/images/guides/features/bundle-size/bundle-size-graph.png)

## Pull/merge request yorumları {#pullmerge-request-comments}

> [!WARNING]
> **Git forge entegrasyonu gerekli**
>
> Otomatik pull/merge request yorumları almak için <.localized_link href="/guides/server/accounts-and-projects">Tuist projenizi</.localized_link> bir Git forge ile entegre edin: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, veya <.localized_link href="/guides/integrations/gitforge/entire">Tüm</.localized_link>.

Tuist projeniz aşağıdaki gibi bir Git platformuna bağlandığında [GitHub](https://github.com), Tuist her çalıştırdığınızda pull/merge request'lerinize doğrudan bir yorum gönderir: `tuist inspect bundle`:

![İncelenen paketleri içeren GitHub uygulaması yorumu](/images/guides/features/bundle-size/github-app-with-bundles.png)

## Boyut eşikleri {#size-thresholds}

> [!WARNING]
> **Git forge entegrasyonu gerekli**
>
> Boyut eşiklerini kullanmak için [Tuist GitHub Uygulamasını](https://github.com/apps/tuist) projenize bağlayın. Bunu projenizin entegrasyonlar sayfasından yapabilirsiniz.

Boyut eşikleri, paket boyutu bir temel dala göre yapılandırılan bir yüzdeyi veya mutlak boyutu aştığında pull request'leri engellemenize olanak tanır. Bir eşik aşıldığında, Tuist PR commit'i üzerinde bir GitHub Check Run oluşturur ve boyut artışı çözülene kadar birleştirmeyi engeller:

![Paket boyutu eşiğinin aşıldığını gösteren PR durum kontrolü](/images/guides/features/bundle-size/github-pr-check-status.png)

Kontrol çalıştırması temel boyutu, geçerli boyutu ve yapılandırılan birimdeki değişimi gösterir. Artış kasıtlıysa, GitHub UI'dan doğrudan **Kabul et** düğmesine tıklayarak kabul edebilirsiniz:

![Eşik ihlalini gösteren GitHub kontrol çalıştırması](/images/guides/features/bundle-size/github-check-run-threshold.png)

### Yapılandırma {#size-thresholds-configuration}

Eşikleri yapılandırmak için projenizin **Ayarlar > Paketler** sekmesine gidin:

![Paket boyutu eşikleri ayarları](/images/guides/features/bundle-size/bundle-size-thresholds.png)

Seçin **Yükleme boyutu** veya **İndirme boyutu**, sonra bir **Eşik türü**:

- **Yüzde (%)**: temel boyuta göre büyümeyi sınırlar. Şunun gibi ondalık yüzdeler `0.47` desteklenir. Mevcut yüzde eşikleri yapılandırılmış değerlerini ve davranışlarını korur.
- **Mutlak boyut (MB)**: temel boyuttan bağımsız olarak büyümeyi sabit bir miktarla sınırlar. Şu değeri girin `1.5` 1,5 MB'a kadar büyümeye izin vermek için. MB ondalık birimler kullanır: 1 MB = 1.000.000 bayt. Değerler pozitif bir tam bayt sayısı olarak çözümlenmelidir.

![Mutlak paket boyutu büyüme eşiği yapılandırması](/images/guides/features/bundle-size/absolute-size-threshold.png)

Her iki tür de yapılandırılmış **Temel dal** üzerindeki en son paketle aynı ada, aynı paket türüne (örneğin `.app` veya `.ipa`) ve en az bir ortak platforma sahip olmalıdır, bu nedenle bir simülatör `.app` yalnızca simülatör `.app` yüklemeleriyle karşılaştırılır. İsteğe bağlı **Paket adı** bir kuralı o paketle sınırlar. Bir kontrol yalnızca büyüme **aşan** sınırdan; eşit büyüme, değişmeyen boyutlar ve düşüşler başarılı sayılır. Seçilen metrik için eşleşen bir temel veya kaydedilmiş bir boyut yoksa kural atlanır. Mutlak sınırlar için sıfır boyutlu bir temel desteklenir; yüzde büyümesi tanımsız olduğu için yüzde sınırları bunu atlamaya devam eder.

### Kabul edebilecek kişileri kısıtlama {#size-thresholds-approvals}

Varsayılan olarak, depoya yazma erişimi olan herkes boyut artışını kabul edebilir çünkü GitHub düğmeyi bu kişilere gösterir. Bunu daraltmak için **Kimler kabul edebilir** altında **Ayarlar > Paketler**:

- **Herkes**: varsayılan seçenektir. Depoya yazma erişimi olan herkes.
- **Seçili GitHub kullanıcıları**: yalnızca eklediğiniz GitHub kullanıcı adları.

Listede olmayan biri, kontrolün bir açıklamayla başarısız olmasına neden olur ve düğme onu kullanabilecek kişiler için görünür kalır.
