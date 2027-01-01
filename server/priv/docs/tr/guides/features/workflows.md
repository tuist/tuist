---
{
  "title": "İş Akışları",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Her çekme isteğini test edin ve her push'u dağıtın. Struo ile yazın ve Tuist runner'larında çalıştırın."
}
---
# İş Akışları {#workflows}

İş akışları, kodunuz değiştiğinde onu test eder, derler ve dağıtır. Bunları [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows) ile yazarsınız ve deponuzun kök dizinindeki `struo.star` dosyasında `trigger` ile neyin çalışacağını bildirirsiniz. Biri push yaptığında veya bir çekme isteği açtığında, Tuist eşleşen tetikleyicilerin adlandırdığı hedefleri, her biri kendi <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link> üzerinde çalıştırır ve sonucu bir GitHub kontrolü olarak bildirir.

> [!NOTE]
> İş akışları erken erişim aşamasındadır. Hesabınız için bunları etkinleştirmek üzere bizimle iletişime geçin.

## Gereksinimler {#requirements}

- Kuruluşunuz için Tuist GitHub Uygulaması yüklü olmalı ve depoya erişimi bulunmalıdır.
- Her çalıştırmanın planlandığı bir Linux runner profili ve bir hedefin ihtiyaç duyması halinde bir macOS profili içeren <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>.
- `push` ve `pull_request` olaylarını alan ve deponun içeriğini okuyabilen bir GitHub Uygulaması. <.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">İş Akışları için Uygulama izinlerine</.localized_link> bakın..

## Hızlı başlangıç {#quick-start}

Kök dizindeki `struo.star` dosyasında bir hedefi ve onu çalıştıracak tetikleyicileri tanımlayın:

```python
LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

genrule(
    name = "checks",
    srcs = ["checks.sh"] + glob(["lib/**", "test/**"]),
    outs = ["checks.log"],
    cmd_bash = "bash $(location checks.sh) && touch $@",
)

trigger(
    id = "pull-requests",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "checks", "verb": "build", "configuration": LINUX}],
)
```

Bunu varsayılan dalınızla birleştirin. Bir sonraki çekme isteği `checks` çalıştırır. Açmanız gereken bir ayar yoktur: neyin çalışacağına `struo.star` karar verir ve bu dosya olmadan yapılan bir commit hiçbir şey çalıştırmaz.

İş akışları kuruluşunuza aittir. GitHub Uygulamasının erişebildiği her depo, bir Tuist projesi olsun ya da olmasın bunlara sahip olabilir. Tüm çalıştırmalar kuruluşun **İş Akışları** sayfasındadır.

## Olaylar {#events}

| Olay | Ne başlatır | Hangi `refs` eşleşir |
| --- | --- | --- |
| `vcs.change_proposed` | Bir çekme isteği açılır, yeniden açılır, yeni bir commit alır veya başka bir temel dal alır | Birleşeceği dal |
| `vcs.ref_changed` | Bir dal veya etiket push edilir | Dal veya etiket |
| `manual` | API veya MCP sunucusuna yapılan bir çağrı | Çalıştırılacak ref, başka bir ad belirtmedikçe varsayılan dal |
| `schedule` | Aynısı, `schedule` olayı ile | Aynısı |

Tuist'in henüz kendi zamanlayıcısı yok, bu nedenle bir `schedule` tetikleyicisinin doğru zamanda API'yi çağıracak bir şeye ihtiyacı vardır.

## Makineler {#machines}

Bir olay tek bir çalıştırma başlatır. Tuist, `invoke` içindeki her girdiyi kendi yeni runner'ında çalıştırır, böylece bir çalıştırma aynı anda hem Linux hem de macOS üzerinde derlenebilir. Girdiler aynı anda başlar ve birbirini bekleyemez. Tüm girdiler başarılı olduğunda çalıştırma başarılı sayılır. Bir girdi en fazla 60 dakika sürebilir.

`"affected": True` ve `test` fiilini içeren bir girdi, yalnızca değişikliğin etkilediği testleri çalıştırır. Tuist yeni bir dalda olduğu gibi neyin değiştiğini anlayamadığında, hepsini çalıştırır.

Runner, girdinin `configuration` değerinde belirtilen Linux `x86_64` veya macOS `aarch64` makinesidir.

## Bir çalıştırmayı canlı olarak takip edin {#graph}

Bir çalıştırma sayfası, olayın başlattığı her şeyi tek bir hedef grafiği olarak çizer ve bunlar başladıkça, önbelleği buldukça, başarılı oldukça veya başarısız oldukça grafiği doldurur. Tetikleyicilerinizin istediği hedefler, bir makine beklerken de dahil olmak üzere en başından itibaren oradadır. İlk çalışacak olan solda, istediğiniz hedefler sağdadır. Bir hedefin neyi beklediğini ve onun neyi beklediğini görmek için hedefin üzerine gelin.

Aynı bağımlılığa ihtiyaç duyan girdiler, bunu grafikte paylaşır ve grafik onu derleyen makineyi gösterir. Hem Linux hem de macOS üzerinde derlenen bir hedef, her biri için bir kez çizilir ve sistemin adı altında gösterilir.

Gerçek bir derlemenin hedeflerinin çoğu, paket yöneticinizin getirdiği bağımlılıklardır. 40'tan fazla hedef olduğunda, grafik hedeflerinizin her birinin oluşturduğu öğeleri (örneğin Cargo'nun tüm crate'leri) ilerlemesini ve içinde herhangi bir başarısızlık olup olmadığını gösteren tek bir grup olarak çizer. Kendi hedefleriniz hala çok fazlaysa, istediğiniz hedefe en uzak olanları klasöre göre gruplandırır.

Şuraya geç: **Zaman Çizelgesi** her hedefin ne zaman çalıştığını, aynı anda nelerin çalıştığını ve çalıştırmayı neyin geciktirdiğini görmek için.

### Günlükler {#logs}

Grafikte, zaman çizelgesinde veya tabloda bir hedef seçerek çalışırken canlı olarak ne yazdırdığını okuyabilirsiniz. Başarısız bir çalıştırma, bozulan hedefte açılır. Grafik bir hedefi yalnızca bir grubun parçası olarak çizdiğinde, adının altındaki yol, istediğiniz hedeften o hedefe götürür. 20 satırdan uzun bir günlük, eşleşen satırları gösteren bir arama özelliğine sahiptir.

Tuist günlükleri 90 gün boyunca ve her hedef için 16 MiB'a kadar saklar. **Tam günlük**, bir hedefin adının yanında, makinesinin yazdırdığı her şeyi, örneğin `prepare` betiğinizin çıktısını içerir. Struo, bir hedefin bildirdiği gizli bilgileri sansürler ve Tuist kendi belirtecini ve işe verdiği gizli bilgileri maskeler. Bir hedefin yazdırdığı diğer her şey saklanır, bu nedenle kimlik bilgilerini yazdırmayın.

Günlükleri yalnızca kuruluşunuzun üyeleri okuyabilir. Kuruluşunuz herkese açıksa, Tuist'te oturum açmış herkes, her çalıştırma başladığında GitHub'ın herkese açık olarak tanımladığı depolar için çalıştırmaları ve hedefleri görebilir. Depo görünürlüğünü değiştirmek yalnızca gelecekteki çalıştırmaları etkiler. Görünürlük kaydı olmayan çalıştırmalar gizli kalır.

### Tüm hedefler {#targets}

Grafik altındaki tablo, neyin başarısız olduğunu ve neyin önce çalıştığını göstererek her hedefi listeler. Arayın veya duruma göre filtreleyin ve günlüğünü açmak için bir hedef seçin. Büyük bir grafik bazı hedefleri bir grup olarak çizer: yalnızca kendi hedeflerini listelemek için birini seçin. Sayfanın adresi seçiminizi saklar, böylece paylaşabilirsiniz.

Grafiğin çalışması için deponun [bir Tuist projesine bağlı olması](#cache), çünkü Struo ilerlemesini orada raporlar. Biri olmadan, grafik yalnızca tetikleyicilerinizin istediği hedeflere sahiptir ve çıktıları tam günlükte yer alır.

## Çalıştırıcıyı hazırlama {#prepare}

Struo sizin için kurulur. Hedeflerinizin ihtiyaç duyduğu diğer araçları kuran bir betiği deponun `tuist.toml` dosyasında adlandırın.:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare`, hedeften önce çalışan, deponun kök dizinine göreli çalıştırılabilir bir betiktir. `profile`, çalıştırıcı profilini adlandırır. O olmadan, Tuist hesabın Tuist'in imajını kullanan ilk profilini ada göre alır. Her ikisi de varsayılan daldan okunur.

Bir Struo eyleminin sonucu, `prepare`'ın kurduğu araçları içermeyen girdileri üzerinden önbelleğe alınır. Sürümlerini sabitleyen dosyayı bir girdi olarak adlandırın, böylece yeni bir sürüm eylemi tekrar çalıştırır.

Bir çalıştırıcı boş başlar ve Struo önbelleğe alınmış bir hedefin çıktılarını onu çalıştırmadan geri yükler. Hedefin başka bir yere, örneğin ev dizinine kurduğu bir araç daha sonra eksik kalır ve ona ihtiyaç duyan sonraki bir hedef başarısız olur. Araçları `prepare` içinde kurun veya aracı onu kuran hedefin bir çıktısı yapın:

```python
genrule(
    name = "prettier",
    srcs = ["prettier-version.txt"],
    outs = ["prettier"],
    cmd_bash = "npm install --global --prefix $@ prettier@$$(cat $<)",
)

genrule(
    name = "format",
    srcs = glob(["src/**/*.js"]),
    tools = ["prettier"],
    outs = ["format.log"],
    cmd_bash = "$(location prettier)/bin/prettier --check $(SRCS) > $@",
)
```

Bir Struo eylemi çalıştırıcının ortamını devralmaz. Bir `genrule`'un ihtiyaç duyduğunu `env` ile ayarlayın veya betiğinin araçlarını bulmasını sağlayın.

## Gizli Bilgiler {#secrets}

Bir paket yayınlayan veya dağıtan bir iş akışının bir kimlik bilgisine ihtiyacı vardır. Bunu bir <.localized_link href="/guides/features/remote-builds#secrets">kasada</.localized_link> saklayın ve kasayı deponun iş akışlarına şu yol altından bağlayın: **Ayarlar > Kasalar**, veya CLI ile:

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

Yalnızca **varsayılan dala bir push işlemi** başlatan makineler, ortam değişkenleri olarak gizli bilgileri alır. Çekme istekleri, diğer dallar, etiketler ve API veya MCP sunucusu üzerinden başlatılan çalıştırmalar asla almaz ve günlükleri bunu belirtir. Böyle bir push işlemini yeniden çalıştırmak da bunları alır, çünkü aynı commit'i çalıştırır.

Varsayılan dala push yapabilecek herkes, iş akışlarının neyi çalıştırdığını değiştirebilir ve dolayısıyla gizli bilgileri okuyabilir. Bir kasayı bağlamadan önce dalı koruyun ve incelemeler isteyin.

Bir hedef çalıştırıcının ortamını görmez. Gizli bilgiyi, onu ihtiyaç duyan tek eyleme ileten bir hedef türünde bildirin. Bunu `release/publish.star` olarak kaydedin.:

```python
npm_token = secret("npm", source = secret_from_env("NPM_TOKEN"))

def _publish_impl(ctx):
    run_action(
        argv = ["bash", ctx["attr"]["script"]],
        inputs = [ctx["attr"]["script"]],
        secrets = {"NPM_TOKEN": npm_token},
        cacheable = False,
    )
    return {"label_id": ctx["label"]["id"]}

publish_script = target_kind(
    docs = "Runs a script that publishes a release.",
    attrs = [attr("script", "string", required = True, docs = "Path of the script from the workspace root.")],
    verbs = [verb("run", ["default"])],
    impl = _publish_impl,
)
```

Ardından varsayılan dal değiştiğinde çalıştırın:

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

Gizli bilgi olmadan eylem çalışmak yerine başarısız olur, bu nedenle böyle bir hedefi bir çekme isteğinin tetikleyicisinden çağırmayın.

Bir gizli bilgiyi bildirmek, yanlışlıkla diğer hedeflere ulaşmasını engeller. Aralarında bir duvar değildir: aynı `invoke` girdisinin her hedefi ve `prepare` betiği, aynı makinede aynı kullanıcı olarak çalışır. Tuist ve Struo günlüklerdeki değerleri maskeler, ancak bir hedefin yazdığı dosyalardaki değerleri maskelemez.

Aynı depoya bağlı iki kasa aynı ada sahip gizli bilgileri tutamaz. Her teslimat, onu alan çalıştırıcı işi ile birlikte kasanın <.localized_link href="/guides/features/remote-builds#secrets-access">günlüğünde</.localized_link> yer alır. GitHub depoyu yeniden adlandırdığında bağlantı depoyu takip eder ve eski adı alan başka bir depo hiçbir şey almaz.

## Çekme istekleri ve güvenlik {#security}

- Bir çekme isteğinin tetikleyicileri temel commit'inden okunur, bu nedenle bir çekme isteği kendi iş akışlarını değiştiremez. `struo.star`'ın tetikleyicilerindeki bir değişiklik, birleştirildiğinde etkili olur.
- Çatalardan gelen çekme istekleri çalıştırmaları başlatmaz.
- Yalnızca varsayılan dala yapılan bir push işlemi, deposuna bağlı projelerin önbelleğine yazabilir. Diğer tüm çalıştırmalar onu okur.
- Yalnızca varsayılan dala yapılan bir push işlemi <.localized_link href="/guides/features/workflows#secrets">gizli bilgileri</.localized_link> alır..
- Bir çekme isteğinin daha yeni bir commit'i, daha eski commit'lerinin çalıştırmalarını iptal eder.

İş akışlarınız geçene kadar birleştirmeyi engellemek için, o dalın koruma kurallarında `tuist/workflows/<branch>` kontrolünü, örneğin `main` için `tuist/workflows/main` kontrolünü zorunlu kılın. Her temel dalın kendine ait bir kontrolü vardır, bu nedenle aynı commit ile başka bir dala yapılan bir çekme isteği onun için geçemez. Bir push işleminin de kendine ait bir kontrolü vardır, örneğin `tuist/workflows (push to main)`. Hiçbir tetikleyici başlatmayan bir çekme isteği, bunu atlanmış olarak raporlar ve GitHub bunu kabul eder.

## Önbelleği kullanma {#cache}

Depoyu bir Tuist projesine bağlayın, ardından makinelerin ve çalıştırmaların birbirlerinin sonuçlarını yeniden kullanabilmesi için projeyi `struo.star` içinde adlandırın:

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

Bir runner, yalnızca kendi deposuna bağlı projelerde oturum açar ve eğer bir deposu yoksa hiçbir projede oturum açmaz.

## API ve MCP {#api}

API [API](https://tuist.dev/api/docs) başlatır, listeler, okur, iptal eder ve çalıştırmaları yeniden çalıştırır. <.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusu</.localized_link> her biri için bir araç sunar. Bir çalıştırmanın `jobs` alanı, `invoke` girdilerinden oluşur. Her girdinin bir `workflow_job_id` değeri vardır; runners API'si ve `tuist runner job logs` komutu bu değeri kullanarak ilgili günlüğü döndürür.

## Sınırlamalar {#limitations}

İş akışları henüz `invoke` girdileri arasındaki bağımlılıkları, yol filtrelerini, servis konteynerlerini, yüklenen artefaktları, birleştirme kuyruklarını veya `schedule` için zaman çizelgelerini desteklememektedir.
