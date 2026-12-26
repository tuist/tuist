---
{
  "title": "Amp",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta los orbs de tu workspace de Amp en Tuist Sandboxes, en Linux o macOS, o dale a cualquier hilo de Amp un Mac para compilaciones de Xcode con el plugin Tuist Mac."
}
---
# Amp {#amp}

[Amp](https://ampcode.com) ejecuta las herramientas de cada hilo en un [orb](https://ampcode.com/docs/orbs), una máquina con el repositorio del hilo clonado. Tuist puede ser el [proveedor de orbs autoalojado](https://ampcode.com/docs/orbs/self-hosted): cada hilo que lo seleccione se ejecutará en su propio <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist, en Linux o macOS. No tienes que ejecutar ni alojar nada por tu cuenta.

Para mantener tus hilos en sus orbs actuales y solo compilar, probar y ejecutar código de plataformas de Apple en un Mac, usa el [plugin Tuist Mac](#remote-mac) en su lugar.

## Conectar Amp {#connect}

Debes ser administrador tanto del workspace de Amp como de la cuenta de Tuist.

1. En Amp, abre la **Ajustes → Orbs**, haz clic en **Añadir proveedor de orbs**, y nómbralo, por ejemplo `tuist`. Los miembros eligen el proveedor por este nombre. Copia el token `aop_live_…`; Amp lo muestra solo una vez.
2. En el diálogo de **Editar** del proveedor en Amp, añade los **tipos de orb** que quieras ofrecer y elige el predeterminado. Los tipos de Linux coinciden con la memoria de [los orbs propios de Amp](https://ampcode.com/docs/orbs/sizes-and-costs). A cada uno se le garantiza un cuarto de vCPU por GiB de memoria y puede llegar a 16 vCPU cuando su máquina tiene núcleos inactivos (consulta <.localized_link href="/guides/features/sandboxes#guaranteed-cpu">CPU garantizada</.localized_link>):

   | Tipo | Forma |
   | --- | --- |
   | `linux` | Linux, 8 GiB RAM, 2 vCPU garantizadas |
   | `linux-tiny` | Linux, 2 GiB RAM, 0,5 vCPU garantizadas |
   | `linux-small` | Linux, 4 GiB RAM, 1 vCPU garantizada |
   | `linux-medium` | Igual que `linux` |
   | `linux-large` | Linux, 16 GiB RAM, 4 vCPU garantizadas |
   | `linux-xxlarge` | Linux, 32 GiB RAM, 8 vCPU garantizadas |
   | `linux-3xlarge` | Linux, 44 GiB de RAM, 11 vCPU garantizadas |
   | `macos` | macOS con el Xcode predeterminado, 8 vCPU, 8 GiB de RAM |
   | `macos-xcode-<version>` | macOS con ese [Xcode](#xcode), 8 vCPU, 8 GiB de RAM |

   Los tipos de Linux tienen un espacio de trabajo de 10 GB, los de macOS de 30 GB.

3. En Tuist, abre **Sandboxes** en el panel de tu cuenta, haz clic en **Conectar** en la tarjeta de Amp y pega el token.

La tarjeta muestra **Conectado** una vez que Tuist está sirviendo el proveedor. Una cuenta de Tuist sirve a un proveedor. Cualquier persona que pueda usar el proveedor en Amp ejecuta orbs en la cuenta de Tuist conectada, y los cargos se aplican a esta. Para detenerlo, haz clic en **Desconectar** en la tarjeta, o desactiva el proveedor en Amp.

## Inicia un thread {#start-a-thread}

En el compositor de nuevos threads de Amp, haz clic en **Orb**, elige el proveedor de Tuist en **Self-Hosted**, y elige un tipo, como `linux-small` para un repositorio que necesita menos que `linux`, o `linux-large` para uno que necesita más. Desde la CLI de Amp:

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos
```

Un thread mantiene su tipo de orb de por vida. Sin un tipo, obtiene el predeterminado del proveedor. Para usar un tipo para cada nuevo thread, elige el proveedor y su tipo en **Orb predeterminado** en **Ajustes → Orbs**.

### Elige un Xcode {#xcode}

`macos` ejecuta el <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> predeterminado. Para usar otro, añade un tipo de orb con su nombre, reemplazando los puntos por guiones: `macos-xcode-26-1-1` ejecuta Xcode 26.1.1, `macos-xcode-27-0` Xcode 27.0. Añade uno por cada Xcode que fijen tus repositorios y elígelo por thread como cualquier otro tipo:

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos-xcode-26-1-1
```

Un tipo para un Xcode que Tuist no ofrece falla al iniciar un nuevo orb. Un orb que Tuist ya inició en él sigue reanudándose después de que Tuist deje de ofrecer ese Xcode.

Amp clona el repositorio, ejecuta tu script `.agents/setup` y configura las credenciales de Git, como hace para cada orb. Cada orb también puede leer la <.localized_link href="/guides/features/cache">caché</.localized_link> de Tuist de tu cuenta..

## Pausa y retención {#retention}

Cuando un thread queda inactivo, Amp pausa su orb. El siguiente mensaje lo reanuda con sus archivos intactos.

- **Linux:** Los procesos en ejecución sobreviven a una pausa. Un orb que ha estado en pausa durante mucho tiempo se transfiere al almacenamiento en archivo y se restaura con el siguiente mensaje, por lo general conservando su memoria y los procesos en ejecución. El proceso de restauración descarga primero la memoria almacenada, por lo que puede tardar decenas de segundos. Los orbs de Linux conservan sus archivos hasta que Amp elimina el orb del hilo.
- **macOS:** Un orb pausado o en estado de error durante 7 días se elimina. El siguiente mensaje del thread inicia un orb nuevo y Amp ejecuta `.agents/setup` de nuevo. El primer orb de macOS en una máquina instala la CLI de Amp, por lo que puede tardar hasta dos minutos en iniciarse.

Un orb que permanece inactivo sin que Amp lo pause, por ejemplo porque nunca llegó una pausa, se pausa después de diez minutos con un uso de CPU casi nulo.

## Usa un sidecar de Mac desde cualquier hilo de Amp {#remote-mac}

El plugin de Tuist para Mac proporciona a un thread de Amp un sandbox de macOS con Xcode, los simuladores de iOS y Homebrew, mientras el thread sigue ejecutándose donde esté, por ejemplo, en uno de los orbs de Linux de Amp. Pídele el trabajo a Amp y iniciará un Mac cuando lo necesite:

> Añade un interruptor de modo oscuro a la pantalla de ajustes, ejecuta la app en el Simulador de iOS y muéstrame una captura de pantalla.

Amp sigue editando el código donde se ejecuta. Antes de cada comando en el Mac, el plugin ejecuta `tuist sandbox sync`, que copia los archivos que Git no ignora, estén o no en el commit, y después solo los que han cambiado. Los productos de compilación y otros archivos ignorados que crea el Mac se quedan allí, para que las compilaciones sigan siendo incrementales. El plugin añade estas herramientas y una habilidad `remote-mac` que le dice a Amp cuándo y cómo usarlas:

| Herramienta | Qué hace |
| --- | --- |
| `tuist_mac_start` | Crea el Mac del hilo, o lo reutiliza, y sincroniza |
| `tuist_mac_shell` | Sincroniza y luego ejecuta un comando en el Mac |
| `tuist_mac_screenshot` | Muestra el simulador o la pantalla en el hilo |
| `tuist_mac_download` | Copia un archivo de vuelta, como un `.app` compilado |
| `tuist_mac_stop` | Elimina el Mac del hilo |

El Mac tiene el CLI de Tuist y ejecuta la propia versión del proyecto cuando se fija una a través de mise; `tuist_mac_shell` pone los shims de mise al principio del `PATH`. Cada comando en el Mac <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">inicia sesión en la caché de tu cuenta</.localized_link> por sí mismo con Tuist 4.218.0 o posterior; con 4.215.0 a 4.217.x, Amp ejecuta `tuist auth login` primero.

Cada hilo utiliza un Mac. Amp indica a `tuist_mac_start` la versión de <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> que fija el repositorio, por ejemplo en `.xcode-version`, o puedes solicitar una concreta ("use Xcode 26.1.1"); si no se especifica ninguna, el Mac ejecuta la versión de Xcode y macOS que el repositorio <.localized_link href="/guides/features/sandboxes#repository-toolchain">fija en su `tuist.toml`</.localized_link>, o la predeterminada en caso contrario. El Mac conserva su versión de Xcode, por lo que cambiarla implica detenerlo e iniciar otro. Tuist lo pausa cuando está inactivo y el siguiente comando lo reanuda. Amp lo elimina cuando la tarea finaliza; un Mac abandonado se elimina tras 30 días en pausa. Los Mac cuentan para tu cuenta de Tuist como cualquier otro sandbox.

### Configuración {#remote-mac-setup}

1. **Instala el plugin.** Es un solo archivo, [`tuist-mac.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-mac.ts). Para que esté disponible para todos en tu workspace de Amp, un administrador del workspace le pide a Amp en un hilo:

   > Añade https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-mac.ts a los plugins de nuestro workspace.

   Amp hace commit en el [repositorio de plugins](https://ampcode.com/docs/customize/global-plugins-and-skills) del workspace y pregunta antes de hacer push. Pide "my personal plugins" en su lugar para instalarlo solo para ti, o guarda el archivo como `.amp/plugins/tuist-mac.ts` en un repositorio para usarlo solo allí. El plugin es una copia: para actualizarlo, pide a Amp que lo reemplace con la última versión de la misma URL.
2. **Instala el CLI de Tuist** donde se ejecuta Amp. En los orbs, añádelo al [`.agents/setup`](https://ampcode.com/docs/orbs/customizing) script del repositorio, por ejemplo `mise use -g tuist@latest`, o `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. **Permite que el CLI use los sandboxes de tu cuenta.** En los orbs, conecta tu workspace de Amp a tu cuenta de Tuist como se describe en <.localized_link href="/guides/server/authentication#amp-orbs">Amp orbs</.localized_link>. Los orbs inician sesión por sí mismos, con acceso a los sandboxes. En otros entornos, como el CLI de Amp en una máquina Linux, ejecuta `tuist auth login` como miembro de la cuenta, o establece `TUIST_MAC_TOKEN` con un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write`, más `ci` para que el Mac use la caché. El plugin pasa `TUIST_MAC_TOKEN` al CLI en lugar de `TUIST_TOKEN`, así que configúralo también cuando tus orbs ya tengan un `TUIST_TOKEN` sin ese scope.
4. **Indica qué cuenta usar**, si el repositorio no tiene un `tuist.toml` con `project = "<account>/<project>"`. En Linux, el CLI no puede leer la cuenta desde `Tuist.swift`. Establece `TUIST_MAC_ACCOUNT` con el identificador de tu cuenta en las variables de entorno de tu proyecto de Amp. Sin esto, Amp pasa la cuenta del `fullHandle` de `Tuist.swift` a `tuist_mac_start`.

El CLI solo llega al Mac a través de `tuist.dev`, por lo que un entorno que restrinja el acceso a la red debe permitir solo ese dominio. Para usar un CLI que no está en el `PATH`, establece `TUIST_MAC_CLI` con su ruta.

Los agentes que no admiten plugins de Amp, como Claude Code o Cursor, pueden hacer lo mismo a través del servidor MCP de Tuist y la CLI, como se describe en <.localized_link href="/guides/features/sandboxes#coding-agents">Sidecar de Mac para agentes de programación</.localized_link>.

### Usa los Mac de Tuist en lugar de los macOS Satellites de Amp {#remote-mac-satellites}

Amp también tiene sus propios Macs en la nube, [macOS Satellites](https://ampcode.com/docs/orbs/mac), en beta para los workspaces que se unieron a su lista de espera. Cuando un hilo puede iniciar ambos, las instrucciones integradas de Amp envían el trabajo de macOS a sus satellites, por lo que rara vez elige el plugin. Para que los hilos usen los Mac de Tuist, haz una de estas cosas:

- **Desactiva los macOS Satellites para ti.** Cada miembro los desactiva en **Mac Satellites** en [Ajustes → Funciones experimentales](https://ampcode.com/settings/experimental-features).
- **Desactívalos para el workspace.** Cuando los orbs de tu workspace [se ejecutan en Tuist](#connect), un administrador del workspace puede configurar **Dónde se ejecutan los Orbs** a **Solo autoalojado** en la configuración del espacio de trabajo de Amp, debajo de **Orbs**. Los agentes no podrán iniciar satélites alojados en Amp, pero los miembros tampoco podrán usar los orbs integrados de Amp, así que hazlo solo cuando todos tus hilos se ejecuten en tus propios proveedores de orbs.
- **Solicita Tuist Macs** Añade "Usa las herramientas `tuist_mac_*` para trabajo en macOS, no los satélites de macOS" al prompt, o a la guía de agentes de tu espacio de trabajo en la configuración del espacio de trabajo de Amp para que todos los hilos la sigan.
