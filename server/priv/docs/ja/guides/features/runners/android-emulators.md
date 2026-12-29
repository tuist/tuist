---
{
  "title": "Androidエミュレーター",
  "titleTemplate": ":title · ランナー · 機能 · ガイド · Tuist",
  "description": "TuistのLinuxランナーでハードウェアアクセラレーション対応のAndroidエミュレーターを実行し、エミュレーター、システムイメージ、起動済みスナップショットをキャッシュボリュームに保持して、数秒で起動できるようにします。"
}
---
# Androidエミュレーター {#android-emulators}

Linuxランナーは `/dev/kvm` を通じて各ジョブにハードウェアアクセラレーション対応の仮想化を提供するため、x86_64 Androidエミュレーターは `tuist-linux` などの通常のLinux<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>で実行できます。デバイスの使用に、特別なプロファイル、KVMセットアップアクション、権限変更、または `sudo` は必要ありません。

このイメージにはAndroid SDKとJDK 21が含まれていますが、エミュレーターやシステムイメージは含まれていません。ジョブごとにインストールする場合、ダウンロードに約30秒、コールドブートにさらに13〜18秒かかります。起動済みスナップショットとともに<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリューム</.localized_link>に保持しておけば、ダウンロードは不要になり、エミュレーターは約3秒で起動します。

## 起動時間 {#start-time}

これらの測定は、16 vCPU / 64 GBのLinuxランナー、API 34の `google_apis` x86_64イメージ、Pixel 6デバイス、および以下のスクリプトのヘッドレスフラグを使用して行いました。ブート時間は `sys.boot_completed` が `1` になるまで計測します。.

| ステップ | 新規ジョブ | ウォームボリュームのジョブ |
| --- | --- | --- |
| エミュレーターライブラリ (`apt-get`) | 約3秒 | 約3秒 |
| エミュレーターとシステムイメージのダウンロード | 約31秒 | なし |
| ブート | 13〜18秒のコールドブート、その後スクリプトがスナップショットを保存 | スナップショットから2.5〜3.1秒 |

`aosp_atd` イメージのダウンロードは約21秒、コールドブートは12〜13秒です。あるランナーで保存されたスナップショットは、同じシェイプの他のランナーでもロードできます。

## 起動スクリプト {#the-start-script}

このスクリプトをリポジトリに保存します（例: `scripts/start-emulator.sh`）。ボリュームにまだ含まれていないものをインストールし、初回使用時にデバイスを作成し、`booted` スナップショットからエミュレーターを起動し、スナップショットがない場合は保存します。エミュレーターはバックグラウンドで実行し続け、次のステップに進みます。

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

スクリプトは `ANDROID_HOME` を自身に対してのみ変更します。後続のステップでは、Gradleが使用するプラットフォームとビルドツールを含むイメージのSDKが保持されます。スクリプトはボリュームの `cmdline-tools` から `avdmanager` を実行します。これは、イメージ側のコピーが `ANDROID_HOME` を無視し、イメージのSDK内でシステムイメージを探すためです。

`sdkmanager` がその内部に作成するディレクトリではなく、SDKルートとデバイスディレクトリをマウントします。`sdkmanager` は一時ディレクトリに展開してその場にリネームしますが、これはマウントポイントでは "Device or resource busy" で失敗します。

## レシピ {#recipes}

スクリプトの実行前にボリュームをアタッチし、エミュレーターを起動してテストを実行し、最後にエミュレーターを停止します。これにより、ロックファイルがボリュームと一緒に保存されるのを防ぎます。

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

テストタスクを独自のタスクに置き換えてください。Gradleとエミュレーター両方に十分なメモリを持つランナーシェイプを選択します。これらはジョブのCPUとメモリを共有します。

## すべてのジョブがウォームスタートするわけではない {#not-every-job-starts-warm}

- **保存されるのは一部のジョブのみです。** ボリュームは、保存を許可された成功したジョブの変更を保持します。<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">変更の保存</.localized_link>を参照してください。Bitriseでは、成功したブランチビルドのみが保存され、プルリクエストやタグビルドは保存されません。BitriseはデフォルトブランチをTuistに通知しないため、デフォルトブランチからのみ保存するプロファイルは、そのブランチ名も明示的にリストする必要があります。
- **測定前に1回ビルドを実行してください。** 最初のビルドですべてがインストールされ、スナップショットが保存されます。そのボリュームは、終了後数分で他のランナーで利用可能になります。
- **バースト時はコールドスタートになることがあります。** ボリュームのコピーがないランナーに割り当てられたジョブは、空の状態から開始され、完全なインストールとコールドブートを実行します。
- **スナップショットは、エミュレーター、イメージ、デバイス、およびCPUに固有のものです。** スナップショットがロードされない場合、エミュレーターはコールドブートし、スクリプトは古いスナップショットを保持します。いずれかを変更した後は、スクリプト内の `AVD` をリネームして、新しいデバイスとスナップショットが保存されるようにします。

## Gradle Managed Devices {#gradle-managed-devices}

Gradle Managed Devicesも使用できます。Gradleがシステムイメージをダウンロードし、デバイス自体を作成してブートします。まずスクリプトからエミュレーターライブラリをインストールし、`/dev/kvm` を書き込み可能なままにします（これはすべてのLinuxプロファイルで可能です）。Gradleはこれらのデバイスを `~/.android/avd/gradle-managed` に保持します。キャッシュボリュームでの測定は行っていません。

エミュレーターはネストされた仮想化を使用するため、そのタイミングは物理的なAndroidデバイスと異なる場合があります。エミュレーターのベンチマークはCI環境の測定値として扱ってください。
