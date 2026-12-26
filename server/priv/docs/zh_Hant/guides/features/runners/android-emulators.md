---
{
  "title": "Android 模擬器",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "在 Tuist Linux runner 上執行硬體加速的 Android 模擬器，並將模擬器、系統映像檔和已啟動的快照保留在快取磁區上，使其能在數秒內啟動。"
}
---
# Android 模擬器 {#android-emulators}

Linux runner 透過 `/dev/kvm` 為每個作業提供硬體加速虛擬化，因此 x86_64 Android 模擬器可以在一般的 Linux <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>（如 `tuist-linux`）上執行。使用該裝置不需要特殊的設定檔、KVM 設定動作、權限變更或 `sudo`。

映像檔內建 Android SDK 和 JDK 21，但不包含模擬器或系統映像檔。每次作業都需安裝，下載約需 30 秒，冷啟動再需 13 到 18 秒。若將其保留在帶有已啟動快照的<.localized_link href="/guides/features/runners/cache-volumes">快取磁區</.localized_link>上，下載時間將歸零，模擬器約 3 秒即可啟動。

## 啟動時間 {#start-time}

我們在 16 vCPU / 64 GB 的 Linux runner 上測量了這些數據，使用 API 34 `google_apis` x86_64 映像檔、Pixel 6 裝置，以及下方腳本中的無頭模式旗標。啟動時間計算至 `sys.boot_completed` 為 `1` 為止.

| 步驟 | 全新作業 | 帶有預熱磁區的作業 |
| --- | --- | --- |
| 模擬器程式庫 (`apt-get`) | 約 3 秒 | 約 3 秒 |
| 下載模擬器與系統映像檔 | 約 31 秒 | 無 |
| 啟動 | 13–18 秒冷啟動，然後腳本儲存快照 | 從快照啟動 2.5–3.1 秒 |

`aosp_atd` 映像檔下載約需 21 秒，冷啟動需 12 到 13 秒。在一個 runner 上儲存的快照可載入至其他相同規格的 runner 上。

## 啟動腳本 {#the-start-script}

將此腳本儲存在你的儲存庫中，例如 `scripts/start-emulator.sh`。它會安裝磁區中尚未包含的內容、在首次使用時建立裝置、從 `booted` 快照啟動模擬器，並在沒有快照時儲存該快照。模擬器會在背景持續執行，以進行後續步驟。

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

該腳本僅為自身變更 `ANDROID_HOME`。後續步驟會保留映像檔的 SDK，其中包含 Gradle 使用的 platforms 和 build-tools。腳本從磁區的 `cmdline-tools` 執行 `avdmanager`，因為映像檔中的副本會忽略 `ANDROID_HOME` 並在映像檔的 SDK 中尋找系統映像檔。

掛載 SDK 根目錄和裝置目錄，而不是 `sdkmanager` 在其中建立的目錄。`sdkmanager` 會解壓縮至暫存目錄並將其重新命名到位，這在掛載點上會因 "Device or resource busy" 而失敗。

## 操作範例 {#recipes}

在腳本執行前掛載磁區、啟動模擬器、執行測試，並在最後停止模擬器，以免其鎖定檔與磁區一起儲存。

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

將測試任務替換為你自己的任務。選擇具有足夠記憶體供 Gradle 和模擬器同時使用的 runner 規格；它們會共用作業的 CPU 和記憶體。

## 並非每個作業都以預熱狀態啟動 {#not-every-job-starts-warm}

- **僅有部分作業會儲存。** 磁區會保留獲准儲存之成功作業的變更；請參閱<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">儲存變更</.localized_link>。在 Bitrise 上，僅有成功的分支建置會儲存，不會儲存拉取請求或標籤建置。Bitrise 不會將你的預設分支告知 Tuist，因此僅從預設分支儲存的設定檔也必須依名稱列出該分支。
- **在測量前先執行一次建置。** 首次建置會安裝所有內容並儲存快照。其磁區在結束幾分鐘後即可供其他 runner 使用。
- **突發作業可能以冷啟動開始。** 若作業分配到沒有磁區副本的 runner 上，將以空白狀態啟動並執行完整的安裝與冷啟動。
- **快照屬於其模擬器、映像檔、裝置和 CPU。** 當快照無法載入時，模擬器會冷啟動，且腳本會保留舊快照。變更其中任何一項後，請重新命名腳本中的 `AVD`，以便儲存新的裝置和快照。

## Gradle 受管理裝置 {#gradle-managed-devices}

Gradle 受管理裝置也可運作：Gradle 會下載系統映像檔並自行建立和啟動裝置。請先從腳本安裝模擬器函式庫，並保持 `/dev/kvm` 可寫入，這在所有 Linux 設定檔上皆是如此。Gradle 會將這些裝置保留在 `~/.android/avd/gradle-managed` 下；我們尚未在快取磁區上測量它們。

模擬器使用巢狀虛擬化，因此其時間可能與實體 Android 裝置不同。請將模擬器基準測試視為對 CI 環境的測量。
