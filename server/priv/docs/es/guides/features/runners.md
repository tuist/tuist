---
{
  "title": "Runners",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Los runners de Tuist son runners gestionados de macOS y Linux para GitHub Actions, Buildkite, GitLab CI y Bitrise, con una caché ubicada junto a los recursos de cómputo y compartida con tus máquinas locales."
}
---
# Runners {#runners}

Los runners de Tuist son runners gestionados de macOS y Linux para tus pipelines de GitHub Actions, Buildkite, GitLab CI y Bitrise. En lugar de ejecutar trabajos en las máquinas alojadas de tu proveedor de CI, asignas un trabajo a un <.localized_link href="/guides/features/runners/profiles">perfil</.localized_link> de Tuist y se ejecuta en la flota de Tuist, junto a la misma <.localized_link href="/guides/features/cache">caché</.localized_link> que ya usa tu equipo, sin necesidad de instalar un agente runner ni de mantener infraestructura. Para calcular qué impulsa tu factura de CI antes de cambiar de máquinas, consulta [Costos de CI](https://tuist.dev/solutions/ci-costs).

Adoptarlos suele requerir un cambio de una sola línea en un trabajo:

::: code-group

```diff [GitHub Actions]
 jobs:
   build:
-    runs-on: macos-latest
+    runs-on: tuist-macos
     steps:
       - uses: actions/checkout@v4
       - run: tuist test
```

```diff [Buildkite]
 steps:
   - label: "Test"
     command: tuist test
     agents:
-      queue: macos
+      queue: tuist-macos
```
<!-- -->
:::

## Emuladores de Android en Linux {#android-emulators}

Los runners de Linux proporcionan virtualización acelerada por hardware a través de `/dev/kvm` en todos los perfiles, por lo que los emuladores de Android x86_64, incluidos los Gradle Managed Devices, se ejecutan sin configuración adicional. Para instalar el emulador y arrancarlo desde una instantánea en cuestión de segundos, consulta <.localized_link href="/guides/features/runners/android-emulators">Emuladores de Android</.localized_link>..

## Límites de concurrencia {#concurrency-limits}

Cada cuenta tiene límites de concurrencia de vCPU y memoria independientes para macOS y Linux. Antes de que Tuist admita un trabajo, comprueba la <.localized_link href="/guides/features/runners/profiles#machine-shapes">forma de la máquina</.localized_link> del trabajo frente a todos los trabajos que se están ejecutando actualmente en esa plataforma. El trabajo solo comienza cuando tanto su vCPU como su memoria caben dentro de la capacidad restante; de lo contrario, permanece en cola hasta que haya capacidad disponible. El trabajo en una plataforma nunca consume la capacidad de la otra plataforma.

Las cuentas Air tienen límites de concurrencia fijos: dos trabajos estándar de macOS (16 vCPU / 48 GB) y 16 vCPU / 64 GB en Linux. Las cuentas Pro y Enterprise comienzan con seis trabajos estándar de macOS (48 vCPU / 144 GB) y 64 vCPU / 128 GB en Linux, y Tuist añade automáticamente margen adicional en función del uso recurrente y del trabajo en cola reciente que no cabe junto a los runners activos. Mientras el límite sea bajo (hasta doce trabajos estándar de macOS, o 128 vCPU / 512 GB en Linux), puede aumentar hasta una vez por hora, con capacidad para la mayor cantidad de trabajo que tu cuenta haya ejecutado o puesto en cola a la vez en la última hora, más una cuarta parte adicional como margen. Por encima de ese umbral, aumenta como máximo una vez al día y como máximo un 50% cada vez, hasta un techo de seguridad, por lo que un pico repentino no otorga concurrencia ilimitada. Los ajustes automáticos solo aumentan los límites: se conservan las asignaciones existentes y la capacidad mínima contractual. Un límite de cuenta más alto no garantiza máquinas disponibles de inmediato.

La **Concurrencia** sección del panel de Runners muestra el pico de uso de vCPU y memoria admitido para cada hora, con una línea escalonada para el límite conocido al inicio de cada hora. Las barras rojas alcanzaron ese umbral histórico; no demuestran por sí solas que un trabajo esperó. Un aumento durante una hora puede situar su pico por encima de la línea de inicio del intervalo. Los límites actuales se muestran junto a cada gráfico. Los períodos anteriores al inicio del seguimiento del historial no tienen línea de límite en lugar de un valor histórico asumido.

Si los flujos de trabajo siguen en cola en el límite de seguridad, [contáctanos](mailto:contact@tuist.dev) con el identificador de tu cuenta, la plataforma y la carga de trabajo paralela esperada para que podamos revisar la capacidad requerida.

## Acceso interactivo {#interactive-access}

Mientras un trabajo está reclamado o en ejecución, puedes abrir una shell en su runner o ver su pantalla, por ejemplo, para inspeccionar una compilación fallida o un simulador atascado. Ambas opciones necesitan un rol que pueda adjuntarse a los runners; el rol **Viewer** no puede.

Los trabajos que inicia el propio Tuist son más restrictivos, al igual que las ramas protegidas en GitLab. El trabajo de una ejecución de <.localized_link href="/guides/features/workflows">Workflows</.localized_link> o de una compilación remota solo es accesible para la persona que lo inició, por lo que, si lo inició un token o un agente sin intervención humana, no será accesible para nadie más. El trabajo de una ejecución iniciada por un push a la rama por defecto, o uno que haya recibido secretos, solo es accesible para alguien que pueda modificar los secretos de la cuenta. Las personas que pueden modificar los secretos pueden abrir cualquiera de ellos.

| | Panel | CLI | Plataformas |
| --- | --- | --- | --- |
| Shell | **Terminal** pestaña en la página del trabajo | `tuist runner ssh <job>` | macOS y Linux |
| Pantalla | **VNC** pestaña en la página del trabajo | `tuist runner vnc <job>` | macOS |

Ambos comandos aceptan una URL de trabajo de runner de Tuist, una URL de trabajo de GitHub Actions o un ID de trabajo de flujo de trabajo de GitHub Actions:

```bash
tuist runner ssh https://github.com/my-org/my-app/actions/runs/29385019740/job/87256360989
tuist runner vnc 87256360989
```

`tuist runner vnc` sirve la pantalla del trabajo en `127.0.0.1` a través del servidor de Tuist y se mantiene en ejecución hasta que lo detienes con Ctrl-C. Imprime una contraseña de un solo uso para tu visor VNC y, en macOS, abre la pantalla en Screen Sharing. Usa `--no-open` para conectarte con otro visor, como TigerVNC o Remmina en Linux, y `--port` para elegir el puerto local en lugar de uno libre.

El acceso termina cuando finaliza el trabajo. Para mantener una máquina disponible para depurar, añade un paso de espera, como `sleep 1800`, después del paso que quieras inspeccionar.

## Acceso a la red {#network-access}

Los trabajos pueden abrir conexiones salientes a internet pública. Los rangos de direcciones privadas (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) están bloqueados y los runners no aceptan conexiones entrantes.

| Plataforma | Puertos de salida |
| --- | --- |
| Linux | TCP 22 (SSH), 80 (HTTP) y 443 (HTTPS), además de DNS |
| macOS | Todos los puertos |

SSH cubre las dependencias `git@`, los submódulos SSH, las claves de despliegue y los despliegues mediante `ssh` o `scp`. Si un flujo de trabajo de Linux necesita otro puerto de salida, [contáctanos](mailto:contact@tuist.dev).

<.home_cards>
  <.home_card
    title="GitHub Actions"
    details="Connect GitHub, point runs-on at a Tuist profile, and run your first job on the fleet."
    link="/guides/features/runners/ci-providers/github-actions"
/>
  <.home_card
    title="Buildkite"
    details="Connect your cluster, name a queue after a Tuist profile, and target it from a step."
    link="/guides/features/runners/ci-providers/buildkite"
/>
  <.home_card
    title="GitLab CI"
    details="Connect GitLab once and choose each job’s machine with pipeline tags."
    link="/guides/features/runners/ci-providers/gitlab-ci"
/>
  <.home_card
    title="Bitrise"
    details="Connect your workspace and run builds of your self-hosted runner pools on Tuist profiles."
    link="/guides/features/runners/ci-providers/bitrise"
/>
  <.home_card
    title="API"
    details="Run jobs from your own git forge or orchestrator with one request and follow them with webhooks."
    link="/guides/features/runners/ci-providers/api"
/>
  <.home_card
    title="Profiles"
    details="Choose a platform, size, and Xcode version with named machine profiles you reference from your jobs."
    link="/guides/features/runners/profiles"
/>
  <.home_card
    title="Images"
    details="See what's preinstalled on macOS and Linux runners: Xcode, simulators, the Metal toolchain, Docker, the Android SDK and more."
    link="/guides/features/runners/images"
/>
  <.home_card
    title="Cache volumes"
    details="Keep the Xcode, module and Gradle caches and any other directory between jobs, with a private writable copy for each run."
    link="/guides/features/runners/cache-volumes"
/>
</.home_cards>

## Acciones de grafos de Struo {#struo-graph-actions}

<a id="once-graph-actions"></a>

Struo puede ejecutar acciones de comandos de grafos elegibles en los workers de Linux de Tuist cuando la cuenta tiene habilitada la ejecución remota y el servidor anuncia capacidades de worker compatibles. Esta es una ejecución a nivel de acción, independiente de los trabajos del proveedor de CI mencionados anteriormente. Consulta la <.localized_link href="/guides/features/runners/struo">ejecución remota de Struo</.localized_link> para ver la configuración, los requisitos de imagen y las comprobaciones de compatibilidad.

## Por qué los Tuist Runners {#why-tuist-runners}

La mayoría de los proveedores de runners de CI aceleran los trabajos ofreciéndote máquinas más potentes y una caché persistente, normalmente un volumen compartido montado de nuevo en tus ejecuciones de CI. Eso ayuda, pero un volumen es solo un disco: conserva lo que las ejecuciones de CI anteriores hayan dejado en él. No está replicado para mantener solo los artefactos más recientes cerca de donde se ejecutan las compilaciones, y nunca llega a los otros lugares donde se compila tu código.

Las compilaciones ya no ocurren en un solo lugar. El mismo código se compila en los portátiles de los desarrolladores, en los entornos de CI y, cada vez más, mediante agentes de programación y otros entornos automatizados. Los Tuist Runners son diferentes porque comparten la misma <.localized_link href="/guides/features/cache">caché</.localized_link> desde la que todos esos entornos ya leen y en la que escriben, independientemente del sistema de compilación que uses. Los artefactos que un compañero calentó en su portátil, que produjo un agente o que dejó atrás una compilación anterior son un acierto de caché en el runner, y viceversa. No hay una caché de CI separada que calentar, y la aceleración no se limita a la CI.

Además, la caché está alojada junto al runner en la misma red privada, por lo que las lecturas y escrituras de caché se mantienen internas y cerca del cómputo en lugar de cruzar internet pública.

En resumen:

- **Compartida en todos los entornos** El runner lee y escribe en la misma caché que tus máquinas de desarrollo, la CI y los agentes de programación, por lo que el trabajo realizado en cualquier lugar calienta la caché en todas partes.
- **Alojada junto al cómputo** El tráfico de caché se mantiene en la red interna junto al runner, no a través de una entrada pública.
- **Los snapshots utilizan el almacenamiento de los runners.** Las imágenes de <.localized_link href="/guides/features/snapshots">Snapshot</.localized_link> se suben y descargan desde el almacenamiento propio de los runners.
- **Un solo sistema, no un añadido** La caché, los <.localized_link href="/guides/features/selective-testing">tests selectivos</.localized_link>, la <.localized_link href="/guides/features/test-sharding">fragmentación de tests</.localized_link> y los <.localized_link href="/guides/features/build-insights">análisis de compilaciones</.localized_link> se ejecutan sobre el mismo proyecto y cuenta, por lo que el runner no es un silo separado de datos de compilación.
