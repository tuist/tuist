## Tracks con tuist share {#share-tracks}

Para flujos de trabajo que publican con `tuist share`, usa `--track` para seleccionar un track:

```bash
tuist share App --track beta
tuist share App --track nightly
```

## Notas de la versión {#release-notes}

Usa tracks para grupos de entornos y notas de la versión para el propósito de una compilación individual:

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

Reemplaza `App` con el nombre de tu app, la ruta del archivo de la aplicación o la distribución del ejecutable y su opción `--executable`. Las notas de la versión son texto plano opcional, de hasta 10.000 caracteres. La primera línea no vacía aparece como un fragmento de una sola línea en las listas de previsualizaciones, para que los números de compilación y otra información identificativa sean visibles de un vistazo. Las líneas largas se truncan; las notas completas aparecen en las páginas de detalle. La búsqueda coincide con los nombres para mostrar y las notas de la versión completas, incluidas las líneas que no se muestran en el fragmento. Se admiten notas multilínea, por ejemplo `--release-notes "$(< release-notes.txt)"`. No cambian el nombre para mostrar de la app ni su track.

### Compatibilidad {#preview-metadata-compatibility}

Las notas de la versión no cambian a qué previsualización pertenece una compilación. Se conservan las primeras notas que recibe una previsualización: una carga posterior puede añadir notas a una previsualización que no las tenga, pero no puede sobrescribir ni borrar las existentes. Las previsualizaciones subidas antes de que existieran las notas de la versión siguen siendo válidas sin ellas.

Las implementaciones autoalojadas necesitan una versión del servidor que admita notas de la versión y filtrado por tracks, junto con un cliente actualizado. Los servidores antiguos ignoran las notas. Para los filtros de track y búsqueda de los endpoints de lista, consulta la [Referencia de la API](https://tuist.dev/api/docs).

## Comentarios en pull/merge requests {#pullmerge-request-comments}

> [!WARNING]
> **Se requiere integración con forja Git**
>
> Para obtener comentarios automáticos en pull/merge requests, integra tu <.localized_link href="/guides/server/accounts-and-projects">proyecto remoto</.localized_link> con una forja Git: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, o <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.

Una vez que tu proyecto de Tuist esté conectado con tu plataforma Git, añade <.localized_link href="/cli/share">`tuist share`</.localized_link> después de una compilación exitosa de la aplicación en CI. Tuist publicará un enlace de previsualización directamente en tus pull/merge requests, para que los revisores puedan probar sin compilar localmente:

![Comentario de la app de GitHub con un enlace de Tuist Preview](/images/guides/features/github-app-with-preview.png)

## Automatizaciones {#automations}

Para notificar a los testers sin añadir un paso de CI, selecciona **Preview published** en <.localized_link href="/guides/features/automations#project-events">Automatizaciones</.localized_link> y añade una acción de Slack o webhook.

Para un flujo de trabajo de CI personalizado, usa `--json` para obtener la salida JSON de `tuist share`:

```bash
tuist share --json
```

Usa el resultado para automatizaciones personalizadas, como publicar un mensaje de Slack desde CI. La clave `url` contiene el enlace completo de la previsualización; `qrCodeURL` apunta a una imagen de código QR para abrir la previsualización en un dispositivo:

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
