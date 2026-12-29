---
{
  "title": "Android 에뮬레이터",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Tuist Linux 러너에서 하드웨어 가속 Android 에뮬레이터를 실행하고 에뮬레이터, 시스템 이미지, 부팅된 스냅샷을 캐시 볼륨에 유지해 몇 초 만에 시작할 수 있습니다."
}
---
# Android 에뮬레이터 {#android-emulators}

Linux 러너는 `/dev/kvm`을 통해 모든 작업에 하드웨어 가속 가상화를 제공하므로, `tuist-linux`와 같은 일반적인 Linux <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link>에서 x86_64 Android 에뮬레이터를 실행할 수 있습니다. 기기를 사용하는 데 특별한 프로필, KVM 설정 액션, 권한 변경 또는 `sudo`가 필요하지 않습니다.

이미지에는 Android SDK와 JDK 21이 포함되어 있지만 에뮬레이터나 시스템 이미지는 포함되어 있지 않습니다. 매 작업마다 설치하면 다운로드에 약 30초, 콜드 부팅에 13-18초가 추가로 소요됩니다. 부팅된 스냅샷과 함께 <.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨</.localized_link>에 보관하면 다운로드 시간이 사라지고 에뮬레이터가 약 3초 만에 부팅됩니다.

## 시작 시간 {#start-time}

16 vCPU / 64GB Linux 러너에서 API 34 `google_apis` x86_64 이미지, Pixel 6 기기, 아래 스크립트의 헤드리스 플래그를 사용해 측정했습니다. 부팅 시간은 `sys.boot_completed`가 `1`이 될 때까지입니다..

| 단계 | 신규 작업 | 웜 볼륨을 사용하는 작업 |
| --- | --- | --- |
| 에뮬레이터 라이브러리 (`apt-get`) | 약 3초 | 약 3초 |
| 에뮬레이터 및 시스템 이미지 다운로드 | 약 31초 | 없음 |
| 부팅 | 콜드 부팅 13-18초, 이후 스크립트가 스냅샷 저장 | 스냅샷에서 2.5-3.1초 |

`aosp_atd` 이미지는 약 21초 만에 다운로드되고 12-13초 만에 콜드 부팅됩니다. 한 러너에 저장된 스냅샷은 동일한 사양의 다른 러너에서도 로드됩니다.

## 시작 스크립트 {#the-start-script}

이 스크립트를 저장소에 저장하세요. 예를 들어 `scripts/start-emulator.sh`로 저장할 수 있습니다. 이 스크립트는 볼륨에 아직 없는 항목을 설치하고, 첫 사용 시 기기를 생성하며, `booted` 스냅샷에서 에뮬레이터를 시작하고 스냅샷이 없을 때 해당 스냅샷을 저장합니다. 에뮬레이터는 다음 단계를 위해 백그라운드에서 계속 실행됩니다.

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

스크립트는 자체적으로만 `ANDROID_HOME`을 변경합니다. 이후 단계에서는 Gradle이 사용하는 플랫폼과 빌드 도구가 포함된 이미지의 SDK를 유지합니다. 스크립트는 볼륨의 `cmdline-tools`에서 `avdmanager`를 실행합니다. 이미지의 복사본은 `ANDROID_HOME`을 무시하고 이미지의 SDK에서 시스템 이미지를 찾기 때문입니다.

`sdkmanager`가 내부에 생성하는 디렉터리가 아닌 SDK 루트와 기기 디렉터리를 마운트하세요. `sdkmanager`는 임시 디렉터리에 압축을 풀고 해당 위치로 이름을 변경하는데, 이 과정에서 마운트 포인트에서 "Device or resource busy" 오류로 실패할 수 있습니다.

## 레시피 {#recipes}

스크립트가 실행되기 전에 볼륨을 연결하고, 에뮬레이터를 시작하고, 테스트를 실행한 후, 마지막에 에뮬레이터를 중지하여 잠금 파일이 볼륨과 함께 저장되지 않도록 하세요.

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

테스트 작업을 자신의 작업으로 바꾸세요. Gradle과 에뮬레이터가 함께 사용할 수 있을 만큼 충분한 메모리가 있는 러너 사양을 선택하세요. 두 가지는 작업의 CPU와 메모리를 공유합니다.

## 모든 작업이 웜 상태로 시작되지는 않음 {#not-every-job-starts-warm}

- **일부 작업만 저장합니다.** 볼륨은 저장이 허용된 성공적인 작업의 변경 사항을 유지합니다. <.localized_link href="/guides/features/runners/cache-volumes#saving-changes">변경 사항 저장</.localized_link>을 참조하세요. Bitrise에서는 성공적인 브랜치 빌드만 저장되며, 풀 리퀘스트나 태그 빌드는 저장되지 않습니다. Bitrise는 Tuist에 기본 브랜치를 알리지 않으므로, 기본 브랜치에서만 저장하는 프로필은 해당 브랜치를 이름으로 명시해야 합니다.
- **측정 전에 한 번 빌드하세요.** 첫 번째 빌드는 모든 것을 설치하고 스냅샷을 저장합니다. 이 빌드의 볼륨은 종료 후 몇 분 안에 다른 러너에서 사용할 수 있게 됩니다.
- **버스트는 콜드 상태로 시작될 수 있습니다.** 볼륨 복사본이 없는 러너에 할당된 작업은 빈 상태로 시작하여 전체 설치 및 콜드 부팅을 실행합니다.
- **스냅샷은 해당 에뮬레이터, 이미지, 기기, CPU에 귀속됩니다.** 스냅샷이 로드되지 않으면 에뮬레이터가 콜드 부팅되고 스크립트는 이전 스냅샷을 유지합니다. 이들 중 하나를 변경한 후 스크립트에서 `AVD`의 이름을 변경하여 새 기기와 스냅샷이 저장되도록 하세요.

## Gradle Managed Devices {#gradle-managed-devices}

Gradle Managed Devices도 작동합니다. Gradle이 시스템 이미지를 다운로드하고 기기를 직접 생성 및 부팅합니다. 먼저 스크립트를 사용해 에뮬레이터 라이브러리를 설치하고, 모든 Linux 프로필에서 쓰기 가능한 `/dev/kvm`을 유지하세요. Gradle은 해당 기기를 `~/.android/avd/gradle-managed` 아래에 보관합니다. 캐시 볼륨에서의 측정값은 아직 없습니다.

에뮬레이터는 중첩 가상화를 사용하므로 실제 Android 기기와 시간이 다를 수 있습니다. 에뮬레이터 벤치마크는 CI 환경의 측정값으로 간주하세요.
