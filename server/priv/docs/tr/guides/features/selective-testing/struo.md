---
{
  "title": "Struo",
  "titleTemplate": ":title · Seçici test · Özellikler · Kılavuzlar · Tuist",
  "description": "Değişikliğinizin etkileyemeyeceği Struo testlerini, önceki çalıştırmaların test bazlı kod kapsamını kullanarak atlayın."
}
---
# Struo için seçici test {#selective-testing-for-struo}

Struo zaten testleri derleme grafiğinden seçer: bir değişiklik, kendisine bağlı olan test hedeflerini çalıştırır. Tuist ile `struo test --coverage-selection` bu kapsamı daha da daraltır. Tuist'e, yakın bir tam çalıştırmadan bu yana yapılan değişikliğin, her bir seçilen hedefin testlerinden hangilerine ulaşabildiğini, her testin kaydettiği kod kapsamından yola çıkarak sorar ve yalnızca bunları çalıştırır.

## Gereksinimler {#requirements}

- Struo 4.4.0 veya sonrası
- <.localized_link href="/guides/features/test-code-coverage/struo">Kod kapsamı</.localized_link>, daraltmak istediğiniz test hedefleri için açık olmalıdır (`coverage_per_test = True`)
- Çalıştırıcısı her seferinde tam bir test kabul eden test hedefleri; test bazlı kapsamı destekleyen her hedef türü bunu yapar
- Çalışma alanınız bir `origin` remote'una sahip Git deposunda olmalı ve Struo temiz bir checkout'ta çalışma alanı kökünden çalıştırılmalıdır. Çalışma alanı, bir monorepo'daki ürünlerden biri gibi, deponun bir alt dizini olabilir.
- **Yeterli sıklıkta tam test çalıştırmaları.** Tüm testlerin çalıştırılması bir temel oluşturur ve seçici bir çalıştırma, commit geçmişindeki en yakın temelle karşılaştırma yaparak temeli olmayan, grafik tarafından seçilen her testi çalıştırır. Projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link> hangi CI çalıştırmalarının bu temelleri oluşturacağını belirler: varsayılan olarak, varsayılan dalınızdaki her çalıştırma.

## Kurulum {#setup}

Her dalda aynı komutu çalıştırın:

```sh
struo test --all --coverage-selection
```

Projenizin <.localized_link href="/guides/features/selective-testing#branch-rules">dal kuralları</.localized_link>, her çalıştırmanın hedeflerini daraltıp daraltmadığını veya her birini eksiksiz çalıştırıp çalıştırmadığını ve her testin neyi yürüttüğünü kaydedip kaydetmediğini belirler; bu kayıt, çalıştırmayı bir temel haline getirir.

> [> [!WARNING]]
> **`--coverage-report` dal kurallarını geçersiz kılar**
>
> `--coverage-report` çalıştırması, projenizin dal kuralları ne derse desin her zaman tüm testleri çalıştırır ve bir temel kaydeder. Bir işin kasıtlı olarak farklı davranmasını sağlamak için kullanın.

`--all` ile değişiklik, temelden bu yana yapılan her şeydir: Struo hedefleri grafiğinden seçer, ardından Tuist'e her birinin testlerini sorar. `--changed-path` ile, ilettiğiniz yollar tüm değişikliği kapsamalıdır, çünkü Struo bunları kendi diff'ine karşı kontrol eder:

```sh
struo test --changed-path crates/core/src/palette.rs --coverage-selection
```

`coverage_per_test` içermeyen bir hedef daraltılmaz: grafik onu seçtiğinde, her zaman olduğu gibi tamamı çalıştırılır.

### Taşınabilir planlar {#portable-plans}

Bir makinede karar verip başka bir yerde çalıştırmak için bunun yerine bir plan dışa aktarın. Taşınabilir bir plan yalnızca tüm hedefleri kaldırır, çünkü kapsamları her hedefin tam keşfini kapsamalıdır:

```sh
struo query test-plan --changed-path lib/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json
```

Plan dosyalarını izlenen girdilerin dışında veya .gitignore'a eklenmiş bir dizinde tutun. Yalnızca çalıştırılacak bir şeyi kalan hedeflerin <.localized_link href="/guides/features/test-sharding/struo">barındırılan parçalı çalıştırmasını</.localized_link> planlamak için `--shards <count>` ekleyin.

## Nasıl çalışır {#how-it-works}

Karar vermeden önce, Struo Tuist'in henüz sahip olmadığı commit'leri, checkout edilen dalın head'ini ve commit'in dosyalarını, Tuist'in zaten bildiği bir commit'ten Git'in ham diff'i olarak yükler. Tuist ardından commit geçmişindeki en yakın temeli bulur, iki commit'i kendisi diff'ler ve her hedef için karar verir. Diff işlemi Tuist üzerinde gerçekleştiğinden, Tuist geçmişi gördüğü sürece sığ bir clone çalışır. Struo, standart hataya neye karar verdiğini yazdırır:

```text
Struo: coverage-based test selection: 5 of 231 tests selected, 226 skipped
```

- **Kesin paketler.** Struo, bir hedefin kalan testlerini paket başına tam bir test olacak şekilde çalıştırır ve tüm testleri atlanan bir hedefi çıkarır. Grafik seçimi, hangi hedeflerin aday olduğunu belirlemeye devam eder.
- **Her zaman çalışanlar.** Yeni testler, son çalıştırmada başarısız olan testler ve kayıtlı kapsamı olmayan testler (örneğin Struo'nun izleyemediği süreçleri başlatanlar) her zaman çalıştırılır. Değiştirilen bir test dosyası, hedefinin tamamını değil, testlerini çalıştırdığı test paketlerini çalıştırır. Bir Rust testinin paketi, `tuist cargo test` örneğindeki gibi modül yoludur: `theme::tests::palette`, `theme::tests` suite'indeki `palette` testidir.
- **Kapsamlar.** Her hedef, aynı kapsamdaki çalıştırmalara göre değerlendirilir: toplayıcısı, araç zinciri ve test yapılandırması. Bunlardan herhangi birinde yapılan bir değişiklik süreci sıfırdan başlatır, ancak kaynaklarınızı düzenlemek veya test eklemek başlatmaz.
- **Raporlama.** Karar verilen her hedef, kendi test çalıştırması olarak raporlanır ve kararına bağlanır, böylece bir çalıştırmanın **Seçici Test** sekmesi her testin kararını ve nedenini gösterir ve projenin **Test Seçimi** sayfası zaman içinde atlama oranını gösterir. Tamamı atlanan bir hedef, testsiz bir çalıştırma olarak raporlanır.

Bazen kapsam uygulanmaz: hedefin grafik tarafından seçilen testlerinin tamamı çalışır ve Struo nedenini belirtir. Bu, yakın bir temel olmadığında, izlenen bir dosya değiştirildiğinde veya Tuist checkout edilen commit'in veya karşılaştırma yapacağı temelin dosyalarına sahip olmadığında gerçekleşir (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Struo: coverage-based test selection not applied to cargo_core_unit_tests: tracked_file_changed (Cargo.lock)
```

Seçim, çalıştırmanızı asla başarısız yapmaz: Tuist'e ulaşılamazsa veya checkout'ta commit edilmemiş değişiklikler varsa, bir uyarı ile birlikte grafik tarafından seçilen tüm testler çalıştırılır.

### İzlenen dosyalar {#tracked-files}

Bazı dosyalar, kapsamda görünmeden testleri etkiler. Bunlardan birindeki değişiklik, ilgili olduğu hedeflerin tüm testlerini çalıştırır:

- **Çalışma alanı geneli**: Struo'nun grafiği yüklemek için okuduğu dosyalar, örneğin `struo.star`, yüklediği Starlark dosyaları ve hedef türlerinin okuduğu manifest dosyaları (bir Cargo çalışma alanı için `Cargo.toml` ve `Cargo.lock`) ve bir hedef türünün bildirdiği çalışma alanı dosyaları, örneğin `rust-toolchain.toml` ve `.cargo/config.toml`.
- **Hedef başına**: hedefin `coverage_sources` dışındaki girdileri; örneğin manifest dosyaları, veri dosyaları ve işlev içermeyen Rust dosyaları gibi kapsamın hiçbir şey kaydetmediği dosyalar. Bir hedefin test dosyaları izlenmez: her testin kapsamı, çalıştırdığı test dosyalarını belirtir.

Bir dosyanın her test çalıştırmasını tetiklemesini önlemek için onu hedefin girdilerinden çıkarın veya `coverage_sources` içine taşıyın ya da `struo.star` içindeki `test_selection` ile hariç tutun. Aynı çağrı kendi dosyalarınızı da ekler:

```python
# Changing these runs every test, on top of the files Struo tracks.
# A leading "!" excludes files, Struo's included.
test_selection(tracked_files = ["crates/core/migrations/**", "!docs/**"])
```

Kalıplar çalışma alanı köküne görelidir ve `*` kullanır, `**`, `?` ve `[...]`. Depo kökünün altındaki bir çalışma alanında, Struo bunların başına çalışma alanının dizinini ekler, böylece Tuist bunları deponun yollarıyla eşleştirir.

### Kapsam yolları {#coverage-paths}

Birden fazla ürün barındıran bir depoda, `struo.star` içindeki `coverage(paths = ...)`, seçimi yalnızca bu çalışma alanıyla ilgili dosyalarla sınırlar. Bunların dışındaki değiştirilen bir dosya hiçbir test seçmez ve izlenen bir dosyayla asla eşleşmez, bu nedenle başka bir ürünün `mise.toml` dosyasını düzenlemek testlerinizi çalıştırmaz:

```python
coverage(paths = ["crates/**", "Cargo.toml", "Cargo.lock", "!crates/*/tests/fixtures/**"])
```

Baştaki `!` hariç tutar ve hariç tutmalar önceliklidir. `paths` olmadığında depodaki her dosya sayılır. Aynı kalıplar <.localized_link href="/guides/features/test-code-coverage/struo">kod kapsamınızla</.localized_link> depolanan dosyaları da sınırlar.

Tuist, bir çalıştırma için her listede en fazla 1.000 kalıp kabul eder. İzlenen dosyalar için bu sayı, Struo'nun eklediği hedef girdilerini de içerir. Bir liste 1.000'e ulaştığında Struo bir uyarı yazdırır, önce yapılandırdığınız kalıpları tutar ve geri kalanını atar; çalıştırmanın **Yapılandırma** sekmesi aynı uyarıyı gösterir. Atılan kalıpların eşleştiği dosyalardaki değişiklikler artık her testin çalışmasına neden olmaz.

> [!NOTE]
> **Sınırlamalar**
>
> - Seçim yaklaşıktır. Kapsam yalnızca bir testin yürüttüğü kodu görür: gerçek girdileri sabit veriler, kaynaklar, ağ veya ortam olan bir test, kapsanan koddan hiçbir şey değişmese bile bozulabilir; bu nedenle varsayılan dalınızda tam çalıştırmalar yapmak önemlidir.
> - Bir Rust test dosyası, bir testin kanıtlarına yalnızca testin çalıştırdığı kod aracılığıyla ulaşır. Yalnızca sabitler veya `mod` bildirimleri içeren bir test dosyası hiçbir şeye ulaşmaz, bu nedenle onda yapılan bir değişiklik hiçbir şey seçmez; eğer önemliyse `test_selection(tracked_files = ...)` ile izleyin.
> - Her test, test başına kesin bir filtre kullanıldığında olduğu gibi kendi işleminde çalışır. Başka bir testin kendi işleminde bıraktığı duruma bağlı olan bir test, sanki tek başına çalışıyormuş gibi davranır.
> - Seçici bir çalıştırma asla bir temel oluşturmaz ve kendi kapsamını raporlamaz. Tuist'in <.localized_link href="/guides/features/test-code-coverage/struo">kod kapsamı</.localized_link>, atlanan testlerin kapsamını temelden ileri taşır, böylece commit'in kapsam oranı bütünlüğünü korur.
> - **Tahmini tasarruf edilen süre** Test Seçimi sayfasında atlanan testlerin sürelerini toplar. Rust testleri, hedefleri `report_time = False` olarak ayarlanmadığı sürece kendi sürelerini raporlar; süre raporlamayan bir test hiçbir şey eklemez.
