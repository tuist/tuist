---
{
  "title": "Android 模擬器",
  "titleTemplate": ":title · 執行器 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist Linux 執行器上運行硬件加速嘅 Android 模擬器，並將模擬器、系統映像同已啟動嘅快照保存喺快取磁區，令佢可以喺幾秒內啟動。"
}
---
# Android 模擬器 {#android-emulators}

Linux 執行器透過 `/dev/kvm` 為每個作業提供硬件加速虛擬化，因此 x86_64 Android 模擬器可以喺你一般嘅 Linux <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>（例如 `tuist-linux`）上運行。你唔需要特別嘅設定檔、KVM 設定動作、權限更改或 `sudo` 嚟使用該裝置。

映像內置咗 Android SDK 同 JDK 21，但冇包含模擬器或系統映像。如果每次作業都安裝，下載大約需要 30 秒，冷啟動再需要 13 到 18 秒。如果將佢哋保存喺帶有已啟動快照嘅 <.localized_link href="/guides/features/runners/cache-volumes">快取磁區</.localized_link> 上，下載時間就會消失，模擬器大約 3 秒即可啟動。

## 啟動時間 {#start-time}

我哋喺 16 vCPU / 64 GB Linux 執行器上測量咗呢啲數據，使用 API 34 `google_apis` x86_64 映像、Pixel 6 裝置，以及下方腳本中嘅無頭模式參數。啟動時間計算到 `sys.boot_completed` 變為 `1` 為止.

| 步驟 | 全新作業 | 帶有熱快取磁區嘅作業 |
| --- | --- | --- |
| 模擬器函式庫 (`apt-get`) | 大約 3 秒 | 大約 3 秒 |
| 下載模擬器同系統映像 | 大約 31 秒 | 無 |
| 啟動 | 13–18 秒冷啟動，然後腳本保存快照 | 從快照啟動需 2.5–3.1 秒 |

`aosp_atd` 映像下載大約需要 21 秒，冷啟動需 12 到 13 秒。喺一個執行器上保存嘅快照可以載入到其他相同規格的執行器上。

## 啟動腳本 {#the-start-script}

將呢個腳本保存喺你嘅代碼庫中，例如保存為 `scripts/start-emulator.sh`。佢會安裝磁區中尚未包含嘅內容，喺首次使用時建立裝置，從 `booted` 快照啟動模擬器，並喺冇快照時保存該快照。模擬器會喺後台持續運行，以便進行後續步驟。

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

腳本僅為自身更改 `ANDROID_HOME`。後續步驟會保留映像嘅 SDK，其中包含 Gradle 使用嘅平台同構建工具。腳本從磁區嘅 `cmdline-tools` 運行 `avdmanager`，因為映像中嘅副本會忽略 `ANDROID_HOME` 並喺映像嘅 SDK 中尋找系統映像。

掛載 SDK 根目錄同裝置目錄，而唔係 `sdkmanager` 喺其中建立嘅目錄。`sdkmanager` 會解壓到臨時目錄並將其重命名到位，如果喺掛載點上執行，會因為「裝置或資源忙碌中」而失敗。

## 配置範例 {#recipes}

喺腳本運行前掛載磁區，啟動模擬器，運行你嘅測試，並喺最後停止模擬器，以免佢嘅鎖定檔案同磁區一齊保存。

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

將測試任務替換為你自己的任務。選擇有足夠記憶體嘅執行器規格，俾 Gradle 同模擬器同時使用；佢哋會共用作業嘅 CPU 同記憶體。

## 唔係每個作業都從熱快取啟動 {#not-every-job-starts-warm}

- **只有部分作業會保存。** 磁區會保存獲准保存嘅成功作業嘅更改；請參閱<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">保存更改</.localized_link>。喺 Bitrise 上，只有成功嘅分支構建會保存，拉取請求或標籤構建永遠唔會保存。Bitrise 唔會將你嘅預設分支告訴 Tuist，因此僅從預設分支保存嘅設定檔亦必須按名稱列出該分支。
- **喺測量之前先運行一次構建。** 第一次構建會安裝所有內容並保存快照。佢嘅磁區喺結束幾分鐘後即可供其他執行器使用。
- **突發作業可能會冷啟動。** 如果作業分配到冇該磁區副本嘅執行器，佢會從空白狀態開始，並執行完整安裝同冷啟動。
- **快照屬於其對應嘅模擬器、映像、裝置同 CPU。** 當快照無法載入時，模擬器會冷啟動，腳本會保留舊快照。喺更改其中任何一項後，請重命名腳本中嘅 `AVD`，以便保存新裝置同快照。

## Gradle 受管理裝置 {#gradle-managed-devices}

Gradle 受管理裝置同樣適用：Gradle 會下載系統映像並自行建立同啟動裝置。請先從腳本安裝模擬器函式庫，並保持 `/dev/kvm` 可寫入，所有 Linux 設定檔都係咁。Gradle 會將呢啲裝置保存喺 `~/.android/avd/gradle-managed` 下；我哋仲未喺快取磁區上測量過佢哋。

模擬器使用巢狀虛擬化，因此佢哋嘅時間可能同實體 Android 裝置唔同。請將模擬器基準測試視為對 CI 環境嘅測量。
