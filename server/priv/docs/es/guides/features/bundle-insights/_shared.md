## Etiquetas {#tags}

Adjunta etiquetas al subir un paquete para distinguir variantes de compilación, entornos o canales de distribución. Las etiquetas de paquete siguen la misma convención que las etiquetas de Análisis de compilaciones:

```bash
tuist inspect bundle App.ipa --tags paid production
```

En CI, también puedes establecer etiquetas separadas por comas con `TUIST_BUNDLE_TAGS`:

```bash
TUIST_BUNDLE_TAGS="paid,production" tuist inspect bundle App.ipa
```

Explícitas `--tags` reemplazan las etiquetas de la variable de entorno. Las etiquetas pueden contener letras, números, guiones y guiones bajos, con un máximo de 10 etiquetas por paquete y 50 caracteres por etiqueta. Las mismas opciones funcionan para los paquetes de Android. `--json` permanece solo en local y no sube etiquetas ni el paquete.

Las etiquetas aparecen junto a los nombres de los paquetes y en los detalles del paquete. Usa el **Etiquetas** e introduce una etiqueta para incluirla o excluirla en la lista de paquetes. La coincidencia es exacta y distingue entre mayúsculas y minúsculas, aunque los operadores del filtro se denominen **contiene** y **no contiene**: `paid` no coincide `paid-extra`. Para filtrar desde la CLI:

```bash
tuist bundle list --tags paid production
```

La CLI, la API (`?tags=paid,production`), y `list_bundles` la herramienta MCP (`tags: ["paid", "production"]`) devuelven los paquetes que contienen **todas** las etiquetas especificadas. Las subidas a la API aceptan `bundle.custom_metadata.tags`; las respuestas de lista y detalle devuelven `custom_metadata.tags`. Los paquetes existentes sin etiquetas siguen disponibles como antes. Las etiquetas filtran la lista de paquetes; no modifican los gráficos de tamaño ni las comparaciones automáticas ni las líneas base de los umbrales.

Los clientes existentes pueden seguir subiendo y leyendo paquetes sin etiquetas. Los clientes actualizados también pueden leer respuestas de servidores antiguos que omiten `custom_metadata`. El almacenamiento y filtrado de etiquetas requiere una versión del servidor que admita etiquetas de paquete: los servidores antiguos ignoran los metadatos de subida y rechazan los filtros de etiquetas. Los clientes actualizados omiten tanto los metadatos de subida como los parámetros de consulta de etiquetas cuando no se proporcionan etiquetas.

## Entender los tamaños de los paquetes {#understanding-sizes}

Para cada paquete analizado, Tuist informa de dos valores:

- **Tamaño de instalación**: el espacio que ocupa la app una vez instalada en un dispositivo.
- **Tamaño de descarga**: el tamaño comprimido que descargan los usuarios. Para los paquetes de Apple, esto solo se informa para `.ipa` (el tamaño del archivo); para `.xcarchive` o `.app` las entradas no está disponible.

Los tamaños se almacenan en bytes y se muestran usando la convención decimal, donde 1 MB es 1.000.000 bytes y 1 GB es 1.000.000.000 bytes, la misma convención que usa Apple para informar sobre el almacenamiento y el tamaño de las apps (consulta [Cómo se mide la capacidad de almacenamiento en los dispositivos Apple](https://support.apple.com/en-us/102119)). Un tamaño de instalación de 733.446.863 bytes se muestra como 733,4 MB.

## Integración continua {#continuous-integration}

Para hacer un seguimiento del tamaño del paquete a lo largo del tiempo, analiza el paquete en CI. Primero, asegúrate de que tu CI esté <.localized_link href="/guides/server/authentication#continuous-integration">autenticado</.localized_link>.

Tuist también necesita saber a qué proyecto reportar el paquete. Si aún no has conectado el proyecto, ejecuta `tuist init`, o declara el handle tú mismo:

::: code-group
```swift [Tuist.swift]
let tuist = Tuist(fullHandle: "my-account/my-project")
```
```toml [tuist.toml]
project = "my-account/my-project"
```
<!-- -->
:::

Usa <.localized_link href="/references/tuist-toml">`tuist.toml`</.localized_link> para proyectos sin un manifiesto de Swift, como los proyectos de Gradle. Cuando ambos archivos están presentes, `Tuist.swift` tiene prioridad.

Un ejemplo de flujo de trabajo de GitHub Actions:

::: code-group
```yaml [Apple]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        run: tuist inspect bundle App.ipa
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
```yaml [Android]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        # .aab is recommended over .apk for more accurate size analysis
        run: tuist inspect bundle App.aab
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
<!-- -->
:::

Una vez configurado, puedes ver cómo evoluciona el tamaño de tu paquete con el tiempo:

![Gráfico de tamaño del paquete](/images/guides/features/bundle-size/bundle-size-graph.png)

## Comentarios en pull/merge requests {#pullmerge-request-comments}

> [!WARNING]
> **Se requiere integración con la forja de Git**
>
> Para obtener comentarios automáticos en pull/merge requests, integra tu <.localized_link href="/guides/server/accounts-and-projects">proyecto de Tuist</.localized_link> con una forja de Git: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, o <.localized_link href="/guides/integrations/gitforge/entire">Completo</.localized_link>.

Una vez que tu proyecto de Tuist esté conectado con tu plataforma de Git como [GitHub](https://github.com), Tuist publicará un comentario directamente en tus pull/merge requests cada vez que ejecutes `tuist inspect bundle`:

![Comentario de la app de GitHub con los paquetes inspeccionados](/images/guides/features/bundle-size/github-app-with-bundles.png)

## Umbrales de tamaño {#size-thresholds}

> [!WARNING]
> **Se requiere integración con la forja de Git**
>
> Para usar los umbrales de tamaño, conecta la [Tuist GitHub App](https://github.com/apps/tuist) a tu proyecto. Puedes hacerlo desde la página de integraciones de tu proyecto.

Los umbrales de tamaño te permiten bloquear pull requests cuando el tamaño del paquete aumenta más allá de un porcentaje o tamaño absoluto configurado en comparación con una rama base. Cuando se infringe un umbral, Tuist crea un Check Run de GitHub en el commit del PR, bloqueando el merge hasta que se resuelva el aumento de tamaño:

![Check de estado del PR que muestra que se superó el umbral de tamaño del paquete](/images/guides/features/bundle-size/github-pr-check-status.png)

El check run muestra el tamaño base, el tamaño actual y el cambio en la unidad configurada. Si el aumento es intencional, puedes aceptarlo directamente desde la UI de GitHub haciendo clic en el **Aceptar** botón:

![Check run de GitHub que muestra la infracción del umbral](/images/guides/features/bundle-size/github-check-run-threshold.png)

### Configuración {#size-thresholds-configuration}

Para configurar los umbrales, ve a la **Ajustes > Paquetes** pestaña:

![Configuración de umbrales de tamaño del paquete](/images/guides/features/bundle-size/bundle-size-thresholds.png)

Elige **Tamaño de instalación** o **Tamaño de descarga**, y luego selecciona un **Tipo de umbral**:

- **Porcentaje (%)**: limita el crecimiento en relación con el tamaño base. Se admiten porcentajes fraccionarios como `0.47` están admitidos. Los umbrales de porcentaje existentes mantienen sus valores y comportamiento configurados.
- **Tamaño absoluto (MB)**: limita el crecimiento por una cantidad fija, independientemente del tamaño base. Introduce `1.5` para permitir un crecimiento de hasta 1,5 MB. MB usa unidades decimales: 1 MB = 1 000 000 bytes. Los valores deben resolverse a un número entero y positivo de bytes.

![Configuración del umbral de crecimiento de tamaño absoluto del paquete](/images/guides/features/bundle-size/absolute-size-threshold.png)

Ambos tipos se comparan con el último paquete en la **rama base** con el mismo nombre, el mismo tipo de paquete (por ejemplo, `.app` o `.ipa`) y al menos una plataforma en común, por lo que un simulador `.app` solo se compara con `.app` subidas de simulador. La **nombre del paquete** restringe una regla a ese paquete. Una comprobación falla solo cuando el crecimiento es **superior a** el límite; un crecimiento igual, tamaños sin cambios y las disminuciones se dan por válidas. Sin una base coincidente o un tamaño registrado para la métrica elegida, la regla se omite. Se admite una base de tamaño cero para límites absolutos; los límites de porcentaje siguen omitiéndola porque el crecimiento porcentual no está definido.

### Restringir quién puede aceptar {#size-thresholds-approvals}

Por defecto, cualquier persona con acceso de escritura al repositorio puede aceptar un aumento de tamaño, porque es a quien GitHub le muestra el botón. Para restringirlo, configura **Quién puede aceptar** en **Ajustes > Paquetes**:

- **Cualquiera**: es el valor por defecto. Cualquier persona con acceso de escritura al repositorio.
- **Usuarios de GitHub seleccionados**: solo los nombres de usuario de GitHub que añadas.

Si alguien no está en la lista, la comprobación falla y muestra una explicación, y el botón sigue disponible para quien pueda usarlo.
