---
{
  "title": "Proyecto Bazel",
  "titleTemplate": ":title · Primeros pasos · Guías · Tuist",
  "description": "Conecta un workspace de Bazel a Tuist para disfrutar de una caché remota compartida y análisis de compilaciones y tests en CI, sin cambiar ningún archivo BUILD."
}
---
# Proyecto Bazel {#bazel-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/bazel-project
```

:::

Sigue esta ruta para conectar un workspace de Bazel existente a Tuist. Tuist expone una [Remote Execution API](https://github.com/bazelbuild/remote-apis) caché a la que Bazel se conecta como caché remota, y un flujo de Build Event Service que convierte cada compilación y test en datos visibles en el panel. Para ver un resumen de lo que Tuist aporta a Bazel, consulta [Bazel con Tuist](https://tuist.dev/build-systems/bazel). Si vienes de otro proveedor de Bazel, las [BuildBuddy](https://tuist.dev/compare/buildbuddy) y [EngFlow](https://tuist.dev/compare/engflow) comparaciones explican los cambios.

Cada sección a continuación comienza con lo que falta hoy en día y luego te guía a través de la funcionalidad que cubre esa carencia.

## Requisitos previos

- Un workspace de Bazel (un `WORKSPACE` o `MODULE.bazel` en su raíz) y Bazel en tu `PATH`.
- La <.localized_link href="/guides/install-tuist">interfaz de línea de comandos de Tuist</.localized_link>.

## Conectar el workspace

Para una configuración impulsada por agentes, sigue la <.localized_link href="/guides/get-started#account-and-project">creación de cuenta y proyecto MCP</.localized_link> con `build_system: "bazel"`, luego llama a `get_bazel_integration_guide`. Esto vincula el proyecto existente en `tuist.toml`, configura Bazel a través de `tuist bazel setup` y verifica la evidencia de caché y compilación a través de MCP. Un `TUIST_TOKEN` autorizado o una identidad de carga de trabajo compatible evita el inicio de sesión en el navegador; la CLI de Tuist sigue siendo necesaria para la configuración y su asistente de credenciales.

Si prefieres una configuración interactiva:

Desde la raíz del workspace de Bazel, ejecuta `tuist init`. Tuist detecta el `WORKSPACE` / `MODULE.bazel` y ofrece **Integrar un workspace de Bazel**. Autentícate en el navegador y elige la cuenta que debe ser propietaria del proyecto.

```bash
tuist init
```

Si eliges la configuración por CLI en lugar de MCP, autentica primero la CLI y luego usa el formulario no interactivo:

```bash
tuist init --build-system bazel --name <project-handle> --account <account>
```

Una vez que init termina, Tuist:

1. Escribe un `tuist.toml` en la raíz del workspace con el identificador del proyecto.
2. Escribe un `.bazelrc.tuist` junto a tu `.bazelrc`, conectado a la región de caché de Tuist más cercana y autenticado a través de un asistente de credenciales por workspace.
3. Añade una línea `try-import %workspace%/.bazelrc.tuist` a tu `.bazelrc`.

Haz commit de la línea `try-import`. Es idéntica en cada máquina. Añade `.bazelrc.tuist` a tu `.gitignore`. La ruta del asistente de credenciales es por usuario y la región de caché es por ubicación, por lo que no debe compartirse.

Todo lo siguiente se activa automáticamente una vez que el workspace está conectado.

## Caché remota

La propia caché de disco local de Bazel se encuentra en `~/.cache/bazel` (o donde apunte `--disk_cache`). Un acierto de caché en la máquina de un desarrollador no llega a nadie más, y los contenedores de trabajos de CI comienzan con una caché vacía en cada ejecución.

La [Remote Execution API](https://github.com/bazelbuild/remote-apis) es el protocolo para extender esa misma caché a un endpoint compartido. Tuist lo entiende. Una vez que `.bazelrc.tuist` está en su lugar, Bazel omite las acciones cuyos resultados ya están en la caché compartida y los descarga en su lugar. El trabajo de una máquina beneficia a cualquier otra máquina que compile la misma revisión.

Verifícalo con dos compilaciones limpias sobre la misma revisión (localmente, o una local + una en CI):

```bash
bazel clean
bazel build //...
```

El resumen de la segunda ejecución debería reportar aciertos de caché. Abre **Caché** en el panel para ver las tasas de aciertos a lo largo del tiempo.

## Análisis de compilaciones y tests

El flujo de eventos de compilación de Bazel y los informes XML por test se emiten en cada invocación. Comparar las duraciones a nivel de target durante una semana, o detectar un test que se ha vuelto inestable en varias ejecuciones de CI, implica recopilar y agregar esos eventos en algún lugar.

El protocolo Build Event Service que Bazel ya emite está diseñado exactamente para eso. El archivo `.bazelrc.tuist` que escribió `tuist init` configura el flujo de BES hacia Tuist, por lo que los análisis de compilaciones y tests empiezan a fluir en el siguiente `bazel build` y `bazel test`. No hay nada más que configurar. Abre **Compilaciones** y **Tests** en el panel para ver los datos.

## Incorpora a tu equipo

Los aciertos de caché y los análisis se potencian con el número de personas conectadas al proyecto. Invita a tus compañeros a la organización desde la configuración de la cuenta en el panel y configura el <.localized_link href="/guides/integrations/authentication/sso">Single Sign-On</.localized_link> (Google, Okta, Microsoft) para que la incorporación sea un solo clic en lugar de un `tuist auth login` por persona.
