---
{
  "title": "Önbellek birimleri",
  "titleTemplate": ":title · Runner'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "GitHub Actions, Buildkite ve GitLab CI ile Tuist Linux veya macOS runner işleri arasında Xcode, modül ve Gradle önbelleklerini ve diğer tüm dizinleri koruyun."
}
---
# Önbellek birimleri {#cache-volumes}

Tuist runner'lar işler arasında önbellekleri koruyabilir, böylece yeni bir runner çalışmaya hazır halde başlar.
Her iş, kaydedilen en son içeriklerin kendisine ait yazılabilir bir kopyasını alır.

- **Yönetilen önbellekler** Xcode derleme önbelleğini, Tuist'in modül önbelleğini ve
  Gradle önbelleklerini tek bir adımla korur. Tuist her önbelleğin nerede bulunduğunu bilir ve
  kendi depolama alanında saklar.
- **Özel birimler** paket yöneticisinin indirme önbelleği gibi
  başka herhangi bir dizini, sizin seçtiğiniz bir anahtar altında korur.

Adımları checkout işleminden sonra ve önbellekleri kullanan komutlardan önce ekleyin. Tuist olmayan
runner'larda hiçbir işlevi yoktur ve bir önbellek sorunu asla
işi başarısız yapmaz: adım bir uyarı kaydeder ve iş boş bir
önbellekle devam eder.

> [!NOTE]
> macOS 27'deki runner'lar henüz önbellek birimleri veya önbelleğe alınmış checkout'lar bağlamaz. Bunların
> önbellek adımları bir uyarı kaydeder ve iş boş bir önbellekle devam eder ve
> `actions/checkout` depoyu her zamanki gibi klonlar.

## Yönetilen önbellekler {#managed-caches}

Adımlar yalnızca önbelleklerin nerede bulunacağına karar verir. Mevcut önbellek kurulumunuzu koruyun:
`tuist setup cache` veya derleme önbelleğini açan derleme ayarları (bkz.
<.localized_link href="/guides/features/cache/xcode-cache">Xcode önbellek kılavuzu</.localized_link>),
modül önbelleği için kimlik doğrulama ve
<.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle eklentisi</.localized_link> ile Gradle'ın uzak derleme önbelleği.
GitLab CI'da, `extends` değiştirdiği için kod parçacıklarını `!reference` ile birleştirin
`before_script`.

### Xcode önbelleği {#xcode-cache}

macOS runner'larında Xcode derleme önbelleğinin deposunu korur.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - run: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [Buildkite]
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

build:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```
<!-- -->
:::

#### Uzak önbellek üzerinden paylaşın {#xcode-remote-cache}

Birim, derleme çıktılarını runner üzerinde saklar, bu nedenle yalnızca
sıcak birimi geri yükleyen işler bunları yeniden kullanır. Bunları runner'lar ve geliştirici
makineleri arasında paylaşmak için Tuist'in
<.localized_link href="/guides/features/cache/xcode-cache">uzak Xcode önbelleğini</.localized_link>:
`Tuist.swift` içinde `enableCaching` ayarlayın ve `tuist setup cache` komutunu derlemeden önce
çalıştırın. `tuist generate` önbellek ayarlarını ekler; Tuist'in oluşturmadığı bir proje için
`tuist setup cache` komutunun yazdırdığı ayarları ekleyin.

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist setup cache
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist setup cache
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist setup cache
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

Depo birim üzerinde kalır: sıcak bir birimi geri yükleyen bir iş onu
yerel olarak yeniden kullanır ve boş bir birimle başlayan bir iş çıktıları
uzak önbellekten çeker. Birim kaydedilmeden önce, runner işin yüklemelerinin uzak önbelleğe ulaşması için iki dakikaya kadar bekler,
böylece kaydedilen bir depo hiçbir zaman uzak önbellekte bulunmayan çıktıları
içermez. Yüklemeler zamanında tamamlanmazsa, işin
birimde yaptığı değişiklikler atılır. Yalnızca CI'dan yükleme yapmak için
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">Önbellek yükleme politikasına</.localized_link>.

### Modül önbelleği {#module-cache}

macOS runner'larında Tuist'in yerel önbelleğini korur:
<.localized_link href="/guides/features/cache/module-cache">modül önbelleği</.localized_link> ikili dosyaları, derlenmiş manifestolar, eklentiler ve seçici test sonuçları.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/module-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist install
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/module-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist install
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/module-cache-gitlab/v1/module-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-module-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist install
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

### Uygulama başına ayrı önbellekler {#separate-caches-per-app}

Bir reponun işleri, onun Xcode ve modül önbelleklerini paylaşır. İşler
farklı uygulamaları derlediğinde, `key` ile her uygulamaya kendi önbelleğini verin, böylece bir iş
kendi uygulamasının doldurduğu önbelleği geri yükler. Her anahtar, `tuist-xcode-<key>` veya
`tuist-module-<key>` şeklinde ayrı bir birimdir; kendi kapasitesi, kaydetme ve saklama süresi vardır. Bir anahtar en fazla
64 harf, rakam, `.`, `_` veya `-` olabilir; anahtarı olmayan işler paylaşmaya devam eder
varsayılan önbellek.

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    key: rider
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      key: rider
```

```yaml [GitLab CI]
build-rider:
  variables:
    TUIST_XCODE_CACHE_KEY: rider
```
<!-- -->
:::

Modül önbelleği aynı girdiyi alır (GitLab CI'da `TUIST_MODULE_CACHE_KEY`).
Anahtar desteği olmayan runner imajları uyarı verir ve paylaşılan önbelleği kullanır.

### Gradle önbelleği {#gradle-cache}

Gradle'ın kullanıcı evindeki `caches` ve `wrapper` dizinlerini Linux ve
macOS çalıştırıcılarında korur: bağımlılıklar, dönüştürülmüş jar dosyaları, derlenmiş yapı betikleri ve
Gradle dağıtımları. Adımı kullanıyorsanız, adımdan önce `GRADLE_USER_HOME` değerini ayarlayın ve
bu dizinlerin `cache: gradle` gibi diğer önbelleğe alma işlemlerini kapatın
`actions/setup-java`.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: tuist/gradle-cache@v1
      - run: ./gradlew test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/gradle-cache#v1: ~
    command: ./gradlew test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/gradle-cache-gitlab/v1/gradle-cache.yml

test:
  tags: [tuist-linux]
  before_script:
    - !reference [.tuist-gradle-cache, before_script]
  script:
    - ./gradlew test
```
<!-- -->
:::

Gradle önbelleği de bir `key` alır (GitLab CI'da `TUIST_GRADLE_CACHE_KEY`), bu nedenle
aynı depodaki projeler ayrı önbellekler tutar (`tuist-gradle-<key>`). Gradle
kullanıcı dizinini yalnızca daemon durduğunda temizler, bu nedenle adım işin
bunun yerine ilk derlemeyi temizletir ve sonraki derlemelere dokunmaz.

## Özel birimler {#custom-volumes}

Kararlı bir `key` ve `path` seçin, ardından birimi
bağımlılıkları yüklemeden önce ekleyin. Yol boş veya mevcut değil olmalıdır. Herhangi bir arşiv önbelleğini veya
aynı dizine yazan yapıt geri yüklemesini kaldırın. Birden fazla dizini
tek bir birimde tutmak için bkz.
[Tek bir birimde birden fazla dizin](#several-directories-in-one-volume).

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: npm
          path: ~/.npm
      - run: npm ci
      - run: npm test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: npm
              path: ~/.npm
    command: |
      npm ci
      npm test
```

```yaml [GitLab CI]
test:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key npm --path ~/.npm
  script:
    - npm ci
    - npm test
```
<!-- -->
:::

### Tek bir birimde birden fazla dizin {#several-directories-in-one-volume}

Bir birim birden fazla dizin barındırabilir. GitHub Actions'ta, her satıra bir yol
yazın; Buildkite'ta `path` değerini bir liste olarak ayarlayın; GitLab CI'da her dizin için `--path` parametresini bir kez
iletin. Boş satırlar ve çevresindeki boşluklar yok sayılır.

::: code-group

```yaml [GitHub Actions]
jobs:
  lint:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: python-tools
          path: |
            ~/.cache/pip
            ~/.cache/pre-commit
      - run: pip install pre-commit
      - run: pre-commit run --all-files
```

```yaml [Buildkite]
steps:
  - label: Lint
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: python-tools
              path:
                - ~/.cache/pip
                - ~/.cache/pre-commit
    command: |
      pip install pre-commit
      pre-commit run --all-files
```

```yaml [GitLab CI]
lint:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key python-tools --path ~/.cache/pip --path ~/.cache/pre-commit
  script:
    - pip install pre-commit
    - pre-commit run --all-files
```
<!-- -->
:::

- **Paylaşılan kapasite.** Tüm yollar birimin kapasitesini paylaşır ve
  birlikte kaydedilir.
- **Küçük, ilgili dizinleri gruplayın.** Büyük veya hızlı değişen bir dizine
  kendi birimini verin.
- **İç içe yerleştirme yok.** Tek bir birimdeki yollar birbirini içermemelidir.
- **Listeyi değiştirmek soğuk başlangıca neden olur.** Her yol, kendi dizininde
  birimde saklanır ve yolun nasıl yazıldığına göre tanımlanır. Arasında geçiş yapmak
  tek bir yol ile birden fazla yol arasında veya bir yol eklemek, kaldırmak ya da yeniden yazmak bu
  düzeni değiştirir: değişiklikten sonraki ilk iş, etkilenen yollar için soğuk başlar.
  Artık listelenmeyen yolların içeriği, siz
  silene kadar birimde kalır.

### Anahtarlar nasıl çalışır {#how-keys-work}

Bir anahtar, zaman içinde değişen bir birimi adlandırır; sabit bir
`actions/cache` anahtarı gibi bir anlık görüntünün adı değildir.

- **Her anahtar için bir birim.** Her anahtar, depoya (Buildkite'ta,
  pipeline'a; GitLab CI'da projeye), platforma, CPU mimarisine ve kullanıcıya göre sınırlandırılır.
  Onu bağlayan her iş, kaydedilen en son içerikten başlar ve uygun
  işler, değişikliklerini aynı birime geri kaydeder.
- **Anahtarları kararlı tutun.** Anahtara sürüm veya kilit dosyası hash değerleri eklemeyin.
  `actions/cache` ile, `deps-${{ hashFiles('Package.resolved') }}` gibi bir anahtar
  her değişiklik için yeni bir giriş oluşturur ve `restore-keys` daha eski bir
  girişe geri döner. Burada, yeni bir anahtar yeni ve boş bir birimdir: her değişiklikten sonraki ilk iş
  soğuk başlar ve eski birimler süresi dolana kadar etrafta kalır. Anahtarı koruyun
  ve aracınızın içeriği güncellemesine izin verin; paket yöneticileri geçerli olan her şeyi
  yeniden kullanır.
- **Kısmi eşleşme yok.** Geri yükleme anahtarları yoktur. Henüz kaydedilmemiş bir anahtar
  boş olarak başlar.
- **`tuist-` ile başlayan anahtarlar** Tuist'in kendi önbellekleri için ayrılmıştır ve
  birim bağlanmadan önce reddedilir.
- **Kasıtlı olarak sıfırdan başlayın.** Bir işin boş başlamasını istediğinizde
  anahtarı değiştirin veya birimi silin.
- **`tuist-` anahtarlarını Tuist'e ayırın.** Yönetilen önbellekler
  `tuist-` ile başlayan anahtarlar kullanır, bu nedenle kendi birimleriniz için farklı bir ad seçin.

Linux'ta yollar sıradan dizinler olarak bağlanır, bu nedenle araçlar
`deps`,, `_build` ve `node_modules` gibi olağan konumlarını kullanabilir. Normal `.gitignore` kurallarınızı koruyun.
macOS'te yollar sembolik bağlantılardır: `~/.npm` gibi indirme önbelleklerini kullanın;;
`node_modules` ve önbellek dizinini değiştiren araçlar
desteklenmez. `.gitignore` dosyasında sonunda eğik çizgi olmayan çalışma alanı bağlantılarını yoksayın..

## Değişiklikleri kaydetme {#saving-changes}

Yönetilen önbellekler ve özel birimler, başarılı işlerin değişikliklerini
kendi deponuzdan, herhangi bir dalda kaydeder:

| Sağlayıcı | Değişiklikleri kaydeden işler |
| --- | --- |
| GitHub Actions | Deponun kendisinden tetiklenen push, schedule, manual dispatch, pull request ve merge queue işleri |
| Buildkite | Pipeline deposunun webhook ve schedule build'leri, pull request'leri de dahil olmak üzere |
| GitLab CI | Projenin push, schedule ve web pipeline'ları ile bağlantının bir <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">API erişim token'ına</.localized_link> sahip olması durumunda kendi merge request pipeline'ları |

Diğer işler önbelleği kullanabilir, ancak değişiklikleri atılır. Bunlara şunlar dahildir:
fork pull request'leri, bir fork'un pull request'ini derleyen merge queue işleri,
`pull_request_target` işleri, şuradan başlatılan Buildkite derlemeleri
API veya dashboard, fork'lardan gelen GitLab merge request'leri, merge train
pipeline'ları, API erişim token'ı olmayan GitLab merge request'leri ve Buildkite ile GitLab tag derlemeleri. GitHub Actions'ta, bir
tag push'u, bir branch push'unun işleri gibi kaydeder. Bir volume'u değiştirmeyen bir iş, kaydedilmiş
sürümü olduğu gibi bırakır. Runner profilinde hangi branch'lerin kayıt yapacağını daraltabilirsiniz; bkz.
[Hangi branch'lerin kayıt yapacağını seçin](#choose-which-branches-save).

Eşzamanlı işler bağımsız olarak çalışır; farklı işlerden gelen değişiklikler birleştirilmez.
Kimlik bilgilerini veya yerine konulamayacak verileri asla önbelleğe almayın.

### Hangi branch'lerin kayıt yapacağını seçin {#choose-which-branches-save}

Yönetilen önbellekleri ve özel volume'ları hangi branch'lerin kaydedeceğini değiştirebilirsiniz. Şurayı açın:
**Runners → Profiller**, işlerinizin kullandığı profili düzenleyin ve şunu genişletin: **Önbelleği kaydet
kaynak**. İşler, talep ettikleri profili kullanır: GitHub Actions'ta `runs-on:` içinde,
Buildkite'ta kuyruk veya GitLab CI'da `tags:` içinde. Ayarlar, o profildeki işler tarafından kullanılan her
volume için geçerlidir; bu, daha sonra oluşturulan volume'ları da içerir.

![Runner profil formu, Önbelleği kaydet bölümü genişletilmiş, Varsayılan branch açık ve develop ile release/* ek branch'ler olarak eklenmiş halde](/images/guides/features/runners/save-cache-from.png)

Varsayılan olarak, depodaki her başarılı iş değişikliklerini kaydeder. Kaydetmek için
yalnızca bazı branch'lerden kaydetmek için şunu açın **Belirli branch'lerle sınırla**:

- **Varsayılan branch** her deponun varsayılan branch'indeki işlerin kayıt yapmasına olanak tanır. Bunu
  kapattığınızda yalnızca ek branch'lerden kayıt yapılır.
- Şunun altında **Ek branch'ler**, kayıt yapacak en fazla 20 branch adı ekleyin. Şunu kullanın:
  `*` wildcard olarak: `release/*`, `release/1.0` ile eşleşir.

Şurada listelenen işler: [Değişiklikleri kaydetme](#saving-changes) değişikliklerini şu durumlarda kaydeder:
branch'leri eşleştiğinde. GitHub Actions push ve manuel dispatch çalıştırmalarında, eşleşen ada sahip bir tag
de eşleşir.

Şununla **Belirli branch'lerle sınırla** açıkken, GitHub Actions merge queue işleri yalnızca
ek bir dal kuyruğu belirttiğinde, tıpkı `gh-readonly-queue/*` gibi; `*`
tek başına bunları kapsamaz. Bir merge queue işi, kuyruğa alınmış herhangi bir pull
request'i bir fork'tan geliyorsa veya Tuist, GitHub ile
hiçbirinin gelmediğini doğrulayamazsa.

Diğer branch'lerdeki işler yine de önbelleği kullanabilir, ancak değişiklikleri
atılır. Fork pull request'leri gibi hiçbir zaman kayıt yapmayan işler, eşleşen bir
branch'te de kayıt yapmaz. Bu ayarları daraltmak veya profili silmek
artık izin vermedikleri bekleyen değişiklikleri atar; silinen bir profil şuna geri döner
her daldan kaydetmeye.

## Kapasite ve saklama {#capacity-and-retention}

Xcode önbelleği şu değerle başlar **30 GB**. Modül önbelleği, Gradle önbelleği ve
her özel birim şu değerle başlar **20 GB**. Bir önbelleğe veya birime farklı bir kapasite vermek için boyut ayarlayın
, `1gb` ile `100gb` arasında tam bir GB sayısı:

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    size: 50gb
- uses: tuist/module-cache@v1
  with:
    size: 40gb
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      size: 50gb
  - tuist/module-cache#v1:
      size: 40gb
```

```yaml [GitLab CI]
build:
  variables:
    TUIST_XCODE_CACHE_SIZE: 50gb
    TUIST_MODULE_CACHE_SIZE: 40gb
```
<!-- -->
:::

Gradle önbelleği ve özel birimler aynı `size` girdisini alır
(GitLab CI'de `TUIST_GRADLE_CACHE_SIZE` ve `TUIST_VOLUME_SIZE`, `--size` ise
`tuist-cache-volume`).
Daha büyük bir boyut, birimin içeriğini koruyarak bir sonraki işinden itibaren boyutunu büyütür. Daha
küçük bir boyut ise birim bir sonraki silindiğinde veya süresi dolduğunda uygulanır. İşler
aynı önbellek için farklı boyutlar istediğinde en büyüğü uygulanır, bu nedenle her boyutu
tek bir yerde tanımlayın.

Hepsinin süresi şundan sonra dolar **bir iş bağlaması olmadan 7 gün**, ve süresi dolduktan sonra bir sonraki iş
boş bir birimle başlar. Tuist, Xcode ve modül
önbelleklerini kapasitelerine sığacak şekilde budar ve Gradle önbellek adımı, Gradle'ın her derlemeden sonra
her işin ilk derlemesinden sonra yedi gün boyunca kullanılmayan girdileri.

Özel birimler eski bağımlılıkları budamaz: bunları küçük tutmak için aracınızın temizleme ayarlarını
kullanın. Dolu bir birime yapılan yazmalar işi başarısızlıkla sonuçlandırabilir. Kaydedilen
içerikler **%80** birimin kapasitesine ulaştığında ve bir işte yer kalmadığında
, bir sonraki iş boş bir birimle başlar ve değişiklikleri yeni bir
kayıtlı durum başlatır.

## Birimleri inceleme ve silme {#inspecting-and-clearing-volumes}

Açın **Runner'lar → Birimler** kullanılan alanı, önbellek isabet oranını ve iş geçmişini incelemek için.
Xcode, modül ve Gradle önbellekleri de burada görünür.

Hesap yöneticileri **Birimi sil** seçeneğiyle bir birimi ve
kayıtlı içeriklerini kaldırabilir. Çalışan işler kendi özel kopyalarını saklar ancak bunları
geri kaydedemez ve aynı anahtarı kullanan bir sonraki iş boş bir birimle başlar.
Silinen birimler artık listede görünmez.

Bir terminalden veya bir iş akışından bir birimi silmek için kimliğini bulun ve şuna iletin:
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

Aynı işlem şu yolla da gerçekleştirilebilir:
[API](https://tuist.dev/api/docs#tag/runners) şu şekilde: `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}`
ve şu yolla: [MCP sunucusu](/guides/features/agentic-coding/mcp) şu komutla:
`delete_runner_volume`. Tüm bu işlemler hesap yönetimi veya bir belirteç gerektirir
`account:runners:write` kapsamına sahip.
