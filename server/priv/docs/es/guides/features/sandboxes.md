---
{
  "title": "Sandboxes",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Máquinas virtuales de Linux y macOS para agentes de programación. Los Sandboxes de Tuist se pausan cuando están inactivos y se reanudan con sus archivos, productos de compilación y herramientas intactos."
}
---
# Sandboxes {#sandboxes}

Un sandbox es una máquina virtual donde un agente de programación ejecuta sus comandos y edita sus archivos. Cada sesión del agente obtiene su propio sandbox, que mantiene su checkout, los productos de compilación y las herramientas instaladas durante toda la sesión. Cuando el agente queda inactivo, el sandbox se pausa; el siguiente mensaje lo reanuda donde lo dejó.

Los sandboxes se ejecutan en la misma flota que los <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, junto a la <.localized_link href="/guides/features/cache">caché</.localized_link> de tu equipo, por lo que las compilaciones de un agente pueden usar los mismos artefactos en caché que tu CI y tus máquinas locales.

Los sandboxes de Linux y macOS están disponibles para todas las cuentas de Tuist. Puedes usarlos desde:

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: ejecuta los orbs de tu workspace de Amp en Tuist, o dale a cualquier hilo de Amp un Mac para compilaciones de Xcode con el <.localized_link href="/guides/features/sandboxes/amp#remote-mac">plugin Tuist Mac</.localized_link>.
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: ejecuta sesiones de Claude Managed Agents y sesiones en la nube de Claude Code (claude.ai, las aplicaciones de escritorio y móvil, y `claude --cloud`) en Tuist.
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: conecta Devin una sola vez y sus sesiones se ejecutan en Tuist a través de Devin Outposts, de modo que Devin compila y ejecuta tests de tus apps en un Mac.
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: ejecuta los entornos autoalojados de Gemini Managed Agents de Google en Tuist, en Linux o macOS.
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: Añade un sandbox de Mac o Linux como máquina y trabaja en él desde cualquier sesión.
- **[La CLI de Tuist](#cli)**: crea sandboxes y ejecuta comandos en ellos desde tu terminal, o desde tus propias herramientas a través de la API.
- **[SSH](#ssh)**: `ssh tuist.run` conecta con tus sandboxes usando las claves SSH de tu perfil de Tuist, sin necesidad de la CLI.

## Primeros pasos con la CLI {#cli}

Crea un sandbox y ejecuta comandos en él desde tu terminal con `tuist sandbox`.

### 1. Inicia sesión {#cli-log-in}

Cualquier miembro de la cuenta puede crear y gestionar sus sandboxes:

```bash
tuist auth login
```

### 2. Crea un sandbox {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

Reemplaza `<account-handle>` con el handle de la cuenta que será propietaria del sandbox. Puedes omitir `--account` al ejecutarlo desde un proyecto de Tuist con un handle completo configurado; la CLI usará entonces la cuenta de ese handle.

Esto crea un sandbox de Linux. Pasa `--platform macos` para un Mac. Pasa `--xcode` con una versión, como `--xcode 26.1.1`, para un Mac con esa [Xcode](#xcode); implica `--platform macos`. Pasa `--vcpus` junto con `--memory-gb` para un [tamaño](#platforms), `--guaranteed-vcpus` para garantizar a un sandbox de Linux más [CPU](#guaranteed-cpu), y `--workspace-gb` para un disco más grande. El sandbox se ejecuta durante dos horas desde su creación, y otras dos horas desde cada reanudación; pasa `--lifetime-minutes` para un valor entre 5 minutos y un día. Cuando finaliza su tiempo de vida, los comandos en ejecución se cancelan y se pausa y archiva, conservando sus archivos, de modo que un sandbox olvidado deja de usar la capacidad de tu cuenta. El comando termina una vez que el sandbox está en ejecución e imprime sus detalles, incluido su ID. Cuando todos los hosts están ocupados, como cuando los trabajos de CI retienen los Macs compartidos, el servidor espera 25 segundos por uno antes de que la creación falle con `fleet_busy`; pasa `--wait-timeout 5m` para seguir intentándolo hasta 5 minutos (como máximo una hora), con el motivo repetido en stderr aproximadamente una vez por minuto.

### 3. Ejecuta comandos {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

El comando se ejecuta con `bash -l` en el sandbox, que se reanuda primero si está pausado. `tuist` transmite su salida durante todo el tiempo que se ejecute y sale con el estado del comando; Ctrl-C lo cancela en el sandbox. Pasa `--cwd`, `--env NAME=VALUE` y `--timeout` (hasta seis horas) según sea necesario. Sin `--timeout`, un comando se detiene después de una hora; extender el sandbox con `tuist sandbox extend` mueve ese plazo a la nueva expiración del sandbox, por lo que un servidor que hayas iniciado seguirá ejecutándose mientras el sandbox esté activo. Un comando detenido por su tiempo de espera o por el fin de la vida útil del sandbox lo indica al final de su salida.

El comando se ejecuta desacoplado de `tuist`, por lo que sobrevive a una conexión interrumpida. Para ajustar una compilación larga a una llamada de herramienta con un límite de tiempo, como la de un agente, pasa `--wait <seconds>`: cuando transcurren, `tuist` deja el comando en ejecución, sale con 75 e imprime el comando `tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …` que continúa su salida donde se detuvo y sale con el estado del comando.

### Ejecuta un comando en tu checkout {#cli-run-checkout}

`tuist exec` ejecuta un comando en tu checkout local dentro de un sandbox que crea para la ejecución, de modo que un conjunto de tests o una compilación se ejecuten en otro lugar sin que tengas que gestionar el sandbox:

```bash
tuist exec -- npm test
```

Los argumentos se pasan tal como los escribiste, comillas incluidas. Para ejecutar varios comandos o un pipeline, pásalos como un único argumento entre comillas, como `tuist exec -- 'npm ci && npm test'`.

Crea un sandbox de Linux (`--platform macos` para un Mac, o `--snapshot` para arrancar desde una [instantánea](#snapshots)), replica tu worktree de Git en él tal como lo hace `tuist sandbox sync`, incluyendo los archivos sin confirmar y sin rastrear, y ejecuta el comando en el directorio correspondiente al desde el que lo ejecutas. La salida se transmite de vuelta y `tuist` finaliza con el código de estado del comando. A continuación, el sandbox se elimina, incluso si el comando falla o presionas Ctrl-C. `--copy-back <path>` recupera un archivo o directorio generado por el comando, como un informe de tests, en la misma ruta de tu checkout, incluso si hay un fallo.

Las ejecuciones repetidas son más rápidas en un mismo sandbox: pasa `--keep` para mantener el sandbox que crea la primera ejecución, y luego `--sandbox <id or name>` para las siguientes. Cada una envía solo los archivos que cambiaron, y los productos de compilación de las ejecuciones anteriores se mantienen, por lo que las compilaciones incrementales y los runners de tests continúan desde donde lo dejaron. `tuist exec` nunca elimina un sandbox que pases con `--sandbox`.

### Tareas comunes {#cli-tasks}

Estos ejemplos asumen que estás en un proyecto de Tuist configurado. De lo contrario, añade `--account <account-handle>` a cada comando.

| Tarea | Comando |
| --- | --- |
| Listar sandboxes | `tuist sandbox list` |
| Mostrar uno | `tuist sandbox show <id>` |
| Pausar o reanudar | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| Mantenerlo en ejecución después de su caducidad | `tuist sandbox extend <id> --lifetime-minutes 240` |
| Reflejar los archivos del worktree local de Git en él | `tuist sandbox sync <id>` |
| Ejecuta un comando en tu checkout dentro de un sandbox creado para la ejecución | `tuist exec -- <command>` |
| Capturar pantalla del Simulador de iOS iniciado o de toda la pantalla de un sandbox de macOS | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| Copiar archivos hacia dentro o hacia fuera | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| Eliminar | `tuist sandbox delete <id> --yes` |
| Ver uso | `tuist sandbox analytics` |
| Consulta el coste, los créditos y el importe facturado de este periodo de facturación | `tuist sandbox usage`, o `GET /api/accounts/{handle}/sandboxes/usage` |

Añade `--json` para una salida legible por máquina. Consulta la <.localized_link href="/cli/sandbox">referencia de la CLI</.localized_link> para ver todas las opciones. Para controlar sandboxes desde código, usa las mismas operaciones a través de la [API de Tuist](https://tuist.dev/api/docs) en `/api/accounts/{account_handle}/sandboxes`, o permite que un agente las use a través de <.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link>.

Las herramientas que no pueden iniciar sesión de forma interactiva, como un plugin de agente que compila en un sandbox de macOS, pueden autenticarse con un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` en su lugar. Puede hacer lo que puede hacer un miembro de la cuenta: crear sandboxes, ejecutar comandos en ellos, y pausarlos, reanudarlos, archivarlos y eliminarlos. La configuración de integraciones y la ejecución de comandos en sandboxes que sirven a una integración siguen siendo responsabilidad de los administradores de la cuenta.

### Abrir una aplicación HTTP en tu navegador {#https-ports}

En servidores con URLs de sandbox HTTPS configuradas, expón un puerto HTTP en un sandbox de macOS o Linux:

```bash
tuist sandbox expose <sandbox-id> 3200
```

El comando imprime una URL HTTPS estable y termina. Ábrela en tu navegador e inicia sesión en Tuist. Cada espectador necesita permiso para ejecutar comandos en ese sandbox; copiar la URL no otorga acceso. El streaming HTTP y los WebSockets funcionan a través de la misma URL.

Inicia la aplicación por separado y mantenla en ejecución. Exponer un puerto no la inicia, ni reanuda un sandbox en pausa (excepto un [sandbox persistente](#persistent) puerto expuesto con `wake=true`), ni extiende su tiempo de vida: cuando el tiempo de vida termina, el sandbox entra en pausa, la aplicación se detiene y la URL muestra cuándo ocurrió eso y cómo reanudarla. `tuist sandbox expose` muestra cuándo expira el sandbox; ejecuta `tuist sandbox extend` para mantenerlo en ejecución, o `tuist sandbox port-forward --keep-alive` para extenderlo mientras dure el reenvío. Por ejemplo, inicia tu `serve-sim` instalado en primer plano con `tuist sandbox exec`, usando `--wait` si quieres que la CLI devuelva el control mientras el comando sigue ejecutándose. Mantén habilitada la autenticación de acceso remoto propia de serve-sim: las versiones que usan `--auth-token` requieren el fragmento `#token=…` correspondiente en la URL HTTPS. Tuist conserva ese fragmento durante el inicio de sesión y pasa las cabeceras y cookies de autenticación de la aplicación; no reemplaza la autenticación de serve-sim. No pongas secretos de la aplicación en la cadena de consulta de la URL.

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

Revocar una URL deja la aplicación en ejecución, rechaza nuevas solicitudes y cierra los streams existentes en un plazo de 45 segundos. Exponer ese puerto de nuevo genera una URL diferente. Las URL sobreviven a pausar/reanudar, pero solo los sandboxes en ejecución y no caducados son accesibles. La autorización del navegador dura como máximo una hora; recarga la página para iniciar sesión de nuevo. Cerrar la sesión de Tuist usada para abrir la URL, perder el acceso al sandbox o cambios en los requisitos de SSO/MFA de tu organización también invalidan su autorización. Los streams deben reconectarse después de reiniciar el gateway; esto es independiente del reenvío TCP de la CLI que se puede reanudar.

Los programas acceden a la URL con el token de acceso de la exposición en lugar de iniciar sesión. `tuist sandbox ports --json` y la API lo devuelven como `access_token`, junto con `access_url`, la URL que incluye el token como parámetro de consulta `tuist_port_token`. Envía el token en la cabecera `X-Tuist-Port-Token` o abre `access_url`; si lo abres en un navegador, este guardará el token en una cookie durante una hora. Tuist elimina el token antes de que la solicitud llegue a tu aplicación. Cada token pertenece a quien haya listado o expuesto el puerto, y solo funciona mientras esa persona siga teniendo acceso al sandbox: salir de la organización, que el acceso sea exclusivo para el creador o un permiso de invitado más restrictivo lo invalidan de inmediato. Un token recibido a través de una app OAuth, un registro de agente, una conexión de espacio de trabajo de Amp, un entorno de Claude Code o una política de confianza de carga de trabajo también se invalida una vez que se revoca o desconecta, en un plazo de 30 segundos para una app OAuth. Cualquiera que tenga el token o la `access_url` puede acceder al puerto, así que trátalos como secretos. Expón el puerto de nuevo con `rotate_token=true` para revocar todos los tokens; dejar de exponerlo también los revoca.

Para compartir una aplicación con cualquiera que tenga la URL, sin iniciar sesión ni usar un token, expónla con `visibility=public`. Expónla de nuevo con `visibility=members` para hacerla privada otra vez. Las URLs públicas son accesibles por cualquier persona en internet, así que solo haz pública una aplicación cuando tenga su propia autenticación o no contenga nada privado.

Tuist rechaza las solicitudes a una URL de sandbox desde otros orígenes, como un script en otro sitio web o la ventana de una app de escritorio. Para una URL pública cuyos clientes estén en otro origen, expónela con `cross_origin=true` (,`PUT .../ports/{port}?visibility=public&cross_origin=true`, o `cross_origin: true` en `expose_sandbox_port`). Estas solicitudes llegan entonces a tu aplicación sin ningún inicio de sesión ni token de Tuist, y las propias cabeceras CORS de tu aplicación deciden qué puede leer el otro origen. Las URL de miembros nunca las aceptan.

Usa `--json` para obtener resultados estructurados. La API proporciona `PUT` (con los parámetros de consulta opcionales `visibility` y `rotate_token`), `DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}` y `GET .../ports`. MCP proporciona `expose_sandbox_port`, `list_sandbox_ports` y `unexpose_sandbox_port`. Estas URL no reemplazan los portales de Amp y no se pueden incrustar en un iframe. No se admiten service workers.

### Tuist dentro del sandbox {#tuist-in-sandbox}

Los sandboxes de macOS vienen con la CLI de Tuist. Cuando tu proyecto fija Tuist a través de mise (`mise.toml` o `.tool-versions`), `tuist` ejecuta esa versión en su lugar, instalada la primera vez que un comando la necesita. Cada comando que inicies con `tuist sandbox exec` tiene los shims de mise (`$HOME/.local/share/mise/shims`) primero en el `PATH` y el Tuist de la imagen al final, por lo que `tuist` y tus otras herramientas de mise se ejecutan en tus comandos y en las fases de compilación de Xcode, como las post-actions de un scheme. Cada Mac también incluye una guía para agentes de programación en `/opt/tuist/agent-guide.md`, generada a partir de su imagen: su Xcode y simuladores, dónde está el repositorio y qué contiene una snapshot lista. Claude Code, Codex y Amp ejecutándose en el Mac la encuentran a través de sus archivos de instrucciones.

Cada comando que inicies con `tuist sandbox exec` también obtiene lo que obtiene un runner de Tuist, por lo que las compilaciones en el sandbox usan la <.localized_link href="/guides/features/cache">caché</.localized_link> de tu cuenta sin que tengas que pasar credenciales:

- `TUIST_URL` y, donde el host del sandbox pueda alcanzarlo, como en macOS, el `TUIST_CACHE_ENDPOINT` de la caché en el mismo rack.
- `TUIST_OIDC_TOKEN`, un token de identidad de corta duración para ese comando. La CLI de Tuist 4.218.0 y posteriores inician sesión con él por sí solas; con la 4.215.0 a la 4.217.x, ejecuta `tuist auth login` primero en el mismo comando.

El token se genera para cada comando y solo se puede intercambiar por un token de Tuist mientras ese comando se ejecuta, por lo que un sandbox nunca almacena una credencial de larga duración. Nunca otorga más de lo que la persona o el token que inició el comando puede hacer con la caché: los miembros de una cuenta cuya caché solo permite escritura a tokens obtienen acceso de lectura, y un token de cuenta necesita scopes de caché, como `ci`, junto con `account:sandboxes:write` para que el sandbox pueda usar la caché. Las variables que pases con `--env` tienen prioridad.

## Conectar con SSH {#ssh}

Accede a tus sandboxes con `ssh` estándar y las claves SSH de tu perfil de Tuist. No necesitas la CLI de Tuist.

```bash
ssh tuist@tuist.run
```

La primera vez, comprueba que ssh muestra la huella digital de la clave del host `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ` antes de aceptarla. Si tu clave aún no está en tu perfil, la terminal imprime un enlace y un código. Abre el enlace, inicia sesión en Tuist, comprueba que la página muestra el mismo código y apruébalo. La página mostrará entonces un código de confirmación: escríbelo en la terminal y la misma sesión SSH continuará. Abre solo los enlaces que haya impreso tu propia terminal y no compartas nunca el código de confirmación. También puedes añadir claves en **Ajustes personales > Claves SSH**, y eliminarlas allí o con `ssh-key rm`. Las claves de seguridad (claves `sk-`) no son compatibles.

Usa `ssh tuist@tuist.run` para abrir el prompt de gestión de sandboxes. `ssh tuist.run` envía tu nombre de usuario local, lo que puede seleccionar un sandbox si todavía tienes una cuenta personal vinculada. En el prompt, ejecuta `ls` para encontrar el identificador de tu organización y el nombre del sandbox:

| Comando | Qué hace |
| --- | --- |
| `ls` | Lista tus sandboxes en todas las cuentas a las que perteneces |
| `new --account my-org` | Crea un sandbox de Linux en `my-org` |
| `ssh my-org+my-app` | Abre una shell en `my-app` en `my-org` |
| `whoami` | Muestra la identidad con la que tu clave inicia sesión |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | Lista o elimina las claves SSH de tu perfil |
| `help` | Lista los comandos |

También puedes listar o crear sandboxes desde tu terminal, por ejemplo `ssh tuist@tuist.run ls --json` o `ssh tuist@tuist.run new --account my-org --macos`.

Usa `--name my-app` para elegir un nombre en lugar de uno generado como `brisk-otter`. Añade `--repository <owner/name>` para un repositorio conectado a un proyecto en esa organización. Linux arranca desde el prebuild `[sandbox.linux]` del repositorio con el checkout en `/workspace/amp/repo`. Con `--macos`, obtienes un [Mac listo](#ready-macs) con el checkout en `~/work/<name>`.

Para conectarte directamente, pon el identificador de la organización antes de `+` y el nombre del sandbox, ID o prefijo de ID único (al menos cuatro caracteres) después. Sin una cuenta personal vinculada, los nombres simples abren el prompt de gestión en lugar de seleccionar un sandbox. En scripts, un objetivo simple con `ls` lista sandboxes en lugar de archivos.

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

En Linux inicias sesión como `user` en `/workspace`; en macOS, como el usuario con el que se ejecutan los comandos del sandbox. Un sandbox se mantiene activo mientras estés conectado. El acceso sigue las mismas reglas que la CLI: necesitas permisos para ejecutar comandos en el sandbox, y eliminar tu clave, salir de la organización o un cambio en los requisitos de SSO o de autenticación de dos factores de tu organización cierra las sesiones abiertas en un plazo de dos minutos. `scp` y `sftp` aún no son compatibles.

Para abrir un puerto del sandbox en tu equipo, como el de un servidor de desarrollo, reenvíalo con `-L`:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

Luego abre `http://localhost:3000`. Solo se pueden reenviar los puertos del propio sandbox. En Linux, una conexión reenviada termina después de una hora, y tu cliente abre otra.

Para clonar repositorios privados con tu propia clave SSH en un Mac, conéctate con `ssh -A`. El sandbox usará el agente SSH de tu portátil mientras estés conectado, sin que la clave salga de tu portátil, por lo que `git clone git@github.com:owner/repo.git` funciona. Cualquier persona que pueda ejecutar comandos en ese sandbox también podrá usar tu agente mientras estés conectado, así que reenvíalo solo a sandboxes de confianza. Los sandboxes de Linux aún no admiten el reenvío de agentes. Para copiar un archivo, pásalo a través de un comando, como `ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt`.

Con OpenSSH 10 o posterior, también puedes conectarte con `ssh <name>.tuist.run`. SSH no le dice al servidor qué nombre de host escribiste, así que añade una regla que lo envíe como nombre de usuario, una sola vez, por encima de cualquier bloque `Host *` que establezca un `User`:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

La regla cubre todos los sandboxes, incluidos los que crees más adelante. Comprueba tu versión con `ssh -V`.

Si tienes varias claves SSH, ssh las ofrece por turnos y Tuist inicia tu sesión con la primera que esté en tu perfil. Para elegir una, añade a `~/.ssh/config`:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## Sidecar de Mac para agentes de programación {#coding-agents}

Un agente de programación que se ejecuta en Linux, como una sesión de agente en la nube, puede compilar, probar y ejecutar código de plataformas de Apple en un sandbox de macOS mientras sigue editando archivos donde se ejecuta. A esto lo llamamos un *sidecar de Mac*: el agente recurre a un Mac solo para comprobar su propio trabajo. En Amp, instala el <.localized_link href="/guides/features/sandboxes/amp#remote-mac">plugin de Tuist para Mac</.localized_link>. Para otros agentes, como Claude Code o Cursor:

1. Conecta el agente al <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP</.localized_link> de Tuist. Su herramienta `create_sandbox` le dice al agente cómo controlar el Mac.
2. Instala la CLI de Tuist donde se ejecuta el agente, por ejemplo en el script de configuración del entorno: `mise use -g tuist@latest`, o `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` (`tuist-linux-aarch64` en ARM).
3. Autentica la CLI. El inicio de sesión del servidor MCP no se transfiere a ella, así que ejecuta `tuist auth login` como miembro de la cuenta o establece `TUIST_TOKEN` con un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write`.
4. Si el entorno restringe el acceso a la red, permite `tuist.dev`. La CLI sube archivos al Mac a través de él, por lo que no necesita ningún otro dominio.
5. Opcionalmente, permite que el agente cree y elimine Macs sin preguntar cada vez. Los agentes preguntan antes de llamar a `create_sandbox` porque un Mac cuenta para los límites de tu cuenta, y antes de `delete_sandbox` porque no se puede deshacer. En Claude Code, permite ambos en `.claude/settings.json`, usando el nombre con el que registraste el servidor MCP (`tuist` en este caso):

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

Para que el agente haga la configuración, dale este prompt:

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

El agente crea un Mac por tarea, con la [Xcode](#xcode) que fija el proyecto: `create_sandbox` lista los Xcode que puede elegir y le dice al agente que lea la versión fijada del proyecto, como `.xcode-version`. Antes de cada comando, ejecuta `tuist sandbox sync`. Copia los archivos que Git no ignora, estén o no en el commit, y después solo los que han cambiado. El Mac ya tiene [Tuist](#tuist-in-sandbox), la versión fijada del proyecto si tiene una, con la sesión iniciada en la caché de tu cuenta, y el agente lee la guía del Mac una sola vez. Luego, el agente ejecuta comandos como `xcodebuild` con `tuist sandbox exec`, lanza la app en el Simulator y te la muestra con `get_sandbox_screenshot` del servidor MCP o `tuist sandbox screenshot`, copia los resultados como la app compilada con `tuist sandbox cp`, y elimina el Mac cuando termina la tarea. Un Mac sigue ejecutándose durante 10 minutos después de su último comando, para que el siguiente empiece de inmediato; `tuist sandbox pause` lo libera antes. Un Mac abandonado se pausa entonces, se archiva cuando termina su tiempo de vida de dos horas, y se elimina después de 14 días; el agente amplía el tiempo de vida antes de una compilación larga.

Un agente con solo el servidor MCP, y sin la CLI de Tuist, aún puede ejecutar comandos en el Mac con `start_sandbox_command` y seguirlos con `read_sandbox_command`. Solo compila lo que el Mac ya tiene, ya que las herramientas MCP no pueden acceder a los archivos locales del agente: la rama por defecto del repositorio cuando tu cuenta prepara Macs para ese repositorio y el Mac se creó con `repository`, y nada en caso contrario, por lo que el agente clona lo que necesita.

## Macs preparados para un repositorio {#ready-macs}

Un Mac creado para un repositorio puede arrancar listo para compilar: la rama por defecto clonada en `~/work/<name>`, tu script de precompilación ejecutado allí, y sus productos de compilación en su sitio. Cualquier agente que pida un Mac con el repositorio obtiene uno, ya sea que use `create_sandbox` del servidor MCP con `repository`, el <.localized_link href="/guides/features/sandboxes/amp#remote-mac">plugin de Tuist para Mac</.localized_link> para Amp, o `tuist sandbox create --repository owner/name`.

1. Da acceso a Tuist al repositorio:
   - **GitHub**: conecta el repositorio a uno de tus proyectos de Tuist (Configuración del proyecto → Integraciones). Tuist lo lee y clona mediante la instalación de tu GitHub App.
   - **GitLab** (GitLab.com o autoadministrado): añade un token de acceso a la API a la <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">conexión de GitLab CI</.localized_link> de tu cuenta (Configuración → Integraciones). Créalo en GitLab como un token de acceso de proyecto o de grupo con el **Reporter** rol y los scopes `read_api` y `read_repository`. Tuist lee `tuist.toml` y sus Macs de compilación clonan la rama por defecto con ese token. Consulta [Repositorios de GitLab](#gitlab-repositories).
2. Haz commit de los scripts y nómbralos en el <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link> en la raíz de la rama por defecto del repositorio:

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   Ambas rutas son relativas a la raíz del repositorio y deben ser ejecutables. Se puede omitir cualquiera de las dos.
3. Opcionalmente, fija la [Xcode y macOS](#repository-toolchain) con los que arrancan los Macs del repositorio.

**`prebuild`** prepara los Macs. Tuist lo ejecuta en un Mac builder inactivo en el clon de la rama por defecto, con `TUIST_SANDBOX_SNAPSHOT=1` configurado, con la sesión iniciada en la <.localized_link href="/guides/features/cache">caché</.localized_link> de tu cuenta, durante una hora como máximo, y luego guarda los discos del Mac. Instala herramientas y dependencias, genera el proyecto y compílalo aquí:

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

Compila para el iPhone Pro más reciente de la imagen (iPhone 18 Pro en Xcode 27.2): cada Mac preparado empieza a arrancarlo en cuanto se ejecuta. No pongas secretos en la precompilación: guarda lo que el script deja en el disco.

**`boot`** se ejecuta en cada Mac creado para el repositorio, desde el clon, como la persona o agente que usa el Mac, antes de su primer comando, y de nuevo solo después de un arranque en frío (un Mac en pausa mantiene su memoria). Inicia servicios e inicia sesión en lo que necesite las credenciales del propio usuario aquí. Se ejecuta durante dos minutos como máximo, y su salida aparece antes de la del primer comando.

La instantánea que deja `prebuild` es la **precompilación**. El primer Mac creado para un repositorio, o para un Xcode sin una precompilación aún, arranca vacío: clona la rama por defecto y ejecuta `prebuild` él mismo mientras un Mac builder ejecuta la precompilación para los Macs posteriores. Sus comandos, incluyendo `tuist sandbox sync`, esperan a que termine y muestran la salida del script.

El primer `tuist sandbox sync` a un Mac preparado envía solo los archivos que difieren del commit de la precompilación, por lo que Xcode solo recompila lo que estos cambian. Tuist ejecuta una precompilación por su cuenta cuando falta una (una nueva ruta de `prebuild`, un nuevo Xcode o una nueva imagen) y, mientras se crean Macs para el repositorio, cuando un commit a la rama por defecto cambia el script de `prebuild`. No ejecuta una solo porque la rama por defecto haya avanzado: <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">ejecuta precompilaciones desde CI</.localized_link> o <.localized_link href="/guides/features/sandboxes#prebuild-schedule">configura una programación</.localized_link> para mantener los Macs al día con la rama por defecto. **Sandboxes → Prebuilds** lista el script de precompilación de cada repositorio, el commit de su última precompilación, y cada precompilación con su salida, duración y el tiempo que tardaron los Macs en estar listos.

Cada precompilación se ejecuta en un Mac builder, normalmente durante 5 a 10 minutos, y se factura como minutos ordinarios de sandbox de macOS, igual que un Mac creado para el repositorio.

### Repositorios de GitLab {#gitlab-repositories}

Nombra un proyecto de GitLab por su host y ruta, como `gitlab.com/group/subgroup/app` o `gitlab.example.com/ios/app`, o por su URL de clonación. El host debe ser el de la conexión de GitLab CI de tu cuenta. Tuist necesita el token de acceso a la API de la conexión para leer el proyecto; el runner de GitLab en sí no participa.

Algunas cosas difieren de GitHub:

- **El token solo llega a las Macs de compilación.** Es una credencial de larga duración para cada proyecto que puede leer, por lo que Tuist se lo entrega a las Macs de compilación que ejecutan prebuilds, a las que solo pueden acceder los administradores de la cuenta, y nunca a las Macs creadas para personas o agentes. Un token de acceso de proyecto o grupo limitado a los proyectos que preparas mantiene esa exposición reducida.
- **Una Mac sin un prebuild inicia sin un clon.** Aun así, ejecuta `boot` una vez que `tuist sandbox sync` ha enviado el checkout, pero no ejecuta `prebuild` por sí misma. Ejecuta un prebuild primero, por ejemplo, desde CI.
- **No hay una programación de prebuilds.** Los proyectos de GitLab no se conectan a los proyectos de Tuist, así que ejecuta los prebuilds [desde CI](#prebuilds-from-ci), por ejemplo, desde un pipeline programado. Tuist aun así ejecuta uno cuando cambia el script de `prebuild`.

### Ejecutar precompilaciones desde CI {#prebuilds-from-ci}

Ejecuta una precompilación desde tu CI cuando te convenga: después de merges a la rama por defecto, por la noche, o después de cambiar el script de precompilación. Con `--wait`, el job imprime la salida del script de precompilación y falla si la precompilación falla, por lo que un script roto aparece como un job de CI fallido. Por ejemplo, en GitHub Actions, con un token de cuenta que tenga el scope `account:sandboxes:write`:

```yaml
name: Sandbox prebuild
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
jobs:
  prebuild:
    runs-on: ubuntu-latest
    steps:
      - uses: jdx/mise-action@v2
        with:
          mise_toml: |
            [tools]
            tuist = "latest"
      - run: tuist sandbox prebuilds create ${{ github.repository }} --account my-account --xcode 27.2 --wait
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```

En GitLab CI, nombra el proyecto con `$CI_SERVER_HOST/$CI_PROJECT_PATH` y ejecuta el job en la rama por defecto, por ejemplo, desde un pipeline programado:

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

Configura `TUIST_TOKEN` como una variable de CI/CD enmascarada. En Buildkite, pasa la URL del repositorio del pipeline, lo que funciona para repositorios en GitHub y GitLab:

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds` y `tuist sandbox create --repository` necesitan Tuist 4.220 o posterior. Nombrar un proyecto de GitLab o una URL de clonación, como en estos ejemplos de GitLab CI y Buildkite, necesita Tuist 4.221 o posterior. Los miembros de la cuenta y los tokens de cuenta con el scope `account:sandboxes:write` pueden iniciar un prebuild en cualquier lugar:

| Dónde | Cómo |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name` o `gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | `POST /api/accounts/<account>/sandboxes/prebuilds` con `{"repository": "owner/name", "platform": "darwin"}` (o un `<host>/<path>` de GitLab), y opcionalmente `"xcode_version"` y `"os_version"` |
| MCP | `create_prebuild` |

Sin un Xcode o un macOS, un prebuild corresponde al par que el repositorio [fija](#repository-toolchain), o del Xcode por defecto cuando no fija ninguno. Un prebuild explícito se ejecuta incluso si el último es reciente o si uno falló en la última hora. Responde con un `409` y el código `prebuild_in_progress` mientras se ejecuta un prebuild para el mismo script e imagen. Sigue los prebuilds, con la salida del script, en **Sandboxes → Prebuilds**, `tuist sandbox prebuilds list` y `show <id>`, o `GET /api/accounts/<account>/sandboxes/prebuilds/<id>`.

### Prebuild programado {#prebuild-schedule}

Para que Tuist mantenga el prebuild actualizado, abre la configuración de un proyecto conectado al repositorio y elige una **Prebuilds de sandbox** programación: cada 6 horas, diaria o semanal. Mientras se usen Macs para el repositorio, Tuist ejecutará un nuevo prebuild cuando el último tenga esa antigüedad y la rama por defecto haya avanzado desde entonces. El prebuild del Xcode y macOS que el repositorio [fija](#repository-toolchain) se mantiene actualizado mientras la cuenta use cualquier Mac; los prebuilds de otros Xcodes se actualizan solo mientras las Macs usen ese repositorio e imagen. La programación está desactivada por defecto porque cada prebuild se factura; cuando varios proyectos de la cuenta están conectados al repositorio, se aplica la programación más frecuente. **Sandboxes → Prebuilds** muestra la programación de cada repositorio y enlaza al proyecto que la establece.

Los usuarios y agentes con permiso para actualizar el proyecto también pueden cambiar la programación a través de:

| Interfaz | Programación diaria |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project` con `{"sandbox_prebuild_interval_hours": 24}` |
| MCP | `update_project` con `account_handle`, `project_handle` y `sandbox_prebuild_interval_hours: 24` |

Usa `6` para cada seis horas, `24` para diaria, `168` para semanal, o `0` para desactivar las recompilaciones programadas. Omitir el campo deja la programación sin cambios. La programación se aplica a los prebuilds de Linux y macOS del repositorio conectado. Léela con la respuesta de proyecto de la API o el `get_project` del MCP; una programación desactivada se devuelve como `null`. Los prebuilds programados incurren en cargos de uso de sandbox normales.

Los prebuilds automáticos de macOS se pausan tras 24 horas sin que se cree o active una Mac en la cuenta, y vuelven a estar disponibles cuando se reanuda el uso de Mac. El uso de sandbox de Linux no mantiene activas las programaciones de macOS. Los workers de prebuild y la ejecución remota no cuentan como uso de sandbox, por lo que los prebuilds no pueden mantener su propia programación activa. Los prebuilds de Linux se activan por demanda a medida que se usan los sandboxes, no por una programación en segundo plano. Las solicitudes explícitas de prebuild, incluidos los trabajos de CI, siguen ejecutándose independientemente de la inactividad; desactiva esos trabajos de CI por separado para detener sus cargos.

### Fijar el Xcode y el macOS {#repository-toolchain}

Cada Xcode y macOS que arrancan las Macs de un repositorio tiene su propio prebuild. Para que un par sea el del repositorio, añádelo a la misma tabla:

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode` es una versión exacta de [Xcode](#xcode) y `os` una [versión de macOS](#macos-version), los valores que toman `xcode_version` y `os_version`. Cualquiera de los dos puede omitirse: sin `xcode`, las Macs arrancan el Xcode por defecto, y sin `os`, el macOS que ejecuta la imagen de ese Xcode.

- **Una Mac creada para el repositorio sin un Xcode o un macOS arranca el par fijado**, y también lo hace un prebuild iniciado sin uno, como `tuist sandbox prebuilds create owner/name`.
- **Una Mac que especifica su propio Xcode o macOS usa ese.** Arranca desde el prebuild de ese par si existe, y si no, ejecuta el propio script de prebuild antes de su primer comando.
- **Un par que Tuist no ofrece se rechaza**, en lugar de arrancar otra toolchain: la creación de una Mac o un prebuild para el repositorio falla entonces con los pares que puedes elegir hasta que cambia la fijación.

La configuración `[sandbox.macos]` de un repositorio reemplaza el <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">script de configuración de macOS</.localized_link> de un entorno de Claude Code para ese repositorio. Los prebuilds usan minutos de sandbox de macOS normales.

## Linux y macOS {#platforms}

**Linux** los sandboxes ejecutan Ubuntu 24.04. Cada sandbox de Linux tiene 16 vCPU y se expande a los núcleos inactivos de la máquina en la que se ejecuta, por lo que su configuración define su memoria:

- 2 GiB de RAM (`--vcpus 1 --memory-gb 2`)
- 4 GiB de RAM (`--vcpus 2 --memory-gb 4`, por defecto)
- 8 GiB de RAM (`--vcpus 4 --memory-gb 8`)
- 16 GiB de RAM (`--vcpus 8 --memory-gb 16`)
- 32 GiB de RAM (`--vcpus 16 --memory-gb 32`)
- 44 GiB de RAM (`--vcpus 16 --memory-gb 44`)

**macOS** los sandboxes se ejecutan en Apple silicon con Xcode:

- 8 vCPU, 8 GiB de RAM (por defecto)
- 8 vCPU, 16 GiB de RAM
- 8 vCPU, 24 GiB de RAM

### CPU garantizada {#guaranteed-cpu}

Un sandbox de Linux tiene garantizada una cuarta parte de una vCPU por cada GiB de su memoria, como 2 vCPU para 8 GiB, y utiliza tantas más como tenga inactivas su máquina, hasta sus 16 vCPU. Esto se adapta bien a un agente, que principalmente espera y luego compila en ráfagas. Cuando una compilación necesita una CPU más constante incluso en una máquina ocupada, asígnale 1, 2, 4 u 8 vCPU al crear el sandbox; obtendrá el mayor valor entre esa asignación y la garantía de su memoria:

| Dónde | Cómo |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| API y MCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **Una garantía es un mínimo, no un límite.** Un sandbox con 4 vCPU garantizadas aún puede expandirse hasta 16 cuando hay núcleos inactivos. Bajo contención, cada sandbox obtiene CPU en proporción a su garantía.
- **Se factura como un mínimo.** Un sandbox en ejecución se factura por la CPU que utiliza, pero nunca por menos de su garantía.
- **Un sandbox mantiene su garantía de por vida.** Para cambiarla, crea un nuevo sandbox.
- **Los sandboxes de macOS siempre tienen su configuración completa**, por lo que no necesitan una garantía.

### Ráfagas de memoria {#memory-bursting}

La forma de un sandbox de Linux es la memoria que tiene garantizada. Cuando un proceso necesita más, el sandbox crece hasta 16 GiB mientras la máquina tenga espacio, y devuelve la memoria a la máquina en unos 25 segundos después de que termine la ráfaga. No puedes elegir ese límite.

- **Se factura por el mayor valor entre la memoria de su forma y la que utilizó**, medido como la memoria que su VM realmente retiene. La caché de archivos inactiva se descarta primero, por lo que no se factura.
- **Un comando en ejecución nunca se pausa ni se termina para liberar espacio.** Cuando una máquina se queda sin memoria, los sandboxes inactivos que superan su forma se pausan primero.
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### Elige una versión de Xcode {#xcode}

Cada sandbox de macOS ejecuta una versión de Xcode en una versión de macOS, que eliges cuando se crea. Los sandboxes ofrecen las mismas imágenes que los <.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link>, con los mismos valores predeterminados, y un sandbox arranca la imagen que utiliza un perfil de runner con ese Xcode y versión para sus ejecuciones, por lo que un agente compila con la misma cadena de herramientas y simuladores que tu CI:

{{runner_macos_releases_table}}

Elige una con `xcode_version` (`--xcode` en la CLI), usando la versión exacta, como hacen los perfiles de runner:

| Dónde | Cómo |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| API y MCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Plugin Tuist Mac para Amp | `tuist_mac_start` con `xcode` |
| Orbs de Amp | El tipo de orb `macos-xcode-26-1-1` (consulta <.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link>) |
| Claude Code y Claude Managed Agents | `xcode_version` en el entorno, o por sesión de Managed Agents (consulta <.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>) |
| Gemini Managed Agents | `xcode_version` en el entorno (consulta <.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link>) |

- **Sin una versión**, un Mac obtiene el Xcode predeterminado en la versión predeterminada, al igual que un perfil de runner, o el Xcode de su repositorio [fija](#repository-toolchain) cuando se crea para uno.
- **Una versión que Tuist no ofrece se rechaza**, y el error muestra las versiones que puedes elegir, para que sepas qué está disponible en este momento.
- **Tuist no lee el `.xcode-version` de tu repositorio.** Tú, o el agente que solicita el Mac, eligen la versión, o el repositorio la fija en su [`tuist.toml`](#repository-toolchain). La herramienta MCP y el plugin de Tuist para Mac indican a los agentes que usen la misma versión que fija el proyecto.
- **Un sandbox conserva su Xcode de por vida.** Para compilar con otro Xcode, crea un nuevo sandbox. `xcodebuild -version` muestra qué Xcode ejecuta un Mac.

### Elige una versión de macOS {#macos-version}

Un Xcode puede estar disponible en más de una versión de macOS, por lo que el Xcode por sí solo no decide qué macOS ejecuta un Mac. Elige la versión con `os_version` (`--os` en la CLI), con el nombre que usan los perfiles de runner, como `macos-26` para macOS 26 Tahoe o `macos-27` para macOS 27 Golden Gate:

| Dónde | Cómo |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| API y MCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| Macs y prebuilds de un repositorio | `os` en su [`tuist.toml`](#repository-toolchain) |

- **Sin una versión**, un Mac ejecuta la versión predeterminada cuando ofrece el Xcode, y en caso contrario, la única versión que lo hace.
- **Un par que Tuist no ofrece se rechaza**, y el error lista cada versión con los Xcode que ejecuta, como la [tabla anterior](#xcode) hace.
- **Un sandbox conserva su macOS de por vida.** `sw_vers` muestra cuál ejecuta un Mac.

## Restringir el acceso a la red {#egress}

Por defecto, un sandbox de Linux tiene acceso a internet. Para limitar lo que puede alcanzar, asígnale una lista de permitidos de salida: direcciones IPv4 o CIDR, y dominios. Una lista de permitidos vacía solo permite Tuist. Todo lo demás se rechaza, con [algunos límites](#egress-limits) a tener en cuenta.

| Tarea | CLI | API | MCP |
| --- | --- | --- | --- |
| Crear una sandbox con una lista de permitidos | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24`, o `--no-internet` | `POST .../sandboxes` con `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}`, o `"egress": {}` | `create_sandbox` con `egress` |
| Cambiar la lista de permitidos de una sandbox | `tuist sandbox egress set <sandbox-id> --allow github.com` (o `--no-internet`) | `PUT .../sandboxes/{sandbox_id}/egress` con `{"egress": {...}}` | `update_sandbox_egress` |
| Abrir una sandbox a internet | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | `update_sandbox_egress` con `egress: null` |
| Consultar a qué ha accedido | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

En el panel, **Sandboxes → Red** cubre todas las sandboxes de la cuenta con una lista de permitidos, en un rango de fechas de hasta 30 días. Su **Resumen** pestaña muestra gráficos de intentos a lo largo del tiempo por resultado (bloqueado, bloquearía o permitido) sobre las [políticas](#egress-policies). Su **Destinos** pestaña enumera cada destino, 25 por página, cada uno con los intentos de cada resultado obtenido (bloqueado, bloquearía o permitido) y los sandboxes detrás de él, que puedes buscar, filtrar por resultado y ordenar. La página de un destino grafica sus propios intentos por resultado y lista los sandboxes que llegaron a él y, para un nombre, las direcciones y puertos a los que se conectaron. La **Red** pestaña en la página del propio sandbox muestra su lista de permitidos y un registro de su tráfico, del más reciente al más antiguo, que puedes buscar, filtrar por resultado y tipo, y ordenar. Una fila es una búsqueda o una conexión. Un sandbox que realiza cientos en 15 segundos agrupa sus repeticiones en una sola fila, indicando cuántas representa, como **×40**. Para cambiar la lista de permitidos, usa la CLI, la API o MCP.

- **Un dominio es un nombre exacto o `*.` seguido de un dominio.** `api.github.com` permite solo ese nombre. `*.githubusercontent.com` permite `githubusercontent.com` y sus subdominios, como `raw.githubusercontent.com`. El host del sandbox comprueba qué sitio solicita cada conexión y se conecta a ese sitio él mismo, por lo que un dominio permitido no abre otros sitios que compartan su dirección. Un dominio abre HTTPS en el puerto 443 y HTTP en el puerto 80. HTTP/3 se rechaza, por lo que los clientes usan HTTPS sobre TCP en su lugar.
- **Una dirección o CIDR permite el acceso a lo que haya allí.** Tuist no comprueba a qué sitio solicita acceso una conexión hacia él, por lo que es preferible usar un dominio cuando las direcciones alojan varios sitios.
- **Se rechazan otros nombres y direcciones.** Una conexión a otra dirección o sitio falla de inmediato, y la resolución de otro nombre devuelve que no existe, por lo que el nombre nunca sale del host.
- **Tuist sigue funcionando.** La sandbox siempre se comunica con el servidor de Tuist y la caché de tu cuenta, por lo que los comandos de `tuist` y la caché de Tuist funcionan independientemente de lo que diga la lista de permitidos. [URLs de puertos](#https-ports) y [SSH](#ssh) alcanzan la sandbox a través de su host, no de su red, por lo que también siguen funcionando.
- **Un cambio se aplica de inmediato.** Un sandbox en ejecución recibe la nueva lista de permitidos en cuestión de segundos y cierra sus conexiones abiertas a destinos que ya no permite. Si antes no tenía lista de permitidos, o solo estaba en modo observación, todas sus conexiones web se cierran y se reconectan. Si está en pausa o archivado, la recibe al reanudarse. La lista de permitidos se mantiene durante las pausas, reanudaciones y archivados.
- **[Snapshots](#snapshots) la hereda.** Una sandbox creada a partir de una instantánea toma la lista de permitidos que tenía la sandbox cuando se tomó la instantánea, y una creación a partir de una instantánea no puede pasar la suya propia.
- **Solo IPv4** Las sandboxes no tienen dirección IPv6. Una lista de permitidos admite hasta 500 entradas.
- **Cambiar la lista de permitidos de un sandbox o leer su registro de tráfico requiere el mismo acceso que ejecutar comandos en él.** Consulta [Acceso](#security-access). La página de Network sigue mostrando a cada miembro los destinos de la cuenta y los sandboxes que llegaron a ellos.
- **Una cuenta puede realizar hasta 60 cambios por minuto** en las listas de permitidos de sus sandboxes y en sus [políticas](#egress-policies) en total, y 50 MB de estos cambios al día, límite que solo alcanzan las listas de permitidos muy largas. Superado ese límite, un cambio devuelve un error `rate_limited` con el tiempo de espera.
- **Las sandboxes de macOS aún no admiten una lista de permitidos.**

### Lo que una lista de permitidos no detiene {#egress-limits}

Tuist lee el nombre del sitio que solicita una conexión, pero no descifra lo que sigue. Esto deja algunas vías para que el código envíe datos al exterior:

- **A través de un sitio permitido.** El código que accede a `github.com` puede hacer push a cualquier repositorio para el que tenga credenciales.
- **Detrás de un sitio permitido.** Algunas redes de distribución de contenido aceptan una solicitud cifrada para uno de sus sitios a través de una conexión que solicitó otro. Muchas la rechazan, pero eso queda a su discreción.
- **A cualquier destino en una dirección o CIDR permitida.**

Mantén fuera del sandbox los secretos que el código no debería tener, sea cual sea su lista de permitidos.

### Crear la lista de permitidos en modo observación {#egress-observe}

Los gestores de paquetes y las herramientas de compilación acceden a más hosts de los que imaginarías, como un registro y su CDN. El modo observación los encuentra: la sandbox mantiene su acceso a internet y su registro marca lo que la lista de permitidos habría bloqueado.

1. Crea la sandbox con `--egress-observe` (API y MCP: `"mode": "observe"` en `egress`), con una lista de permitidos o `--no-internet`. O cambia una en ejecución con `tuist sandbox egress set <sandbox-id> --observe`.
2. Ejecuta el trabajo una vez.
3. Ejecuta `tuist sandbox egress log <sandbox-id>`. Lista cada nombre que la sandbox resolvió y cada dirección a la que se conectó, como `allowed`, `would block` o `denied`, e imprime el comando `tuist sandbox egress set` que aplica todo lo alcanzado. La API y MCP lo devuelven como `suggested_egress`.

- **El registro guarda las conexiones, no su contenido.** Conserva el nombre o la dirección, el puerto, el protocolo, el veredicto y un contador, y nunca lo que se envió.
- **El registro cubre sandboxes con una lista de permitidos**, aplicada u observada, y se conserva durante 30 días. Las resoluciones y conexiones aparecen unos 15 segundos después de ocurrir.

### Reutilizar listas de permitidos como políticas {#egress-policies}

Una política es una lista de permitidos con nombre que puede usar cualquier sandbox de Linux de tu cuenta, como `ci-github` para los hosts que necesita tu trabajo de CI. Una política puede ser la predeterminada de la cuenta, que obtiene un sandbox de Linux a menos que al crearlo se especifique otra política o su propia lista de permitidos. Los sandboxes de Linux de las sesiones de Claude, Gemini y Devin, y los orbs de Amp también la obtienen, a menos que [eliges otra política para ese agente](#egress-agents).

| Tarea | CLI | API | MCP |
| --- | --- | --- | --- |
| Listar políticas | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| Crear una política | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | `POST .../sandboxes/egress-policies` con `name`, `egress` y `default` | `create_sandbox_egress_policy` |
| Cambiar una política | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| Eliminar una política | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| Crear un sandbox con una política | `tuist sandbox create --egress-policy ci-github` | `POST .../sandboxes` con `"egress_policy": "ci-github"` | `create_sandbox` con `egress_policy` |
| Cambiar un sandbox a una política | `tuist sandbox egress set <sandbox-id> --policy ci-github` | `PUT .../sandboxes/{sandbox_id}/egress` con `{"egress_policy": "ci-github"}` | `update_sandbox_egress` con `egress_policy` |

En el panel, **Sandboxes → Red** enumera las políticas, y los administradores las crean, editan y eliminan allí. La **Red** pestaña en la página de un sandbox muestra la política que sigue.

- **Un sandbox copia las reglas de la política cuando se le asignan.** Editar una política solo afecta a los sandboxes creados o asignados a ella con posterioridad, por lo que el trabajo en ejecución nunca cambia de forma inesperada. Eliminar una política deja los sandboxes que la utilizaban con sus reglas actuales.
- **Las instantáneas siguen la política.** Un sandbox creado a partir de la instantánea de un sandbox que seguía una política obtiene las reglas de dicha política tal como están en el momento de la creación, o la copia de la instantánea una vez eliminada la política.
- **Las reglas propias de un sandbox rompen el vínculo.** Modificar directamente la lista de permitidos de un sandbox hace que deje de seguir una política.
- **Solo los administradores crean, modifican y eliminan políticas.** Los miembros pueden listarlas y asignarlas a sus sandboxes. Los nombres son letras minúsculas, dígitos y guiones, y una cuenta puede tener hasta 100 políticas.
- **`"egress": null` mantiene el acceso a internet** al crear en la API, incluso cuando la cuenta tiene una política predeterminada. Los sandboxes de macOS no siguen la predeterminada.

### Políticas para sesiones de agentes {#egress-agents}

Cada agente que conectes puede tener su propia política para los sandboxes de Linux de sus nuevas sesiones. Los administradores la eligen en **Ajustes → Integraciones**, junto a cada entorno de Claude o Gemini, bajo Devin, o bajo el proveedor de orbs de Amp. Para un entorno de Claude Code, establece `egress_policy_id` con `PATCH .../sandboxes/agent-environments/{agent_environment_id}`. Un agente sin política propia obtiene la predeterminada de la cuenta, y también lo hace aquel cuya política eliminas.

Una sesión siempre se comunica con Tuist y con los hosts que necesita su propio agente, independientemente de lo que diga la política:

| Agente | Siempre permitido |
| --- | --- |
| Claude Code | `api.anthropic.com`, que también transporta su tráfico de Git |
| Claude Managed Agents | `api.anthropic.com`, y `github.com` cuando la sesión especifica un repositorio de GitHub |
| Gemini Managed Agents | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai` y la puerta de enlace que Devin asigna a la sesión |
| Orbs de Amp | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` y `github.com` |

- **`github.com` significa todo GitHub**, no solo el repositorio de la sesión, por lo que un agente que acceda a él también podría hacer push a un repositorio para el que tenga credenciales.
- **Todo lo demás debe estar en la política**, como registros de paquetes u otro host de Git. Usa [modo de observación](#egress-observe) para averiguar a qué acceden tus sesiones antes de aplicar una política.
- **Devin puede establecer la suya propia.** La <.localized_link href="/guides/features/sandboxes/devin#network-policy">política de red de Devin</.localized_link> de la sesión reemplaza la tuya.
- **Las sesiones existentes mantienen sus reglas.** Una nueva selección se aplica a las sesiones que se inicien a partir de entonces. Los scripts de configuración y las precompilaciones que preparan la instantánea de un repositorio se ejecutan sin política.

## Sandboxes persistentes {#persistent}

Un sandbox persistente es una máquina Linux que conservas: no tiene tiempo de vida limitado, se pone en reposo cuando no se usa y se reactiva cuando vuelves a usarla. Utiliza uno para un entorno de desarrollo de larga duración o para un agente que vuelve a la misma máquina a lo largo de varios días, como <.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>.

| Tarea | CLI | API | MCP |
| --- | --- | --- | --- |
| Crear uno | `tuist sandbox create --persistent` | `POST /api/accounts/{account_handle}/sandboxes` con `{"persistent": true}` | `create_sandbox` con `persistent: true` |
| Eliminarlo tras un mes inactivo | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | `create_sandbox` con `persistent: true, retention_days: 30` |
| Ejecuta un servidor que le permita entrar en suspensión | `tuist sandbox exec <sandbox-id> --background -- <command>` | `POST .../sandboxes/{sandbox_id}/commands` con `{"background": true}` | `start_sandbox_command` con `background: true` |
| Despiértalo cuando se abra su URL | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | `expose_sandbox_port` con `wake: true` |

- **Se duerme cuando está inactivo** Sin ningún comando, sesión exec o SSH en ejecución, se pausa como cualquier sandbox. Tras unas horas en pausa, sus archivos, y su memoria cuando es posible, se mueven al almacenamiento de objetos, para que no ocupe el disco de ningún host mientras duerme.
- **Cualquier comando lo despierta** Uno en pausa se reanuda en menos de un segundo. Uno dormido en el almacenamiento se restaura en cualquier host con espacio, en unos 15 segundos en la mediana y 45 segundos en el percentil 90; conserva sus procesos en ejecución si su memoria se almacenó, y en caso contrario arranca con sus archivos.
- **Los comandos en segundo plano no lo mantienen despierto.** Inicia un servidor de larga duración, como un servidor de desarrollo o el servidor de un agente, con `background: true`: no tiene tiempo de espera, no se cancela al llegar al límite de 24 horas y no impide que el sandbox entre en suspensión. Su proceso se suspende junto con el sandbox y continúa cuando este despierta, siempre que su memoria se haya almacenado. No recibe credenciales de Tuist, por lo que no puede usar la caché de tu cuenta. Los comandos en segundo plano son solo para sandboxes persistentes y no aceptan `timeout_ms`.
- **Un puerto expuesto puede despertarlo.** Expón un puerto con `wake=true` y una solicitud a su URL despertará el sandbox en lugar de responder que está dormido; la solicitud espera mientras el sandbox se reanuda o se restaura. Combínalo con un comando en segundo plano para que la aplicación esté en ejecución cuando el sandbox despierte. Cualquiera que pueda alcanzar la URL puede despertar el sandbox, incluido cualquier usuario en internet cuando el puerto es público, y pagas por el tiempo que esté en ejecución.
- **Nunca se elimina por inactividad**, solo cuando lo eliminas o eliminas tu cuenta, a menos que configures `retention_days` al crearlo: entonces se elimina una vez que ha estado inactivo esa cantidad de días sin activarse. Si ha dado error, se elimina igualmente después de 30 días.
- **Se ejecuta como máximo 24 horas seguidas** Un sandbox persistente que se ha ejecutado durante 24 horas sin pausarse tiene sus comandos cancelados y se pausa con sus archivos, como un Amp Orb; el siguiente comando lo despierta.
- **Si no lo usas en una semana, duerme más lejos** Tras siete días dormido, su archivo se mueve a un almacenamiento de objetos con copias redundantes, y despertarlo puede tardar un poco más.
- **No tiene tiempo de vida**, así que no acepta `lifetime_seconds` y no hay nada que extender. Los comandos mantienen sus propios tiempos de espera.
- **Solo para Linux** La memoria de un Mac solo se puede restaurar en el host que la guardó, por lo que los sandboxes de macOS mantienen su tiempo de vida.
- **Pagas por su almacenamiento mientras duerme** Consulta [Precios](#pricing).

## Snapshots {#snapshots}

Un snapshot guarda los archivos de un sandbox, para que puedas crear nuevos sandboxes que comiencen con ellos: configura un proyecto una vez y luego dale a cada tarea del agente una copia nueva. Contiene los discos del sandbox, no su memoria, por lo que los procesos en un nuevo sandbox comienzan desde cero.

| Tarea | CLI | API | MCP |
| --- | --- | --- | --- |
| Crear un snapshot de un sandbox | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`, opcionalmente con `name` y `expires_in_seconds` | `create_sandbox_snapshot` |
| Crear un sandbox a partir de un snapshot | `tuist sandbox create --snapshot <snapshot-id>` | `POST /api/accounts/{account_handle}/sandboxes` con `{"snapshot_id": "<id>"}` | `create_sandbox` con `snapshot_id` |
| Listar o mostrar instantáneas | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| Eliminar una instantánea | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **El sandbox continúa ejecutándose.** Un sandbox de Linux en ejecución se pausa brevemente mientras se guardan sus discos, y sus procesos continúan. Un Mac en ejecución se reinicia, por lo que sus procesos se detienen.
- **Se guarda una instantánea en el host donde se ejecuta el sandbox.** Cuando ese host tiene poco espacio en disco, el servidor dedica hasta 25 segundos a liberar espacio. Si aun así el host no tiene espacio, la solicitud falla con `host_disk_full` y el sandbox permanece sin cambios. Inténtalo de nuevo en unos minutos.
- **Una nueva sandbox ejecuta la plataforma, la imagen, el tamaño del disco y [lista de permitidos de salida](#egress).** Aún puedes elegir su configuración y tiempo de vida.
- **Un sandbox creado a partir de una snapshot siempre tiene sus archivos.** El estado de un snapshot es `saving` hasta que se carga en el almacenamiento, por lo general en unos pocos minutos, y pasa a `ready` cuando cualquier host puede restaurarlo. Mientras está `saving`, solo el host que lo guardó puede restaurarlo: si ese host no tiene espacio, la creación espera hasta 25 segundos y luego falla con `snapshot_host_busy`. Espera a que el estado sea `ready` antes de crear varios sandboxes a partir de un nuevo snapshot. Cualquier otro error devuelve `snapshot_restore_failed`. Ninguno de los dos casos crea un sandbox vacío en su lugar.
- **Un snapshot se conserva durante una semana por defecto.** Establece `expires_in_seconds` para conservarlo desde una hora hasta 30 días. Una cuenta puede almacenar hasta 20 snapshots.
- **Solo los sandboxes que creas con la CLI, la API o MCP pueden tener snapshots**, por alguien que pueda ejecutar comandos en ellos. Crear un sandbox a partir de un snapshot sigue la misma regla que acceder al interior del sandbox del que se tomó, incluyendo [acceso solo para el creador](#creator-only).

## Precios {#pricing}

Pagas por los sandboxes mientras se ejecutan. Los sandboxes en pausa y archivados son gratuitos, y su disco también, excepto un [sandbox persistente](#persistent) dormido en el almacenamiento. Las instantáneas son gratuitas, por ahora.

- **macOS**: $0.05 por minuto, igual que un minuto de runner de macOS, sea cual sea la configuración del sandbox. Un Mac aloja dos sandboxes como máximo, por lo que las configuraciones más pequeñas cuestan lo mismo.
- **Linux**: se tarifica según la tabla de precios de runners de Linux, $0.048 por hora de vCPU más $0.006 por hora y GiB de memoria. Un sandbox de Linux se factura por la CPU que usa, pero nunca por menos de su [garantía](#guaranteed-cpu), y por la memoria de su configuración, o más si su VM tiene más. Una hora de 2 vCPU / 8 GiB cuesta lo mismo que una hora en el runner de Linux de 2 vCPU / 8 GB, $0.144.
- **<.localized_link href="/guides/features/simulators">Simuladores y emuladores en la nube</.localized_link>**: $0.02 por minuto por cada simulador de iOS o emulador de Android, desde su arranque hasta que se elimina. La máquina Mac o Linux en la que se ejecuta no se factura. Un minuto de simulador de iOS consume 0.4 minutos gratuitos de macOS, por lo que 100 minutos gratuitos de macOS cubren 250 minutos de simulador; un minuto de emulador consume los minutos gratuitos de Linux según su valor. La página de uso muestra los simuladores en su propia tarjeta.
- **Almacenamiento de sandboxes persistentes**: los archivos de tus [sandboxes persistentes](#persistent) dormidos en el almacenamiento son gratuitos hasta un total de 10 GiB, y luego cuestan $0.03 por GiB-mes para el resto, según su tamaño almacenado. Dos sandboxes dormidos de 20 GiB cada uno conservados durante un mes completo cuestan (40 − 10) × $0.03 = $0.90.

Los sandboxes comparten con los runners los minutos gratuitos mensuales de <.localized_link href="/guides/features/runners">runner</.localized_link> de tu cuenta: 100 minutos de macOS y 2500 minutos de Linux. Un minuto de Mac consume un minuto gratuito de macOS. El uso de Linux consume los minutos gratuitos de Linux según su valor, a $0.0024 por minuto. El uso del sandbox aparece en tu factura como cómputo de runner, y la página de Uso de tu cuenta lo detalla mes a mes.

Cuando una cuenta gratuita agota su asignación, Tuist cancela los comandos en ejecución y pausa sus sandboxes en la siguiente comprobación de uso. Los sandboxes en pausa conservan sus archivos durante el periodo habitual [retención](#security-retention). Puedes crear y reanudar sandboxes el próximo mes o después de actualizar tu plan.

En tuist.dev, la asignación gratuita es de una por persona: cada creador de Amp verificado puede ejecutar Orbs gratis en una sola cuenta de Tuist al mes (según el calendario UTC), concretamente en la primera cuenta donde ejecute un Orb durante ese mes. Los Orbs que se ejecuten en cualquier otra cuenta gratuita durante ese mes se pausarán y no podrán crearse ni reanudarse. Las cuentas de pago y las pruebas activas de runners están exentas. Si necesitas usar otra cuenta, actualízala o ponte en contacto con el equipo de soporte para solicitar una revisión de facturación.

Cada cuenta puede crear hasta 10 sandboxes por minuto. [Contáctanos](mailto:contact@tuist.dev) cuando necesites límites más altos.

## Limitar sandboxes por miembro {#member-limit}

Los límites de sandboxes de tu organización se aplican al conjunto de sus miembros. Para evitar que un miembro lo use todo, un administrador de la organización también puede limitar cuántos sandboxes puede ejecutar cada miembro a la vez:

- **Panel**: Ajustes → Sandboxes. Activar **Limitar sandboxes en ejecución por miembro**, introduce el número y guarda.
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings` muestra la configuración actual.
- **API y MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` con `member_limit_enabled` y `running_sandboxes_per_member`, o la herramienta `update_sandbox_settings`.

El límite cuenta los sandboxes de Linux y los Mac conjuntamente. Los sandboxes pausados y archivados no cuentan, por lo que un miembro que haya alcanzado el límite puede pausar o eliminar uno para iniciar otro. Un sandbox cuenta para el miembro que lo creó, ya sea a través del dashboard, la CLI, la API o MCP, una sesión de agente que Tuist inició para él, o un Amp Orb cuyo correo electrónico verificado coincide con su cuenta. Amp le dice a Tuist quién inició un Orb solo aproximadamente un minuto después de que arranque, así que hasta entonces los Orbs cuyo creador aún no se conoce comparten el límite de un miembro; un Orb que no puede iniciarse espera a que haya espacio, como ocurre con los límites de la organización. Los sandboxes creados con un token de cuenta y las sesiones de Claude Code no se pueden asociar a un miembro, por lo que solo se les aplican los límites de la organización. Un miembro que alcance el límite recibe un error `member_limit`. Desactivar el límite conserva el número para la próxima vez.

El límite restringe la cantidad de sandboxes que cada miembro puede ejecutar a la vez. No limita lo que gastan en un mes, lo cual tu organización paga como una sola cuenta.

## Limitar el acceso a la sandbox a su creador {#creator-only}

De forma predeterminada, cualquier miembro de la organización puede ejecutar comandos en cualquiera de sus sandboxes. Un administrador de la organización puede limitar este acceso al creador de cada sandbox:

- **Panel**: Ajustes → Sandboxes. Activar **Limitar el acceso a la sandbox a su creador**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **API y MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` con `creator_only_access`, o la herramienta `update_sandbox_settings`.

Mientras esté activada, solo quien haya creado un sandbox puede ejecutar comandos en él, leer y escribir sus archivos, reenviar o exponer sus puertos, abrir una terminal en él, usar sus simuladores y cambiar su [lista de permitidos](#egress) o leer su registro de tráfico, tanto a través de la CLI como de la API y MCP. Eso incluye a los administradores: los miembros y administradores aún pueden listar, ver, pausar, reanudar, archivar y eliminar cualquier sandbox, pero no pueden acceder al interior de uno creado por otra persona. Un sandbox creado con un token de cuenta solo puede ser accedido con ese mismo token. Los sandboxes creados antes de que se registrara el token, y aquellos que una Amp orb o una sesión de Claude Code crearon con sus propias credenciales, no registran ningún creador, por lo que nadie puede acceder a su interior mientras esta opción esté activada. Los sandboxes que alojan una integración mantienen su propia regla: solo los administradores pueden acceder a su interior. Una solicitud rechazada devuelve un error `forbidden`.

## Medir el tiempo de configuración y el coste total {#measure-value}

Comienza con un repositorio y su comando normal de compilación o test. Compara el mismo commit, toolchain, forma de la máquina y comando antes y después de un cambio, como habilitar una caché compartida compatible o preparar un [Mac listo](#ready-macs). Registra estos casos por separado:

- **Nuevo sandbox sin una instantánea del repositorio:** tiempo desde la solicitud hasta la primera compilación exitosa, incluyendo las esperas por capacidad, arranque, checkout, configuración y compilación.
- **Nuevo Mac con una instantánea del repositorio coincidente:** el mismo tiempo de extremo a extremo, más el coste del commit de la instantánea y la preparación. Si falta una instantánea, se toma la ruta de primer uso en su lugar.
- **Sesión reanudada:** tiempo desde la reanudación hasta la compilación exitosa con archivos y productos de compilación retenidos. Este no es un resultado de arranque en frío.
- **Cambio en el código fuente en una sesión existente:** tiempo de sincronización y compilación después de una edición representativa, con los aciertos, fallos y transferencias de caché observados cuando estén disponibles.

Repite cada caso e informa del número de muestras, la mediana y el tiempo observado más lento, incluyendo los fallos y los rechazos por capacidad en el registro. Mantén explícito el estado de la instantánea y el estado de la caché: los productos de compilación retenidos, las salidas de instantánea restauradas y las descargas de caché remota son formas diferentes de reutilización. Una compilación repetida rápida no establece un primer uso rápido.

Compara los cargos totales para la misma carga de trabajo, incluyendo el uso de sandboxes en ejecución, precompilaciones, tráfico de caché y cualquier cargo de CI restante. Utiliza los [términos de facturación](#pricing) y la página de Uso de tu cuenta; las garantías de CPU de Linux también son suelos de facturación. Los sandboxes pausados no incurren en cargos de cómputo en ejecución, pero esto por sí solo no establece una factura total más baja. Mantén los requisitos previos específicos del sistema de compilación de la <.localized_link href="/guides/features/cache">guía de caché</.localized_link>; una VM de Linux o macOS no implica paridad de funcionalidades entre toolchains.

## Seguridad {#security}

### Aislamiento {#security-isolation}

- Cada sandbox es su propia máquina virtual con su propio kernel. Los sandboxes no comparten sistema de archivos, memoria ni procesos entre sí ni con los trabajos de CI.
- Los sandboxes se ejecutan en máquinas dedicadas gestionadas por Tuist, la misma flota que los <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>.
- Un sandbox puede acceder a internet a menos que tú o la [política predeterminada](#egress-policies) le asignen una [lista de permitidos de salida](#egress), que limita un sandbox de Linux a las direcciones y dominios que especifiques, o solo a Tuist. Una lista de permitidos tiene [límites](#egress-limits), por lo que trata lo que un agente puede acceder desde ella como lo harías con un trabajo de CI.
- Las sandboxes no pueden comunicarse entre sí, ni con los hosts en los que se ejecutan, ni con los servicios internos de Tuist.

### Cifrado {#security-encryption}

- **En tránsito:** todo lo que envías o recibes de un sandbox, a través de la CLI, la API o MCP, viaja por TLS.
- **Discos y memoria:** en Linux y macOS, los discos de un sandbox y la memoria de un sandbox en pausa residen en un volumen cifrado en cada máquina. Cada máquina tiene su propia clave, que los servidores de Tuist liberan cuando la máquina arranca.
- **Los archivos y snapshots de Linux** se cifran en la máquina con una clave para tu cuenta antes de subirse, por lo que permanecen cifrados dondequiera que se almacenen.
- **Los archivos y snapshots de macOS** siguen la configuración de cifrado propia del almacenamiento. Próximamente habrá una clave para tu cuenta, como en Linux.
- **Las credenciales de integración**, como un token de proveedor de Amp o una clave de entorno de Claude o Gemini, se almacenan cifrados y nunca se vuelven a mostrar.

Si tu cuenta almacena sus artefactos en su propio bucket de S3, los archivos de los sandboxes también van allí, cifrados como se indicó anteriormente, y se aplica además la configuración propia de ese bucket.

### Retención de datos {#security-retention}

- **El registro de un comando** (el comando, su directorio de trabajo, estado y código de salida) se conserva durante 7 días después de que finalice. Tuist no almacena las variables de entorno que pasas a un comando.
- **El stdin, stdout y stderr de un comando** permanecen en el propio disco del sandbox y se eliminan con él.
- **Un sandbox pausado o con error durante 30 días se elimina**, con sus discos y archivo. [Sandboxes persistentes](#persistent) se conservan mientras están inactivos, por mucho tiempo que sea, hasta que los elimines; si ha dado error, se elimina después de 30 días. Los orbs de Amp siguen a Amp: los orbs de Linux se conservan hasta que Amp los elimina, y los orbs de macOS se eliminan después de 7 días.
- **Un snapshot se conserva durante una semana por defecto.** Consulta [Snapshots](#snapshots).
- **Eliminar un sandbox borra sus discos, memoria y archivo.** Elimina los sandboxes cuando termines con ellos para borrar antes su contenido.

### Acceso {#security-access}

- Las sandboxes pertenecen a una cuenta y cualquiera de sus miembros puede usarlas y gestionarlas, a menos que un administrador [limite el acceso a su creador](#creator-only). Los tokens de cuenta necesitan el scope `account:sandboxes:write` para ejecutar comandos o leer su salida.
- Los sandboxes que alojan una integración, como una Amp orb o una sesión de Claude Code, guardan el trabajo y las credenciales de esa sesión: los miembros pueden verlos, pausarlos, reanudarlos, archivarlos y eliminarlos, pero solo los administradores pueden ejecutar comandos en ellos, subirles archivos y cambiar su [lista de permitidos](#egress) o leer su registro de tráfico. Solo los administradores conectan integraciones. Las sesiones de una integración solo acceden a los sandboxes de la cuenta a la que está conectada la integración.
- Un pequeño número de ingenieros de Tuist con acceso a la infraestructura puede acceder a los datos del sandbox mientras operan el servicio o investigan un problema.

Para reportar una vulnerabilidad, envía un correo a [incidents@tuist.dev](mailto:incidents@tuist.dev). Para otras preguntas de seguridad, envía un correo a [contact@tuist.dev](mailto:contact@tuist.dev).
