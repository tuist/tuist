---
{
  "title": "Caché de Struo",
  "titleTemplate": ":title · Caché · Funcionalidades · Guías · Tuist",
  "description": "Comparte los resultados de las acciones de Struo entre las máquinas de los desarrolladores y la CI con la caché remota de Tuist."
}
---
# Caché de Struo {#struo-cache}

<a id="once-cache"></a>

Struo puede reutilizar resultados localmente, pero la caché local de un desarrollador no llega a sus compañeros ni a un worker de CI nuevo. Tuist proporciona una caché remota compartida para que el trabajo coincidente solo tenga que ejecutarse en una máquina.

## Configuración {#setup}

Completa <.localized_link href="/guides/get-started/struo-project#connect-the-project">Primeros pasos con Struo</.localized_link>, luego revisa la vinculación de caché en el `struo.star` en la raíz de tu repositorio:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

Autentícate con `struo auth login --provider tuist`. No se requiere ningún ejecutable de Tuist ni plugin de caché adicional. El mismo proveedor admite [scripts cacheables](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) y [targets del grafo](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

Solo el trabajo declarado como cacheable por Struo puede reutilizarse. Declara las entradas, salidas y el entorno del que depende el trabajo; configurar una caché remota no hace que un comando arbitrario sea reproducible.

## Verifica la reutilización compartida {#verify-shared-reuse}

Ejecuta el mismo script cacheable o target del grafo en dos máquinas con entradas y configuración coincidentes:

```bash
struo build MyApplication
```

La primera máquina puebla la caché compartida. En una segunda máquina cuya caché local no ha visto ese resultado, un acierto de caché y las salidas restauradas confirman la reutilización remota. Repetir el comando solo en la primera máquina puede demostrar un acierto local, no que Tuist haya proporcionado el resultado.

## Inspecciona la actividad de la caché {#inspect-cache-activity}

Abre **Struo Cache** en tu proyecto de Tuist para inspeccionar los aciertos de caché de acciones, transferencias, latencia y rendimiento. Abre la vista de **Caché** para inspeccionar las decisiones de acción reportadas y la actividad de objetos de contenido.

Los resultados de acción y los objetos de contenido responden a preguntas diferentes: un resultado de acción faltante significa que Struo debe hacer el trabajo, mientras que una solicitud de objeto de contenido transfiere una entrada o salida. No trates la descarga de un blob como una acción ejecutada o un acierto de caché de acción.

Para el grafo de acciones de la ejecución y los errores estructurados, consulta <.localized_link href="/guides/features/build-insights/struo">Análisis de compilaciones de Struo</.localized_link>.

## Integración continua {#continuous-integration}

Usa `TUIST_TOKEN` o el inicio de sesión OIDC sin interfaz de Struo, como se describe en <.localized_link href="/guides/integrations/continuous-integration#struo">Struo en integración continua</.localized_link>. Mantén las credenciales fuera de `struo.star`.

La <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">política de subida a la caché de la cuenta</.localized_link> determina quién puede publicar resultados. Un desarrollador de solo lectura puede consumir entradas producidas por la CI sin convertirse en un escritor de la caché.

Consulta [la integración de Struo con Tuist](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) para ver los reintentos de conexión y la resolución de problemas. Los reintentos no hacen que las subidas interrumpidas se puedan reanudar.
