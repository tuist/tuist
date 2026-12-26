---
{
  "title": "Görüntüler",
  "titleTemplate": ":title · Çalıştırıcılar · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Çalıştırıcılarında önceden yüklü olanlar: Xcode, simülatörler ve Metal araç zinciri içeren macOS görüntüleri ve Docker ile Android SDK içeren Ubuntu görüntüleri."
}
---
# Görüntüler {#images}

Her Tuist Çalıştırıcı işi, bir çalıştırıcı görüntüsünden başlatılan yeni bir sanal makinede başlar. <.localized_link href="/guides/features/runners/profiles">Profiliniz</.localized_link> görüntüyü seçer: platform, macOS'teki Xcode sürümü ve Linux'taki Ubuntu sürümü. İş bittiğinde sanal makine atılır, bu nedenle bir işin yüklediği her şey bir sonraki iş için kaybolur.

Görüntüler, iş akışları için önemli olan konularda GitHub'da barındırılan çalıştırıcıları takip eder: aynı kullanıcı, ev alanı ve çalışma alanı yolları, `ImageOS`, şifresiz `sudo` ve çoğu iOS, macOS ve Linux iş akışının beklediği araçlar. Kasıtlı olarak GitHub'ınkilerden daha küçüktürler, bu nedenle farklılıklar aşağıda her platform için listelenmiştir.

## Bir görüntü seçme {#choosing-an-image}

- **Xcode, Apple SDK'ları veya simülatörler:** Projenizin derlendiği Xcode sürümüne sabitlenmiş bir macOS profili.
- **Docker, Android derlemeleri ve emülatörler veya diğer Linux araçları:** Ubuntu 24.04 üzerinde bir Linux profili.
- **Henüz Ubuntu 24.04'ü desteklemeyen bir bağımlılık:** Ubuntu 22.04 üzerinde bir Linux profili.
- **Kendi Linux araç zinciriniz önceden yüklü:** <.localized_link href="/guides/features/runners/custom-images">özel imaj</.localized_link> üzerinde bir Linux profili (erken erişim).

macOS'te görüntüyü değil, Xcode'u seçersiniz: her Xcode sürümü kendi görüntüsüdür ve `26.4.1`'e sabitlenmiş bir profil her zaman Xcode 26.4.1 ile oluşturulan görüntü üzerinde çalışır. İki Xcode sürümünü çalıştırmak için her biri için bir profil oluşturun.

## macOS {#macos}

macOS çalıştırıcıları, şunları çalıştıran Apple silicon (arm64) sanal makinelerdir **macOS 26 Tahoe** veya **macOS 27 Golden Gate**, hangisi profilin **İşletim sistemi** adlarıysa. Yeni profiller, her yeni hesabın aldığı `macos` profili de dahil olmak üzere, varsayılan olarak Golden Gate kullanır. Seçim yapılmadan önce oluşturulan profiller Tahoe üzerinde çalışır. Her Xcode, her macOS sürümü için ayrı ayrı derlendiğinden, bir profilin seçebileceği Xcode sürümleri işletim sistemine bağlıdır. Bir çalıştırıcının adı tam macOS sürümünü içerir, örneğin `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-…`, ve işin **İşi ayarla** adımında görünür.

### Xcode {#xcode}

Her görüntü **tam olarak bir Xcode içerir**, ve bu, `xcode-select` ile seçilir, böylece `xcodebuild` ve `xcrun` bir kurulum adımına gerek kalmadan onu kullanır. Bu, iş zamanında geçiş yapmak için birkaç Xcode sürümü barındıran GitHub'da barındırılan görüntülerden en büyük farkıdır. Kullanılabilir sürümler:

{{runner_macos_xcode_versions}}

Her macOS sürümü şu Xcode sürümlerini sunar. <.localized_link href="/guides/features/sandboxes#xcode">macOS sandbox'ları</.localized_link> aynı imajları aynı varsayılan ayarlarla sunar:

{{runner_macos_releases_table}}

- **Yol.** Xcode `/Applications/Xcode_<version>.app` konumundadır. Yama bileşeni olan bir sürüm için, `/Applications/Xcode_<major>.<minor>.app` aynı pakete işaret eder, bu nedenle `Xcode_26.4.app`, `Xcode_26.4.1.app` olarak çözümlenir. GitHub tarzı bir yolu sabit olarak kodlayan veya `xcode-select -s` komutunu bununla çağıran iş akışları çalışmaya devam eder.
- **Simülatörler.** O Xcode ile birlikte gelen iOS, tvOS, watchOS ve visionOS simülatör çalışma zamanları görüntüye indirilir, böylece ilk `xcodebuild test` komutunun bunları getirmesi gerekmez.
- **Metal araç zinciri.** Xcode 26'dan beri, Metal derleyicisi Xcode ile birlikte gelmez ve ayrı olarak indirilmesi gerekir. Her görüntü, kendi Xcode'uyla eşleşen Metal araç zincirini içerir ve işlerin çalıştığı kullanıcı için kurulur, böylece `xcrun metal` ve `.metal` kaynaklarına sahip projeler `xcodebuild -downloadComponent MetalToolchain` komutunu çalıştırmadan derlenir..
- **Beta sürümleri ve yayın adayları.** Ön sürüm profilleri (örneğin `27.3-rc`), o sürümün en son beta veya yayın adayını takip eder. Apple yeni bir sürüm yayınladığında imaj yeniden oluşturulur ve profil, sizde herhangi bir değişiklik yapmanıza gerek kalmadan bu yeni sürüme geçer. Her sürüm aynı anda yalnızca bir ön sürüm sunar: yayın adayı yayınlandığında, beta üzerindeki profiller yayın adayına geçer.

### Önceden başlatılmış simülatörler {#pre-booted-simulators}

İşlerin kullandığı simülatörlerin çoğu, görüntü oluşturulurken bir kez başlatılmış ve kapatılmıştır, bu nedenle işinizde birini başlatmak, yeni bir simülatörün ilk başlatmada yaptığı tek seferlik kurulumu atlar. Diğer tüm simülatörler gibi kapatılmış olarak başlarlar ve işiniz onları başlatmadığı sürece CPU veya bellek kullanmazlar. İşinizin kendisinin oluşturduğu bir simülatör, örneğin `xcrun simctl create` ile, ilk başlatmada yine o kurulumu yapar.

{{runner_macos_prebooted_simulators}}

### Önceden yüklenmiş yazılımlar {#macos-software}

- **Apple araçları:** Xcode (görüntü başına bir tane), simülatör çalışma zamanları, Metal araç zinciri, `xcodes`, `xcbeautify`
- **Swift ve iOS araçları:** SwiftLint, SwiftFormat, SwiftGen, LicensePlist, Mint, Carthage, CocoaPods, fastlane
- **Cihazlar:** `libimobiledevice`, `ideviceinstaller`, `ios-deploy`
- **Diller ve çalışma zamanları:** Bundler ile `rbenv` üzerinden Ruby (2.7 ve en son iki 3.x sürümü, en yenisi varsayılan), npm, Yarn ve pnpm ile Node.js 24, Go, Java 21 (Temurin, `JAVA_HOME` olarak ayarlandı))
- **Paket ve sürüm yöneticileri:** Homebrew, mise
- **Sürüm kontrolü:** Git, Git LFS, Git Credential Manager, GitHub CLI (`gh`))
- **Yardımcı araçlar:** `jq`, `yq`, `curl`, `wget`, `zip`/`unzip`, CMake, GCC, AWS CLI
- **CI ajanları:** GitHub Actions runner, Buildkite agent, Bitrise agent ve CLI, GitLab job executor
- **Diğer:** Rosetta 2, `safaridriver` etkin

Araç sürümleri görüntü oluşturulurken Homebrew'den gelir ve görüntüler düzenli olarak yeniden oluşturulur. Bir çalıştırıcıdaki tam sürümü görmek için bunu bir adımda yazdırın, örneğin `swiftlint version` veya `xcodebuild -version`.

### Ortam {#macos-environment}

- **Kullanıcı ve yollar** İşler, ev dizini `/Users/runner` ve çalışma alanı `/Users/runner/work` olan `runner` olarak çalışır; bu, GitHub tarafından barındırılan çalıştırıcılarla aynı yollardır, bu nedenle bunları sabit kodlayan eylemler çalışır.
- **`sudo`.** Parolasız. VM yalnızca işinize özeldir.
- **Homebrew.** Önek (`/opt/homebrew`) `runner` aittir, bu nedenle `brew install <formula>` `sudo` olmadan çalışır. `HOMEBREW_NO_AUTO_UPDATE` ayarlanmıştır.
- **Kabuk.** Adımlar bir oturum açma kabuğunda çalışır, bu nedenle Homebrew, `rbenv` ve Node.js `PATH` üzerindedir. `LANG` `en_US.UTF-8`'dir..
- **`ImageOS`** GitHub tarafından barındırılan çalıştırıcılardaki gibi `macos26`'dır, önceden derlenmiş ikili dosyaları buna göre seçen kurulum eylemleri için.
- **Sertifikalar.** Apple'ın WWDR (G3) ve Developer ID (G2) ara sertifikaları, imzalama ve onaylama için sistem güven deposundadır.
- **Gizlilik izinleri.** GitHub tarafından barındırılan görüntülerde olduğu gibi, iki macOS gizlilik onayı önceden verilir: `create-dmg` ve `osascript`'in ihtiyaç duyduğu Apple Events aracılığıyla Finder'ı betikleme ve UI testlerinde ses kaydeden uygulamaların ihtiyaç duyduğu iOS Simülatörü'nün mikrofona erişimi. Bir simülatör içindeki izinler, `simctl privacy` gibi, işinizin sorumluluğundadır.
- **Disk.** Her iş en az 100 GB boş disk alanıyla başlar.

### Dahil değil {#macos-not-included}

- **Tuist CLI.** Projenizin sürümü kontrol etmesi için onu iş sırasında kurun, örneğin mise ile.
- **Diğer Xcode sürümleri.** `xcode-select` yerine Xcode sürümü başına bir profil kullanın.
- **Docker.** macOS runner'larında Docker daemon'u bulunmaz. Bir Linux profili kullanın; bkz. <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>.
- **GitHub'ın macOS üzerinde paketlediği araç zincirleri** iOS derlemelerinin nadiren ihtiyaç duyduğu, diğer Java sürümleri, Android SDK, .NET, Rust, Python sürümleri veya tarayıcılar gibi araçlardır. Bunları bir adımda Homebrew, mise veya bir setup action ile yükleyin.

## Linux {#linux}

Linux runner'ları, aşağıdaki sürümlerden birini kullanan x86_64 (amd64) sanal makinelerdir: **Ubuntu 24.04** veya **Ubuntu 22.04**, profil tarafından seçilir. Bir sürümün nasıl seçileceğini öğrenmek için bkz. <.localized_link href="/guides/features/runners/profiles#linux">Profiller</.localized_link>.

### Önceden yüklenmiş yazılımlar {#linux-software}

- **Derleme araç zinciri:** `build-essential` (GCC, G++, make), autoconf, automake, libtool, `pkg-config`, CMake, Ninja, m4, bison, flex, gettext
- **Geliştirme üstbilgileri:** OpenSSL, libffi, zlib, bzip2, readline, SQLite, ncurses, libxml2, libxslt, libyaml, libcurl, uuid
- **Java:** OpenJDK 21 (headless), GitHub'ın Ubuntu imajında olduğu gibi `JAVA_HOME` ve `JAVA_HOME_21_X64` ayarlanmış olarak
- **Python:** Ubuntu sürümünün Python 3'ü ile `pip` ve `venv`; `pip`, GitHub'ın Ubuntu imajında olduğu gibi `--break-system-packages` kullanmadan sistem Python'una kurulum yapar
- **Konteynerler:** Buildx ve Compose ile Docker CLI; daemon, işle birlikte çalışır (bkz. <.localized_link href="/guides/features/runners/docker">Docker</.localized_link>)
- **Kubernetes:** `kubectl`, Helm
- **Android:** `/usr/local/lib/android/sdk` konumunda komut satırı araçları, platform-tools ve API 34'ten itibaren tüm platform ve build-tools sürümleriyle birlikte Android SDK, lisanslar kabul edilmiş durumda
- **Sürüm kontrolü:** Git, Git LFS, OpenSSH istemcisi, GitHub CLI (`gh`)
- **Veritabanı istemcileri:** PostgreSQL, MariaDB, Redis (`redis-cli`), SQLite
- **Arşivler:** `tar`, `zip`/`unzip`, `xz`, `bzip2`, `p7zip`, `zstd`
- **Yardımcı araçlar:** `curl`, `wget`, `jq`, ripgrep, `fd`, `tree`, `less`, `vim`, HTTPie, `netcat`, `dig`, `ip`, `ping`, `file`
- **CI ajanları:** GitHub Actions runner, Buildkite agent, Bitrise agent ve CLI, GitLab job executor

### Ortam {#linux-environment}

- **Kullanıcı ve yollar** İşler, `/home/runner` ev dizinine sahip `runner` (UID 1000) kullanıcısı olarak, `docker` grubunda ve şifresiz `sudo` ile çalışır.
- **`ImageOS`** GitHub tarafından barındırılan runner'larla eşleşecek şekilde `ubuntu24` veya `ubuntu22`'dir.
- **Android** `ANDROID_HOME` ve `ANDROID_SDK_ROOT` SDK'yı işaret eder. Emülatör önceden kurulu değildir; bkz. <.localized_link href="/guides/features/runners/android-emulators">Android emülatörleri</.localized_link>.
- **Yerel ayar** `LANG` ve `LC_ALL` `C.UTF-8`'dir ve `DEBIAN_FRONTEND` `noninteractive`'dır, bu nedenle `sudo apt-get install` komutu kullanıcıdan girdi istemez.

### Dahil değil {#linux-not-included}

Linux imajı, GitHub'ın ön yüklediği her dil araç zinciri yerine derleme temellerini kapsar. İşinizin ihtiyaç duyduklarını olağan kurulum eylemleriyle (`actions/setup-java`, `actions/setup-node`, `actions/setup-go`, `ruby/setup-ruby`), mise veya `apt-get` ile:

- **Diğer dil çalışma zamanları** Java'nın diğer sürümleri, Node.js, Go, Ruby, .NET ve Rust gibi.
- **Android NDK.** İhtiyacınız olan sürümü `"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "ndk;<version>"` ile kurun. `ANDROID_NDK_HOME` değişkeni, derleme işleminin olmayan bir NDK'yı işaret etmek yerine açıkça hata vermesi için ayarlanmamış olarak bırakılır.
- **Tarayıcılar** ve `kubectl`, Helm ve `gh` dışındaki bulut CLI araçları.

Bir araç zincirini her seferinde kurmak yerine işler arasında saklamak için onu bir <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimine</.localized_link> koyun.

## İmaj güncellemeleri {#image-updates}

İmajlar, Apple yeni bir Xcode veya beta sürümünü yayınladığında, CI ajanları güncellendiğinde ve imajların kendisini değiştirdiğimizde yeniden oluşturulur. Bir iş her zaman tam ve test edilmiş bir imaj üzerinde çalışır: yeni imajlar filoya kademeli olarak dağıtılır ve bir iş çalışırken asla değişmez.

İş akışınızın güvendiği bir araç eksikse, [bizimle iletişime geçin](mailto:contact@tuist.dev) veya [Discord topluluğu](https://discord.gg/VDX5Tq8x99).
