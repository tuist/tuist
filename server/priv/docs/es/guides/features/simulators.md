---
{
  "title": "Simuladores en la nube",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Inicia simuladores de iOS y emuladores de Android en las máquinas de Tuist, contrólalos desde el panel, la CLI, la API o un agente a través de MCP, e instala tus Previews en ellos."
}
---
# Simuladores en la nube {#cloud-simulators}

Un simulador en la nube es un simulador de iOS o un emulador de Android que se ejecuta en las máquinas de Tuist en lugar de en las tuyas. Solicitas un dispositivo, Tuist lo inicia y tú o un agente de programación lo controlas desde cualquier lugar: toca, escribe y desliza, lee su árbol de accesibilidad, haz capturas de pantalla, graba la pantalla, lee los logs de la app o míralo en directo en el navegador.

No creas ni gestionas la máquina donde se ejecuta. Tuist aloja hasta cuatro simuladores de iOS de tu cuenta en un mismo Mac, asigna una máquina Linux independiente a cada emulador de Android y los elimina cuando terminas. Pagas por cada simulador por minuto.

Los simuladores en la nube ejecutan tu app como una <.localized_link href="/guides/features/previews">Preview</.localized_link> o como una app que has compilado tú mismo. Úsalos para probar la build de un pull request sin necesidad de un Mac, para que un agente compruebe sus propios cambios o para mostrarle un bug a un compañero.

## Crear un simulador {#create}

Cualquier miembro de la cuenta puede crear simuladores. Los viewers pueden verlos, pero no crearlos ni usarlos.

| | Simulador de iOS | Emulador de Android |
| --- | --- | --- |
| Se ejecuta en | Un Mac, hasta 4 por Mac | Su propia máquina Linux |
| Dispositivos | iPhones y iPads | `pixel_7` |
| Dispositivo por defecto | `iPhone 18 Pro` | `pixel_7` |
| SO | iOS 27.3 (por defecto), 27.2, 27.0 | Android 14 (API 34) |
| Tiempo de preparación | Hasta aproximadamente un minuto | Aproximadamente 25 segundos |

Tuist mantiene algunos dispositivos por defecto (`iPhone 18 Pro` y `pixel_7`) iniciados con antelación, por lo que al crear uno se suele usar uno de ellos y la respuesta tarda aproximadamente un segundo. Un nuevo simulador de iOS en un Mac que tu cuenta ya tiene en ejecución tarda unos segundos. Cuando los hosts están ocupados, la creación puede tardar varios minutos.

### Desde el panel {#create-dashboard}

Abre **Simuladores** en la barra lateral de tu cuenta y haz clic en **Crear simulador**. Elige la plataforma, el dispositivo y, para iOS, el runtime, y luego haz clic en **Crear**. Se abre la página del simulador y muestra el dispositivo en cuanto se inicia.

Para ejecutar una Preview, ábrela y haz clic en **Ejecutar**, y luego **En el navegador**. Tuist usa el simulador más reciente de esa plataforma que hayas creado y que siga en ejecución, o crea uno nuevo, y luego instala y lanza la Preview en él.

### Desde la CLI {#create-cli}

Los comandos de `tuist simulator` necesitan Tuist 4.221 o posterior. Inicia sesión y luego crea un simulador:

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

El comando imprime el ID del simulador una vez que está listo. Pasa `--platform android` para un emulador de Android, `--device` para otro dispositivo, como `--device "iPad Air 11-inch (M4)"`, y `--runtime "iOS 27.2"` para otro runtime de iOS. `--preview <id-or-link>` instala y lanza una Preview en cuanto se inicia el simulador, y `--open` lo muestra en una ventana en tu Mac.

Todos los demás comandos toman el ID del simulador como primer argumento. Configura `TUIST_SIMULATOR_ID` para omitirlo:

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### Desde la API {#create-api}

Crea un simulador con `POST /api/accounts/{account_handle}/sandboxes/simulators`, usando un token de cuenta con acceso de escritura al sandbox. El cuerpo acepta `platform` (`ios` o `android`), `device`, `runtime` (solo iOS) y `wait_seconds`. Los otros endpoints del simulador están en `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}`; la [referencia de la API](https://tuist.dev/api/docs) los lista en **Simuladores de sandbox**.

Sin `wait_seconds`, la petición espera hasta que el simulador esté listo, lo que puede tardar minutos si los hosts están ocupados. Con él, si el simulador no está listo para entonces, se responde con el estado `creating` y sigue arrancando. Lista los simuladores con `GET .../sandboxes/simulators` hasta que esté `ready`, o `failed` con un `error_code` y `error_message`.

### Desde un agente a través de MCP {#create-mcp}

Los agentes conectados al <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP de Tuist</.localized_link> crean un simulador con `create_simulator` y obtienen su `sandbox_id`, `session` y `device_id`. Lo controlan con las herramientas de dispositivo del sandbox, como `send_sandbox_device_input`, `get_sandbox_device_ui` y `get_sandbox_screenshot`, pasando esos tres valores. `list_simulators` y `delete_simulator` los listan y eliminan.

## Instala tu app {#install}

Un simulador ejecuta una app desde una de estas dos fuentes:

- **Una Preview** de uno de los proyectos de la cuenta que puedas leer. Un simulador de iOS instala su build de simulador, compilado con `-sdk iphonesimulator`, y un emulador de Android su APK. Consulta <.localized_link href="/guides/features/previews">Previews</.localized_link> para compartir una.
- **Una app en tu máquina**: un `.app` de simulador (o un `.zip` que contenga uno) o un `.apk`. La CLI lo sube, por lo que Tuist nunca lee una ruta en tu máquina.

Para instalar una:

- **Dashboard**: haz clic en **Lanzar preview** en la página del simulador, luego elige el proyecto y la Preview.
- **CLI**: `tuist simulator install --preview <id-or-link> --launch`, o `tuist simulator install MyApp.app --launch`.
- **API**: `POST .../simulators/{simulator_id}/install` con `preview_id`, o con el `upload_id` de un `POST .../simulators/{simulator_id}/uploads` al que subiste la app comprimida. `launch: true` la ejecuta.
- **MCP**: `install_simulator_app` con `preview_id` y `launch: true`.

La instalación devuelve el identificador de bundle de la app, que `tuist simulator launch --app-id` y la herramienta `launch_sandbox_app` usan para volver a ejecutarla.

## Controla un simulador {#drive}

La CLI, la API y MCP ofrecen las mismas acciones. Una entrada puede encontrar un elemento por su identificador o etiqueta de accesibilidad, por lo que un agente no necesita calcular las coordenadas a partir de una captura de pantalla, y puede esperar hasta que la pantalla deje de cambiar y responder qué hay en ella.

| Tarea | CLI (`tuist simulator …`) |
| --- | --- |
| Lee la pantalla como un árbol de accesibilidad | `describe-ui`, o `describe-ui --short` para solo lo que requiere acción |
| Toca un elemento o un punto | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| Reemplaza el texto de un campo de texto | `fill "jane@example.com" --label Email` |
| Escribe en el campo enfocado | `type "hello"` |
| Desliza, pellizca o rota | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| Pulsa una tecla o un botón físico | `key 40` (Intro), `button home` |
| Abre una página web o un enlace profundo | `open-url myapp://settings` |
| Toma una captura de pantalla | `screenshot -o screen.png` |
| Graba la pantalla | `record start`, luego `record stop -o demo.mp4`; las grabaciones se detienen después de 5 minutos |
| Lee el log y los cierres inesperados de la app | `logs --app-id com.example.app`, `crashes` |
| Configura la ubicación, envía una notificación push | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| Cambia la apariencia, la barra de estado, el portapapeles y los permisos | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| Lista las apps instaladas | `apps` |

Añade `--then-describe-ui` a cualquier entrada para esperar a que la pantalla se estabilice e imprimirla, en lugar de hacer una pausa y llamar a `describe-ui`. Ejecuta `tuist simulator --help` para ver todos los comandos y opciones. La <.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">lista de herramientas MCP</.localized_link> tiene las herramientas correspondientes.

## Observa un simulador en directo {#view}

Cada simulador tiene una página en el dashboard, en **Simuladores** en la barra lateral de tu cuenta. Transmite el dispositivo en el navegador y lo usas con tu ratón y teclado. Junto al dispositivo, la **Actividad** línea de tiempo muestra qué agentes y personas interactuaron con él, quién lo hizo y cuándo. La página también ofrece **Lanzar preview**, en directo de la app **Logs**, a pantalla completa, y **Eliminar simulador**.

- **CLI**: `tuist simulator open` muestra el simulador en una ventana en tu Mac. Los clics son toques, Option añade un segundo dedo y Cmd+V pega el portapapeles de tu Mac.
- **API y MCP**: `POST .../simulators/{simulator_id}/view` y `open_simulator_view` devuelven una URL de WebSocket que transmite la pantalla para tu propio programa, y `dashboard_url`, la página del simulador. Un agente puede pasar ese enlace a una persona que haya iniciado sesión en Tuist.

Observar un simulador cuenta como usarlo, por lo que no se elimina mientras alguien lo observa. Una vista se detiene 5 minutos después de que el último espectador se marche.

## Cuánto tiempo vive un simulador {#lifetime}

- **Un simulador se elimina después de 10 minutos sin uso.** Cualquier acción sobre él, como una instalación o que alguien lo supervise, cuenta como uso. Elimínalo cuando termines para dejar de pagar por él.
- **El Mac de un simulador de iOS vive como máximo un día.** Cuando termina ese día, el Mac y todos los simuladores que contiene se eliminan, incluso los que están en uso. El Mac también se elimina con el último simulador que contenga, y tu próximo simulador de iOS obtendrá uno nuevo.
- **Un emulador de Android se detiene 6 horas después de arrancar.** Un emulador en caliente puede haber arrancado hasta una hora antes de que lo obtengas, así que calcula al menos 5 horas. Crea uno nuevo después de ese tiempo.
- **Una creación fallida se mantiene durante 5 minutos** con su `error_code` y `error_message`, y luego se elimina. Un simulador que sigue arrancando después de 5 minutos falla.

Las apps de un simulador y sus datos solo viven en ese simulador. No se conserva nada una vez que se elimina.

## Límites {#limits}

- **Una cuenta gratuita puede ejecutar hasta 4 simuladores de iOS a la vez, y una cuenta Pro o Enterprise hasta 8.** Un simulador cuenta desde su creación hasta que se elimina, incluyendo el arranque. Si se intenta crear uno más allá del límite, la creación falla inmediatamente con el estado HTTP 429 y el código `simulator_limit`. Reintentar no sirve de ayuda: elimina un simulador que ya no necesites o espera a que se elimine uno sin usar, y luego créalo de nuevo. Para aumentar el límite, actualiza tu plan o escribe a contact@tuist.dev.
- **Los simuladores de iOS tienen su propio límite.** Sus Mac no cuentan para el límite de sandbox de macOS de tu cuenta. Cada emulador de Android se ejecuta en su propia máquina Linux, lo que cuenta para los límites de sandbox de Linux de tu cuenta, por lo que, al alcanzar el límite, la creación de un emulador de Android obtiene un error `account_limit` o `member_limit`. Consulta los <.localized_link href="/guides/features/sandboxes#member-limit">límites de sandbox</.localized_link>.
- **Los hosts de simuladores de Tuist son compartidos por todas las cuentas.** Cuando no hay espacio para la nueva máquina Mac o Linux que necesita una creación, esta falla con el estado HTTP 503 y el código `fleet_busy`. No reintentes en bucle: vuelve a intentarlo en unos minutos. Un simulador de iOS que cabe en una de las Mac de tu cuenta, incluso si aún está arrancando, no necesita una Mac nueva, por lo que no se rechaza de esta forma.
- **<.localized_link href="/guides/features/sandboxes#creator-only">Limitar el acceso al sandbox a su creador</.localized_link> también se aplica a los simuladores.** Mientras esté activa, solo quien haya creado un simulador puede usarlo, instalar en él o inspeccionarlo.

## Lo que los emuladores de Android aún no pueden hacer {#android}

Los emuladores de Android funcionan con los mismos comandos, endpoints y herramientas que los simuladores de iOS, con estas limitaciones:

- **Un dispositivo y una versión de Android**: `pixel_7` en Android 14 (API 34). Se rechaza `--runtime` y no se admiten otros perfiles de hardware.
- **Sin rotación, agitación ni pellizco.** La vista en vivo tiene los botones Atrás, Inicio y Selector de apps en lugar de Rotar y Agitar.
- **Sin `fill`.** Toca el campo de texto y luego escribe.
- **Sin lista de cierres inesperados.** Los cierres inesperados de una app aparecen en su registro (`tuist simulator logs`), que es el logcat del emulador para esa app.
- **Sin ajustes de ubicación, notificaciones push, apariencia, barra de estado, portapapeles ni privacidad.**
- **Renderizado por software.** El emulador renderiza sin GPU, por lo que las animaciones y los juegos van más lentos que en un teléfono o un emulador local.
- **Las coordenadas están en píxeles**, no en puntos como en iOS.

## Precios {#pricing}

Cada simulador de iOS o emulador de Android cuesta **$0.02 por minuto**, desde que se inicia hasta que se elimina. No se factura el Mac o la máquina Linux en la que se ejecuta. Un minuto de simulador de iOS consume 0,4 de los minutos gratuitos de macOS de tu cuenta, por lo que los 100 minutos gratuitos de macOS cubren 250 minutos de simulador, y un minuto de emulador consume los minutos gratuitos de Linux según su valor. La página de uso de tu cuenta muestra los simuladores en su propia tarjeta. Consulta los <.localized_link href="/guides/features/sandboxes#pricing">precios de sandbox</.localized_link> para ver los minutos gratuitos y los planes.

Una cuenta en el plan gratuito no puede crear simuladores una vez que se agotan sus minutos gratuitos, hasta el mes siguiente; recibe un error de `allowance_exhausted`.
