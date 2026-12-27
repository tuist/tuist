---
{
  "title": "Tests inestables en Elixir",
  "titleTemplate": ":title · Tests inestables · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Detecta y gestiona tests inestables en proyectos de Elixir construidos con Mix."
}
---
# Tests inestables en Elixir {#elixir-flaky-tests}

> [!IMPORTANT]
> **Requisitos**
>
> - Completa la <.localized_link href="/guides/get-started/elixir-project">configuración compartida de Elixir</.localized_link> para reportar tus ejecuciones de tests

<!-- @snippet: ./_intro -->

![Tests inestables de una aplicación Phoenix](/images/guides/features/elixir/flaky-tests.png)

## Cómo funciona la detección de inestabilidad {#how-it-works}

Tuist detecta tests inestables de dos maneras:

### Reintentos de tests {#test-retries}

ExUnit ejecuta cada test una vez, por lo que un test que falla intermitentemente parece igual que uno que está roto. Con los reintentos habilitados, el paquete Hex ejecuta de nuevo los tests que fallaron, hasta el número de veces que hayas configurado. Un test que pasa en un reintento se reporta como inestable, y la ejecución tiene éxito si cada test fallido finalmente pasa.

Los reintentos están desactivados por defecto. Añade `test_retries` a tus opciones existentes de Tuist en `mix.exs` para habilitarlos:

```elixir
tuist: [project: "account/project", cache: true, test_retries: 2]
```

O para una sola ejecución, con un flag o una variable de entorno:

```bash
mix test --retries 2
TUIST_TEST_RETRIES=2 mix test
```

El flag tiene prioridad sobre la variable de entorno, y la variable de entorno sobre `mix.exs`.

Solo se vuelven a ejecutar los tests que fallaron, de la misma manera que los ejecuta `mix test --failed`, y el dashboard muestra cada intento de un test y cuánto tiempo tardó. No se reintenta una ejecución que ExUnit detuvo antes de tiempo debido a `--max-failures`. Tampoco se reintenta una ejecución en la que todos los tests fallidos dieron timeout, ya que cada reintento esperaría cada timeout de nuevo. Los reintentos también se omiten con `--warnings-as-errors`, que `mix test` ya no aplicaría, y desde la raíz de un proyecto umbrella; ejecuta los tests dentro de una de sus aplicaciones para reintentarlos.

![Un test inestable de ExUnit y su historial](/images/guides/features/elixir/flaky-test-case.png)

### Detección entre ejecuciones {#cross-run-detection}

Incluso sin reintentos de tests, Tuist puede detectar tests inestables comparando resultados entre diferentes ejecuciones de CI en el mismo commit. Si un test pasa en una ejecución de CI pero falla en otra ejecución para el mismo commit y etiqueta de esquema (`--scheme`), la ejecución fallida se marca como inestable.

Esto es particularmente útil para detectar tests inestables que no fallan con la suficiente consistencia para ser capturados por los reintentos, pero que aun así causan fallos intermitentes en la CI.

<!-- @snippet: ./_managing -->

## Poner en cuarentena tests inestables {#quarantining}

Poner en cuarentena evita que un test inestable bloquee la CI mientras lo arreglas. En la página de un test en el dashboard, cambia su estado a **Silenciado** o **Omitido**, o configura una automatización en **Automatizaciones** que silencia u omite un test cuando se vuelve inestable y lo habilita de nuevo una vez que se recupera. Antes de ejecutar los tests, `mix test` lee cada test en cuarentena del proyecto y los aplica:

- **Silenciado**: el test se ejecuta y su fallo sigue siendo reportado, pero una ejecución cuyos únicos fallos son tests silenciados pasa. Los reintentos siguen volviendo a ejecutar un test silenciado que falla, por lo que uno inestable puede pasar y ser reportado como inestable.
- **Omitido**: el test no se ejecuta. `mix test` lista los tests omitidos antes de que comience la ejecución.

```text
Tuist: skipping 1 quarantined test:
  MyApp.CheckoutTest: create_order/2 times out
Tuist: 1 muted test run, and their failures do not fail the run.
```

La ejecución falla como de costumbre cuando falla cualquier test que no esté silenciado, o cuando ExUnit se detiene antes de tiempo debido a `--max-failures`.

> [!WARNING]
> **Limitaciones**
>
> - Solo las versiones recientes del paquete Hex aplican la cuarentena. Las versiones anteriores ejecutan los tests silenciados y omitidos como cualquier otro, por lo que el fallo de un test silenciado sigue haciendo fallar la ejecución. Actualiza `tuist_ex` antes de confiar en ello.
> - Los tests silenciados no se aplican con `--warnings-as-errors`, ni desde la raíz de un proyecto umbrella. Sus fallos entonces hacen fallar la ejecución. En su lugar, ejecuta los tests dentro de cada aplicación de un umbrella.
> - Omitir coincide con un test por su bloque describe y su nombre, no por su módulo. Un test con el mismo bloque describe y nombre en otro módulo también se omite. Consulta [cómo la omisión selecciona tests](#how-skipping-selects-tests).
> - Un test omitido sigue ejecutándose cuando lo seleccionas con `--only`, `--include`, o `path:line`, o cuando no está declarado con `test`, como una `property` de StreamData.
> - Si `mix test` no puede leer los tests en cuarentena, ejecuta cada test y cuenta cada fallo.
> - Leer los tests en cuarentena requiere credenciales, incluso para un proyecto público. Una ejecución sin un `TUIST_TOKEN`, una sesión de `mix tuist.login` o un token de identidad de integración continua no aplica ninguna cuarentena. Esto incluye las pull requests desde forks, que normalmente se ejecutan sin secretos.
> - Con `--cover`, un test omitido cuenta como eliminado: las líneas que solo cubría se reportan como no cubiertas.
>
> `mix test` nombra los tests que una omisión excluyó por error, y los tests omitidos que se ejecutaron de todos modos, después de su resumen.

### Cómo la omisión selecciona tests {#how-skipping-selects-tests}

Un test omitido se excluye con un filtro de ExUnit sobre su nombre completo, como `--exclude "test:test create_order/2 times out"`. Los filtros de ExUnit no pueden coincidir también con el módulo, así que:

- Un test con el mismo bloque describe y nombre en otro módulo también se excluye. `mix test` nombra esos tests después de la ejecución.
- Un test que seleccionas con `--only`, `--include`, o `path:line` se ejecuta incluso cuando está omitido, porque ExUnit aplica los filtros de inclusión después de los de exclusión. Lo mismo ocurre con un test que no está declarado con `test`, como una `property` de StreamData. `mix test` nombra esos tests después de la ejecución.

### Volver a ejecutar tests en cuarentena {#running-quarantined-tests-again}

Pasa `--no-quarantine` para ejecutar todos los tests y contar todos los fallos, por ejemplo para comprobar una corrección:

```bash
mix test --no-quarantine
```

Devuelve el test a **Habilitado** en su página para incluirlo en ejecuciones posteriores. Un test omitido no produce nuevos resultados hasta que se vuelve a ejecutar.

Si `mix test` no puede leer los tests en cuarentena, imprime una advertencia y ejecuta todos los tests sin ellos. Sin credenciales o un proyecto configurado, ejecuta todos los tests sin ninguna advertencia.

El paquete de Hex aún no somete los tests nuevos a pruebas de estrés.

<!-- @snippet: ./_slack -->

## Consultar el estado de inestabilidad {#querying}

Los datos están disponibles a través de HTTP. Consulta los [endpoints de casos de test](https://tuist.dev/api/docs#tag/test-cases) en la referencia de la API para ver la lista completa de rutas, filtros y campos de respuesta. Para marcar o desmarcar un caso de test como inestable, envía `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` con `is_flaky`, o usa la herramienta `update_test_case` del Model Context Protocol.
