---
{
  "title": "Workflows",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Prueba cada pull request y despliega cada push. Escríbelo en Struo y ejecútalo en los runners de Tuist."
}
---
# Workflows {#workflows}

Los Workflows prueban, compilan y despliegan tu código cuando cambia. Los escribes en [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows) y declaras qué se ejecuta con `trigger` en el `struo.star` en la raíz de tu repositorio. Cuando alguien hace un push o abre una pull request, Tuist ejecuta los targets que nombran los triggers coincidentes, cada uno en su propio <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link>, y reporta el resultado como un check de GitHub.

> [!NOTE]
> Los Workflows están en acceso anticipado. Contáctanos para activarlos en tu cuenta.

## Requisitos {#requirements}

- La GitHub App de Tuist instalada para tu organización, con acceso al repositorio.
- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> con un perfil de runner para Linux, en el que se planifica cada ejecución, y un perfil para macOS si un target lo necesita.
- Una GitHub App que recibe los eventos `push` y `pull_request` y puede leer el contenido del repositorio. Consulta los <.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">permisos de la App para Workflows</.localized_link>.

## Inicio rápido {#quick-start}

Declara un target y los triggers que lo ejecutan en el `struo.star` de la raíz:

```python
LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

genrule(
    name = "checks",
    srcs = ["checks.sh"] + glob(["lib/**", "test/**"]),
    outs = ["checks.log"],
    cmd_bash = "bash $(location checks.sh) && touch $@",
)

trigger(
    id = "pull-requests",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "checks", "verb": "build", "configuration": LINUX}],
)
```

Fusiona los cambios en tu rama por defecto. La siguiente pull request ejecutará `checks`. No hay nada que activar: `struo.star` decide qué se ejecuta, y un commit sin él no ejecuta nada.

Los Workflows pertenecen a tu organización. Cada repositorio al que la GitHub App tenga acceso puede tenerlos, con o sin un proyecto de Tuist. Todas las ejecuciones están en la **Workflows** página.

## Eventos {#events}

| Evento | Qué lo inicia | Con qué `refs` coincide |
| --- | --- | --- |
| `vcs.change_proposed` | Se abre o reabre una pull request, recibe un nuevo commit o cambia de rama base | La rama en la que se fusionaría |
| `vcs.ref_changed` | Se hace push a una rama o etiqueta | La rama o etiqueta |
| `manual` | Una llamada a la API o al servidor MCP | La ref a ejecutar, la rama por defecto a menos que indiques otra |
| `schedule` | Lo mismo, con el evento `schedule` | Lo mismo |

Tuist aún no tiene su propio programador, por lo que un trigger `schedule` necesita algo que llame a la API en el momento adecuado.

## Máquinas {#machines}

Un evento inicia una ejecución. Tuist ejecuta cada entrada de `invoke` en un runner nuevo y propio, por lo que una ejecución puede compilar en Linux y macOS a la vez. Las entradas comienzan juntas y no pueden esperar unas a otras. Una ejecución pasa cuando todas pasan. Una entrada puede tardar hasta 60 minutos.

Una entrada con `"affected": True` y el verbo `test` ejecuta solo los tests que afecta el cambio. Cuando Tuist no puede determinar qué cambió, como en una rama nueva, los ejecuta todos.

Un runner es Linux `x86_64` o macOS `aarch64`, especificado en la `configuration` de la entrada.

## Sigue una ejecución en vivo {#graph}

La página de una ejecución dibuja todo lo que inició el evento como un único grafo de targets, y lo va completando a medida que comienzan, aciertan en la caché, pasan o fallan. Los targets que piden tus triggers están ahí desde el principio, incluso mientras esperan una máquina. Lo que se ejecuta primero está a la izquierda y los targets que pediste están a la derecha. Apunta a un target para ver qué espera y qué lo espera a él.

Las entradas que necesitan la misma dependencia la comparten en el grafo, y este muestra la máquina que la compiló. Un target compilado tanto en Linux como en macOS se dibuja una vez por cada uno, con el sistema bajo su nombre.

La mayoría de los targets de una compilación real son dependencias que trae tu gestor de paquetes. Por encima de 40 targets, el grafo dibuja los que generó cada uno de tus targets, como todos los crates de Cargo, como un único grupo que muestra su progreso y si algo en él falló. Si tus propios targets siguen siendo demasiados, agrupa por carpeta los que están más lejos del target que pediste.

Cambiar a **Línea de tiempo** para ver cuándo se ejecutó cada objetivo, qué se ejecutó al mismo tiempo y qué retrasó la ejecución.

### Logs {#logs}

Elige un objetivo en el gráfico, la línea de tiempo o la tabla para leer lo que imprimió, en vivo mientras se ejecuta. Una ejecución fallida se abre en el objetivo que falló. Cuando el gráfico solo dibuja un objetivo como parte de un grupo, la ruta bajo su nombre lleva desde el objetivo que solicitaste hasta él. Un log de más de 20 líneas tiene una búsqueda que muestra las líneas que coinciden.

Tuist conserva los logs durante 90 días, y hasta 16 MiB por cada objetivo. **Log completo**, junto al nombre de un objetivo, tiene todo lo que imprimió su máquina, como la salida de tu script `prepare`. Struo redacta los secretos que declara un objetivo, y Tuist oculta su propio token y los secretos que le dio al trabajo. Cualquier otra cosa que imprima un objetivo se almacena, así que no imprimas credenciales.

Solo los miembros de tu organización pueden leer los logs. Si tu organización es pública, cualquier persona que haya iniciado sesión en Tuist puede ver las ejecuciones y los objetivos de los repositorios que GitHub identificó como públicos cuando comenzó cada ejecución. Cambiar la visibilidad del repositorio afecta solo a las ejecuciones futuras. Las ejecuciones sin un registro de visibilidad permanecen privadas.

### Todos los objetivos {#targets}

La tabla debajo del gráfico lista cada objetivo, con lo que falló y lo que se ejecuta primero. Búscala o fíltrala por estado, y elige un objetivo para abrir su log. Un gráfico grande dibuja algunos objetivos como un grupo: elige uno para listar solo sus objetivos. La dirección de la página guarda tu elección, para que puedas compartirla.

El gráfico necesita que el repositorio esté [conectado a un proyecto de Tuist](#cache), porque Struo reporta su progreso allí. Sin uno, el gráfico solo tiene los objetivos que piden tus triggers, y su salida está en el log completo.

## Preparar el runner {#prepare}

Struo se instala por ti. Nombra un script que instale las otras herramientas que necesitan tus objetivos en el `tuist.toml` del repositorio:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare` es un script ejecutable, relativo a la raíz del repositorio, que se ejecuta antes del objetivo. `profile` nombra el perfil del runner. Sin él, Tuist toma el primer perfil de la cuenta por nombre que usa la imagen de Tuist. Ambos se leen de la rama por defecto.

El resultado de una acción de Struo se almacena en caché según sus entradas, que no incluyen las herramientas que instala `prepare`. Nombra el archivo que fija sus versiones como una entrada, para que una nueva versión ejecute la acción de nuevo.

Un runner empieza vacío, y Struo restaura las salidas de un objetivo en caché sin ejecutarlo. Una herramienta que el objetivo instaló en otro lugar, como en el directorio home, entonces falta, y un objetivo posterior que la necesita falla. Instala las herramientas en `prepare`, o haz que la herramienta sea una salida del objetivo que la instala:

```python
genrule(
    name = "prettier",
    srcs = ["prettier-version.txt"],
    outs = ["prettier"],
    cmd_bash = "npm install --global --prefix $@ prettier@$$(cat $<)",
)

genrule(
    name = "format",
    srcs = glob(["src/**/*.js"]),
    tools = ["prettier"],
    outs = ["format.log"],
    cmd_bash = "$(location prettier)/bin/prettier --check $(SRCS) > $@",
)
```

Una acción de Struo no hereda el entorno del runner. Establece lo que necesita un `genrule` con `env`, o haz que su script encuentre sus herramientas.

## Secretos {#secrets}

Un workflow que publica un paquete o despliega necesita una credencial. Guárdala en una <.localized_link href="/guides/features/remote-builds#secrets">bóveda</.localized_link>, y conecta la bóveda a los workflows del repositorio en **Ajustes > Bóvedas**, o con la CLI:

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

Solo las máquinas que **un push a la rama por defecto** inician reciben los secretos, como variables de entorno. Las pull requests, otras ramas, tags y ejecuciones iniciadas a través de la API o el servidor MCP nunca lo hacen, y su log lo indica. Volver a ejecutar un push de este tipo también los recibe, ya que ejecuta el mismo commit.

Cualquiera que pueda hacer push a la rama por defecto puede cambiar lo que ejecutan sus workflows, y por lo tanto leer los secretos. Protege la rama y exige revisiones antes de conectar una bóveda.

Un objetivo no ve el entorno del runner. Declara el secreto en un tipo de objetivo, que lo pasa a la única acción que lo necesita. Guárdalo como `release/publish.star`:

```python
npm_token = secret("npm", source = secret_from_env("NPM_TOKEN"))

def _publish_impl(ctx):
    run_action(
        argv = ["bash", ctx["attr"]["script"]],
        inputs = [ctx["attr"]["script"]],
        secrets = {"NPM_TOKEN": npm_token},
        cacheable = False,
    )
    return {"label_id": ctx["label"]["id"]}

publish_script = target_kind(
    docs = "Runs a script that publishes a release.",
    attrs = [attr("script", "string", required = True, docs = "Path of the script from the workspace root.")],
    verbs = [verb("run", ["default"])],
    impl = _publish_impl,
)
```

Luego ejecútalo cuando la rama por defecto cambie:

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

Sin el secreto, la acción falla en lugar de ejecutarse, así que no invoques un objetivo así desde el trigger de una pull request.

Declarar un secreto evita que llegue a otros objetivos por accidente. No es un muro entre ellos: cada objetivo de la misma entrada `invoke`, y su script `prepare`, se ejecuta en la misma máquina como el mismo usuario. Tuist y Struo ocultan los valores en los logs, pero no en los archivos que escribe un objetivo.

Dos bóvedas conectadas al mismo repositorio no pueden tener secretos con el mismo nombre. Cada entrega está en el <.localized_link href="/guides/features/remote-builds#secrets-access">log</.localized_link> de la bóveda, con el trabajo del runner que la recibió. Una conexión sigue al repositorio cuando GitHub lo renombra, y otro repositorio que tome el nombre antiguo no recibe nada.

## Pull requests y seguridad {#security}

- Los triggers de una pull request se leen de su commit base, así que una pull request no puede cambiar sus propios workflows. Un cambio en los triggers de `struo.star` surte efecto una vez que se fusiona.
- Las pull requests de forks no inician ejecuciones.
- Solo un push a la rama por defecto puede escribir en la caché de los proyectos conectados a su repositorio. Cada otra ejecución la lee.
- Solo un push a la rama por defecto recibe <.localized_link href="/guides/features/workflows#secrets">secretos</.localized_link>.
- Un commit más nuevo de una pull request cancela las ejecuciones de sus commits anteriores.

Para bloquear la fusión hasta que tus workflows pasen, exige la verificación `tuist/workflows/<branch>` en las reglas de protección de esa rama, como `tuist/workflows/main` para `main`. Cada rama base tiene su propia verificación, así que una pull request hacia otra rama con el mismo commit no puede pasar por ella. Un push también tiene su propia verificación, como `tuist/workflows (push to main)`. Una pull request que no inicia ningún trigger lo reporta como omitido, lo cual GitHub acepta.

## Usar la caché {#cache}

Conecta el repositorio a un proyecto de Tuist, luego nombra el proyecto en `struo.star` para que las máquinas y las ejecuciones reutilicen los resultados de las demás:

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

Un runner solo inicia sesión en los proyectos conectados a su repositorio, y en ninguno si no tiene uno.

## La API y el MCP {#api}

La [API](https://tuist.dev/api/docs) inicia, lista, lee, cancela y reejecuta ejecuciones. El <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP</.localized_link> tiene una herramienta para cada una. Los `jobs` de una ejecución son sus entradas `invoke`. Cada una tiene un `workflow_job_id`, que la API de runners y `tuist runner job logs` utilizan para devolver su log.

## Limitaciones {#limitations}

Los workflows aún no admiten dependencias entre entradas `invoke`, filtros de ruta, contenedores de servicio, artefactos subidos, colas de merge ni programaciones para `schedule`.
