---
{
  "title": "Android emulators",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Run hardware-accelerated Android emulators on Tuist Linux runners, and keep the emulator, its system image and a booted snapshot on a cache volume so it starts in seconds."
}
---
# Android emulators {#android-emulators}

Linux runners give every job hardware-accelerated virtualization through `/dev/kvm`, so x86_64 Android emulators run on your ordinary Linux <.localized_link href="/guides/features/runners/profiles">profile</.localized_link>, such as `tuist-linux`. You don't need a special profile, a KVM setup action, a permission change, or `sudo` to use the device.

The image ships the Android SDK and JDK 21, but not the emulator or a system image. Installed every job, they take about 30 seconds to download, and a cold boot takes another 13 to 18 seconds. Kept on a <.localized_link href="/guides/features/runners/cache-volumes">cache volume</.localized_link> with a booted snapshot, the download disappears and the emulator boots in about 3 seconds.

## Start time {#start-time}

We measured these on a 16 vCPU / 64 GB Linux runner, with an API 34 `google_apis` x86_64 image, a Pixel 6 device, and the headless flags from the script below. Boot time runs until `sys.boot_completed` is `1`.

| Step | Fresh job | Job with a warm volume |
| --- | --- | --- |
| Emulator libraries (`apt-get`) | about 3 s | about 3 s |
| Download emulator and system image | about 31 s | none |
| Boot | 13–18 s cold boot, then the script saves a snapshot | 2.5–3.1 s from the snapshot |

An `aosp_atd` image downloads in about 21 seconds and cold boots in 12 to 13 seconds. A snapshot saved on one runner loaded on other runners of the same shape.

## The start script {#the-start-script}

Save this script in your repository, for example as `scripts/start-emulator.sh`. It installs what the volume doesn't hold yet, creates the device on first use, starts the emulator from the `booted` snapshot, and saves that snapshot when there isn't one. The emulator keeps running in the background for the next steps.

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

The script changes `ANDROID_HOME` only for itself. Later steps keep the image's SDK, which holds the platforms and build-tools Gradle uses. The script runs `avdmanager` from the volume's `cmdline-tools`, because the image's copy ignores `ANDROID_HOME` and looks for system images in the image's SDK.

Mount the SDK root and the device directory, not the directories `sdkmanager` creates inside them. `sdkmanager` unpacks into a temporary directory and renames it into place, which fails on a mount point with "Device or resource busy".

## Recipes {#recipes}

Attach the volume before the script runs, start the emulator, run your tests, and stop the emulator at the end so its lock files aren't saved with the volume.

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

Replace the test task with your own. Choose a runner shape with enough memory for Gradle and the emulator together; they share the job's CPU and memory.

## Not every job starts warm {#not-every-job-starts-warm}

- **Only some jobs save.** A volume keeps the changes of successful jobs that are allowed to save; see <.localized_link href="/guides/features/runners/cache-volumes#saving-changes">Saving changes</.localized_link>. On Bitrise, only successful branch builds save, never pull request or tag builds. Bitrise doesn't tell Tuist your default branch, so a profile that saves only from the default branch must also list it by name.
- **Run one build before you measure.** The first build installs everything and saves the snapshot. Its volume is available to other runners a few minutes after it ends.
- **Bursts can start cold.** A job that lands on a runner without a copy of the volume starts empty and runs the full install and cold boot.
- **A snapshot belongs to its emulator, image, device and CPU.** When one doesn't load, the emulator boots cold and the script keeps the old snapshot. Rename `AVD` in the script after changing any of them, so a new device and snapshot are saved.

## Gradle Managed Devices {#gradle-managed-devices}

Gradle Managed Devices work too: Gradle downloads the system image and creates and boots the device itself. Install the emulator libraries from the script first, and keep `/dev/kvm` writable, which it is on every Linux profile. Gradle keeps those devices under `~/.android/avd/gradle-managed`; we haven't measured them on a cache volume.

Emulators use nested virtualization, so their timings can differ from a physical Android device. Treat emulator benchmarks as measurements of the CI environment.
