---
{
  "title": "Эмуляторы Android",
  "titleTemplate": ":title · Раннеры · Возможности · Руководства · Tuist",
  "description": "Запускайте аппаратно ускоренные эмуляторы Android на Linux-раннерах Tuist и храните эмулятор, его системный образ и снимок загруженной системы на томе кэша, чтобы он запускался за секунды."
}
---
# Эмуляторы Android {#android-emulators}

Linux-раннеры предоставляют каждому заданию аппаратно ускоренную виртуализацию через `/dev/kvm`, поэтому эмуляторы Android x86_64 работают в вашем обычном Linux-<.localized_link href="/guides/features/runners/profiles">профиле</.localized_link>, например `tuist-linux`. Вам не нужен специальный профиль, действие по настройке KVM, изменение прав или `sudo` для использования устройства.

Образ включает Android SDK и JDK 21, но не содержит эмулятор или системный образ. При установке в каждом задании их загрузка занимает около 30 секунд, а холодный запуск — еще от 13 до 18 секунд. Если хранить их на <.localized_link href="/guides/features/runners/cache-volumes">томе кэша</.localized_link> вместе со снимком загруженной системы, загрузка не потребуется, и эмулятор запустится примерно за 3 секунды.

## Время запуска {#start-time}

Мы проводили замеры на Linux-раннере с 16 vCPU и 64 ГБ ОЗУ, используя образ x86_64 `google_apis` API 34, устройство Pixel 6 и флаги без графического интерфейса из скрипта ниже. Время загрузки отсчитывается до тех пор, пока `sys.boot_completed` не станет равен `1`.

| Шаг | Новое задание | Задание с прогретым томом |
| --- | --- | --- |
| Библиотеки эмулятора (`apt-get`) | около 3 с | около 3 с |
| Загрузка эмулятора и системного образа | около 31 с | нет |
| Запуск | 13–18 с холодный запуск, затем скрипт сохраняет снимок | 2,5–3,1 с из снимка |

Образ `aosp_atd` загружается примерно за 21 секунду, а холодный запуск занимает от 12 до 13 секунд. Снимок, сохраненный на одном раннере, загружается на других раннерах той же конфигурации.

## Скрипт запуска {#the-start-script}

Сохраните этот скрипт в репозитории, например как `scripts/start-emulator.sh`. Он устанавливает то, чего еще нет на томе, создает устройство при первом использовании, запускает эмулятор из снимка `booted` и сохраняет этот снимок, если его еще нет. Эмулятор продолжает работать в фоновом режиме для следующих шагов.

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

Скрипт изменяет `ANDROID_HOME` только для себя. Последующие шаги используют SDK образа, который содержит платформы и инструменты сборки, применяемые Gradle. Скрипт запускает `avdmanager` из `cmdline-tools` тома, потому что копия в образе игнорирует `ANDROID_HOME` и ищет системные образы в SDK образа.

Монтируйте корень SDK и каталог устройства, а не каталоги, которые `sdkmanager` создает внутри них. `sdkmanager` распаковывает данные во временный каталог и переименовывает его на место, что приводит к ошибке «Устройство или ресурс заняты» в точке монтирования.

## Сценарии {#recipes}

Подключите том перед запуском скрипта, запустите эмулятор, выполните тесты и остановите эмулятор в конце, чтобы его файлы блокировок не сохранились вместе с томом.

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

Замените задачу тестирования своей. Выберите конфигурацию раннера с достаточным объемом памяти для совместной работы Gradle и эмулятора; они используют общие процессорные мощности и память задания.

## Не каждое задание стартует с прогретым томом {#not-every-job-starts-warm}

- **Только некоторые задания сохраняют изменения.** Том сохраняет изменения успешных заданий, которым разрешено сохранение; см. <.localized_link href="/guides/features/runners/cache-volumes#saving-changes">Сохранение изменений</.localized_link>. В Bitrise сохраняются только успешные сборки веток, но никогда — сборки pull request или тегов. Bitrise не сообщает Tuist вашу ветку по умолчанию, поэтому профиль, сохраняющий изменения только из ветки по умолчанию, должен также явно указывать ее по имени.
- **Запустите одну сборку перед проведением замеров.** Первая сборка устанавливает все необходимое и сохраняет снимок. Ее том становится доступен другим раннерам через несколько минут после завершения.
- **При пиковых нагрузках задания могут стартовать с холодным кэшем.** Задание, попавшее на раннер без копии тома, стартует с пустым кэшем и выполняет полную установку и холодный запуск.
- **Снимок привязан к своему эмулятору, образу, устройству и процессору.** Если он не загружается, эмулятор выполняет холодный запуск, а скрипт сохраняет старый снимок. Переименуйте `AVD` в скрипте после изменения любого из этих параметров, чтобы были сохранены новое устройство и новый снимок.

## Gradle Managed Devices {#gradle-managed-devices}

Gradle Managed Devices тоже работают: Gradle скачивает системный образ, а также создает и запускает устройство самостоятельно. Сначала установите библиотеки эмулятора с помощью скрипта и убедитесь, что `/dev/kvm` доступен для записи, что верно для каждого Linux-профиля. Gradle хранит эти устройства в `~/.android/avd/gradle-managed`; мы не проводили замеры с томом кэша для них.

Эмуляторы используют вложенную виртуализацию, поэтому их показатели времени могут отличаться от показателей физического устройства Android. Рассматривайте бенчмарки эмулятора как замеры среды CI.
