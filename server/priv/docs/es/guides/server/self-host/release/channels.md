---
{
  "title": "Canales de lanzamiento",
  "titleTemplate": ":title | Self-hosting | Server | Guides | Tuist",
  "description": "Cómo Tuist publica las imágenes Docker del servidor y de Kura a través de los canales canary, release candidate y stable, y cómo fijar tu despliegue a una línea en la que puedas confiar."
}
---

# Canales de lanzamiento {#release-channels}

El servidor de Tuist y el servidor de caché Kura se publican a través de tres canales de imágenes de GHCR con distintas garantías de estabilidad. La instalación recomendada es **stable** y se actualiza una vez a la semana: no avanza cada vez que se fusiona una funcionalidad en `main`, por lo que actualizar ya no significa absorber un lote de cambios no relacionados. Los primeros en adoptar aún pueden ejecutar compilaciones por cada commit en **canary**, y el canal **release candidate** te permite probar a fondo una próxima línea antes de que se vuelva estable.

El servidor y Kura siguen el mismo ritmo semanal y se lanzan al unísono con el <.localized_link href="/cli/release/channels">calendario de lanzamiento del CLI de Tuist</.localized_link>.

## Lanzamientos actuales {#live-release-status}

Los lanzamientos actuales de cada componente se muestran a continuación. Consulta el <.localized_link href="/guides/server/self-host/release/calendar">calendario de lanzamientos</.localized_link> para ver las próximas ventanas y los lanzamientos recientes, incluidas las correcciones y los backports.

<.release_status status={@release_status} components="server,kura" calendar_path="/guides/server/self-host/release/calendar" locale={@locale} />

## Los canales {#the-channels}

| Canal | Formato de versión | Cadencia | Actualiza `:latest`? |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (p. ej., `1.351.0-canary.5`) | Cada commit en `main` | No, activación explícita |
| Release candidate | `X.Y.0-rc.N` (p. ej., `1.351.0-rc.1`) | Se crea a partir de `main` cada lunes y se prueba ~1 semana | No, activación explícita |
| Stable | `X.Y.Z` (p. ej., `1.350.2`, `1.351.0`) | Se promociona cada lunes tras una prueba sin incidencias | **Sí** |

Las compilaciones de Canary y Release candidate se publican como prereleases en GitHub. Cualquier herramienta que excluya las prereleases al resolver `:latest` las omitirá, por lo que solo llegarás a una de ellas si la solicitas explícitamente.

### Canary {#canary}

Cada commit en `main` publica una imagen canary. Canary siempre representa la **siguiente versión menor no publicada**: una vez que se corta una línea para su lanzamiento, `main` avanza a la siguiente versión menor (por ejemplo, de `1.350.0-canary.42` a `1.351.0-canary.1`). Canary es el canal adecuado para un entorno de staging que refleja producción y te da la señal más temprana posible sobre regresiones, o para verificar que una corrección que reportaste se comporta como se espera antes de llegar a stable.

```
ghcr.io/tuist/tuist:1.351.0-canary.5
ghcr.io/tuist/kura:0.55.0-canary.5
```

### Release candidate {#release-candidate}

Cuando una versión menor está lista para publicarse, su línea se congela en una rama protegida `releases/server-<major>.<minor>.x` (o `releases/kura-<major>.<minor>.x`) y se publica como `X.Y.0-rc.1`. La línea tiene las funcionalidades congeladas; solo se aplican mediante cherry-pick las correcciones críticas y las regresiones, y cada corrección aceptada itera la release candidate (`-rc.2`, `-rc.3`, y así sucesivamente). Una vez que el periodo de prueba concluye sin incidencias, la línea se promociona a stable el lunes siguiente.

```
ghcr.io/tuist/tuist:1.351.0-rc.1
ghcr.io/tuist/kura:0.55.0-rc.1
```

### Stable {#stable}

Stable es el canal recomendado y al que apunta toda la documentación. Una versión menor estable (`X.Y.0`) se publica solo cuando una release candidate ha superado el periodo de prueba sin incidencias, y lo **no** avanzan cuando se fusionan nuevas funcionalidades en `main`. Los parches (`X.Y.1`, `X.Y.2`, y siguientes) en una línea estable contienen únicamente correcciones aplicadas mediante backport, nunca nuevas funcionalidades. `:latest` avanza únicamente cuando se promueve una versión estable.

```
ghcr.io/tuist/tuist:1.351.0
ghcr.io/tuist/kura:0.55.0
ghcr.io/tuist/tuist:latest
ghcr.io/tuist/kura:latest
```

## El tren de los lunes {#the-monday-train}

Cada lunes a las 06:00 UTC, los trenes de lanzamiento de los tres componentes se ejecutan de forma sincronizada:

1. **06:00 UTC** — se ejecutan los trabajos de promoción. Cada uno promueve la línea candidata a lanzamiento más reciente que aún no es estable (normalmente la línea creada el lunes anterior) y no hace nada si no hay ninguna.
2. **Después de que se completa cada promoción** — el trabajo de candidato a lanzamiento crea la siguiente línea desde `main`, por lo que una línea recién creada nunca se promueve en la misma ejecución.

Una promoción fallida retrasa la creación: solo se selecciona la línea candidata a lanzamiento más alta por encima de la última estable, por lo que crear la siguiente línea sobre un fallo dejaría aislada la que no se publicó. El lunes siguiente se reintenta automáticamente la línea retrasada.

## Fijar un canal {#pinning-a-channel}

Fija la etiqueta específica que quieras en tu manifiesto de despliegue, valores de Helm o archivo Docker Compose. Ejemplo, usando el chart de Helm:

```yaml
server:
  image:
    repository: ghcr.io/tuist/tuist
    tag: "1.350.2"          # Pinned to a stable patch
    # tag: "1.351.0-rc.1"   # Or opt into a release candidate to soak it
    # tag: "1.351.0-canary.5" # Or opt into a specific canary build

kuraRuntime:
  image:
    repository: ghcr.io/tuist/kura
    tag: "0.54.0"           # Same three channels apply to Kura
```

`:latest` tanto en `ghcr.io/tuist/tuist` como en `ghcr.io/tuist/kura` sigue la versión estable más reciente, y avanza solo en la promoción de los lunes. Fijar `:latest` te da la cadencia semanal estable sin tener que actualizar la etiqueta; fijar una versión específica te da control total sobre cuándo actualizas.

## Estrategia recomendada {#recommended-strategy}

Los canales existen para que puedas desacoplar "obtener las correcciones más recientes" de "obtener las nuevas funcionalidades". Una opción por defecto segura y de bajo esfuerzo es:

1. **Fija producción a una línea menor estable**, por ejemplo `ghcr.io/tuist/tuist:1.351`. Esa línea solo recibe correcciones aplicadas mediante backport, nunca nuevas funcionalidades, por lo que las actualizaciones del día a día mantienen un riesgo bajo. Cambia la fijación cuando estés listo para adoptar la siguiente versión menor.
2. **Ejecuta un entorno de staging en canary o en una etiqueta específica de candidato a lanzamiento.** Staging detecta las regresiones que de otro modo llegarían a tus usuarios, y cuanto más cerca de `main` siga staging, antes las encontrarás. Un entorno de staging en la línea candidata a lanzamiento actual es un buen punto intermedio: prueba exactamente los mismos bytes que se volverán estables el próximo lunes.
3. **Sigue el [changelog del servidor](/changelog) para saber qué se ha publicado realmente.** Cada promoción estable se anuncia allí con la lista de pull requests que se incluyeron.

Si prefieres que las nuevas funcionalidades lleguen a producción automáticamente en cuanto se vuelvan estables, mantén producción en `:latest`. Solo ten en cuenta que la etiqueta avanza semanalmente los lunes por la mañana, así que programa tu ventana de despliegue en consecuencia.

## Backports {#backports}

En cualquier momento se mantienen activamente dos líneas estables del servidor (y de Kura): la línea actual recibe regresiones y correcciones de seguridad como pull requests de backport, y la línea anterior solo recibe correcciones críticas y de seguridad. Las líneas más antiguas no reciben backports; actualiza a una línea mantenida para recibir correcciones. Cuando se promueve una nueva línea a estable, la línea que era actual pasa a ser "anterior", y la línea que era "anterior" deja de recibir backports.

Los backports se publican bajo demanda como lanzamientos de parche `X.Y.(Z+1)`. Nunca mueven `:latest`.
