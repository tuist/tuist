---
{
  "title": "Android 模拟器",
  "titleTemplate": ":title · 运行器 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Linux 运行器上运行硬件加速的 Android 模拟器，并将模拟器、系统镜像和启动快照保留在缓存卷上，从而实现秒级启动。"
}
---
# Android 模拟器 {#android-emulators}

Linux 运行器通过 `/dev/kvm` 为每个任务提供硬件加速的虚拟化，因此 x86_64 Android 模拟器可以在普通的 Linux <.localized_link href="/guides/features/runners/profiles">配置文件</.localized_link>（如 `tuist-linux`）上运行。你无需使用特殊配置文件、KVM 设置操作、权限更改或 `sudo` 即可使用该设备。

该镜像预装了 Android SDK 和 JDK 21，但不包含模拟器或系统镜像。如果在每个任务中安装，下载大约需要 30 秒，冷启动还需 13 到 18 秒。如果将它们和启动快照一起保存在<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>上，下载时间即可省去，模拟器启动只需约 3 秒。

## 启动时间 {#start-time}

我们在 16 vCPU / 64 GB 的 Linux 运行器上进行了测量，使用 API 34 `google_apis` x86_64 镜像、Pixel 6 设备以及下方脚本中的无头模式参数。启动时间测量至 `sys.boot_completed` 为 `1` 为止.

| 步骤 | 全新任务 | 使用热缓存卷的任务 |
| --- | --- | --- |
| 模拟器库 (`apt-get`) | 约 3 秒 | 约 3 秒 |
| 下载模拟器和系统镜像 | 约 31 秒 | 无 |
| 启动 | 13–18 秒冷启动，然后脚本保存快照 | 从快照启动 2.5–3.1 秒 |

`aosp_atd` 镜像下载约需 21 秒，冷启动需 12 到 13 秒。在一个运行器上保存的快照可加载到相同规格的其他运行器上。

## 启动脚本 {#the-start-script}

将此脚本保存在你的代码库中，例如保存为 `scripts/start-emulator.sh`。它会安装缓存卷中尚未包含的内容，在首次使用时创建设备，从 `booted` 快照启动模拟器，并在没有快照时保存该快照。模拟器会在后台持续运行，以供后续步骤使用。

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

该脚本仅针对自身更改 `ANDROID_HOME`。后续步骤继续使用镜像自带的 SDK，其中包含 Gradle 使用的 platforms 和 build-tools。脚本从缓存卷的 `cmdline-tools` 运行 `avdmanager`，因为镜像自带的副本会忽略 `ANDROID_HOME`，并在镜像的 SDK 中查找系统镜像。

挂载 SDK 根目录和设备目录，而不是 `sdkmanager` 在其中创建的子目录。`sdkmanager` 会解压到临时目录并将其重命名到位，如果在挂载点上执行此操作，会因“设备或资源繁忙”而失败。

## 实践方案 {#recipes}

在脚本运行前挂载缓存卷，启动模拟器，运行测试，并在最后停止模拟器，以免其锁文件随缓存卷一起被保存。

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

将测试任务替换为你自己的任务。选择具有足够内存的运行器规格，以同时满足 Gradle 和模拟器的需求；它们共享任务的 CPU 和内存。

## 并非每个任务都能热启动 {#not-every-job-starts-warm}

- **只有部分任务会保存。** 缓存卷会保留允许保存的成功任务的更改；请参阅<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">保存更改</.localized_link>。在 Bitrise 上，只有成功的分支构建会保存，拉取请求或标签构建永远不会保存。Bitrise 不会将默认分支告知 Tuist，因此仅从默认分支保存的配置文件也必须按名称列出该分支。
- **在测量前先运行一次构建。** 首次构建会安装所有内容并保存快照。其缓存卷在结束几分钟后即可供其他运行器使用。
- **突发任务可能会冷启动。** 如果任务分配到没有该缓存卷副本的运行器上，将从空状态开始，并执行完整的安装和冷启动。
- **快照专属于其对应的模拟器、镜像、设备和 CPU。** 当快照无法加载时，模拟器会冷启动，脚本将保留旧快照。更改其中任何一项后，请在脚本中重命名 `AVD`，以便保存新的设备和快照。

## Gradle 托管设备 {#gradle-managed-devices}

Gradle 托管设备同样适用：Gradle 会自行下载系统镜像并创建和启动设备。请先通过脚本安装模拟器库，并保持 `/dev/kvm` 可写，这在所有 Linux 配置文件中都是如此。Gradle 将这些设备保存在 `~/.android/avd/gradle-managed` 下；我们尚未在缓存卷上对其进行测量。

模拟器使用嵌套虚拟化，因此其计时可能与物理 Android 设备有所不同。请将模拟器基准测试视为对 CI 环境的测量。
