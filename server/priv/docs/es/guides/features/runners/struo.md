---
{
  "title": "Ejecución remota de Struo",
  "titleTemplate": ":title · Runners · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta acciones de comandos de grafo de Struo elegibles en los workers de ejecución remota de Linux de Tuist."
}
---
# Ejecución remota de Struo {#struo-remote-execution}

<a id="once-remote-execution"></a>

La caché compartida evita repetir el trabajo que otra máquina ya ha completado. La ejecución remota también traslada los fallos de caché elegibles fuera de tu ordenador: Struo programa las acciones de comandos de grafo en los workers de un solo uso de Linux de Tuist y recupera sus resultados a través de la misma caché del proyecto.

> [!NOTE]
> La ejecución remota está disponible actualmente solo por invitación. [Contáctanos](mailto:contact@tuist.dev) para solicitar acceso para tu cuenta.

> [!IMPORTANT]
> **Requisitos**
>
> - Una cuenta de Tuist con la ejecución remota habilitada y capacidad de ejecución disponible.
> - Struo 4.4.0 o posterior.
> - Un servidor compatible que anuncie la imagen del worker, el endpoint de caché, la concurrencia y un directorio de ejecución absoluto. Los servidores que omiten el directorio no son compatibles con el cliente actual de Struo; Struo se detiene antes de subir el trabajo.
> - Comandos y toolchains que pueden ejecutarse en `linux/amd64` dentro de la imagen del worker anunciada.

Esto ejecuta acciones de grafo, no un trabajo de CI completo. Configurar Struo no instala la orquestación de flujos de trabajo de GitHub o GitLab.

## Configuración {#setup}

Completa <.localized_link href="/guides/get-started/struo-project">Primeros pasos con Struo</.localized_link>. Selecciona el mismo proveedor de Tuist para la caché y la ejecución, y fija en `struo.star` la imagen del worker que anuncia el servicio:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
    execution_image = "sha-REPLACE_WITH_THE_IMAGE_TAG",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    execution = {"provider": "tuist"},
)
```

Autentícate con credenciales que puedan leer y escribir en la caché del proyecto, y luego solicita la ejecución remota:

```bash
struo build --remote MyTarget
```

Reemplaza el objetivo y la etiqueta de la imagen con los tuyos. Struo comprueba la imagen anunciada, el directorio de ejecución, el destino de la caché y la capacidad de la cuenta antes de subir el trabajo. La caché y la ejecución deben apuntar al mismo proyecto.

## Preparar acciones para los workers {#prepare-actions-for-workers}

- Declara las entradas y salidas. Las salidas deben permanecer dentro del directorio de trabajo de la acción.
- Resuelve las herramientas dentro de la imagen del worker, no en rutas absolutas del ordenador iniciador.
- Usa acciones que sean seguras de repetir: un fallo del worker o un reinicio del servicio pueden provocar otra ejecución.
- Mantén los tiempos de espera dentro del límite de diez minutos por acción del servicio. Los requisitos no compatibles, incluida la denegación de red, fallan en lugar de ejecutarse localmente en silencio.

Struo respeta la concurrencia de acciones anunciada por la cuenta y aplica un retroceso cuando la cola del servicio está llena. Cambiar la imagen separa la configuración de compilación y los resultados en caché, evitando la reutilización entre imágenes de workers incompatibles.

## Inspeccionar la ejecución remota {#inspect-remote-execution}

La barra lateral del proyecto tiene una página de **Ejecución remota** . Su tarjeta de **Analíticas** muestra las ejecuciones y el tiempo total de ejecución del período seleccionado, como se describe en <.localized_link href="/guides/features/cache/bazel-cache#running-actions-and-usage">Ejecutar acciones y uso</.localized_link>. Con las versiones de Struo posteriores a la 2.19.0, cada acción remota nombra la ejecución de Struo a la que pertenece, por lo que la página también grafica los tiempos de cola y ejecución, y lista las ejecuciones con sus acciones remotas, resultados y tiempos, mostrando primero las ejecuciones en curso. Una ejecución abre su página en **Ejecuciones de compilación**. . Las ejecuciones de clientes anteriores y las acciones respondidas desde la caché remota no se cuentan allí. Las acciones remotas en ejecución y en cola en este momento están disponibles desde la herramienta MCP `get_remote_execution_activity` y su endpoint REST. Ambas provienen del servicio de ejecución, no de los carriles de workers.

Consulta [la guía de ejecución remota de Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-runners#run-actions-on-tuist-workers) para conocer la gestión de colas, la actualización de autenticación y las anulaciones de endpoints de caché. Sigue <.localized_link href="/guides/features/build-insights/struo">Análisis de compilaciones de Struo</.localized_link> para inspeccionar las ejecuciones resultantes.
