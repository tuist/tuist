---
{
  "title": "Previews de Struo",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Publica previews de aplicaciones para Android, simuladores de Apple y macOS a través del proveedor nativo de Tuist de Struo."
}
---
# Previews de Struo {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) puede publicar artefactos de aplicaciones en Tuist para que tus compañeros puedan probar un build sin tener que recompilarlo localmente. Usa [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) o posterior y un servidor de Tuist con el receptor de artefactos.

## Configura el destino

Completa <.localized_link href="/guides/get-started/struo-project">Get started with Struo</.localized_link>, luego añade la vinculación del artefacto en el `struo.star` del workspace. Reutiliza el proveedor si ya está configurado para la caché y añade `artifacts` a tu llamada existente a `use_infrastructure`, ya que Struo solo acepta una:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo auth login --provider tuist
struo artifact publish MyApplication --track review
```

El receptor conserva el conjunto completo, los manifiestos de los miembros y las cargas útiles, incluidas las interfaces desconocidas. Las interfaces nativas compatibles se proyectan de forma asíncrona en las previews utilizando la visibilidad, el acceso y la distribución predeterminados del proyecto. El contenido genérico de los artefactos se mantiene privado, incluso en proyectos públicos. Un recibo confirma el almacenamiento del artefacto, no la finalización del procesamiento de la preview; su URL abre la lista de previews del proyecto.

## Aplicaciones elegibles

La proyección de Apple acepta metadatos `dev.struo.apple-install.v2` para aplicaciones de macOS y simulador firmadas ad-hoc exportadas en macOS. Las aplicaciones para dispositivos físicos no son elegibles. La proyección de Android acepta metadatos `dev.struo.android-install.v1` con una firma verificada. Struo aprueba la publicación automática solo para APKs firmados para debug y sin instrumentación. Las interfaces desconocidas siguen siendo descargables como artefactos sin crear previews. Los enlaces de instalación de Android conservan un nombre de archivo `.apk` aunque las cargas útiles se almacenen bajo resúmenes de contenido.

## Activar la publicación tras las compilaciones

Enumera las aplicaciones en la misma llamada a `use_infrastructure`:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
    publish_on_build = ["MyApplication"],
)
```

```bash
struo artifact publish MyApplication --allow-on-build
struo build MyApplication
```

Todas las compilaciones solicitadas deben completarse con éxito. La publicación automática también requiere la aprobación del productor para todo el cierre y la autorización local para esta máquina, workspace, endpoint exacto, target y destino estable del proyecto de Tuist. Sin una política o autorización, no se realizan solicitudes de red para la publicación de artefactos. Las compilaciones normales de Struo siguen estando libres de efectos secundarios de publicación implícitos.

Reproducir la misma publicación retenida verifica el recibo remoto y evita otra carga. Esto difiere del comportamiento de build duplicado de `tuist share`.

## Retención

Las publicaciones de artefactos expiran después de 30 días en Tuist alojado. Las instancias autoalojadas usan `TUIST_APP_PREVIEW_RETENTION_DAYS`; dejarlo sin configurar desactiva la expiración para esta familia. Los registros expirados permanecen como tumbas y no pueden reactivarse reproduciendo la misma intención. Los flujos de trabajo existentes de firma, visibilidad y distribución de `tuist share` permanecen sin cambios.

Consulta <.localized_link href="/guides/features/previews#run-a-preview">Ejecutar una preview</.localized_link> para ejecutar compilaciones publicadas, acceso, tracks y badges de README.

## Previews de Apple

Para previews elegibles de simuladores de Apple y macOS, consulta las <.localized_link href="/guides/features/previews/run/macos">instrucciones de la app complementaria de Tuist para macOS</.localized_link>. Las aplicaciones para dispositivos físicos siguen sin ser elegibles para la publicación en Struo.
