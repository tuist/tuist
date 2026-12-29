---
{
  "title": "Snapshots",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Detecta regresiones visuales en proyectos de Xcode y Gradle: Tuist almacena las imágenes de tus snapshots, compara cada pull request con su línea base y te permite aprobar o rechazar los cambios desde el panel o el pull request."
}
---
# Snapshots {#snapshots}

> [!IMPORTANT]
> **Solo por invitación**
>
> Actualmente, Snapshots está disponible solo por invitación. [Contáctanos](mailto:contact@tuist.dev) o escríbenos en el [Discord de la comunidad](https://discord.gg/VDX5Tq8x99) para solicitar acceso para tu cuenta.

Los tests de snapshots renderizan tu UI en imágenes y las comparan con imágenes de referencia para detectar regresiones visuales. En lugar de hacer commit de esas imágenes de referencia en tu repositorio, subes a Tuist las imágenes que genera cada ejecución de tests. Tuist las compara con una **línea base**, , muestra los cambios en el panel y falla la ejecución hasta que alguien apruebe los cambios.

- Sin imágenes de referencia en Git, los checkouts se mantienen pequeños y nadie tiene que resolver conflictos en archivos PNG.
- Los revisores ven los cambios junto al código: uno al lado del otro, como un diff, o con efectos de barrido o de capa cebolla.
- Los cambios se aprueban o rechazan en el panel o en el pull request, y la aprobación se convierte en la nueva línea base una vez que se fusiona la rama.

## Cómo funciona {#how-it-works}

1. Tus tests renderizan imágenes, por ejemplo, de cada preview de SwiftUI o Compose.
2. El CLI de Tuist o el plugin de Gradle las sube como un **build de snapshots** del commit actual.
3. Tuist elige la línea base: el build de tu rama por defecto en el commit desde el que partió tu rama.
4. Cada imagen se compara con su línea base y se marca como cambiada, añadida, eliminada o sin cambios.
5. El build recibe un veredicto:

| Veredicto | Ejecución | Cuándo |
| --- | --- | --- |
| Línea base | Pasa | La compilación proviene de la rama por defecto, por lo que las compilaciones posteriores se comparan con ella. Su página muestra los cambios del commit respecto al anterior. |
| Pasó | Pasa | Ninguna imagen cambió ni se eliminó. Las imágenes nuevas no necesitan revisión. |
| Necesita revisión | Falla | Las imágenes cambiaron o se eliminaron, y nadie las ha revisado todavía. |
| Aprobado | Pasa | Alguien aprobó los cambios. |
| Rechazado | Falla | Alguien ha rechazado los cambios. |

Las compilaciones se comparan dentro de un **conjunto**, como `ios-iphone` o `android-phone`. Usa un conjunto por configuración de dispositivo para que las imágenes renderizadas a diferentes tamaños nunca se comparen entre sí.

## Configuración {#set-up}

Elige la integración para tu proyecto:

<.home_cards>
  <.home_card
    title="Xcode"
    details="Snapshot every SwiftUI preview of an Xcode project with tuist xcodebuild test."
    link="/guides/features/snapshots/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Snapshot every SwiftUI preview of a Tuist generated project with tuist test."
    link="/guides/features/snapshots/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Snapshot every Compose preview, or upload what Paparazzi and Roborazzi record, with the Tuist Gradle plugin."
    link="/guides/features/snapshots/gradle"
/>
</.home_cards>

> [!TIP]
> **Más rápido en Tuist Runners**
>
> En <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, las imágenes de snapshot se guardan en el almacenamiento propio de los runners, por lo que las subidas y las descargas de la línea base no esperan al almacenamiento predeterminado. Así, la primera línea base de 5000 imágenes tarda unos 13 segundos en lugar de 46.

## Revisa los cambios en el panel {#dashboard}

Cada build de snapshots tiene una página en **Tests → Snapshots** del panel de tu proyecto. Muestra el veredicto del build, la rama, el commit, el pull request y la línea base, y lista las imágenes por estado y grupo. Usa **Aprobar cambios** o **Rechazar cambios** para revisar el build. Puedes cambiar la revisión más tarde.

![Un build de snapshots que necesita revisión, con una imagen modificada junto a su línea base](/images/guides/features/snapshots/review.png)

Cambia entre **Lado a lado**, **Diff**, que resalta los píxeles modificados, **Barrido**, que se desliza entre la línea base y la nueva imagen, y **Cebolla**, que funde una con la otra. Cada imagen se puede abrir a pantalla completa.

![El modo de barrido, deslizándose entre la línea base y la nueva imagen](/images/guides/features/snapshots/wipe.png)

## Revisa los cambios en el pull request {#pull-request}

Con la <.localized_link href="/guides/integrations/gitforge/github">app de GitHub</.localized_link> instalada, cada build de snapshots de un pull request recibe un check llamado `tuist/snapshots (<set>)`. Mientras los cambios necesitan revisión, o después de que un revisor los haya rechazado, el check falla y bloquea el merge si es obligatorio:

![El cuadro de merge del pull request con el check de snapshots fallando porque los cambios fueron rechazados](/images/guides/features/snapshots/github-pr-checks.png)

El check cuenta las imágenes modificadas, añadidas y eliminadas del conjunto y enlaza al build en el panel. Aprueba o rechaza los cambios desde la página del check, sin salir de GitHub. El check se actualiza con el nombre del revisor, y un build rechazado aún puede aprobarse más tarde.

![El check de snapshots en GitHub después de que se rechazaron los cambios, con el botón para aprobarlos](/images/guides/features/snapshots/github-check-run.png)

Aprobar no vuelve a ejecutar tus tests: solo pasa el check. Los builds posteriores de la misma rama mantienen la aprobación siempre que tengan exactamente los mismos cambios, por lo que volver a ejecutar el CI o hacer push de un commit que no toque las imágenes revisadas también pasa. Cualquier otro cambio en las imágenes requiere una nueva revisión. Una vez que la rama se fusiona, el build de la rama por defecto se convierte en la nueva línea base.
