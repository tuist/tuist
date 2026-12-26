---
{
  "title": "Emuladores de Android",
  "titleTemplate": ":title · Runners · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta emuladores de Android con aceleración por hardware en los runners de Linux de Tuist, y mantén el emulador, su imagen de sistema y una instantánea iniciada en un volumen de caché para que arranque en cuestión de segundos."
}
---
# Emuladores de Android {#android-emulators}

Los runners de Linux proporcionan a cada trabajo virtualización con aceleración por hardware a través de `/dev/kvm`, por lo que los emuladores de Android x86_64 se ejecutan en tu perfil habitual de Linux <.localized_link href="/guides/features/runners/profiles">profile</.localized_link>, como `tuist-linux`. No necesitas un perfil especial, una acción de configuración de KVM, un cambio de permisos ni `sudo` para usar el dispositivo.

La imagen incluye el SDK de Android y JDK 21, pero no el emulador ni una imagen de sistema. Si se instalan en cada trabajo, tardan unos 30 segundos en descargarse y un arranque en frío tarda otros 13 a 18 segundos. Si se mantienen en un <.localized_link href="/guides/features/runners/cache-volumes">volumen de caché</.localized_link> con una instantánea iniciada, la descarga desaparece y el emulador arranca en unos 3 segundos.

## Tiempo de arranque {#start-time}

Hemos medido estos tiempos en un runner de Linux de 16 vCPU / 64 GB, con una imagen x86_64 `google_apis` de API 34, un dispositivo Pixel 6 y las flags headless del script de abajo. El tiempo de arranque se mide hasta que `sys.boot_completed` es `1`.

| Paso | Trabajo desde cero | Trabajo con volumen precalentado |
| --- | --- | --- |
| Librerías del emulador (`apt-get`) | unos 3 s | unos 3 s |
| Descargar emulador e imagen de sistema | unos 31 s | ninguno |
| Arranque | 13-18 s de arranque en frío, luego el script guarda una instantánea | 2,5-3,1 s desde la instantánea |

Una imagen `aosp_atd` se descarga en unos 21 segundos y arranca en frío en 12 a 13 segundos. Una instantánea guardada en un runner se carga en otros runners de la misma configuración.

## El script de inicio {#the-start-script}

Guarda este script en tu repositorio, por ejemplo como `scripts/start-emulator.sh`. Instala lo que el volumen aún no contiene, crea el dispositivo en el primer uso, inicia el emulador desde la instantánea `booted` y guarda esa instantánea cuando no hay ninguna. El emulador sigue ejecutándose en segundo plano para los siguientes pasos.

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

El script cambia `ANDROID_HOME` solo para sí mismo. Los pasos posteriores mantienen el SDK de la imagen, que contiene las plataformas y las build-tools que usa Gradle. El script ejecuta `avdmanager` desde las `cmdline-tools` del volumen, porque la copia de la imagen ignora `ANDROID_HOME` y busca las imágenes de sistema en el SDK de la imagen.

Monta la raíz del SDK y el directorio del dispositivo, no los directorios que `sdkmanager` crea dentro de ellos. `sdkmanager` descomprime en un directorio temporal y lo renombra en su lugar, lo que falla en un punto de montaje con el error "Device or resource busy".

## Recetas {#recipes}

Adjunta el volumen antes de que se ejecute el script, inicia el emulador, ejecuta tus tests y detén el emulador al final para que sus archivos de bloqueo no se guarden con el volumen.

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

Reemplaza la tarea de test con la tuya. Elige una configuración de runner con suficiente memoria para Gradle y el emulador juntos; comparten la CPU y la memoria del trabajo.

## No todos los trabajos empiezan en caliente {#not-every-job-starts-warm}

- **Solo algunos trabajos guardan.** Un volumen conserva los cambios de los trabajos exitosos que tienen permiso para guardar; consulta <.localized_link href="/guides/features/runners/cache-volumes#saving-changes">Guardar cambios</.localized_link>. En Bitrise, solo las compilaciones de rama exitosas guardan, nunca las de pull request o etiqueta. Bitrise no le dice a Tuist cuál es tu rama predeterminada, por lo que un perfil que solo guarda desde la rama predeterminada también debe listarla por su nombre.
- **Ejecuta una compilación antes de medir.** La primera compilación instala todo y guarda la instantánea. Su volumen estará disponible para otros runners unos minutos después de que termine.
- **Las ráfagas pueden empezar en frío.** Un trabajo que llega a un runner sin una copia del volumen empieza vacío y ejecuta la instalación completa y el arranque en frío.
- **Una instantánea pertenece a su emulador, imagen, dispositivo y CPU.** Cuando no se carga una, el emulador arranca en frío y el script conserva la instantánea anterior. Cambia el nombre de `AVD` en el script después de modificar cualquiera de ellos, para que se guarden un nuevo dispositivo y una nueva instantánea.

## Gradle Managed Devices {#gradle-managed-devices}

Los Gradle Managed Devices también funcionan: Gradle descarga la imagen de sistema y crea y arranca el dispositivo por sí mismo. Instala primero las librerías del emulador desde el script y mantén `/dev/kvm` con permisos de escritura, como lo está en todos los perfiles de Linux. Gradle guarda esos dispositivos en `~/.android/avd/gradle-managed`; no los hemos medido en un volumen de caché.

Los emuladores usan virtualización anidada, por lo que sus tiempos pueden diferir de los de un dispositivo Android físico. Trata los benchmarks de los emuladores como mediciones del entorno de CI.
