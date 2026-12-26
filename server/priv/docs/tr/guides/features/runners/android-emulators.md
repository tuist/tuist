---
{
  "title": "Android emülatörleri",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Tuist Linux runner'larında donanım hızlandırmalı Android emülatörleri çalıştırın ve emülatörü, sistem imajını ile önyüklenmiş bir anlık görüntüyü önbellek biriminde tutarak saniyeler içinde başlamasını sağlayın."
}
---
# Android emülatörleri {#android-emulators}

Linux runner'ları, her işe `/dev/kvm` aracılığıyla donanım hızlandırmalı sanallaştırma sağlar, böylece x86_64 Android emülatörleri `tuist-linux` gibi sıradan Linux <.localized_link href="/guides/features/runners/profiles">profilinizde</.localized_link> çalışır. Cihazı kullanmak için özel bir profile, KVM kurulum eylemine, izin değişikliğine veya `sudo`'ya ihtiyacınız yoktur.

İmaj, Android SDK ve JDK 21 ile birlikte gelir, ancak emülatör veya sistem imajı içermez. Her işte kurulduklarında indirilmeleri yaklaşık 30 saniye sürer ve soğuk önyükleme ek 13 ila 18 saniye alır. Önyüklenmiş bir anlık görüntüyle birlikte bir <.localized_link href="/guides/features/runners/cache-volumes">önbellek biriminde</.localized_link> tutulduklarında indirme ortadan kalkar ve emülatör yaklaşık 3 saniyede önyüklenir.

## Başlangıç süresi {#start-time}

Bu ölçümleri 16 vCPU / 64 GB Linux runner'ında, API 34 `google_apis` x86_64 imajı, Pixel 6 cihazı ve aşağıdaki betikteki headless bayraklarıyla yaptık. Önyükleme süresi, `sys.boot_completed` `1` olana kadar ölçülür.

| Adım | Yeni iş | Isınmış birime sahip iş |
| --- | --- | --- |
| Emülatör kütüphaneleri (`apt-get`) | yaklaşık 3 sn | yaklaşık 3 sn |
| Emülatör ve sistem imajını indir | yaklaşık 31 sn | yok |
| Önyükleme | 13–18 sn soğuk önyükleme, ardından betik bir anlık görüntü kaydeder | Anlık görüntüden 2,5–3,1 sn |

Bir `aosp_atd` imajı yaklaşık 21 saniyede indirilir ve 12 ila 13 saniyede soğuk önyükleme yapar. Bir runner'da kaydedilen anlık görüntü, aynı şekle sahip diğer runner'larda yüklenir.

## Başlangıç betiği {#the-start-script}

Bu betiği deponuza kaydedin, örneğin `scripts/start-emulator.sh` olarak. Henüz birimde bulunmayanları kurar, ilk kullanımda cihazı oluşturur, emülatörü `booted` anlık görüntüsünden başlatır ve yoksa bu anlık görüntüyü kaydeder. Emülatör, sonraki adımlar için arka planda çalışmaya devam eder.

```bash
#!/usr/bin/env bash
set -euo pipefail

SDK="$HOME/android-sdk"                     # on the cache volume
export ANDROID_AVD_HOME="$HOME/android-avd" # on the cache volume
IMAGE="system-images;android-34;google_apis;x86_64"
AVD="ci-api34"  # rename it when you change IMAGE or the device, to save a new snapshot

test -w /dev/kvm

sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends \
  libx11-6 libx11-xcb1 libxext6 libxrender1 libxkbfile1 libxcomposite1 \
  libxcursor1 libxdamage1 libxfixes3 libxi6 libxrandr2 libxtst6 \
  libpulse0 libgl1 libnss3 libasound2t64

# Install into the volume's own SDK root only when something is missing, so the
# emulator version, and with it the saved snapshot, stays the same between jobs.
if [ ! -x "$SDK/emulator/emulator" ] || [ ! -d "$SDK/system-images/android-34/google_apis/x86_64" ]; then
  { yes || true; } | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$SDK" \
    "cmdline-tools;latest" emulator platform-tools "$IMAGE" >/dev/null
fi

export ANDROID_HOME="$SDK" ANDROID_SDK_ROOT="$SDK"
ADB="$SDK/platform-tools/adb"
mkdir -p "$ANDROID_AVD_HOME"
rm -f "$ANDROID_AVD_HOME/$AVD.avd"/*.lock
if [ ! -d "$ANDROID_AVD_HOME/$AVD.avd" ]; then
  echo no | "$SDK/cmdline-tools/latest/bin/avdmanager" create avd -n "$AVD" -k "$IMAGE" -d pixel_6 >/dev/null
fi

nohup "$SDK/emulator/emulator" -avd "$AVD" -snapshot booted -no-snapshot-save \
  -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect >/tmp/emulator.log 2>&1 &

"$ADB" wait-for-device
until [ "$("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do sleep 1; done

for setting in window_animation_scale transition_animation_scale animator_duration_scale; do
  "$ADB" shell settings put global "$setting" 0
done
"$ADB" emu avd snapshot list | grep -q booted || "$ADB" emu avd snapshot save booted
```

Betik, `ANDROID_HOME` değerini yalnızca kendisi için değiştirir. Sonraki adımlar, Gradle'ın kullandığı platformları ve derleme araçlarını barındıran imajın SDK'sını kullanır. Betik, `avdmanager`'ı birimin `cmdline-tools`'undan çalıştırır çünkü imajın kopyası `ANDROID_HOME`'u yok sayar ve sistem imajlarını imajın SDK'sında arar.

SDK kökünü ve cihaz dizinini bağlayın, `sdkmanager`'ın içlerinde oluşturduğu dizinleri değil. `sdkmanager` geçici bir dizine açar ve yerine yeniden adlandırır; bu işlem, bir bağlama noktasında "Cihaz veya kaynak meşgul" hatasıyla başarısız olur.

## Tarifler {#recipes}

Betiği çalıştırmadan önce birimi bağlayın, emülatörü başlatın, testlerinizi çalıştırın ve sonunda emülatörü durdurun, böylece kilit dosyaları birimle birlikte kaydedilmez.

::: code-group

```yaml [GitHub Actions]
jobs:
  instrumented-tests:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: android-emulator
          path: |
            ~/android-sdk
            ~/android-avd
          size: 15gb
      - run: bash scripts/start-emulator.sh
      - run: ./gradlew connectedDebugAndroidTest
      - if: always()
        run: ~/android-sdk/platform-tools/adb emu kill || true
```

```yaml [Bitrise]
workflows:
  instrumented-tests:
    steps:
      - git-clone@8: {}
      - git::https://github.com/tuist/cache-volume-bitrise.git@v1:
          title: Android emulator cache volume
          inputs:
            - key: android-emulator
            - paths: |-
                $HOME/android-sdk
                $HOME/android-avd
            - size: 15gb
      - script@1:
          title: Start emulator
          inputs:
            - content: bash scripts/start-emulator.sh
      - script@1:
          title: Instrumented tests
          inputs:
            - content: ./gradlew connectedDebugAndroidTest
      - script@1:
          title: Stop emulator
          is_always_run: true
          inputs:
            - content: $HOME/android-sdk/platform-tools/adb emu kill || true
```
<!-- -->
:::

Test görevini kendi görevinizle değiştirin. Gradle ve emülatör için yeterli belleğe sahip bir runner şekli seçin; işin CPU'sunu ve belleğini paylaşırlar.

## Her iş ısınmış başlamaz {#not-every-job-starts-warm}

- **Yalnızca bazı işler kaydeder.** Birim, kaydetmesine izin verilen başarılı işlerin değişikliklerini saklar; bkz. <.localized_link href="/guides/features/runners/cache-volumes#saving-changes">Değişiklikleri kaydetme</.localized_link>. Bitrise'ta yalnızca başarılı dal derlemeleri kaydeder, asla çekme isteği veya etiket derlemeleri kaydetmez. Bitrise, Tuist'e varsayılan dalınızı söylemez, bu nedenle yalnızca varsayılan daldan kaydeden bir profilin onu ayrıca adıyla listelemesi gerekir.
- **Ölçüm yapmadan önce bir derleme çalıştırın.** İlk derleme her şeyi kurar ve anlık görüntüyü kaydeder. Birimi, bittikten birkaç dakika sonra diğer runner'lar tarafından kullanılabilir hale gelir.
- **Ani artışlar soğuk başlayabilir** Birimden bir kopyası olmayan bir runner'a düşen iş boş başlar ve tam kurulum ile soğuk önyüklemeyi çalıştırır.
- **Bir anlık görüntü kendi emülatörüne, imajına, cihazına ve CPU'suna aittir** Biri yüklenmediğinde, emülatör soğuk önyükleme yapar ve betik eski anlık görüntüyü korur. Herhangi birini değiştirdikten sonra betikteki `AVD`'yi yeniden adlandırın, böylece yeni bir cihaz ve anlık görüntü kaydedilir.

## Gradle Yönetimli Cihazlar {#gradle-managed-devices}

Gradle Yönetimli Cihazlar da çalışır: Gradle sistem imajını indirir ve cihazı kendisi oluşturup önyükler. Önce betikten emülatör kütüphanelerini kurun ve her Linux profilinde yazılabilir olan `/dev/kvm`'yi yazılabilir tutun. Gradle bu cihazları `~/.android/avd/gradle-managed` altında tutar; bunları bir önbellek biriminde ölçmedik.

Emülatörler iç içe sanallaştırma kullanır, bu nedenle zamanlamaları fiziksel bir Android cihazdan farklılık gösterebilir. Emülatör kıyaslamalarını CI ortamının ölçümleri olarak değerlendirin.
