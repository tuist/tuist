---
{
  "title": "Elixir",
  "titleTemplate": ":title · Tests selectivos · Funcionalidades · Guías · Tuist",
  "description": "Omite los tests que tu cambio no puede afectar en un proyecto de Elixir, utilizando el código que cada test ejecutó en ejecuciones anteriores de mix test --cover."
}
---
# Tests selectivos para Elixir {#selective-testing-for-elixir}

El paquete de Hex puede omitir los tests que tu cambio no puede afectar. Antes de que se ejecute `mix test`, le pregunta a Tuist a qué tests puede llegar el cambio desde la última ejecución completa, basándose en el código que cada test ejecutó en ejecuciones anteriores, y ejecuta solo esos.

## Requisitos {#requirements}

- La <.localized_link href="/guides/get-started/elixir-project">configuración compartida de Elixir</.localized_link>, que enruta `mix test` a través del paquete
- <.localized_link href="/guides/features/test-code-coverage/elixir">Cobertura de código</.localized_link> en tus ejecuciones de CI, con `--cover` o `coverage: [enabled: true]`: las ejecuciones que corren todos los tests también registran qué código ejecutó cada test, que es lo que cada ejecución selecciona por
- Tu proyecto en un repositorio de Git
- **Ejecuciones completas de tests, con la frecuencia suficiente.** Una ejecución de todos los tests se convierte en una línea base, y una ejecución selectiva se compara con una reciente en el historial de su commit. Con el paquete Hex 1.8.0 o posterior, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden cuáles son esas ejecuciones de CI: por defecto, cada ejecución en tu rama por defecto. Con una versión anterior, configúralas tú mismo como [Ejecutar todos los tests tú mismo](#running-every-test-yourself) describe.

## Configuración {#setup}

Configura la estrategia de cobertura y activa la cobertura en las opciones de `tuist` de tu `mix.exs`:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true]
    ]
  ]
end
```

Luego ejecuta tus tests:

```sh
mix test
```

Un `mix test` local ejecuta todos los tests, como lo haría sin Tuist. Para seleccionar también en local, configura `local: true`:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, local: true],
      coverage: [enabled: true]
    ]
  ]
end
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` activa la selección local para una ejecución, y `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` la desactiva, sin importar lo que indique el proyecto. Una ejecución que omite tests muestra cuántos en su salida.

### Reglas de rama en CI {#branch-rules-on-ci}

En CI, las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link> de tu proyecto deciden si cada ejecución selecciona o corre todos los tests, y si registra lo que ejecutó cada test, para que el mismo `mix test` funcione en cada rama. Por defecto, las ejecuciones en tu rama por defecto corren todos los tests y registran lo que ejecutó cada uno cuando esa evidencia necesita actualizarse, y cualquier otra rama selecciona. Cambia las reglas en **Ajustes del proyecto → Selección de tests** en el dashboard. <.localized_link href="/guides/features/selective-testing#branch-rules">Reglas de rama</.localized_link> incluye ejemplos para un equipo que hace push directo a la rama por defecto, ramas de release y colas de merge.

Las reglas necesitan el paquete Hex 1.8.0 o posterior. Con una versión anterior, cada ejecución en CI selecciona, así que ejecuta todos los tests tú mismo como [Ejecutar todos los tests tú mismo](#running-every-test-yourself) describe.

### Archivos rastreados {#tracked-files}

Algunos archivos afectan a los tests sin aparecer en la cobertura, como los fixtures que lee un test. Un cambio en un archivo rastreado ejecuta todos los tests. Tuist rastrea estos archivos por defecto, en cualquier nivel del repositorio:

- `mix.exs` y `mix.lock`
- `config/**` y `test_helper.exs`
- `priv/repo/migrations/**`, ya que una migración cambia el esquema contra el que se ejecuta cada test de base de datos
- `.tool-versions`, `mise.toml` y `.mise.toml`

Añade los tuyos en `tracked_files`, como globs relativos a tu `mix.exs`. Un patrón que empieza por `!` excluye archivos, incluyendo los que Tuist rastrea por defecto:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, tracked_files: ["test/fixtures/**", "!config/dev.exs"]],
      coverage: [enabled: true]
    ]
  ]
end
```

> [!NOTE]
> **Los valores por defecto coinciden en cualquier lugar, tus patrones coinciden en tu proyecto**
>
> - **Los valores por defecto de Tuist** coinciden en cualquier nivel del repositorio: `**/mix.lock` coincide con el `mix.lock` de tu proyecto, de cualquier directorio superior y de cualquier otro proyecto en el repositorio.
> - **Tus patrones**, incluidas las exclusiones, son relativos al directorio de tu `mix.exs`. En un proyecto en `server/`, `test/fixtures/**` rastrea `server/test/fixtures/**`, y `!**/mise.toml` deja de rastrear los archivos `mise.toml` solo dentro de `server/`.
>
> Por lo tanto, una exclusión no puede evitar que los archivos de otro proyecto coincidan con un valor por defecto. Usa [rutas de cobertura](#monorepos) para eso.

### Monorepositorios {#monorepos}

Los archivos rastreados por defecto coinciden en cualquier nivel, por lo que en un repositorio que contiene otros proyectos, un cambio en el `mix.lock` o `mise.toml` de otro proyecto ejecutará todos tus tests. Nombra los archivos que pertenecen a tu proyecto con <.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">rutas de cobertura</.localized_link>:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, paths: ["**", "../shared/**"]]
    ]
  ]
end
```

Tuist las aplica en dos pasos:

1. **Primero las rutas.** Los archivos modificados fuera de tus rutas se descartan: no seleccionan ningún test y nunca ejecutan todos los tests.
2. **Archivos rastreados sobre lo que queda.** Los patrones de archivos rastreados, incluidos los valores por defecto de Tuist, se comparan con los archivos modificados que quedan.

`paths` no desactiva ningún valor por defecto; decide qué archivos ven los valores por defecto. Para un proyecto en `server/` con `paths: ["**"]`, un cambio en `atlas/mise.toml` se descarta en el primer paso, mientras que un cambio en `server/mise.toml` sigue coincidiendo con el valor por defecto `**/mise.toml` y ejecuta todos los tests. Para dejar de rastrear uno de tus propios archivos, añade un patrón `!` a [`tracked_files`](#tracked-files).

Los directorios `lib` y `priv` de tus dependencias de ruta dentro del repositorio se añaden a tus rutas automáticamente. Un test que ejecuta código fuera de tus rutas no se selecciona cuando ese código cambia, así que enumera el código compartido que ejecutan tus tests. Sin `paths`, todo el repositorio cuenta.

### Ejecutar todos los tests tú mismo {#running-every-test-yourself}

> [!WARNING]
> **Estos ajustes anulan las reglas de rama**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` y un `scope` en `coverage` tienen prioridad sobre lo que decidan las reglas de rama de tu proyecto. Úsalos con un paquete Hex anterior a la versión 1.8.0, que ignora las reglas, o para hacer que un job se comporte de forma diferente a propósito.

Desactiva la selección para las ejecuciones que deben ejecutar todos los tests, como el trabajo de CI de tu rama por defecto, con `TUIST_TEST_SELECTIVE_TESTING=0`.

#### Registrar lo que ejecutó cada test {#recording-what-each-test-executed}

Tuist selecciona en función del código que ejecutó cada test, lo cual solo lo registran las ejecuciones con cobertura delimitada a tests. Sin un alcance propio, las reglas de rama lo eligen. Con un paquete Hex anterior, la cobertura se delimita a tests por defecto cuando se establece la estrategia de cobertura, incluso en ejecuciones que desactivan la selección. Delimítala a la ejecución para reportar únicamente la cobertura de dicha ejecución:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, scope: :run]
    ]
  ]
end
```

Registrar hace que tus módulos de tests se ejecuten uno a uno, por lo que una ejecución que registra tarda más a menos que la dividas en shards; una ejecución con scope en la ejecución mantiene la concurrencia de tu suite. `TUIST_TEST_COVERAGE` (`1`/`0`) activa o desactiva la cobertura y `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) establece su ámbito para una ejecución, sin importar lo que diga la configuración, para que tu CI pueda registrar solo en la rama por defecto:

| Lo que hace la ejecución | Comando |
| --- | --- |
| Ejecuta todos los tests y registra lo que ejecutó cada uno (rama por defecto) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| Ejecuta todos los tests y reporta la cobertura | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| Selecciona, reporta la cobertura y registra lo que ejecutó cada test | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| Selecciona y reporta la cobertura | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| Selecciona, sin cobertura | `TUIST_TEST_COVERAGE=0 mix test` |

Los comandos asumen que la cobertura está activada en tu configuración (`coverage: [enabled: true]`, o pasa `--cover`); un `--cover` explícito siempre recopila cobertura.

Una ejecución que selecciona sin registrar lo indica en su salida. No actualiza lo que Tuist usa para seleccionar: un test que pasa se decide de nuevo a partir de los mismos registros la próxima vez, y un test añadido desde la última ejecución de registro siempre se ejecuta. Una ejecución sin cobertura tampoco deja rastro para futuras selecciones cuando un test falla. Mantén las ejecuciones de registro en tu rama por defecto: actualizan los registros y detectan lo que una selección pasó por alto.

## Cómo funciona {#how-it-works}

Cada ejecución de `mix test` pregunta a Tuist qué tests puede afectar tu cambio antes de ejecutarlos, e imprime lo que decidió:

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- Los módulos de tests sin ningún test seleccionado se excluyen de la ejecución. Dentro de los demás módulos, los tests que Tuist no seleccionó se excluyen mediante filtros.
- Los tests nuevos, los tests que fallaron la última vez, los tests en un archivo de tests modificado y los tests sin cobertura registrada se ejecutan siempre.
- Con <.localized_link href="/guides/features/test-sharding/elixir">fragmentación de tests</.localized_link>, `mix tuist.test.build` selecciona una vez y planifica solo los tests seleccionados, y cada fragmento ejecuta solo esos.
- Los tests en cuarentena se siguen omitiendo como antes.
- Las raíces de los umbrella no se seleccionan: ejecuta la selección dentro de cada aplicación.

A veces la cobertura no se aplica, y la salida indica el motivo: se ejecutan todos los tests. Esto ocurre sin una línea base reciente, cuando uno de tus [archivos rastreados](#tracked-files) ha cambiado, o cuando Tuist no tiene los archivos del commit comprobado o la línea base para compararlos (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

Un archivo modificado que no está incluido en la cobertura de ningún test ni rastreado por ningún patrón no selecciona ningún test. La selección nunca hace fallar tu ejecución: si no se puede contactar con Tuist, se ejecutan todos los tests, con una advertencia.

De una ejecución de tests, la **Tests Selectivos** pestaña en el panel muestra la decisión de cada test y el motivo, los archivos modificados, y en su **Configuración** pestaña se muestran todos los patrones de archivos rastreados que utilizó la ejecución.

> [!NOTE]
> **Limitaciones**
>
> La cobertura solo ve el código que ejecuta un test: un test cuyas entradas reales son fixtures, la base de datos, la red o el entorno puede fallar sin que cambie ningún código cubierto, por eso las ejecuciones completas en tu rama por defecto son importantes.

> [!TIP]
> **Cobertura de tests**
>
> Una ejecución selectiva omite los tests que saltó. La <.localized_link href="/guides/features/test-code-coverage/elixir">cobertura de código</.localized_link> de Tuist arrastra su cobertura desde una ejecución anterior en su lugar, para que la cifra del commit se mantenga completa.
