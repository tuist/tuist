---
{
  "title": "Test sharding de Elixir",
  "titleTemplate": ":title · Test sharding · Funcionalidades · Guías · Tuist",
  "description": "Distribuye los tests de tu proyecto de Elixir en múltiples runners de CI con el test sharding de Tuist."
}
---
# Test sharding de Elixir {#elixir-test-sharding}

El paquete Hex de Tuist incluye soporte integrado para el sharding de tests de un proyecto de Elixir. Utiliza el servidor de Tuist para crear planes de shards equilibrados basados en datos de tiempos históricos, y compila tu proyecto una sola vez para que cada runner pueda pasar directamente a ejecutar los tests.

> [!IMPORTANT]
> **Requisitos**
>
> - Completa la <.localized_link href="/guides/get-started/elixir-project">configuración compartida de Elixir</.localized_link> antes de configurar los trabajos de shards de tu CI

## Cómo funciona {#how-it-works}

El test sharding sigue un flujo de trabajo de dos fases:

1. **Fase de compilación:** Tuist compila tu proyecto para testing, enumera tus archivos de test y crea un **plan de shards** en el servidor. El servidor utiliza datos históricos de tiempos de tests de los últimos 30 días para distribuir los tests entre los shards, de modo que cada shard tome aproximadamente la misma cantidad de tiempo. La fase de compilación sube el build y genera una **matriz de shards** que tu sistema de CI utiliza para lanzar runners en paralelo.
2. **Fase de tests:** Cada runner de CI recibe un **índice de shard**, descarga el build y ejecuta solo los tests asignados a ese shard.

> [!NOTE]
> En los runners de Linux de Tuist registrados, las compilaciones de shards pueden usar almacenamiento local de artefactos. Todos los shards que consuman este build deben ejecutarse en runners registrados en el mismo sitio; vuelve a ejecutar el build con el almacenamiento local deshabilitado al mover el flujo de trabajo a otros runners.

Los tests se distribuyen por archivo: todos los tests de un archivo se ejecutan en el mismo shard. Los tests que Tuist aún no ha visto reciben una estimación, por lo que los primeros planes de un proyecto están menos equilibrados que los posteriores.

## Fase de compilación {#build-phase}

Prepara los shards de tests usando la tarea `tuist.test.build`:

```sh
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix tuist.test.build --shard-max 5
```

Compila a través del alias instalado por la configuración compartida antes de invocar la
tarea de sharding. En un checkout en frío, Mix puede compilar dependencias mientras descubre
`tuist.test.build`, antes de que la caché de dependencias de Tuist tenga la oportunidad de restaurarlas.
La compilación explícita se ejecuta en el mismo entorno de tests que la tarea de sharding.

Esta tarea:
1. Compila el proyecto en el entorno de tests
2. Crea un plan de shards en el servidor de Tuist usando datos históricos de tiempos
3. Sube el build para que los shards no tengan que compilar de nuevo
4. Genera una matriz de shards para tu sistema de CI

### Opciones de compilación {#build-options}

| Opción | Descripción |
|--------|-------------|
| `--shard-max <N>` | Número máximo de shards (predeterminado: 2) |
| `--shard-min <N>` | Número mínimo de shards |
| `--shard-total <N>` | Número exacto de shards, en lugar de un rango |
| `--shard-max-duration <MS>` | Duración máxima objetivo por shard en milisegundos |
| `--shard-reference <REF>` | El nombre con el que los shards encuentran el plan |
| `--no-upload` | Planifica los shards sin subir el build; cada shard se compila por sí mismo |

Cualquier otro argumento se reenvía a `mix compile`.

La referencia del shard se deriva automáticamente de las variables de entorno de CI (`GITHUB_RUN_ID`, `CI_PIPELINE_ID`, `CIRCLE_WORKFLOW_ID`, `BUILDKITE_BUILD_ID`) o se puede establecer explícitamente mediante la variable de entorno `TUIST_SHARD_REFERENCE`. Fuera de estos proveedores, debes configurarla con un valor que compartan la fase de build y los shards de una misma ejecución del pipeline. En GitHub Actions, las referencias también incluyen el intento de ejecución: al volver a ejecutar solo los trabajos fallidos, pasa la referencia del trabajo de build original en lugar de derivar una nueva en los trabajos de shard.

## Fase de tests {#test-phase}

Cuando se establece `TUIST_SHARD_INDEX`, el paquete obtiene la asignación del shard desde el servidor, descarga el build y ejecuta solo los archivos de test asignados sin compilar. En un runner frío, inicializa el SDK y carga sus rutas antes de invocar la tarea:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test
```

Compilar el SDK en los procesos worker de Mix no lo carga en el proceso padre. El paso explícito `deps.loadpaths` evita que el descubrimiento de tareas compile las dependencias restantes antes de descargar el build. Esta forma de comando único preserva el alias de preparación de tests de tu proyecto. Si sus comandos de configuración activan la compilación, utiliza la secuencia de configuración separada que se muestra a continuación.

Cualquier archivo o directorio de tests que pases reduce aún más el shard: solo se ejecutan los archivos que están tanto en el shard como en tu selección. Un shard que termine sin tests finaliza correctamente.

Los resultados de todos los shards llegan al dashboard como una única ejecución de tests, y su **Shards** sección muestra cuánto tardó cada uno.

Si la configuración debe ejecutarse antes de los tests, descarga primero el build sin iniciar la aplicación:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
```

Ejecuta tu configuración en un proceso separado con la compilación desactivada. Por ejemplo, un proyecto Ecto puede crear y migrar sus bases de datos usando:

```sh
MIX_ENV=test mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
```

Mantén cualquier otra preparación específica del proyecto en esta fase. Tu alias de compilación también debe respetar `--no-compile` antes de realizar el trabajo de inicialización: Mix solo reenvía flags a la última tarea de un alias de lista, por lo que un `deps.compile` incondicional anterior se seguirá ejecutando. Consulta el alias protegido en <.localized_link href="/guides/features/cache/elixir-advanced#manual-compile-integration">integración manual de compilación</.localized_link>.

Luego carga el SDK restaurado sin compilación antes de ejecutar el shard. Esto también evita que el descubrimiento de tareas compile una dependencia de ruta cuando sus fuentes son más recientes que el build descargado:

```sh
MIX_ENV=test TUIST_SHARD_INDEX=0 mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

Ambos comandos necesitan la misma referencia de shard. `--prepare-only` requiere un build subido, y `--no-download` falla si falta el artefacto de aplicación preparado. `--no-download` omite explícitamente el alias de preparación de tests de tu proyecto, incluso en reintentos, e imprime un aviso cuando omite los pasos de configuración. Las ejecuciones normales mantienen sus alias, incluso cuando reenvías `--no-compile --no-deps-check`. Mantener las migraciones de base de datos en un proceso separado también evita advertencias de redefinición de módulos cuando los tests de regresión de migraciones cargan esos módulos por sí mismos.

Al probar diferentes entornos, pasa una etiqueta `--scheme` estable, como `--scheme clickhouse-current` o `--scheme clickhouse-floor`. Los resultados con diferentes etiquetas no se tratan como reejecuciones inestables de la misma configuración.

### Lo que necesitan los shards {#what-the-shards-need}

El build subido es el directorio `_build/test`. Cada runner de shard todavía necesita:
- El mismo checkout que la fase de build
- Las mismas versiones de Elixir y Erlang/OTP
- Las fuentes de las dependencias, de `mix deps.get`

El sharding desde la raíz de un proyecto umbrella aún no es compatible. Ejecuta ambas fases dentro de una de sus aplicaciones.

## Integración continua {#continuous-integration}

### GitHub Actions {#github-actions}

En GitHub Actions, la fase de build escribe los índices de shard en la salida `matrix` de su paso. Usa una estrategia de matriz para ejecutar los shards en paralelo:

```yaml
name: Tests
on: [pull_request]

env:
  MIX_ENV: test
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    name: Build test shards
    runs-on: ubuntu-latest
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix compile --warnings-as-errors
      - id: build
        run: mix tuist.test.build --shard-max 5

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        shard: ${{ fromJson(needs.build.outputs.matrix).shard }}
    env:
      TUIST_SHARD_INDEX: ${{ matrix.shard }}
    steps:
      - uses: actions/checkout@v4
      - uses: erlef/setup-beam@v1
        with:
          elixir-version: '1.18'
          otp-version: '27'
      - run: mix deps.get
      - run: mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.test --prepare-only
      # Ecto example: keep all project-specific test preparation here.
      # The project's compile alias must honor --no-compile (see above).
      - run: mix run --no-start --no-compile --no-deps-check -e 'Mix.Tasks.Ecto.Create.run([]); Mix.Tasks.Ecto.Migrate.run([])'
      - run: mix do deps.loadpaths --no-compile --no-deps-check + tuist.test --no-download
```

### Otros proveedores {#other-providers}

Fuera de GitHub Actions, la fase de build escribe el plan en `.tuist-shard-matrix.json`:

```json
{
  "reference": "gitlab-1234",
  "shard_count": 2,
  "shards": [
    {
      "index": 0,
      "test_targets": ["MyApp.AccountsTest", "MyApp.CheckoutTest"],
      "estimated_duration_ms": 41000
    },
    {
      "index": 1,
      "test_targets": ["MyAppWeb.PageControllerTest"],
      "estimated_duration_ms": 39500
    }
  ]
}
```

Usa `shard_count` para configurar tus trabajos en paralelo y asigna a cada trabajo su `TUIST_SHARD_INDEX`, desde `0` hasta `shard_count - 1`. En un proveedor del que Tuist no deriva la referencia, asigna también a cada trabajo el mismo `TUIST_SHARD_REFERENCE`.
