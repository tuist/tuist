---
{
  "title": "Análisis de compilaciones de Elixir",
  "titleTemplate": ":title · Análisis de compilaciones · Funcionalidades · Guías · Tuist",
  "description": "Mide cuánto tarda en compilar tu proyecto de Elixir con Mix, sus advertencias y los archivos que ralentizan tus compilaciones."
}
---
# Análisis de compilaciones de Elixir {#elixir-build-insights}

El paquete Hex de Tuist puede enviar analíticas de compilación a Tuist. Los tiempos de compilación, el grafo de dependencias entre tus archivos y cómo evolucionan ambos con el tiempo te dan lo que necesitas para optimizar tu grafo de compilación y aprovechar al máximo todos los núcleos disponibles en el entorno donde se realiza la compilación.

> [!IMPORTANT]
> **Requisitos**
>
> - Completo <.localized_link href="/guides/get-started/elixir-project">Primeros pasos con Elixir</.localized_link>

## Reporta tus compilaciones {#report-your-builds}

La configuración compartida instala la integración de compilación. Sigue usando tus comandos habituales:

```bash
mix compile
```

La integración cubre `mix compile` y cada compilación que dispara otra tarea, como `mix test` o `mix phx.server`. No se reporta una compilación si no hay nada que hacer, por lo que el panel solo muestra las compilaciones que han realizado trabajo.

## Reclamación del actor del reporte {#report-actor-claim}

Las solicitudes de reporte de compilación y tests de Mix incluyen el opcional `x-tuist-actor-id` header solo cuando configuras explícitamente una etiqueta. Establece `TUIST_ACTOR_ID` a una etiqueta con ámbito de organización, o añade `actor_id: "developer-label"` a la `tuist` configuración. La resolución prioriza la variable de entorno, luego las opciones de `:actor_id` tiempo de ejecución, luego la configuración del proyecto. No se envía ninguna etiqueta por defecto y el paquete no detecta los nombres de usuario del sistema operativo. Una etiqueta de proyecto fija se aplica a todos los que usan esa configuración. Las anulaciones vacías o inválidas omiten la reclamación en lugar de usar un valor por defecto; esto no elimina la identidad verificada basada en credenciales. Si un proxy personalizado rechaza headers desconocidos, puedes desactivarlo con `TUIST_ACTOR_ID=""`.

Los identificadores deben tener entre 1 y 128 bytes de ASCII imprimible sin espacios. Las anulaciones inválidas se omiten sin usar valores por defecto. Las credenciales individuales verificadas tienen prioridad; otros identificadores reportados por el cliente se muestran como **No verificado**, nunca autorizan el acceso ni se vinculan automáticamente a los usuarios. Cualquiera que pueda ver los reportes del proyecto puede ver estos identificadores, incluidos los espectadores públicos cuando el proyecto es público, y se incluyen en las exportaciones de datos, por lo que no debes incluir secretos. Los servidores antiguos ignoran el header opcional y los nuevos servidores aceptan clientes antiguos sin él. Los nuevos reportes con token compartido sin identificador muestran **Desconocido**, en lugar de la organización que publica; los reportes históricos conservan su atribución anterior. El reporte de compilaciones y tests requiere autenticación por defecto. Las instalaciones autoalojadas pueden habilitar explícitamente el reporte sin credenciales como se describe a continuación.

## Reporte sin credenciales en una red privada {#network-trusted-publishing}

Después de que un operador configura `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` en la instancia y la reinicia como se describe en la <.localized_link href="/guides/server/self-host/server#network-trusted-access">guía de autoalojamiento</.localized_link>, configura tu destino. El SDK descubre automáticamente si la instancia permite el reporte sin credenciales cuando estas están ausentes. La configuración de la instancia cubre todos los proyectos compatibles y no tiene un interruptor en el panel:

```elixir
tuist: [
  url: "https://tuist.internal.example",
  project: "account/project"
]
```

`mix tuist.compile` Errores `mix tuist.test` publican reportes estructurados sin iniciar sesión cuando las credenciales están genuinamente ausentes y el descubrimiento confirma que el servidor lo permite. No se requiere ningún flag de cliente ni opt-in del proyecto. Las credenciales presentes, incluida la identidad OIDC de CI suministrada, se usan o rechazan, nunca se ignoran para degradar a un reporte sin firmar. Un `TUIST_TOKEN` solo con espacios en blanco es un error. Un `TUIST_TOKEN` vacío puede recurrir a credenciales almacenadas válidas o a un OIDC suministrado, y las credenciales almacenadas obsoletas pueden recurrir al OIDC suministrado; ambas rutas permanecen autenticadas y nunca habilitan el reporte sin firmar. Las credenciales inutilizables se conservan y fallan cuando ningún respaldo autenticado tiene éxito. Actualiza cada réplica del servidor a una versión compatible con el descubrimiento antes de actualizar los clientes sin credenciales; los servidores antiguos sin descubrimiento, las instancias deshabilitadas y los fallos de descubrimiento siguen requiriendo autenticación.

Las ejecuciones sin firmar son telemetría, no evidencia de confianza para tests inestables, cuarentena, cobertura o ejecución selectiva. La planificación de shards, los archivos de compilación y los endpoints de cobertura/artefactos siguen requiriendo credenciales. Establece `TUIST_ACTOR_ID=""` de forma independiente para omitir la reclamación del actor configurada; la identidad de credencial verificada no se ve afectada.

## Qué se rastrea {#what-is-tracked}

Para cada compilación, el paquete recopila:
- Su duración, si tuvo éxito y el entorno de Elixir, Erlang/OTP y Mix con el que se ejecutó
- Cada advertencia y error, con su archivo y línea
- Cuánto tardó en compilar cada archivo y los módulos que define
- Los archivos de los que depende cada archivo, y si los necesita en tiempo de compilación o solo en tiempo de ejecución
- Lo que hizo el build además de compilar archivos, como la comprobación de tipos, la escritura en disco y los demás compiladores de Mix
- El uso de procesador, memoria, red y disco de la máquina durante el build
- La rama y el commit, y en integración continua, el proveedor y la ejecución

## Descubre qué ralentiza un build {#find-what-slows-a-build-down}

Abre un build desde **Builds → Ejecuciones de builds** en el dashboard. Los builds, sus recuentos de diagnósticos y sus resúmenes de caché de dependencias también están disponibles a través de `tuist build mix list` Errores `tuist build mix show`, `GET /api/projects/{account_handle}/{project_handle}/mix/builds`, y las `list_mix_builds` Errores `get_mix_build` <.localized_link href="/guides/features/agentic-coding/mcp">La</.localized_link>.

Advertencias **pestaña muestra los archivos que compiló el build. Puedes agruparlos por módulo, buscarlos y ordenarlos por:** Duración de la compilación
- **para encontrar los archivos que son lentos por sí mismos.**, Dependientes en tiempo de compilación
- **el número de archivos que no pueden compilarse hasta que este lo haga. Un archivo lento con muchos dependientes retrasa el resto del build, y cambiarlo obliga a recompilarlos todos.**, Dependencias en tiempo de compilación
- **el número de archivos a los que este espera.**, Resumen de un build de Mix de una aplicación Phoenix

![La](/images/guides/features/elixir/build.png)

Advertencias **pestaña muestra el mismo build a lo largo del tiempo: qué archivos se compilaron en paralelo, dónde el build comprobó tipos y escribió en disco, y cómo estaba la máquina en cada momento. Un tramo con una sola barra es un tramo donde el build no pudo usar los núcleos que tenía.** Línea de tiempo de un build completo de Mix de una aplicación Phoenix

![Las](/images/guides/features/elixir/build-timeline.png)

Advertencias **y** Errores **pestañas muestran los diagnósticos del build.** Metadatos personalizados

## Adjunta etiquetas y datos clave-valor a los builds de Mix para distinguir ejecuciones de diferentes equipos, hardware o flujos de trabajo. Ambos aparecen en la página de detalles de cada build. {#custom-metadata}

Configura metadatos con variables de entorno:

También puedes configurar metadatos en

```sh
export TUIST_TAGS="nightly,release"
export TUIST_VALUES="ticket=TUIST-123,runner=linux-arm64"
```

Las etiquetas de ambos lugares se combinan. Cuando la misma clave se configura en ambos lugares, el valor en la variable de entorno tiene prioridad. `mix.exs`:

```elixir
tuist: [
  project: "account/project",
  tags: ["nightly", "release"],
  values: %{"ticket" => "TUIST-123", "runner" => "linux-arm64"}
]
```

Las etiquetas solo deben contener letras, números, guiones y guiones bajos. Un build puede tener hasta 50 etiquetas, y cada etiqueta puede contener hasta 50 caracteres. Un build puede tener hasta 20 entradas clave-valor, cada clave puede contener hasta 50 caracteres y cada valor puede contener hasta 500 caracteres. Estos son los mismos límites del lado del servidor utilizados para los metadatos de builds de Xcode. El paquete omite las etiquetas no válidas y las entradas de metadatos vacías o de tamaño excesivo antes de enviar el informe, por lo que una configuración no válida no puede impedir que se almacene el resto del informe de análisis de compilaciones. Usa metadatos clave-valor para los valores que no cumplan con la restricción de etiquetas.

Los metadatos personalizados se adjuntan a los builds, no a las ejecuciones de tests.

Los metadatos personalizados son visibles para los miembros del proyecto en el dashboard. No los uses para credenciales, tokens de acceso u otros datos sensibles. Tuist conserva los datos de builds de Mix, incluidos estos metadatos, durante 90 días. Consulta la

Los metadatos personalizados son visibles para los miembros del proyecto en el dashboard. No los uses para credenciales, tokens de acceso u otros datos sensibles. Tuist conserva los datos de builds de Mix, incluidos estos metadatos, durante 90 días. Consulta la <.localized_link href="/guides/server/data-retention">política de retención de datos</.localized_link> para más detalles.

## Solución de problemas {#troubleshooting}

Los informes nunca cambian el resultado de tu compilación: si no se puede enviar el informe, la compilación finaliza como lo habría hecho de todos modos y no se imprime nada. Para ver por qué no se envió un informe, configura `TUIST_DEBUG=1`:

```bash
TUIST_DEBUG=1 mix compile --force
```
