---
{
  "title": "Análisis de tests de Elixir",
  "titleTemplate": ":title · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Haz seguimiento de los tests de tu proyecto de Elixir en el panel de Tuist para monitorizar el rendimiento de los tests."
}
---
# Análisis de tests de Elixir {#elixir-test-insights}

El paquete Hex de Tuist sube los resultados de los tests de tu proyecto de Elixir después de cada ejecución de tests, dándote visibilidad sobre el rendimiento de los tests y los tests inestables directamente en el panel de Tuist.

> [!IMPORTANT]
> **Requisitos**
>
> - Completa la guía <.localized_link href="/guides/get-started/elixir-project">Primeros pasos con Elixir</.localized_link>

## Reporta tus ejecuciones de tests {#report-your-test-runs}

La configuración compartida instala la integración de tests. Sigue usando `mix test`, con los mismos argumentos, salida y código de salida:

```bash
mix test test/my_app_test.exs:12 --trace
```

Tuist reporta la ejecución cuando termina; no se necesita ningún alias de test adicional.

Puedes acceder a tus análisis de tests en el panel de Tuist y ver cómo evolucionan a lo largo del tiempo:

![Panel de tests de una aplicación Phoenix](/images/guides/features/elixir/tests-dashboard.png)

## Qué se registra {#what-is-tracked}

El paquete recopila resultados de ExUnit, incluyendo:
- Estado de aprobado/fallido y duración de cada test individual
- El módulo y el bloque `describe` al que pertenece cada test
- El mensaje y la ubicación de cada fallo
- Detección de tests inestables entre ejecuciones
- La rama y el commit, y en integración continua, el proveedor y la ejecución
- En integración continua, el [Historial de Git](#git-history) del checkout

Los doctests se reportan como cualquier otro test. Con `--cover`, la cobertura de líneas de la ejecución también se sube: consulta la <.localized_link href="/guides/features/test-code-coverage/elixir">cobertura de código de Elixir</.localized_link>.

> [!NOTE]
> El paquete reporta a través de un formateador de ExUnit que añade junto a los que ya usas. Si pasas `--formatter` en la línea de comandos, Mix reemplaza toda la lista, por lo que la ejecución no se reporta y la tarea te advierte sobre ello.

### Historial de Git {#git-history}

En integración continua, el paquete también sube el historial de commits del checkout: los SHA de los commits, sus padres, las fechas de los commits y la rama en la que estaban la ejecución y la rama base de su pull request. No se sube el contenido de los archivos, los mensajes de los commits ni los autores. Es lo que le dice a Tuist qué commits llegaron a tu rama por defecto, por ejemplo, los que probó una cola de merge. El paquete lee el historial que ya tiene el checkout y, cuando el checkout no tiene la rama base, le pide al remoto su último commit (`git ls-remote`). Fuera de la cobertura de código (`--cover`), no obtiene el historial. Con cobertura de código, se profundiza un checkout superficial, sin el contenido de los archivos, para encontrar dónde se ramificó un pull request y, en integración continua, para alcanzar los commits que Tuist ya tiene, de modo que nunca se sube un commit sin el padre en el que se basa.

| Variable | Efecto |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | No lee ni sube ningún historial de Git. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | Solo lee el checkout, sin contactar con el remoto. |
| `TUIST_GIT_BRANCH=<branch>` | Nombra la rama de la ejecución, por delante de la del proveedor de CI y la del checkout. Configúrala en sistemas de CI que Tuist no reconoce y que hacen checkout de un commit en lugar de una rama, cuyas ejecuciones de otro modo no tendrían rama. |

## Solución de problemas {#troubleshooting}

El reporte nunca cambia el resultado de tus tests: si no se puede enviar el reporte, la ejecución termina como lo habría hecho y no se imprime nada. Para ver por qué no se envió un reporte, establece `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix test
```
