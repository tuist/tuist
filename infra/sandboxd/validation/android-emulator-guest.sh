#!/usr/bin/env bash
# Guest half of validate-android-emulator.sh: runs as root inside a sandbox
# booted with infra/sandbox-kvm-kernel. One step per call, so the host side
# can pause and resume the sandbox between them:
#   kvm        the kernel exposes a usable /dev/kvm
#   setup      apt libraries, a JRE, the SDK, one system image and an AVD
#   boot N     boots emulator N (0-based) and prints its boot time
#   drive N    install-free device actions on emulator N, timed
#   measure    memory and CPU of the booted emulators after a minute idle
#   alive      which emulators still answer, and whether they still render
set -euo pipefail

SDK=/opt/android
AVD=pixel
IMAGE="system-images;android-34;default;x86_64"
TOOLS=commandlinetools-linux-13114758_latest.zip
export ANDROID_HOME=$SDK ANDROID_SDK_ROOT=$SDK ANDROID_AVD_HOME=/opt/avd
export PATH="$SDK/platform-tools:$SDK/emulator:$SDK/cmdline-tools/latest/bin:$PATH"
as_user() { runuser -u user -- env ANDROID_HOME=$SDK ANDROID_SDK_ROOT=$SDK ANDROID_AVD_HOME=$ANDROID_AVD_HOME HOME=/home/user PATH="$PATH" "$@"; }
serial() { echo "emulator-$((5554 + 2 * $1))"; }
t0() { date +%s.%N; }
since() { echo "$(t0) - $1" | bc | xargs printf '%.1f'; }

case "${1:?step}" in
  kvm)
    uname -r
    grep -m1 'model name' /proc/cpuinfo
    echo "svm cpus: $(grep -c -w svm /proc/cpuinfo)"
    nproc; free -m | head -2
    ls -l /dev/kvm
    dmesg | grep -i -E 'kvm|svm' | tail -5 || true
    # The device is root's; sandboxes run the emulator as `user`.
    chmod 666 /dev/kvm
    ;;
  setup)
    start=$(t0)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends openjdk-17-jre-headless unzip bc \
      libx11-6 libxcomposite1 libxcursor1 libxi6 libxtst6 libxrandr2 libxrender1 \
      libpulse0 libnss3 libxkbcommon-x11-0 libxcb-cursor0 libasound2t64 libglu1-mesa >/dev/null
    mkdir -p "$SDK/cmdline-tools" "$ANDROID_AVD_HOME"
    if [ ! -x "$SDK/cmdline-tools/latest/bin/sdkmanager" ]; then
      curl -fsSL -o /tmp/tools.zip "https://dl.google.com/android/repository/$TOOLS"
      rm -rf /tmp/tools && unzip -q /tmp/tools.zip -d /tmp/tools && mv /tmp/tools/cmdline-tools "$SDK/cmdline-tools/latest"
    fi
    # yes dies of SIGPIPE once sdkmanager stops reading, which pipefail reports.
    yes | sdkmanager --licenses >/dev/null || [ "$?" = 141 ]
    sdkmanager --install platform-tools emulator "$IMAGE" >/dev/null
    chown -R user:user "$SDK" "$ANDROID_AVD_HOME"
    echo no | as_user avdmanager create avd --force -n "$AVD" -k "$IMAGE" -d pixel_7 >/dev/null
    # The default 6 GB data partition needs 7.2 GB free per emulator, and the
    # emulator ignores -partition-size when config.ini names a size.
    sed -i 's/^disk.dataPartition.size *=.*/disk.dataPartition.size = 1610612736/' "$ANDROID_AVD_HOME/$AVD.avd/config.ini"
    emulator -version | head -1
    emulator -accel-check
    du -sh "$SDK"
    echo "setup took $(since "$start") s"
    ;;
  boot)
    n=${2:?emulator index}
    s=$(serial "$n")
    start=$(t0)
    # setsid keeps the emulator out of this exec's process group, which the
    # agent kills when the exec returns.
    as_user setsid -f emulator -avd "$AVD" -read-only -port "$((5554 + 2 * n))" \
      -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect \
      -memory 2048 -cores 2 >"/tmp/emulator-$n.log" 2>&1 </dev/null
    as_user adb -s "$s" wait-for-device
    until [ "$(as_user adb -s "$s" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do
      sleep 1
      [ "$(since "$start" | cut -d. -f1)" -lt 400 ] || { tail -30 "/tmp/emulator-$n.log"; exit 1; }
    done
    echo "$s booted in $(since "$start") s"
    as_user adb -s "$s" shell 'echo "api=$(getprop ro.build.version.sdk) abis=$(getprop ro.product.cpu.abilist)"'
    grep -i -E 'accel|kvm|hax' "/tmp/emulator-$n.log" | head -3 || true
    ;;
  drive)
    s=$(serial "${2:?emulator index}")
    a() { as_user adb -s "$s" "$@"; }
    a shell input keyevent KEYCODE_WAKEUP
    a shell input keyevent KEYCODE_HOME
    start=$(t0); a shell am start -W -a android.settings.SETTINGS | grep -E 'Status|TotalTime'; echo "launch Settings: $(since "$start") s"
    start=$(t0); a shell input tap 540 1200; echo "tap: $(since "$start") s"
    start=$(t0); a shell input swipe 540 1800 540 600 300; echo "swipe: $(since "$start") s"
    start=$(t0); a shell input text tuist; echo "type: $(since "$start") s"
    start=$(t0); a shell uiautomator dump /sdcard/ui.xml >/dev/null
    nodes=$(a shell cat /sdcard/ui.xml | grep -o '<node ' | wc -l)
    echo "describe-ui: $nodes nodes in $(since "$start") s"
    start=$(t0); bytes=$(a exec-out screencap -p | wc -c); echo "screenshot: $bytes bytes in $(since "$start") s"
    start=$(t0); a shell am start -W -a android.intent.action.VIEW -d https://tuist.dev | grep -E 'Status' || true
    echo "open-url: $(since "$start") s"
    start=$(t0); lines=$(a logcat -d -t 200 | wc -l); echo "logcat: $lines lines in $(since "$start") s"
    start=$(t0); a shell screenrecord --time-limit 5 /sdcard/r.mp4
    echo "record 5 s: $(a shell stat -c %s /sdcard/r.mp4) bytes in $(since "$start") s"
    ;;
  measure)
    sleep 60
    free -m | head -2
    echo "load: $(cut -d' ' -f1-3 /proc/loadavg)"
    ps -C qemu-system-x86_64-headless,qemu-system-x86_64 -o pid=,rss=,pcpu=,etime= \
      | awk '{printf "qemu pid %s rss %.0f MiB cpu %s%% up %s\n", $1, $2/1024, $3, $4}'
    top -bn1 | sed -n 3p
    ;;
  alive)
    for n in 0 1 2 3; do
      s=$(serial "$n")
      as_user adb devices | grep -q "^$s" || continue
      if out=$(timeout 30 runuser -u user -- env PATH="$PATH" HOME=/home/user adb -s "$s" shell 'getprop sys.boot_completed; cat /proc/uptime' 2>&1); then
        echo "$s answers: $(echo "$out" | tr -d '\r' | tr '\n' ' ')"
        start=$(t0); bytes=$(timeout 30 runuser -u user -- env PATH="$PATH" HOME=/home/user adb -s "$s" exec-out screencap -p | wc -c || true)
        echo "$s screenshot: $bytes bytes in $(since "$start") s"
      else
        echo "$s does not answer: $out"
      fi
    done
    as_user adb devices
    pgrep -a -f qemu-system | cut -c1-120 || echo "no emulator process"
    dmesg | grep -i -E 'kvm|svm|nested' | tail -10 || true
    ;;
  *) echo "unknown step $1" >&2; exit 2 ;;
esac
