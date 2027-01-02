---
{
  "title": "T3 Code",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Ejecuta T3 Code en los sandboxes de Linux y macOS de Tuist, que aparecen en T3 Code como Tuist Linux y Tuist macOS."
}
---
# T3 Code {#t3-code}

Ejecutar [T3 Code](https://t3.codes) en los <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link> de Tuist, para que tus agentes y sus hilos se ejecuten en máquinas que tú gestionas en lugar de en tu equipo. En T3 Code aparecen como **Tuist Linux** y **Tuist macOS**, junto a tu propia computadora, y eliges uno al iniciar un hilo. El sandbox de Linux es <.localized_link href="/guides/features/sandboxes#persistent">persistente</.localized_link>: se suspende cuando no hay ninguna ventana de T3 Code conectada y se reactiva cuando vuelves a abrir T3 Code. El Mac es para el trabajo que requiere Xcode.

## Requisitos {#requirements}

- Node.js 22.19 o posterior en tu computadora.
- La app de escritorio de T3 Code, o cualquier navegador.
- Una cuenta de Tuist con sandboxes. Inicia sesión con `tuist auth login`, o establece `TUIST_TOKEN` como un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el alcance `account:sandboxes:write`.

## Añadir sandboxes a la app de escritorio {#ssh}

La app de escritorio se conecta a otras máquinas por SSH, y los sandboxes de Tuist funcionan como esas máquinas. Ejecuta esto una vez:

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

Crea un sandbox persistente de Linux llamado `t3-code-<your handle>` y un Mac llamado `t3-code-<your handle>-macos`, añade los hosts `tuist-linux` y `tuist-macos` a tu `~/.ssh/config`, y se conecta a cada uno para comprobar que funciona. La primera vez, `ssh` te pide que aceptes la clave del host y muestra un enlace para añadir tu clave SSH si aún no está en tu perfil de Tuist; <.localized_link href="/guides/features/sandboxes#ssh">Conectar con SSH</.localized_link> tiene la huella digital para comparar.

Luego, en T3 Code, abre **Configuración > Entornos**, elige **Añadir entorno > SSH** y elige `tuist-linux` o `tuist-macos`. T3 Code instala e inicia su servidor en el sandbox y se conecta a él a través de la conexión SSH, por lo que nada es público y no hay enlace de emparejamiento.

- **El sandbox permanece activo mientras T3 Code está conectado**, y pagas por él. Después de desconectarte, se pausa cuando está inactivo.
- **T3 Code lo reactiva al conectarse**, tanto en Linux como en macOS. Un Mac que ha estado suspendido durante un tiempo puede tardar unos minutos en restaurarse.
- **Salir de T3 Code detiene su servidor en el sandbox**, y los agentes que se ejecutan allí con él. Los hilos y los archivos permanecen. Para mantener los agentes trabajando después de salir, abre T3 Code con un enlace en su lugar, como se indica abajo.

`--platform`, `--name`, `--retention-days` y `--account` funcionan igual que para `open`. Un sandbox con otro nombre obtiene un host como `tuist-linux-my-app`.

## Abrir T3 Code con un enlace {#open}

Para usarlo en un navegador, un teléfono o agentes que sigan trabajando después de salir de T3 Code, ejecuta el servidor en el sandbox y emparéjalo con él:

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

La primera vez, esto crea un sandbox persistente de Linux llamado `t3-code-<your handle>` y un Mac llamado `t3-code-<your handle>-macos`, instala T3 Code en ambos e inicia sus servidores, lo que tarda alrededor de medio minuto. Después, abre la app de T3 Code emparejada con cada uno. También imprime enlaces para emparejar un navegador en su lugar. Cada enlace de emparejamiento funciona una sola vez. `--platform linux`, el valor por defecto, o `--platform macos` abre solo uno.

Ejecútalo de nuevo en otro dispositivo, o después de eliminar una vinculación, para vincularlo nuevamente. Reutiliza los mismos sandboxes y servidores, y toma un par de segundos.

Si perteneces a más de una cuenta de Tuist, añade `--account <handle>` o establece `TUIST_ACCOUNT_HANDLE`. Otras opciones:

- `--name <name>` usa otro sandbox, como uno por proyecto. Con `--platform all`, el Mac recibe el nombre con `-macos` añadido. Las versiones hasta la 0.4.1 nombraban los sandboxes como `t3-code` y `t3-code-macos`; pasa ese nombre para seguir usándolos o elimina uno que hayas creado.
- `--retention-days <days>` elimina el sandbox de Linux una vez que ha estado suspendido esa cantidad de días sin reactivarse.
- `--restart` reinicia un servidor de T3 Code en ejecución, por ejemplo, para proporcionarle nuevas credenciales de agente. Los clientes vinculados permanecen vinculados.
- `--no-open` solo imprime los enlaces, y `--json` los imprime como JSON.

## Inicia sesión en tus agentes {#agents}

Un nuevo sandbox no tiene ningún agente autenticado, por lo que T3 Code te pide que configures uno. Elige **Configurar** junto a Claude, Codex u otro agente en la configuración de T3 Code, e inicia sesión desde allí; funciona en un sandbox igual que en tu equipo.

Para omitir esto para Claude con `open`, establece `ANTHROPIC_API_KEY`, o el `CLAUDE_CODE_OAUTH_TOKEN` que `claude setup-token` imprime para una suscripción de Claude, antes de ejecutar `open`. Tuist se lo pasa al servidor de T3 Code que inicia y no lo almacena, pero [otros miembros de tu organización pueden leerlo en el sandbox](#security) por defecto. Añade `--restart` para pasárselo a un servidor que ya esté en ejecución. T3 Code ejecuta su propia copia de Codex, que ignora `OPENAI_API_KEY`, así que inicia sesión en Codex desde T3 Code.

## Suspensión y reactivación con un enlace {#sleep}

En Linux:

- **Cerrar T3 Code permite que el sandbox se suspenda.** Mientras cualquier ventana de T3 Code esté conectada, el sandbox permanece activo y pagas por él. Una vez que se cierran todas las ventanas, se pausa y, después de unas horas, su memoria y archivos se mueven al almacenamiento.
- **Abrir T3 Code lo reactiva.** Un sandbox pausado responde en menos de un segundo; uno en almacenamiento, en unos 15 segundos. El servidor de T3 Code sigue ejecutándose en ambos casos, con sus hilos y agentes donde los dejaste.
- **Se ejecuta durante un máximo de 24 horas seguidas.** Después de 24 horas sin una pausa, el sandbox se pausa incluso con T3 Code abierto, y la siguiente solicitud lo reactiva.

En macOS:

- **El Mac ejecuta T3 Code durante 6 horas** desde que `open` inicia su servidor, y pagas por ello todo ese tiempo, ya sea que T3 Code esté abierto o no.
- **Luego se suspende junto con sus archivos.** Sus repositorios y los hilos de T3 Code se conservan durante 30 días; los Mac comparten sus hosts con CI, por lo que sus procesos en ejecución no se conservan.
- **Ejecuta `open --platform macos` para reactivarlo.** Eso toma alrededor de uno o dos minutos e inicia el servidor de T3 Code de nuevo. T3 Code permanece vinculado, por lo que la app se reconecta sin necesidad de un nuevo enlace. Hasta entonces, T3 Code muestra Tuist macOS como sin conexión: abrir T3 Code no reactiva un Mac.

## Seguridad {#security}

**Por defecto, cualquier miembro de tu organización que pueda usar sus sandboxes puede ejecutar comandos en el tuyo**, y por lo tanto leer lo que hay en él: las credenciales de Claude que `open` pasa al servidor, las que usas para iniciar sesión desde T3 Code, tus repositorios y tus hilos. También pueden cambiar lo que se ejecuta allí. Antes de poner credenciales personales en un sandbox, pide a un administrador de la organización que active <.localized_link href="/guides/features/sandboxes#creator-only">Limitar el acceso al sandbox a su creador</.localized_link>, o usa tu cuenta personal. Si ya usaste uno en una organización sin esa configuración, trata las credenciales como compartidas y reemplázalas.

`open` y `ssh` utilizan únicamente los sandboxes que has creado y rechazan cualquier sandbox con el mismo nombre creado por otra persona. Un sandbox creado con un token de cuenta se considera creado por cualquiera que posea ese token, así que inicia sesión con `tuist auth login` en lugar de compartir uno. Antes de iniciar un servidor, `open` instala una copia nueva de T3 Code, verificada mediante las sumas de comprobación de la versión.

Por [SSH](#ssh), solo se conectan los miembros que pueden alcanzar el sandbox, y T3 Code no tiene URL.

Con `open`, la URL de T3 Code de cada sandbox es pública, porque la app de T3 Code no puede iniciar sesión en Tuist, y acepta peticiones de otros orígenes, porque la app de T3 Code se conecta desde su propia ventana. Cualquiera con la URL de Linux puede reactivar el sandbox, por el que pagas, pero T3 Code solo deja entrar a clientes emparejados con un enlace de un solo uso. Mantén los enlaces de emparejamiento en privado y elimina los emparejamientos que ya no uses en la configuración de T3 Code. T3 Code muestra la dirección de cada cliente emparejado como `127.0.0.1`, porque Tuist se conecta a él desde dentro del sandbox.

## Eliminar el sandbox {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

Esto elimina los sandboxes, con los hilos de T3 Code y todo lo que hayas clonado en ellos, y sus hosts en `~/.ssh/config`. `--platform` y `--name` los seleccionan igual que para `open`.
