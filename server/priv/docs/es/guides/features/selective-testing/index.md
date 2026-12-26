---
{
  "title": "Tests selectivos",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta solo los tests afectados por tus últimos cambios con Tuist Selective Testing, para que la integración continua entregue feedback en segundos."
}
---
# Tests selectivos {#selective-testing}

A medida que los proyectos crecen, ejecutar todos los tests en cada push deja de ser viable. Tuist Selective Testing ejecuta solo los tests que tu cambio puede afectar, para que la integración continua entregue feedback en segundos. Para conocer otras formas de reducir el tiempo de los tests, como el sharding y la corrección de tests lentos, consulta [Tests lentos](https://tuist.dev/solutions/slow-tests).

Tuist decide qué puede afectar un cambio de una de estas dos formas:

- **Mediante hashing** En los proyectos de Xcode generados, Tuist calcula el hash de cada target de tests y sus dependencias con nuestro <.localized_link href="/guides/features/projects/hashing">algoritmo de hashing</.localized_link>, y omite los targets cuyo hash ya haya pasado.
- **Mediante cobertura** Tuist registra qué archivos ejecutó cada test en ejecuciones anteriores, y ejecuta solo los tests cuyo código haya sido modificado por el cambio desde la última ejecución completa. Un archivo modificado que ningún test ejecutó, como un README, no selecciona ningún test.

<.home_cards>
  <.home_card
    title="Xcode projects"
    details="Select tests by coverage in Xcode projects Tuist doesn't generate, with tuist xcodebuild test."
    link="/guides/features/selective-testing/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Skip test targets whose hash already passed, or select tests by coverage, in Tuist generated projects with tuist test."
    link="/guides/features/selective-testing/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Run only the tests a change can affect in Elixir projects tested with mix test --cover."
    link="/guides/features/selective-testing/elixir"
/>
  <.home_card
    title="Gradle"
    details="Skip the tests a change can't affect in Gradle projects, with the coverage each test recorded."
    link="/guides/features/selective-testing/gradle"
/>
  <.home_card
    title="Rust"
    details="Skip the Cargo tests a change can't affect, with the coverage each test recorded under tuist cargo test."
    link="/guides/features/selective-testing/rust"
/>
  <.home_card
    title="Struo"
    details="Narrow Struo's graph-selected tests to the ones a change can affect, with struo test --coverage-selection."
    link="/guides/features/selective-testing/struo"
/>
</.home_cards>

## Reglas de rama {#branch-rules}

La selección basada en cobertura requiere ejecuciones completas: una ejecución de todos los tests se convierte en la línea base con la que comparan las ejecuciones posteriores y registra qué ejecutó cada test. Las reglas de rama permiten a Tuist decidir, en cada ejecución de CI, si la ejecución selecciona tests o los ejecuta todos y registra esa evidencia. Las configuras una sola vez por proyecto, en **Ajustes del proyecto → Selección de tests** en el panel de control, y tu CI ejecuta el mismo comando en cada rama.

> [!IMPORTANT]
> **Las reglas de rama necesitan un cliente reciente**
>
> Las ejecuciones siguen las reglas de rama del proyecto a partir de estas versiones:
>
> | Cliente | Versión |
> | --- | --- |
> | Tuist CLI (`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1 o posterior |
> | Paquete Hex (`tuist_ex`) | 1.8.0 o posterior |
> | Plugin de Gradle | 0.33.0 o posterior |
> | Struo | 4.1.0 o posterior |
>
> En los proyectos de Xcode, las suites de Swift Testing registran qué ejecutó cada test mediante el trait `.coverageAttribution` de TestCoverageAttribution 0.6.0 o posterior. Un cliente más antiguo no sigue las reglas del todo: ignora el nivel de cobertura que se elige y, en un proyecto de Xcode generado, sigue omitiendo los targets cuyo hash ya pasó incluso cuando las reglas exigen una ejecución completa. La pestaña de dicha ejecución **Tests selectivos** dice "Configurado para ejecutar todos los tests, pero se omitieron los módulos sin cambios". Actualiza el cliente o configura tú mismo las ejecuciones completas, tal como se describe en la guía de cada tipo de proyecto dentro de su configuración manual.

### Cómo deciden las reglas {#how-rules-decide}

Cada regla coincide con ramas por patrón y elige un modo. La primera regla que coincide con la rama de una ejecución es la que decide. La última regla, **Todas las demás ramas**, coincide con todas las ramas, siempre se mantiene al final y no se puede eliminar.

| Modo | Qué hace la ejecución |
| --- | --- |
| **Ejecutar todos los tests** | Se ejecutan todos los tests, con cobertura básica por archivo fuente. No se registra nada por test. |
| **Ejecutar todos los tests y registrar evidencia cuando sea necesario** | Se ejecutan todos los tests. Cuando la evidencia que utiliza la selección necesita actualizarse, la ejecución también registra qué ejecutó cada test. |
| **Seleccionar tests** | Solo se ejecutan los tests que el cambio puede afectar, con cobertura básica por archivo fuente. |
| **Dejar que Tuist decida** | Cuando la evidencia necesita actualizarse, se ejecutan todos los tests y se registra qué ejecutó cada uno. De lo contrario, solo se ejecutan los tests afectados. |

Tuist actualiza la evidencia cuando se cumple cualquiera de estas condiciones para los tests que cubre la ejecución, como un scheme de Xcode en una plataforma:

- Aún no hay línea base.
- Un archivo rastreado ha cambiado desde la línea base.
- Más del 10% de los archivos que midió la línea base han cambiado desde entonces. Los archivos fuera de ellos, como los de otro proyecto en un monorepo, no cuentan.
- Ninguna ejecución ha registrado qué ejecutó cada test en las últimas 24 horas.
- Un archivo modificado fue ejecutado por más del 25% de los tests de la línea base, por lo que cada ejecución selectiva volvería a ejecutar esos tests.

Estos umbrales son de Tuist. No son configurables y pueden cambiar. La cobertura en sí sigue la configuración de tu proyecto: las reglas solo deciden si una ejecución con cobertura activada registra por test o por archivo fuente, y una ejecución con cobertura desactivada no registra nada.

Los patrones son globs: `**` cruza barras, mientras que `*` y `?` se mantienen dentro de un solo segmento del nombre de la rama. Dos tokens representan ramas que Tuist conoce:

- `{default_branch}` es la rama por defecto del proyecto.
- `{long_lived_branches}` es cualquiera de las ramas de larga duración del proyecto.

**Ramas de larga duración** se comportan como la rama por defecto para el historial de Git, la cobertura de código y la selección de tests: sus ejecuciones se convierten en líneas base y otras ramas pueden seleccionar contra ellas. La rama por defecto siempre es una de ellas.

Escribe el nombre de una rama en **Comprobar una rama** para ver qué regla decide sus ejecuciones y qué hacen.

### Configuración por defecto {#default-setup}

Sin ningún cambio, la rama por defecto ejecuta todos los tests y registra evidencias cuando es necesario, y todas las demás ramas seleccionan. Esto se ajusta a un equipo que fusiona pull requests en una única rama por defecto.

![Reglas de rama con la rama por defecto configurada para ejecutar todos los tests y registrar evidencias cuando sea necesario, y el resto de las ramas seleccionando tests](/images/guides/features/selective-testing/branch-rules-default.png)

### Un equipo que hace push directamente a la rama por defecto {#push-to-default-branch-setup}

Un equipo que hace push de commits directamente a la rama por defecto, sin pull requests, también obtiene feedback rápido allí con **Dejar que Tuist decida**. La mayoría de los push seleccionan, y Tuist ejecuta todos los tests y registra cuándo es necesario refrescar las evidencias. En un monorepo, los commits a otros proyectos del repositorio no cuentan para el umbral del 10%, por lo que no desencadenan ejecuciones completas.

![Reglas de rama con la rama por defecto configurada para dejar que Tuist decida, y el resto de las ramas seleccionando tests](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### Ramas de release {#release-branches-setup}

Añade `release/**` como una rama de larga duración para que las ramas de release mantengan sus propias líneas base, y luego apunta una regla a `{long_lived_branches}`. Una regla cubre la rama por defecto y todas las ramas de release.

![Reglas de rama con release/** como rama de larga duración, una regla ejecutando todos los tests y registrando evidencias en cada rama de larga duración, y Comprobar una rama mostrando que release/6.2 coincide con ella](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### Cola de merge {#merge-queue-setup}

Una cola de merge prueba cada cambio antes de que se integre, por lo que sus ejecuciones deben ejecutar todos los tests. Sus ramas son de corta duración, así que no necesitan registrar evidencias ni convertirse en ramas de larga duración. Para la cola de merge de GitHub, añade una regla para `gh-readonly-queue/**` configurada como **Ejecutar todos los tests**:

![Reglas de rama con una gh-readonly-queue/** configurada para ejecutar todos los tests, y Comprobar una rama mostrando que una rama de la cola de merge coincide con ella](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### Lo que decidió una ejecución {#what-a-run-decided}

Una ejecución indica en su salida cuándo lo deciden las reglas, como por ejemplo "Se ejecutan todos los tests, según deciden las reglas de rama del proyecto para esta rama". En el dashboard, la pestaña **Tests selectivos** indica qué decidieron las reglas y por qué, debajo de las cifras de selección de la ejecución:

![La pestaña Tests selectivos de una ejecución de tests indicando que la ejecución ejecutó todos los tests y registró lo que ejecutó cada uno, porque un archivo rastreado cambió desde la línea base, con un botón Ver regla de rama](/images/guides/features/selective-testing/run-decision.png)

**Ver regla de rama** abre la sección **Config** , que lista las reglas tal como estaban cuando la ejecución lo solicitó, con la que coincidió con su rama marcada:

![La sección Config de la pestaña Tests selectivos de una ejecución de tests, listando las reglas de rama con la regla de la rama por defecto marcada como coincidente](/images/guides/features/selective-testing/run-config.png)

### Sobrescribir las reglas {#overriding-the-rules}

> [!WARNING]
> **Los ajustes explícitos prevalecen sobre las reglas de rama**
>
> Desactivar la selección para una ejecución (`--no-selective-testing` o `TUIST_TEST_SELECTIVE_TESTING=0`) ejecuta todos los tests, sin importar lo que digan las reglas. Establecer tú mismo un alcance de cobertura, con `TUIST_TEST_COVERAGE_SCOPE` o un `scope` en la configuración de tu proyecto, mantiene ese alcance. Deja ambos sin configurar para permitir que las reglas decidan.

La guía de cada tipo de proyecto describe estos ajustes, que también son la forma de configurar ejecuciones completas con un cliente anterior a las versiones mencionadas.
