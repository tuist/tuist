---
{
  "title": "Análisis de tests de Gradle",
  "titleTemplate": ":title · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Sigue las analíticas de tests de Gradle en el panel de Tuist para supervisar el rendimiento de los tests."
}
---
# Análisis de tests de Gradle {#gradle-test-insights}

> [!IMPORTANT]
> **Requisitos**
>
> - Tener aplicado el plugin de Gradle `dev.tuist`, como se describe en <.localized_link href="/guides/get-started/gradle-project">Primeros pasos con un proyecto de Gradle</.localized_link>.

El plugin de Gradle de Tuist sube automáticamente los resultados de los tests tras cada ejecución de una tarea de test, lo que te da visibilidad sobre el rendimiento de los tests y los tests inestables directamente en el panel de Tuist.

El análisis de tests se recopila automáticamente una vez aplicado el plugin. No se necesita configuración adicional.

Puedes acceder a tu análisis de tests en el panel de Tuist y ver cómo evolucionan con el tiempo:

![Panel con análisis de tests](/images/guides/features/build-insights/tests-dashboard.png)

## Qué se rastrea {#what-is-tracked}

El plugin recopila los resultados de todas las tareas `Test` de Gradle, incluyendo:
- Estado de aprobado/fallido y duración de cada caso de test individual
- Estructura de suites y clases de tests
- Detección de tests inestables entre ejecuciones

Activa la <.localized_link href="/guides/features/test-code-coverage/gradle">cobertura de código</.localized_link> para subir también qué código han ejecutado tus tests.

## Configurar el comportamiento de subida {#configure-upload-behavior}

Por defecto:
- Los resultados de los tests se suben en segundo plano para compilaciones locales.
- Los resultados de los tests se suben en primer plano para ejecuciones en CI para evitar perder telemetría en agentes de corta duración.

Puedes anular este comportamiento usando `uploadInBackground` en el bloque `tuist` de tu `settings.gradle.kts`:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

### Historial de Git {#git-history}

En CI, el plugin también sube el historial de commits del checkout al reportar una ejecución de tests: los SHA de los commits, sus padres, las fechas de los commits y la rama en la que estaban la ejecución y la rama base de su pull request. No se sube el contenido de los archivos, los mensajes de los commits ni los autores. Es lo que le dice a Tuist qué commits han llegado a tu rama por defecto, por ejemplo, los que probó una cola de merge. El plugin lee el historial que ya tiene el checkout y, cuando el checkout no tiene la rama base, le pide al remoto su último commit (`git ls-remote`). Fuera de la cobertura de código, no obtiene el historial. Con la cobertura de código, se profundiza un checkout superficial, sin contenido de archivos, para encontrar dónde se ramificó un pull request y alcanzar los commits que Tuist ya tiene, de modo que un commit nunca se sube sin el padre en el que se basa.

| Variable | Efecto |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | No lee ni sube ningún historial de Git. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | Solo lee el checkout, sin contactar con el remoto. |
| `TUIST_GIT_BRANCH=<branch>` | Nombra la rama de la ejecución, por delante de la del proveedor de CI y la del checkout. Configúralo en sistemas de CI que Tuist no reconoce y que hacen checkout de un commit en lugar de una rama, cuyas ejecuciones de otro modo no tendrían rama. |
