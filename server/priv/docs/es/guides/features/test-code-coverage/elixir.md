---
{
  "title": "Cobertura de código de Elixir",
  "titleTemplate": ":title · Cobertura de código · Funcionalidades · Guías · Tuist",
  "description": "Sube la cobertura de líneas de tu proyecto de Elixir con mix test --cover y haz un seguimiento por archivo, por aplicación y por commit."
}
---
# Cobertura de código de Elixir {#elixir-code-coverage}

La cobertura de código te indica qué líneas de tu código ejecutaron tus tests. El paquete de Hex sube la cobertura de líneas de cada ejecución de `mix test --cover`, y Tuist consolida las ejecuciones de un commit en una sola cifra, para el proyecto, cada aplicación OTP y cada archivo. La página de **Cobertura de código** muestra la cobertura por commit y como una tendencia para cada rama.

> [!IMPORTANTE]
> **Requisitos**
>
> - Completa la <.localized_link href="/guides/get-started/elixir-project">configuración compartida de Elixir</.localized_link>, que enruta `mix test` a través del paquete
> - tuist_ex 1.8.0 o posterior

## Configuración {#setup}

### Ejecuta tus tests con cobertura {#run-your-tests}

Pasa `--cover`, como lo harías con `mix test` sin Tuist:

```sh
mix test --cover
```

El paquete sube la cobertura junto con los resultados de los tests de la ejecución. Cuando la suite termina, también hace lo que hace la herramienta de cobertura de Mix, configurada con las mismas opciones de `test_coverage`:

- **Resumen.** Imprime la cobertura de cada módulo y el total. `summary: false` lo desactiva.
- **Umbral.** Falla la ejecución con el estado de salida 3 cuando el total cae por debajo del umbral, que es del 90% a menos que configures uno:

```elixir
def project do
  [
    test_coverage: [summary: [threshold: 80]]
  ]
end
```

Al igual que en Mix, el umbral pertenece al resumen, por lo que `summary: false` desactiva ambos. Para imprimir el resumen sin que falle la ejecución, establece `threshold: 0`. Los módulos listados en `test_coverage: [ignore_modules: [...]]` se excluyen del resumen y de la subida.

Tuist hace un seguimiento de la cobertura por commit, por lo que necesita tu proyecto en un repositorio de Git: una ejecución fuera de uno sube sus resultados de tests pero no la cobertura.

La cobertura se basa en el <.localized_link href="/guides/features/test-insights/elixir#git-history">historial de Git</.localized_link> que sube el paquete, el cual sitúa el commit en su rama. Las ejecuciones en integración continua siempre lo suben, y las ejecuciones con `--cover` lo suben en cualquier máquina. Con `--cover`, el paquete también encuentra dónde se ramificó un pull request: obtiene la rama base y profundiza un clon superficial tanto como sea necesario. En la integración continua, un checkout superficial también se profundiza, sin los contenidos de los archivos, hasta que alcanza los commits que Tuist ya tiene, por lo que un commit nunca se sube sin el padre en el que se asienta. Establece `TUIST_GIT_UNSHALLOW_ENABLED=false` para evitar que contacte con el remoto.

### Rutas de cobertura {#coverage-paths}

Por defecto, Tuist mide cada archivo de tu repositorio que ejecutan tus tests. Cuando el repositorio alberga otros proyectos también, como hace un monorepo, limita la cobertura y la <.localized_link href="/guides/features/selective-testing/elixir#monorepos">selección de tests basada en cobertura</.localized_link> a los archivos que pertenecen a tu proyecto con `paths`:

```elixir
def project do
  [
    tuist: [
      coverage: [paths: ["**", "../shared/**", "!lib/generated/**"]]
    ]
  ]
end
```

- **Patrones.** Globs relativos al directorio de tu `mix.exs`, por lo que `**` es todo el proyecto y `../shared/**` alcanza un directorio hermano. `*` y `?` se mantienen dentro de un directorio, y `**` coincide con cualquier número de directorios.
- **Exclusiones.** Un patrón que empieza con `!` excluye los archivos con los que coincide, y tiene prioridad sobre los demás patrones. Una lista con solo exclusiones mantiene todo lo demás.
- **Dependencias de ruta.** Cuando `paths` tiene al menos un patrón que no es una exclusión, los directorios `lib` y `priv` de cada dependencia de ruta dentro del repositorio se añaden por ti.

Los archivos fuera de `paths` nunca se almacenan, por lo que no aparecen en ninguna cifra, en la lista de archivos ni en el registro por test que lee la selección. La selección descarta un archivo modificado fuera de `paths` antes de comprobar los archivos rastreados, por lo que los archivos rastreados por defecto de Tuist solo coinciden dentro de tus rutas (consulta <.localized_link href="/guides/features/selective-testing/elixir#monorepos">Monorepos</.localized_link>). Cuando omites `paths`, no se filtra nada.

Cambiar `paths` no hace que un commit esté incompleto ni fuerza una ejecución completa. Los archivos que añades empiezan a contar desde la siguiente ejecución que los mida.

### Ejecuciones fragmentadas {#sharded-runs}

Cuando <.localized_link href="/guides/features/test-sharding/elixir">fragmentas tus tests</.localized_link>, ejecuta cada fragmento con `--cover`:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix tuist.test --cover
```

En un runner nuevo, usa el comando bootstrap de la <.localized_link href="/guides/features/test-sharding/elixir#test-phase">fase de tests</.localized_link> de la guía de fragmentación, lo que evita que Mix compile cada dependencia antes de que el fragmento descargue su build, y añádele `--cover`.

Un fragmento reporta solo su propia cobertura y no comprueba el umbral, ya que ejecuta parte de la suite. Tuist fusiona los fragmentos de una ejecución en una sola cifra.

Cada fragmento añade los contadores de cobertura al build que descarga. Para hacerlo solo una vez en su lugar, pasa `--cover` también a la fase de build:

```sh
MIX_ENV=test mix tuist.test.build --shard-max 5 --cover
```

Omitelo cuando mantengas el directorio de build entre ejecuciones del pipeline y lo reutilices en ejecuciones que no recopilan cobertura, para que ese build se mantenga sin contadores.

### Completa cada commit en CI {#complete-each-commit}

La cobertura de un commit a menudo proviene de varios trabajos: uno por fragmento, por versión de base de datos o por aplicación. Tuist no puede saber cuándo ha terminado de reportar el último de ellos, así que díselo. Una vez que cada trabajo de tests para un commit ha terminado, ejecuta esto en un trabajo que dependa de todos ellos:

```sh
MIX_ENV=test mix tuist.coverage.complete
```

En GitHub Actions, por ejemplo:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: MIX_ENV=test mix tuist.coverage.complete
```

Por defecto, un job se omite si uno del que depende falla o se omite. `!cancelled()` lo ejecuta de todos modos: los tests que fallaron siguen reportando su cobertura. Es preferible a `always()`, que también completa el commit de un workflow cancelado antes de que se ejecuten todos sus tests. En otros proveedores de CI, configura el job para que se ejecute sin importar el resultado de los jobs de tests.

La tarea lee el commit de `GIT_COMMIT` o del `HEAD` del checkout; pasa `--commit <sha>` para nombrar otro. Hasta que un commit esté completo, su cobertura se muestra como **En progreso** y se mantiene fuera de la tendencia de su rama.

Completa el commit en el que se ejecutaron tus tests. En el evento `pull_request` de GitHub, ese es el commit de merge que `actions/checkout` clona, no el head del pull request, así que no pases `github.event.pull_request.head.sha` a `--commit` a menos que tus jobs de tests también lo clonen.

Si nada completa un commit, Tuist lo completa dos horas después de su última carga. La cobertura que llega más tarde sigue contando. Cuando para entonces falta un scheme que todos tus commits recientes tenían, el commit se **Incompleta**.

## Cómo funciona {#how-it-works}

### Contadores de líneas nativos {#native-line-counters}

La herramienta de cobertura de Mix recompila cada módulo para `cover` de Erlang al inicio de cada ejecución, lo que se vuelve lento en proyectos grandes. En su lugar, el paquete utiliza los contadores de líneas nativos del runtime. Solo recompila los módulos que un proceso de compilación modificó desde la última ejecución, cambia el runtime a esos contadores y los lee cuando termina la suite. La herramienta de cobertura de Mix se omite, pero se conservan su resumen y su umbral.

El paquete recurre a la herramienta de cobertura de Mix, con la misma carga, para:

- La raíz de un proyecto umbrella. Ejecuta los tests dentro de cada aplicación para contar de forma nativa.
- Un proyecto que define su propio `test_coverage: [tool: ...]`.
- Un runtime sin JIT, que no puede contar de forma nativa.

### Qué mide Tuist {#what-tuist-measures}

- **Aplicaciones.** Cada aplicación OTP es un target en el panel, con su propia cobertura.
- **Solo código de producto.** Los archivos en tus rutas de test son código de test. Tuist los almacena pero los excluye de todas las cifras.
- **Líneas por archivo.** Una línea cuenta una vez por archivo, sin importar a cuántos módulos pertenezca.
- **Funciones.** Cada línea pertenece a la función cuya cláusula comienza más cerca por encima de ella. Las funciones que genera el compilador o una macro, como `__info__/1` o `__schema__/1`, no se listan, pero sus líneas siguen contando para su archivo.
- **Plantillas.** Con el conteo nativo, una plantilla compilada en un módulo, como el `.html.heex` de un LiveView,, `embed_templates` o `EEx.function_from_file`, se mide como un archivo independiente, con sus propias líneas y sin funciones. La herramienta de cobertura de Mix no mide plantillas, por lo que el resumen y el umbral las excluyen.

Por lo tanto, las cifras de Tuist difieren del propio informe de cobertura de Mix en algunos aspectos: excluyen el código de test y cuentan las líneas por archivo en lugar de por módulo. El conteo nativo también incluye el código que se ejecuta mientras tu aplicación inicia, y excluye las líneas que el compilador demuestra que nunca se pueden ejecutar, las cuales la herramienta de Mix reporta como nunca cubiertas.

### Tests omitidos {#skipped-tests}

Tuist no puede trasladar la cobertura de los tests que una ejecución omite: el paquete registra lo que ejecutó la ejecución completa, no lo que ejecutó cada test. Por eso, cuando los argumentos de una ejecución omiten tests, con `--only`,, `--exclude`, `--failed`, `--stale`, `--name-pattern`, `--max-failures`, o archivos o líneas de test, la cobertura del commit es **Incompleta**, a menos que también se haya ejecutado una ejecución de la misma variante que no haya omitido nada. Dos ejecuciones que omiten tests cada una, como `--exclude slow` y `--only slow`, siguen dejando el commit incompleto, aunque juntas hayan ejecutado todos los tests.

Algunos tests se omiten a propósito y no dejan un commit incompleto:

- **Las exclusiones de tu test helper.** Los tests que `ExUnit.start(exclude: [...])` omite por defecto son la elección de tu proyecto sobre lo que su suite ejecuta por defecto, por lo que Tuist no los cuenta como faltantes. Ejecútalos en otro job, con `--include` o `--only`, para añadir su cobertura al commit.
- **Tests omitidos en el código** con `@tag :skip`.
- **Tests que omite la <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#quarantining">cuarentena</.localized_link>.** Se omiten como si hubieran sido eliminados, por lo que las líneas que solo ellos cubrían cuentan como no cubiertas.

### Commits completos e incompletos {#commit-status}

Cada commit en el panel tiene un estado:

| Estado | Significado |
| --- | --- |
| En progreso | Las ejecuciones han reportado cobertura, pero `mix tuist.coverage.complete` aún no se ha ejecutado para el commit, y su última carga fue hace menos de dos horas. |
| Completo | Todos los tests de las ejecuciones del commit se ejecutaron o se omitieron a propósito. |
| Incompleta | No se pudo determinar parte de la cobertura, por lo que la cifra es un límite inferior. |
| No medido | Ninguna ejecución reportó cobertura para el commit. |

La tendencia de una rama solo incluye commits completos. Un commit está incompleto cuando, por ejemplo:

- Cada ejecución de una variante omitió tests con sus propios argumentos.
- En cada ejecución de una variante faltaron algunos de sus shards.
- La cobertura de una variante solo provino de ejecuciones de CI en un checkout con cambios no confirmados.

Una variante es la etiqueta que pasas con `--scheme`, como una versión de base de datos. Las ejecuciones sin etiqueta son una sola variante. La cifra del commit fusiona todas las ejecuciones, pero Tuist comprueba la integridad de cada variante por separado, por lo que cada variante necesita una ejecución que no omita nada.

## Impacto en el rendimiento {#performance-impact}

Recopilar cobertura añade sobrecarga, por lo que las ejecuciones con `--cover` tardan más que las que no lo usan. La primera ejecución recompila tus módulos con los contadores de líneas; las siguientes solo recompilan lo que cambió, por lo que cuestan mucho menos. En proyectos grandes, el conteo nativo también es mucho más rápido que la herramienta de cobertura de Mix.

## Limitaciones {#limitations}

- **Sin informe HTML.** El conteo nativo no escribe ningún informe en el directorio `test_coverage: [output: ...]`, y la ejecución avisa si hay uno configurado. En su lugar, las páginas de archivos del dashboard muestran las líneas cubiertas.
- **Los reintentos no añaden cobertura.** Con los <.localized_link href="/guides/features/test-insights/flaky-tests/elixir#test-retries">reintentos de tests</.localized_link>, la cobertura es la del primer intento. Ese intento ya ejecutó los tests fallidos, por lo que las únicas líneas que faltan son aquellas a las que un test inestable llega en un reintento pero no en su primer intento.
- **Sin cobertura en pull requests desde forks.** La cobertura solo la suben las ejecuciones que se autentican con Tuist, y el CI suele ocultar los secretos y tokens de identidad a las pull requests abiertas desde forks, por lo que esas ejecuciones no reportan cobertura. Una vez fusionadas, el commit se ejecuta en tu rama con credenciales y reporta su cobertura como de costumbre.

## Consultar cobertura {#querying}

La **Cobertura de código** página muestra la cifra de cada commit, sus aplicaciones y sus archivos, con las líneas que cubrió cada ejecución. Los mismos datos están disponibles para los agentes a través del <.localized_link href="/guides/features/agentic-coding/mcp">servidor de Model Context Protocol</.localized_link>.
