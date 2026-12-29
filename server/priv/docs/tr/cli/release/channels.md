---
{
  "title": "Sürüm kanalları",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist'in CLI'ı canary, yayın adayı ve kararlı kanallar arasında nasıl dağıttığı ve ekibinizi güvenebileceğiniz bir sürüme nasıl sabitleyeceğiniz."
}
---

# Sürüm kanalları {#release-channels}

Tuist CLI, farklı kararlılık garantilerine sahip üç kanal üzerinden dağıtılır. Önerilen kurulum **kararlı** ve yavaş ilerler: her özellik birleştirildiğinde güncellenmez, bu nedenle yükseltmek artık birbiriyle ilgisiz değişiklik yığınını absorbe etmek anlamına gelmez. Erken benimseyenler yine de commit bazlı derlemeleri şu kanalda çalıştırabilir: **canary**, ve **yayın adayı** kanalı, ekiplerin kararlı hale gelmeden önce yaklaşan bir sürümü test etmesine olanak tanır.

## Güncel sürümler {#live-release-status}

Kararlı sürüme terfi Pazartesi günleri 06:00 UTC'de planlanmıştır. Başarılı bir planlı terfiden sonra, bir sonraki yayın adayı şuradan kesilir: `main`ve sonraki kanaryalar bir sonraki minör sürüme geçer. Şu sayfaya bakın: <.localized_link href="/cli/release/calendar">sürüm takvimine</.localized_link> yaklaşan pencereler ve yamalar ile geri taşımalar dahil olmak üzere son sürümler için.

<.release_status status={@release_status} components="cli" calendar_path="/cli/release/calendar" locale={@locale} />

## Kanallar {#the-channels}

| Kanal | Sürüm biçimi | Sıklık | Varsayılan olarak çözümlenir mi? |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (örn. `4.201.0-canary.42`) | Her commit `main` | Hayır — açık tercih gerekir |
| Yayın adayı | `X.Y.0-rc.N` (örn. `4.200.0-rc.1`) | Şuradan kesilir: `main` her Pazartesi, test edilir ~1 hafta | Hayır — açık tercih gerekir |
| Kararlı | `X.Y.Z` (örn. `4.200.0`, `4.200.1`) | Temiz bir testin ardından her Pazartesi terfi ettirilir | **Evet** |

Kanarya ve yayın adayı derlemeleri ön sürüm olarak yayınlanır. Mise ve Homebrew gibi araçlar, çözümleme sırasında ön sürümleri hariç tutar `latest`, boş bir kurulum veya bir sürüm sabitlemesi çözümlenirken ön sürümleri hariç tutar, bu nedenle bunlardan yalnızca açıkça talep ettiğinizde birine geçersiniz.

### Canary {#canary}

Her commit `main` bir kanarya sürüm yayınlar. Kanarya her zaman şunu temsil eder: **bir sonraki yayınlanmamış minörü**: bir sürüm hattı kesildiğinde, `main` bir sonraki minör sürüme geçer (örneğin, şuradan: `4.200.0-canary.42` şuraya: `4.201.0-canary.1`). Canary, en erken sinyali almak isteyen erken benimseyenler için veya bildirdiğiniz ya da katkıda bulunduğunuz bir düzeltmenin kararlı sürüme geçmeden önce beklendiği gibi çalıştığını doğrulamak için uygun kanaldır.

### Yayın adayı {#release-candidate}

Bir minör sürüm yayınlanmaya hazır olduğunda, dalı korumalı bir `releases/<major>.<minor>.x` dalına sabitlenir ve şu olarak yayınlanır: `X.Y.0-rc.1` olarak yayımlanır. Hat özellik açısından dondurulur; yalnızca kritik düzeltmeler ve gerilemeler seçilerek alınır ve kabul edilen her düzeltme RC'yi artırır (`-rc.2`, `-rc.3`, …). Deneme süresi sorunsuz tamamlandıktan sonra hat kararlı sürüme terfi ettirilir.

### Kararlı {#stable}

Kararlı, önerilen kanaldır ve tüm belgelerin işaret ettiği kanaldır. Kararlı bir alt sürüm (`X.Y.0`) yalnızca bir yayın adayı sorunsuz bir şekilde test edildiğinde yayınlanır ve **asla** yeni özellikler şuraya birleştirildiğinde ilerlemez `main`. Yamalar (`X.Y.1`, `X.Y.2`, …) yalnızca geri taşınmış düzeltmeleri içerir, asla yeni özellikler içermez.

## Bir sürüm seçme {#choosing-a-version}

İle <.localized_link href="/guides/install-tuist">Mise</.localized_link> (önerilen):

```bash
mise use tuist@latest              # Latest stable (recommended)
mise use tuist@4.200               # Pin to a stable line; receives backported fixes only
mise use tuist@4.200.1             # Pin to an exact stable patch
mise use tuist@4.201.0-rc.1        # Opt into a release candidate to soak it
mise use tuist@4.201.0-canary.42   # Opt into a specific canary build
```

Homebrew ile, `brew install --formula tuist` her zaman en son kararlı sürümü kurar; ön sürümler formül üzerinden dağıtılmaz.

## Önerilen strateji {#recommended-strategy}

1. **Kararlı bir hatta sabitle**, örneğin `tuist@4.200`. Bu hat yalnızca geri taşınmış düzeltmeleri alır, asla yeni özellikler almaz, böylece günlük yükseltmeler düşük riskli kalır.
2. **Yeni özellikleri bilinçli bir şekilde benimseyin.** Bir sonraki minör sürüme hazır olduğunuzda, onu yayın adayı kanalında test edin, ardından sabitlemenizi yeni kararlı dala taşıyın.
3. **Canary'yi deneyin** mümkün olan en erken geri bildirimi almak isteyen erken benimseyenler için kritik olmayan bir ortamda.

## Destek ve geri taşımalar {#support-and-backports}

Herhangi bir zamanda iki kararlı hat aktif olarak sürdürülür:

| Hat | Alır |
| --- | --- |
| Güncel (`X.Y.x`) | Gerilemeler ve güvenlik düzeltmeleri |
| Önceki (`X.(Y-1).x`) | Yalnızca kritik ve güvenlik düzeltmeleri |
| Daha eski | Yok - sürdürülen bir hatta yükseltin |

Düzeltmeler ilk olarak şuraya gelir: `main` (kanarya). Gerilemeler ve güvenlik düzeltmeleri mevcut kararlı dala geri taşınır ve önceki dal yalnızca kritik ve güvenlik düzeltmelerini alır. Diğer hata düzeltmeleri geri taşınmaz; bir sonraki minör sürümle birlikte gelirler. Yeni bir dal kararlı sürüme terfi ettiğinde, mevcut olan dal "önceki" haline gelir ve "önceki" olan dal geri taşıma almayı durdurur.

Kanaldan bağımsız olarak, Tuist sunucusu <.localized_link href="/cli/compatibility">uyumlu</.localized_link> son 3 ay içinde yayınlanan herhangi bir CLI ile uyumlu kalır, bu nedenle bu süre içinde yükseltme yaptığınız sürece kararlı bir dale sabitlemek sizi desteklenen pencerenin dışına çıkarmaz.
