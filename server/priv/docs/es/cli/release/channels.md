---
{
  "title": "Canales de publicación",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Cómo Tuist distribuye la CLI a través de los canales canary, candidato a versión y estable, y cómo fijar a tu equipo en una línea de versiones en la que puedas confiar."
}
---

# Canales de publicación {#release-channels}

El CLI de Tuist se distribuye a través de tres canales con distintas garantías de estabilidad. La instalación recomendada es **stable** y avanza lentamente: no progresa cada vez que se integra una funcionalidad, por lo que actualizar ya no implica asimilar un lote de cambios no relacionados. Los early adopters aún pueden ejecutar builds por cada commit en **canary**, y el **release candidate** canal permite a los equipos probar a fondo una línea futura antes de que se estabilice.

## Publicaciones actuales {#live-release-status}

La promoción a estable está programada para los lunes a las 06:00 UTC. Tras una promoción programada exitosa, la siguiente release candidate se corta desde `main`, y los canary posteriores pasan al siguiente minor. Consulta el <.localized_link href="/cli/release/calendar">calendario de lanzamientos</.localized_link> para conocer las próximas ventanas y las releases recientes, incluidos los parches y los backports.

<.release_status status={@release_status} components="cli" calendar_path="/cli/release/calendar" locale={@locale} />

## Los canales {#the-channels}

| Los canales | Canal | Formato de versión | Cadencia |
| --- | --- | --- | --- |
| Canary | `X.Y.0-canary.N` (p. ej. `4.201.0-canary.42`) | Cada commit en `main` | 1 semana |
| Release candidate | `X.Y.0-rc.N` (p. ej. `4.200.0-rc.1`) | Cortado desde `main` cada lunes, se prueba a fondo ~ cada lunes, prueba a fondo durante  | 1 semana |
| Stable | `X.Y.Z` (p. ej. `4.200.0`, `4.200.1`) |  (p. ej.,  | **Promovido cada lunes tras una validación limpia** |

Los builds de los canales canary y release candidate se publican como prereleases. Herramientas como Mise y Homebrew excluyen las prereleases al resolver `latest`Las builds de canary y release candidate se publican como prereleases. Herramientas como Mise y Homebrew excluyen las prereleases al resolver ",", una instalación básica o un pin de línea, por lo que solo acabarás en una de ellas si la solicitas explícitamente.

### Canary {#canary}

Cada commit en `main` publica un canary. Canary siempre representa la **siguiente minor no publicado**: una vez que se corta una línea para el lanzamiento, `main` avanza al siguiente minor (por ejemplo, de `4.200.0-canary.42` a `4.201.0-canary.1`). Canary es el canal adecuado para los early adopters que quieren la señal más temprana posible, o para verificar que una corrección que reportaste o a la que contribuiste se comporta como se espera antes de llegar a stable.

### Release candidate {#release-candidate}

Cuando un minor está listo para publicarse, su línea se congela en una rama protegida de `releases/<major>.<minor>.x` y se publica como `X.Y.0-rc.1`. La línea tiene las funcionalidades congeladas; solo se incorporan mediante cherry-pick las correcciones críticas y las regresiones, y cada corrección aceptada incrementa la RC (`-rc.2`, `-rc.3`, …). Una vez que el período de estabilización concluye sin problemas, la línea se promueve a stable.

### Stable {#stable}

Stable es el canal recomendado y al que apunta toda la documentación. Una versión minor stable (`X.Y.0`) se publica solo cuando una release candidate se ha probado a fondo sin problemas, y no **no** avanza cuando se integran nuevas funcionalidades en `main`. Los parches (`X.Y.1`, `X.Y.2`, …) en una línea stable contienen solo correcciones backporteadas, nunca nuevas funcionalidades.

## Elegir una versión {#choosing-a-version}

Con <.localized_link href="/guides/install-tuist">Mise</.localized_link> (recomendado):

```bash
mise use tuist@latest              # Latest stable (recommended)
mise use tuist@4.200               # Pin to a stable line; receives backported fixes only
mise use tuist@4.200.1             # Pin to an exact stable patch
mise use tuist@4.201.0-rc.1        # Opt into a release candidate to soak it
mise use tuist@4.201.0-canary.42   # Opt into a specific canary build
```

Con Homebrew, `brew install --formula tuist` siempre instala la última versión estable; las prereleases no se distribuyen a través de la fórmula.

## Estrategia recomendada {#recommended-strategy}

1. **Fijar en una línea stable**, por ejemplo `tuist@4.200`. Esa línea solo recibe correcciones backporteadas, nunca nuevas funcionalidades, por lo que las actualizaciones del día a día tienen un riesgo mínimo.
2. **Adopta nuevas funcionalidades de forma deliberada.** Cuando estés listo para el siguiente minor, pruébalo a fondo en el canal release candidate y luego mueve tu pin a la nueva línea estable.
3. **Prueba canary** en un entorno no crítico si eres un early adopter que quiere la señal más temprana posible.

## Soporte y backports {#support-and-backports}

En cualquier momento se mantienen activamente dos líneas stable:

| Línea | Recibe |
| --- | --- |
| Actual (`X.Y.x`) | Correcciones de regresiones y de seguridad |
| Anterior (`X.(Y-1).x`) | Solo correcciones críticas y de seguridad |
| Anteriores | Ninguna - actualiza a una línea con soporte |

Las correcciones llegan primero a `main` (canary). Las regresiones y las correcciones de seguridad se llevan a la línea estable actual mediante backport, y la línea anterior solo recibe correcciones críticas y de seguridad. Otras correcciones de errores no se llevan mediante backport; se publican con el siguiente minor. Cuando una nueva línea se promueve a estable, la línea que era actual pasa a ser "anterior", y la línea que era "anterior" deja de recibir backports.

Independientemente del canal, el servidor de Tuist se mantiene <.localized_link href="/cli/compatibility">compatible</.localized_link> compatible con cualquier CLI publicado en los últimos 3 meses, por lo que fijar el pin a una línea estable nunca te deja fuera de la ventana de soporte siempre que actualices dentro de ese período.
