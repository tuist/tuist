---
{
  "title": "Xcode",
  "titleTemplate": ":title · Uzaktan derlemeler · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist'in macOS runner'larında bir Apple projesini Linux veya Mac'ten tuist xcodebuild --remote ile derleyip test edin ve uygulamayı bulut simülatöründe çalıştırmak üzere bir Preview olarak geri alın."
}
---
# Xcode uzaktan derlemeleri {#xcode-remote-builds}

`tuist xcodebuild build --remote` komutu, hesabınızdaki Tuist macOS runner'larından birinde bir Xcode şemasını derler ve `tuist xcodebuild test --remote` komutu testleri orada çalıştırır. Checkout'ınızı olduğu gibi, commit edilmemiş değişiklikler dahil olmak üzere gönderir, bu nedenle önce hiçbir şey push etmeniz gerekmez. Komut, derleme günlüğünü terminalinize aktarır. Şema bir uygulama derlediğinde, uygulamayı bulut simülatörüne kurabileceğiniz özel bir Preview olarak paylaşır.

Uzaktan derlemeler için Mac gerekmez, bu nedenle bunları şuralardan çalıştırabilirsiniz:

- **Linux makineleri ve bulut agent'ları.** Linux konteynerindeki bir agent, bir Mac'e sahip olmadan kodu değiştirir, iOS uygulamasını derler ve bir simülatörde dener.
- **Bir Mac.** Kendi makinenizde uygun Xcode sürümü veya kapasite yoksa bir runner üzerinde derleyin veya makinenizi diğer işler için boşta tutun.

## Gereksinimler {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> ile hesapta en az bir macOS runner profili.
- GitHub deposuna bağlı bir Tuist projesi. Tam tanıtıcısı `tuist.toml` dosyasındaki `project` veya `Tuist.swift` dosyasındaki `fullHandle` alanından okunur..
- Linux veya macOS üzerinde deponun bir Git checkout'ı.
- Projeye erişebilen bir hesap yöneticisi veya `account:remote_builds:write` ya da `account:runners:write` kapsamına sahip bir hesap belirteci. Bağlı Amp çalışma alanlarındaki ve Claude Code ortamlarındaki <.localized_link href="/guides/features/remote-builds#agents">Agent'lar</.localized_link> bunlardan birine sahiptir. Hesaptaki her üye uzaktan derlemelerin işlerini ve günlüklerini okuyabilir.

## Hızlı başlangıç {#quick-start}

Deponun kök dizininden uygulamanın şemasını derleyin:

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` Linux'ta varsayılandır ve Mac'te gereklidir; Mac'te bu bayrak olmadan `tuist xcodebuild` yerel olarak derleme yapar. Depo birden fazla çalışma alanı veya proje içeriyorsa, komutu çalıştırdığınız dizine göreli bir yol ile `-workspace` veya `-project` belirtin:

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

Komut, commit'i ve değişikliklerinizi yükler, bir işi kuyruğa alır, iş çalışırken günlüğünü yazdırır ve Preview ile işin bağlantılarıyla sonlanır:

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

Preview'ı bulut simülatörüne `tuist simulator install <simulator> --preview <id>` komutuyla kurun. İş başarısız olduğunda komut sıfırdan farklı bir durumla çıkar ve derleyici hataları yerel checkout'ınızdaki dosyaları işaret eder.

Testleri aynı şekilde çalıştırın:

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

`-destination` olmadan, testler runner'ın Xcode'undaki ilk kullanılabilir iPhone simülatöründe çalışır. Sonuçlar <.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>'ta görünür ve komut test çalıştırmasının bağlantısını yazdırır.

## Runner'da ne çalışır {#what-runs}

Her uzaktan derleme, yeni bir macOS runner'da bir iş olarak çalışır:

1. **Checkout.** İş, checkout'ınızın bulunduğu commit'i, CI'ın depoyu checkout ettiği yola checkout eder ve commit edilmemiş değişikliklerinizi, izlenmeyen dosyalar dahil olmak üzere uygular. Runner depoyu asla klonlamaz: CLI commit'in kendisini yükler, böylece derlemeler özel depolar ve yalnızca makinenizde bulunan commit'ler için çalışır.
2. **Önbellekler.** İş, deponun Xcode derleme önbelleğini ve Tuist modül önbelleğini ve ayrıca [listelediğiniz önbellek birimlerini](#ci-caches) bağlar. Bunları okur ve asla kaydetmez, çünkü değişiklikleriniz henüz incelenmemiştir.
3. **Kurulum.** İş,  [hazırlık betiğinizi](#prepare), ardından `tuist install` ve `tuist generate` çalışma alanı veya proje dizini bir `Tuist.swift` içerdiğinde, `Project.swift` veya `Workspace.swift`. `tuist`, deponun mise ile sabitlediği sürümdür; eğer hiçbir sürüm sabitlenmemişse runner'ın kendi sürümüdür.
4. **Derleme.** Şemanızla, `-configuration` belirtmediğiniz sürece `Debug` yapılandırmasıyla ve derlemeler için genel iOS Simulator hedefiyle `tuist xcodebuild` komutunu çalıştırır.
5. **Preview.** Derleme bir iOS simülatör uygulaması ürettiğinde, uygulamayı Preview olarak paylaşır. Preview özeldir ve bildirim göndermez.

Bir iş en fazla 60 dakika çalışabilir. Yüklenen kaynak, derlemeden yaklaşık bir gün sonra silinir.

## Takip et, ayır ve iptal et {#jobs}

İşi takip ederken iptal etmek için Ctrl-C tuşlarına basın. İşi kuyruğa alıp hemen geri dönmek için `--detach` parametresini kullanın:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

Ardından herhangi bir makineden <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job` komutlarıyla</.localized_link> takip edebilir veya durdurabilirsiniz.

## Bir ajan aracılığıyla uzak derlemeleri kullanma {#agents}

Uygulamanızı derlemek ve bir simülatörde göstermek için bir kodlama ajanına bunun gibi bir komut verin:

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## Yapılandırma {#configuration}

Uzak derlemeler yapılandırma olmadan çalışır. Depo kök dizinindeki `tuist.toml` Xcode sürümünü seçebilir, çalıştırıcıyı hazırlayabilir ve CI önbelleklerini ekleyebilir. CLI bu dosyayı derlemeyle birlikte gönderir, bu nedenle dosyada yapılan değişiklikler siz commit etmeden önce uygulanır.

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| Anahtar | Açıklama |
| --- | --- |
| `[sandbox.macos] xcode` | Xcode sürümü, örneğin `"26.3"` |
| `[sandbox.macos] os` | macOS sürümü, örneğin `"macos-26"` |
| `[remote.macos] prepare` | Şunları yapan bir betik [çalıştırıcıyı hazırlar](#prepare) |
| `[[remote.macos.caches]]` | [CI önbellekleri](#ci-caches) eklemek için |

Derleme, hesabın ilk macOS çalıştırıcı profilinde, ada göre, sabitlenmiş Xcode ve macOS sürümüyle çalışır veya dosya hiçbirini sabitlemediğinde ilk profilinde çalışır. `prepare` varsayılan olarak <.localized_link href="/guides/features/sandboxes">sandbox'ları</.localized_link> da hazırlayan `[sandbox.macos] boot` değerini alır.

### Çalıştırıcıyı hazırlama {#prepare}

Hazırlık betiği, Xcode ve Tuist dışında derlemenin ihtiyaç duyduğu şeyleri, örneğin deponun mise araçlarını, Ruby gem'lerini, CocoaPods'u veya bir kod oluşturucuyu kurar. Önbellekler eklendikten sonra, mise'ın shim'leri `PATH` üzerinde olacak şekilde çalışır, böylece `mise install` ile kurulan araçlar da sonraki adımlarda çalışır:

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

Yolunu deponun kök dizinine göre verin ve çalıştırılabilir yapın (`chmod +x`). Başarısız olan bir betik, derlemeyi de başarısız yapar.

### CI önbelleklerini yeniden kullanma {#ci-caches}

Xcode derleme önbelleği ve Tuist modül önbelleği her zaman eklenir. CI'ın Tuist Runner'larında tuttuğu diğer önbellekleri yeniden kullanmak için, CI'ınızın <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimi</.localized_link> adımlarının kullandığı anahtarları ve her birinin tuttuğu yolları listeleyin: her biri en fazla 8 yol içeren en fazla 16 önbellek. Yollar deponun kök dizinine göredir veya `~/` ile başlar. Anahtarlar Tuist'in kendi önbelleklerinin kullandığı `tuist-` ile başlayamaz. `size` parametresi `"20gb"` veya `"500mb"` gibi bir değer alır.

CI'ınız bağımlılıkları <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link> ile kurduğunda, kullandığı anahtarı ve yol olarak paketin `.build` dizinini listeleyin; uzak derlemeler de paketleri tıpkı CI gibi buradan kurar. Anahtar `install-v1-<job>` şeklindedir, ardından paketin dizini gelir (eğer deponun kök dizini değilse), adım `cache-key` ayarlamadığı sürece:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

Uzak derleme bir önbellek birimini okur ve asla kaydetmez, bu nedenle yalnızca deponun dallarının ve çekme isteklerinin CI derlemeleri onu doldurur. Bir önbellek sorunu derlemeyi asla başarısız yapmaz: iş bir uyarı günlüğe kaydeder ve derlemeye önbellek olmadan devam eder.

> [!NOTE]
> macOS 27'deki çalıştırıcılar henüz önbellek birimlerini eklemiyor, bu nedenle oradaki derlemeler önbellekler olmadan başlar. Bunları kullanmak için `[sandbox.macos]` ile macOS 26'da çalışan bir Xcode sürümünü sabitleyin.

### Derleme sırları {#secrets}

Özel Swift paketleri ve CocoaPods depoları kimlik bilgileri gerektirir. Bunları hesabın <.localized_link href="/guides/features/remote-builds#secrets">gizli anahtarları</.localized_link> olarak saklayın ve projenin uzak derlemelerinin bunları kullanmasını sağlayın. Derleme bunları ortam değişkenleri olarak alır; prepare betiği bunları okuyabilir, örneğin Git'in özel paketlere erişmesini sağlamak için:

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## Komut referansı {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| Seçenek | Açıklama |
| --- | --- |
| `-scheme` | Derlenip test edilecek şema. Gereklidir. |
| `-workspace`, `-project` | Geçerli dizine göre çalışma alanı veya proje. |
| `-configuration` | Derleme yapılandırması. Varsayılan olarak `Debug`. |
| `-destination` | Hedef. Varsayılan olarak bir iOS Simülatörü. |
| `-only-testing` | Çalıştırılacak testler, tekrarlanabilir. Yalnızca testler. |
| `--remote` | Tuist çalıştırıcılarında derle. Linux'ta varsayılandır. |
| `--detach` | İşi kuyruğa al ve takip etmeden geri dön. |
| `--no-preview` | Uygulamayı Önizleme olarak paylaşma. |
| `--path` | `tuist.toml` dosyasının bulunduğu dizin. Varsayılan olarak geçerli dizin. |

Derlemeler varsayılan olarak `generic/platform=iOS Simulator` kullanır ve testler mevcut ilk iPhone simülatörünü hedefler. Diğer `xcodebuild` seçenekleri henüz desteklenmemektedir ve komut bunları belirten bir hata vererek durur.
