---
{
  "title": "Profiller",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Runner profilleri, Tuist Runners için bir platform, boyut, Ubuntu sürümü veya Xcode sürümü seçmek üzere runs-on üzerinden başvurduğunuz adlandırılmış makine şekilleridir."
}
---
# Profiller {#profiles}

Bir **profil** hesap kapsamlı, adlandırılmış bir makine şeklidir. İş akışınızın `runs-on` alanından buna başvurursunuz ve Tuist, işi eşleşen bir runner'a yönlendirir. Profiller, altyapı seçimlerini (platform, boyut, Ubuntu sürümü veya Xcode sürümü) her iş akışı dosyasına dağıtmak yerine tek bir yerde tutar ve CI'ın işaret edebileceği kararlı bir etiket sağlar.

```yaml
jobs:
  build:
    runs-on: tuist-macos
```

Etiket, `tuist-` önekine sahip profil adının kendisidir. `macos` adlı bir profil `runs-on: tuist-macos` şeklindedir; `linux-large` adlı bir profil `runs-on: tuist-linux-large` şeklindedir. Eşleştirme büyük/küçük harfe duyarlı değildir.

## Varsayılan profiller {#default-profiles}

Runners için etkinleştirilen her hesap, filoyu herhangi bir yapılandırma yapmadan kullanabilmeniz için iki profille başlar:

{{runner_default_profiles_table}}

Her ikisi de kendi platformları için varsayılan <.localized_link href="/guides/features/runners/profiles#machine-shapes">şekli</.localized_link> işaret eder. Bunlar **korumalı**, bu nedenle silinemezler ve iş akışlarınızın bağımlı olduğu etiketler her zaman çözümlenir. Yine de şekillerini veya Xcode sürümlerini değiştirebilir ve diğer boyutlar veya Xcode sürümleri için ek profiller oluşturabilirsiniz.

## Makine şekilleri {#machine-shapes}

Runner'lar macOS (Apple silicon, Mac filosunda sanallaştırılmış) ve Linux'ta kullanılabilir. Her profil, aşağıdaki katalogdan bir makine boyutunu, yani bir `(vCPUs, memory)` çiftini sabitler.

### Linux {#linux}

{{runner_linux_shapes_table}}

Linux profilleri ayrıca bir **Ubuntu sürümü**, seçer; tıpkı macOS profillerinin bir Xcode sürümü seçmesi gibi:

- **Ubuntu 24.04** (`ubuntu-24.04`), yeni profiller için varsayılan sürümdür.
- **Ubuntu 22.04** (`ubuntu-22.04`), hala ihtiyaç duyan iş akışları içindir. GitHub, 22.04 barındırılan imajını kullanımdan kaldırdı ve 17 Nisan 2027'de tamamen kaldıracak; o tarihe kadar geçiş yapmayı planlayın.

Bir profil, siz değiştirmediğiniz sürece seçtiğiniz sürümde kalır; bu nedenle daha yeni bir varsayılan sürüm, işlerinizi kendi kendine başka bir işletim sistemine taşımaz. 24.04 üzerinde derlenen ikili dosyalar onun daha yeni glibc'sine (2.39) ihtiyaç duyar ve eski sistemlerde çalışmayabilir ve sistem Python'u sanal bir ortam dışında `pip install` komutunu reddeder (PEP 668). Runner, `ImageOS` değerini (`ubuntu24` veya `ubuntu22`) olarak, GitHub tarafından barındırılan runner'ların yaptığı gibi ayarlar; böylece kurulum eylemleri doğru sürüm için derlemeleri seçer.

Her Linux profili, <.localized_link href="/guides/features/runners/android-emulators">donanım hızlandırmalı Android emülatörlerini</.localized_link> `/dev/kvm` üzerinden destekler. Ayrı bir KVM profili gerekmez.

### macOS {#macos}

{{runner_macos_shapes_table}}

8 vCPU / 24 GB macOS boyutu, 18 çekirdekli M5 Pro'nun yarısı olan 9 vCPU / 24 GB'lık bir sanal makine üzerinde çalışır. Profiller, çalıştırıcı adları, eşzamanlılık sınırları ve faturalandırma onu 8 vCPU / 24 GB olarak adlandırmaya devam eder ve maliyeti aynıdır.

Daha büyük macOS şekilleri filodaki daha az makinede çalışır, bu nedenle bunlardan birini talep eden bir iş, daha küçük bir şekil üzerindeki aynı işe kıyasla başlaması için daha uzun süre bekleyebilir. Bir iş CPU ile sınırlı olduğunda daha büyük bir şekil tercih edin ve diğer her şey için varsayılan şekli kullanın. Emin değilseniz, işi her ikisinde de çalıştırın ve panodaki süreleri karşılaştırın.

macOS profilleri ayrıca bir **Xcode sürümü**. Sürüm, ilgili Xcode'un önceden yüklü olduğu bir runner imajı seçer, böylece işler araç zinciri zaten kurulu olarak başlar. Her imajın içerdiği diğer her şey için <.localized_link href="/guides/features/runners/images">İmajlar</.localized_link> sayfasına bakın. Bugün desteklenen sürümler:

{{runner_macos_xcode_versions}}

> [!NOTE]
> Katalog, donanım ve Xcode sürümleri ekledikçe gelişir. Paneldeki **Yeni profil** formu ve `tuist runner profile catalog` komutu her zaman hesabınızda şu anda kullanılabilir olan şekilleri, Xcode sürümlerini ve Ubuntu sürümlerini gösterir; bu nedenle bunları gerçek kaynağı olarak kabul edin.

Bir macOS runner'ının adı, çalıştırdığı macOS sürümünü, profilin Xcode sürümünü ve şeklini gösterir; örneğin `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-1a2b3c4d5e6f`. Bu ad, işin GitHub'daki **İşi ayarla** adımında ve Tuist panelindeki işin ayrıntılarında görünür.

## Profil oluşturma {#creating-a-profile}

1. Hesap panonuzdaki **Runners → Profiles** bölümünü açın.
2. Seçin: **Yeni profil**.
3. Bir ad verin, bir platform seçin ve bir boyut belirleyin. Linux için bir Ubuntu sürümü; macOS için bir Xcode sürümü seçin.
4. Kaydedin ve ardından bir iş akışında `runs-on: tuist-<name>` kullanarak buna referans verin..

Profilleri komut satırından da yönetebilirsiniz. Profil oluşturmak, değiştirmek ve silmek, tıpkı panodaki gibi hesap yönetimi yetkisi veya `account:runners:write` kapsamına sahip bir hesap belirteci gerektirir:

```bash
tuist runner profile catalog
tuist runner profile create linux-large --platform linux --vcpus 8 --memory-gb 32
tuist runner profile update linux-large --vcpus 16 --memory-gb 32
tuist runner profile delete linux-large --yes
```

Ajanlar aynı işlemleri <.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusu</.localized_link> üzerinden de gerçekleştirebilir..

Örneğin, 8 vCPU / 32 GB boyutunda `linux-large` adlı bir profil:

```yaml
jobs:
  integration-tests:
    runs-on: tuist-linux-large
```

Veya Xcode `26.4.1`'e sabitlenmiş `xcode-26-4` adlı bir macOS profili; böylece varsayılan `macos` profiliniz en son sürümü takip ederken bir iş eski bir araç zincirinde çalışabilir:

```yaml
jobs:
  build-legacy:
    runs-on: tuist-xcode-26-4
```
