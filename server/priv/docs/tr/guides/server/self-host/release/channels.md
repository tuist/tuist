---
{
  "title": "Yayın kanalları",
  "titleTemplate": ":title | Kendi Sunucunuzda | Server | Kılavuzlar | Tuist",
  "description": "Tuist'ın sunucu ve Kura Docker imajlarını canary, aday sürüm ve kararlı kanalları arasında nasıl yayınladığı ve dağıtımınızı güvenebileceğiniz bir sürüme nasıl sabitleyeceğiniz."
}
---

# Yayın kanalları {#release-channels}

Tuist sunucusu ve Kura önbellek sunucusu, farklı kararlılık garantilerine sahip üç GHCR imaj kanalı üzerinden yayınlanır. Önerilen kurulum **kararlı** kanalıdır ve haftada bir kez güncellenir: `main` dalına her özellik birleştirildiğinde ilerlemez, bu nedenle yükseltmek artık birbiriyle ilgisi olmayan değişiklikleri topluca kabul etmek anlamına gelmez. Erken benimseyenler yine de **canary**, üzerinden commit bazlı derlemeleri çalıştırabilir ve **aday sürüm** kanalı ile kararlı hale gelmeden önce yaklaşan bir sürümü test edebilir.

Sunucu ve Kura aynı haftalık döngüyü takip eder ve her ikisi de <.localized_link href="/cli/release/channels">Tuist CLI'nın yayın takvimiyle</.localized_link> tam uyumlu olarak ilerler..

## Güncel sürümler {#live-release-status}

Her bileşenin güncel sürümleri aşağıda gösterilmiştir. Yaklaşan yayın pencereleri ve yamalar ile geri taşımalar dahil olmak üzere son sürümler için <.localized_link href="/guides/server/self-host/release/calendar">yayın takvimine</.localized_link> bakın.

<.release_status status={@release_status} components="server,kura" calendar_path="/guides/server/self-host/release/calendar" locale={@locale} />

## Kanallar {#the-channels}

| Kanal | Sürüm formatı | Periyot | `:latest`'i günceller? |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (örn. `1.351.0-canary.5`) | `main`'e yapılan her commit | Hayır, açıkça seçilmelidir |
| Aday sürüm | `X.Y.0-rc.N` (örn. `1.351.0-rc.1`) | Her Pazartesi `main`'den kesilir, test edilir ~1 hafta | Hayır, açıkça seçilmelidir |
| Kararlı | `X.Y.Z` (örn. `1.350.2`, `1.351.0`) | Temiz bir test döneminin ardından her Pazartesi terfi ettirilir | **Evet** |

Canary ve aday sürüm derlemeleri GitHub ön sürümleri olarak yayınlanır. `:latest` çözümlenirken ön sürümleri hariç tutan araçlar bunları atlayacaktır, bu nedenle bunlardan birine yalnızca açıkça talep ettiğinizde geçersiniz.

### Canary {#canary}

`main`'e yapılan her commit bir canary imajı yayınlar. Canary her zaman **bir sonraki yayınlanmamış alt sürümü**: temsil eder; bir sürüm için dal kesildiğinde `main` bir sonraki alt sürüme ilerler (örneğin, `1.350.0-canary.42`'den `1.351.0-canary.1`'e). Canary, üretim ortamını yansıtan ve gerilemeler hakkında mümkün olan en erken sinyali veren bir staging ortamı için veya bildirdiğiniz bir düzeltmenin kararlı sürüme ulaşmadan önce beklendiği gibi davranıp davranmadığını doğrulamak için doğru kanaldır.

```
ghcr.io/tuist/tuist:1.351.0-canary.5
ghcr.io/tuist/kura:0.55.0-canary.5
```

### Aday sürüm {#release-candidate}

Bir alt sürüm yayınlanmaya hazır olduğunda, sürüm hattı korumalı bir `releases/server-<major>.<minor>.x` (veya `releases/kura-<major>.<minor>.x`) dalına dondurulur ve `X.Y.0-rc.1` olarak yayınlanır. Hat özellik açısından dondurulmuştur; yalnızca kritik düzeltmeler ve gerilemeler bu dala seçilerek eklenir ve kabul edilen her düzeltme aday sürümü yineleştirir (`-rc.2`, `-rc.3` ve benzeri). Test dönemi temiz bir şekilde sona erdikten sonra, hat ertesi Pazartesi günü kararlı sürüme terfi ettirilir.

```
ghcr.io/tuist/tuist:1.351.0-rc.1
ghcr.io/tuist/kura:0.55.0-rc.1
```

### Kararlı {#stable}

Kararlı, önerilen kanaldır ve tüm belgelerin işaret ettiği sürümdür. Kararlı bir alt sürüm (`X.Y.0`), yalnızca bir aday sürüm temiz bir şekilde test edildikten sonra yayınlanır ve **değil** `main`'e yeni özellikler birleştirildiğinde ilerlemez. Yamalar (`X.Y.1`, `X.Y.2` ve benzeri) yalnızca geriye aktarılan düzeltmeleri içerir, asla yeni özellik içermez. `:latest` yalnızca kararlı bir sürüm terfisi olduğunda ilerler.

```
ghcr.io/tuist/tuist:1.351.0
ghcr.io/tuist/kura:0.55.0
ghcr.io/tuist/tuist:latest
ghcr.io/tuist/kura:latest
```

## Pazartesi döngüsü {#the-monday-train}

Her Pazartesi saat 06:00 UTC'de, üç bileşenin yayın döngüsü eş zamanlı olarak tetiklenir:

1. **06:00 UTC** - terfi işleri çalışır. Her biri, henüz kararlı olmayan en yeni sürüm adayı hattını (normalde bir önceki Pazartesi kesilen hattı) terfi ettirir ve eğer böyle bir hat yoksa hiçbir şey yapmaz.
2. **Her terfi tamamlandıktan sonra** - sürüm adayı işi `main`'den bir sonraki hattı keser, bu nedenle yeni kesilen bir hat hiçbir zaman aynı çalışmada terfi ettirilmez.

Başarısız bir terfi, kesimi bekletir: yalnızca en son kararlı sürümün üzerindeki en yüksek sürüm adayı hattı seçilir, bu nedenle bir başarısızlığın üzerine bir sonraki hattı kesmek, yayınlanamayan hattı sahipsiz bırakır. Takip eden Pazartesi, bekletilen hat otomatik olarak yeniden denenir.

## Bir kanalı sabitleme {#pinning-a-channel}

Dağıtım manifestinizde, Helm değerlerinde veya Docker Compose dosyanızda istediğiniz belirli etiketi sabitleyin. Örnek, Helm chart kullanarak:

```yaml
server:
  image:
    repository: ghcr.io/tuist/tuist
    tag: "1.350.2"          # Pinned to a stable patch
    # tag: "1.351.0-rc.1"   # Or opt into a release candidate to soak it
    # tag: "1.351.0-canary.5" # Or opt into a specific canary build

kuraRuntime:
  image:
    repository: ghcr.io/tuist/kura
    tag: "0.54.0"           # Same three channels apply to Kura
```

`ghcr.io/tuist/tuist` ve `ghcr.io/tuist/kura` üzerindeki `:latest`, en yeni kararlı sürümü takip eder ve yalnızca Pazartesi terfisinde ilerler. `:latest`'i sabitlemek, etiketi güncellemenize gerek kalmadan haftalık kararlı döngüyü sağlar; belirli bir sürümü sabitlemek ise yükseltme zamanı üzerinde tam kontrol sahibi olmanızı sağlar.

## Önerilen strateji {#recommended-strategy}

Kanallar, "en yeni düzeltmeleri alma" ile "en yeni özellikleri alma" süreçlerini birbirinden ayırabilmeniz için vardır. Güvenli ve zahmetsiz bir varsayılan yaklaşım şudur:

1. **Üretim ortamını kararlı bir alt sürüm hattına sabitleyin**, örneğin `ghcr.io/tuist/tuist:1.351`. Bu hat yalnızca geriye aktarılan düzeltmeleri alır, asla yeni özellikler almaz, böylece günlük yükseltmeler düşük riskli kalır. Bir sonraki alt sürümü benimsemeye hazır olduğunuzda sabitlemeyi güncelleyin.
2. **Bir hazırlık ortamını canary veya belirli bir sürüm adayı etiketi üzerinde çalıştırın.** Hazırlık ortamı, aksi takdirde kullanıcılarınıza ulaşacak olan gerilemeleri yakalar ve hazırlık ortamı `main`'e ne kadar yakınsa, bunları o kadar erken bulursunuz. Mevcut sürüm adayı hattındaki bir hazırlık ortamı iyi bir orta yoldur: önümüzdeki Pazartesi kararlı hale gelecek tam byte miktarını test eder.
3. **Takip edin [Sunucu değişiklik günlüğü](/changelog) gerçekte yayınlananlar için.** Her kararlı terfi, içine giren pull request'lerin listesiyle birlikte burada duyurulur.

Yeni özelliklerin kararlı hale geldikçe üretime otomatik olarak yansımasını tercih ediyorsanız, üretimi `:latest` üzerinde tutun. Ancak etiketin her hafta Pazartesi sabahı ilerlediğini unutmayın, bu nedenle dağıtım pencerenizi buna göre planlayın.

## Geriye aktarmalar {#backports}

Herhangi bir zamanda iki kararlı sunucu (ve Kura) hattı aktif olarak sürdürülür: mevcut hat, gerilemeleri ve güvenlik düzeltmelerini geriye aktarma pull request'leri olarak alır ve önceki hat yalnızca kritik ve güvenlik düzeltmelerini alır. Daha eski hatlara geriye aktarma yapılmaz; düzeltmeleri almak için sürdürülen bir hatta yükseltin. Yeni bir hat kararlı sürüme terfi ettiğinde, mevcut olan hat "önceki" haline gelir ve "önceki" olan hat geriye aktarma almayı durdurur.

Geriye aktarmalar, talep üzerine `X.Y.(Z+1)` yama sürümleri olarak kesilir. `:latest`'i asla ilerletmezler..
