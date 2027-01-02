---
{
  "title": "Cobertura de código",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Haz un seguimiento de la cobertura de líneas de cada archivo y commit en tus ejecuciones de tests."
}
---
# Cobertura de código {#code-coverage}

La cobertura de código te indica qué líneas de tu código ejecutan tus tests. Tuist sube la cobertura de cada ejecución de tests y consolida las ejecuciones de un commit en un solo valor, tanto por archivo como para el proyecto completo, para que puedas hacer un seguimiento en el dashboard commit tras commit.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Upload the code coverage of Xcode projects tested with tuist xcodebuild test."
    link="/guides/features/test-code-coverage/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Measure code coverage in Tuist generated projects with tuist test, the binary cache, and selective testing."
    link="/guides/features/test-code-coverage/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Upload the line coverage of Elixir projects tested with mix test --cover."
    link="/guides/features/test-code-coverage/elixir"
/>
  <.home_card
    title="Rust"
    details="Upload the line coverage of Rust projects tested with cargo test."
    link="/guides/features/test-code-coverage/rust"
/>
  <.home_card
    title="Gradle"
    details="Upload the code coverage of Gradle projects, with which files each test executed."
    link="/guides/features/test-code-coverage/gradle"
/>
  <.home_card
    title="Struo"
    details="Upload the per-test line coverage of Struo test targets with struo test --coverage-report."
    link="/guides/features/test-code-coverage/struo"
/>
</.home_cards>

## Ramas {#branches}

La **Cobertura de código** página se abre en tu rama por defecto. El desplegable de ramas también muestra las ramas con cobertura que nunca han tenido un pull request, y las ramas de larga duración de tu proyecto, tengan o no uno.

Para mantener una rama en la lista, como una rama de release desde la que abres pull requests, añádela en **Ajustes del proyecto → Selección de tests → Ramas de larga duración**, por nombre (`develop`) o con un patrón (`release/**`). Los patrones coinciden con las ramas igual que las <.localized_link href="/guides/features/selective-testing#branch-rules">reglas de rama</.localized_link>: `*` y `?` se mantienen entre barras y `**` las cruza.

El desplegable muestra hasta 100 ramas: la rama por defecto, luego las de larga duración y después las demás, mostrando primero las medidas más recientemente en cada grupo. La cobertura de cualquier otra rama se sigue recopilando y se muestra en sus commits y pull requests.

## Comentarios en pull requests {#pull-request-comments}

Cuando un proyecto está conectado a <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, el comentario del informe de ejecución de Tuist en un pull request incluye una sección de cobertura. Aparece una vez que todas las ejecuciones de tests del commit más reciente del pull request han finalizado y tu pipeline indica la finalización, por ejemplo con `tuist coverage complete` o `mix tuist.coverage.complete`, como describe la guía de cada sistema de compilación. Hasta entonces, la sección indica que la cobertura aún se está recopilando.

![La sección de cobertura de un comentario en un pull request, que muestra la cobertura total y de parche, y las líneas cambiadas que ningún test cubre](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

La sección muestra:

- **Total**: la cobertura del proyecto en el commit y su cambio respecto al commit base del pull request. Si el commit base no tiene una cobertura completa, Tuist compara con el commit más reciente anterior en la rama base que sí la tenga, e indica cuál es.
- **Parche**: la cobertura de las líneas que el pull request añade o modifica. Solo cuenta el código ejecutable: se excluyen los comentarios, las líneas en blanco y las líneas eliminadas. Cuando ninguna línea cambiada es ejecutable, la fila lo indica.
- **Módulos**: la cobertura de cada módulo, su cambio y su porcentaje de las líneas cambiadas, para proyectos con más de un módulo. Un archivo compilado en varios módulos cuenta para cada uno.
- **Líneas cambiadas que ningún test cubre**: cada archivo cambiado con líneas cambiadas sin cobertura y los números de línea a revisar.
- **Archivos con mayor cambio de cobertura**: archivos cuya cobertura varió, incluyendo archivos que el pull request no modificó.

La cobertura del patch no requiere configuración adicional: Tuist determina las líneas modificadas a partir de los commits que ya conoce y de la comparación de GitHub entre ambos commits. Se mide en relación con el commit del que se bifurcó la pull request, por lo que los commits fusionados en la rama base posteriormente no cuentan como cambios. Cuando los tests selectivos omiten tests que ejecutó un push anterior de la pull request, las líneas modificadas que cubren esos tests siguen considerándose cubiertas.

## Reglas de la puerta de cobertura {#coverage-gate-rules}

Las reglas de la puerta de cobertura convierten esas cifras en una comprobación de `tuist/coverage` en cada pull request, que puedes configurar como [comprobación de estado obligatoria](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging) en GitHub. Activa **Code coverage gate** en **Ajustes del proyecto → Code coverage**, luego establece las reglas. Un proyecto con esta opción desactivada o sin reglas no recibe ninguna comprobación. La comprobación solo está disponible para repositorios en GitHub.

Cada regla se aplica a **el proyecto** o a **un módulo**, por su nombre tal como aparece en Code Coverage, en mayúsculas o minúsculas. El nombre de un módulo de Xcode funciona con o sin su extensión, por lo que una regla para `Core` cubre `Core.framework`. El proyecto y cada módulo pueden tener una regla. Una regla comprueba cualquiera de estos aspectos:

| Comprobación | Qué compara |
| --- | --- |
| **Cobertura mínima** | La cobertura del proyecto o del módulo |
| **Caída de cobertura** | Los puntos porcentuales que el proyecto o el módulo han perdido respecto al commit base |
| **Cobertura mínima del patch** | La cobertura de las líneas que modifica el pull request |

La cobertura del patch se omite cuando el pull request modifica menos líneas ejecutables de las que estableces como tamaño mínimo, para que una sola línea sin cubrir en un cambio pequeño no haga fallar la comprobación.

Cada comprobación tiene un valor que hace fallar el pull request y otro que solo genera una advertencia, y puedes dejar cualquiera de los dos vacío. Una advertencia no bloquea el merge. Por ejemplo, una regla de proyecto con un mínimo que falla por debajo del 75 % y avisa por debajo del 90 %, y una caída que avisa por encima de 0 puntos, solo bloquea los pull requests que dejan el proyecto por debajo del 75 %.

La regla de un módulo se aplica cuando el pull request toca el módulo, lo que significa que modifica uno de sus archivos. Cuando el pull request cambia tests, también se consideran tocados los módulos cuya cobertura ha variado, por lo que se comprueba la eliminación de tests. Los módulos sin regla nunca se comprueban por sí solos. Si la comprobación indica que el commit no tiene cobertura para un módulo, compara el nombre en la regla con el que aparece en Code Coverage.

Desactivar **Code coverage gate** conserva tus reglas para más adelante. Si la comprobación es obligatoria en GitHub, elimina primero ese requisito: una comprobación obligatoria que nunca informa bloquea el merge.

La comprobación informa una vez que tu pipeline señala su finalización, al igual que el comentario, o después de dos horas sin nuevos informes si nunca lo hace. Cuando no se puede decidir una regla, por ejemplo porque la cobertura del commit está incompleta o ningún commit base tiene cobertura completa, la comprobación lo indica y no bloquea el merge. Lo mismo ocurre cuando la pipeline señala su finalización y ninguna ejecución de tests ha informado cobertura.

Para hacer merge a pesar de una regla fallida, pulsa **Aceptar** en la comprobación de GitHub. Puede hacerlo cualquier persona con acceso de escritura al repositorio, o solo los usuarios de GitHub que selecciones en la configuración. Se aplica a ese commit: el siguiente push se vuelve a comprobar.

Cuando varios proyectos de Tuist están conectados a un mismo repositorio, el primero en configurar su puerta informa como `tuist/coverage` y los demás como `tuist/coverage (project)`. La página de configuración muestra el nombre que se debe exigir.

En un repositorio privado, la comprobación y la cobertura del parche requieren que la app de Tuist para GitHub tenga acceso de solo lectura a **Contenido**. Si la app se instaló antes de que solicitara ese permiso, un propietario de la organización de GitHub debe aceptarlo en la configuración de instalación de la app. Mientras la puerta esté activada, la página de configuración te avisa si falta este permiso. Una vez aceptado, el siguiente commit recibirá la comprobación.
