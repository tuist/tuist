---
{
  "title": "Lanzamientos",
  "titleTemplate": ":title | Colaboradores | Tuist",
  "description": "Descubre cómo funciona el proceso de lanzamiento continuo de Tuist"
}
---
# Lanzamientos

Tuist publica nuevas versiones automáticamente a medida que los cambios se fusionan en la rama principal. La CLI, el servidor y el servidor de caché Kura se distribuyen a través de canales de lanzamiento (canary, release candidate, stable) para que la instalación recomendada se mantenga estable y con un ritmo pausado; generar un release candidate y promoverlo a stable son pasos deliberados y semanales. La app se publica de forma continua (la app de iOS solo se despliega de forma continua en TestFlight, ver más [aquí](#app-store-release)).

## Visión general

Publicamos estos componentes principales:
- **CLI de Tuist** - La herramienta de línea de comandos, distribuida a través de canary, release candidate y stable [canales](#release-channels)
- **Tuist Server** - Los servicios de backend, distribuidos a través del mismo modelo de canales que la CLI
- **Kura** - El servidor de caché, distribuido a través del mismo modelo de canales que la CLI
- **Tuist App** - Las apps de macOS e iOS, publicadas de forma continua (la app de iOS solo se despliega de forma continua en TestFlight, ver más [aquí](#app-store-release))

Cada push a `main` publica un prerelease canary para la CLI, el servidor y Kura. Un lanzamiento estable para cada uno de esos componentes se genera solo cuando un mantenedor promueve un release candidate probado, y el calendario semanal ejecuta los tres trenes al mismo tiempo (ver [Canales de lanzamiento](#release-channels)). La app publica una versión estable en cada push a `main`.

## Cómo funciona

### 1. Convenciones de commits

Usamos [Conventional Commits](https://www.conventionalcommits.org/) para estructurar nuestros mensajes de commit. Esto permite que nuestras herramientas comprendan la naturaleza de los cambios, determinen los incrementos de versión y generen los changelogs correspondientes.

Formato: `type(scope): description`

#### Tipos de commit y su impacto

| Tipo | Descripción | Impacto en la versión | Ejemplo |
|------|-------------|----------------|---------|
| `feat` | Nueva funcionalidad o capacidad | Incremento de versión menor (x.Y.z) | `feat(cli): add support for Swift 6` |
| `fix` | Corrección de error | Incremento de versión de parche (x.y.Z) | `fix(app): resolve crash when opening projects` |
| `docs` | Cambios en la documentación | Sin lanzamiento | `docs: update installation guide` |
| `style` | Cambios en el estilo de código | Sin lanzamiento | `style: format code with swiftformat` |
| `refactor` | Refactorización de código | Sin lanzamiento | `refactor(server): simplify auth logic` |
| `perf` | Mejoras de rendimiento | Incremento de versión de parche | `perf(cli): optimize dependency resolution` |
| `test` | Adiciones y cambios en tests | Sin lanzamiento | `test: add unit tests for cache` |
| `chore` | Tareas de mantenimiento | Sin lanzamiento | `chore: update dependencies` |
| `ci` | Cambios en CI/CD | Sin lanzamiento | `ci: add workflow for releases` |

Para la CLI, estos incrementos determinan la versión canary y la agrupación del changelog. Las versiones estables de la CLI son líneas menores ("`X.Y.0`") recortadas manualmente, y los parches estables ("`X.Y.Z`) provienen solo de backports, por lo que un `feat` o `fix` llega a los usuarios de la CLI a través del flujo de canales que se detalla a continuación en lugar de como un lanzamiento estable inmediato.

#### Breaking changes

Los cambios incompatibles provocan un incremento de versión mayor (X.0.0) y deben indicarse en el cuerpo del commit:

```
feat(cli): change default cache location

BREAKING CHANGE: The cache is now stored in ~/.tuist/cache instead of .tuist-cache.
Users will need to clear their old cache directory.
```

### 2. Detección de cambios

Cada componente usa [git cliff](https://git-cliff.org/) para:
- Analizar commits desde el último lanzamiento
- Filtrar commits por ámbito (cli, app, server)
- Determinar si hay cambios listos para publicar
- Generar changelogs automáticamente

### 3. Pipeline de lanzamiento

Cuando se detectan cambios listos para publicar:

1. **Cálculo de versión**: El pipeline determina el siguiente número de versión
2. **Generación del changelog**: git cliff genera un changelog a partir de los mensajes de commit
3. **Proceso de compilación**: El componente se compila y se prueba
4. **Generación de artefactos**: Se generan artefactos específicos del release, como los bundles de la CLI, los checksums y el `tuist.spec.json` especificación de la CLI generada a partir de `tuist --experimental-dump-help`
5. **Creación del lanzamiento**: Se crea un release en GitHub con los artefactos
6. **Distribución**: Las actualizaciones se publican en los gestores de paquetes (por ejemplo, Homebrew para la CLI)

Para la app, esto produce un lanzamiento estable en cada merge. Para la CLI, el servidor y Kura, esta misma pipeline automática produce un **canary** prerelease únicamente; los release candidates y los lanzamientos estables se generan en el tren de lanzamiento semanal (ver [Canales de lanzamiento](#release-channels)).

### 4. Filtrado por scope

Cada componente solo se lanza cuando tiene cambios relevantes:

- **CLI**: Commits con `(cli)` scope o sin scope
- **App**: Commits con `(app)` scope
- **Server**: Commits con `(server)` scope

## Canales de lanzamiento

La CLI, el servidor y Kura no se promueven a un lanzamiento estable en cada push a `main`. Cada uno se distribuye a través de tres canales para que la instalación recomendada se mantenga estable y con un ritmo pausado, mientras que los early adopters mantienen los builds por cada commit. La documentación para usuarios se encuentra en <.localized_link href="/cli/release/channels">canales de lanzamiento de la CLI</.localized_link> y <.localized_link href="/guides/server/self-host/release/channels">canales de lanzamiento del servidor</.localized_link>; esta sección es el manual para mantenedores.

Cada componente utiliza los mismos tres canales:

| Canal | Versión | Creado por |
|---------|---------|--------|
| Canary | `X.Y.0-canary.N` | Automáticamente, en cada push que toque un componente a `main` (`<component>-release.yml`; para Kura, llamado por `server-production-deployment.yml` cuando `kura/` cambia) |
| Release candidate | `X.Y.0-rc.N` | Cada lunes, o manualmente, en una `releases/<component>-<major>.<minor>.x` rama (`<component>-rc.yml`) |
| Estable | `X.Y.Z` | Cada lunes, o manualmente, promoviendo una RC probada (`<component>-promote.yml`); parches a través de `<component>-backport.yml` |

Los builds canary y RC se publican como prereleases de GitHub (nunca marcados como "Latest", nunca mueven `:latest` en GHCR, nunca se publican en Homebrew para la CLI), por lo que los gestores de paquetes y los resolvedores de imágenes solo los adoptan con una aceptación explícita. Canary siempre apunta a la siguiente versión menor no publicada: una vez que se genera una línea RC, `main` su canary avanza al siguiente minor.

Hosted Tuist no espera al tren estable: el servidor se despliega por cada commit, y el canary y producción de Hosted ejecutan el canary más reciente de Kura. La cascada de despliegue publica ese canary en sí mismo antes de desplegarlo, por lo que `kura-release.yml` no tiene su propio trigger. Los cambios solo en las herramientas de lanzamiento de Kura (`mise/tasks/kura/**`, los `kura-*.yml` workflows) no generan una versión canary.

Nunca eliges los números de versión a mano. La próxima versión de cada canal se deriva de las etiquetas de git existentes mediante `mise/tasks/<component>/release/channel-version.sh`, que los flujos de trabajo siguientes invocan.

Las ramas de lanzamiento tienen un espacio de nombres por componente (`releases/server-X.Y.x`, `releases/kura-X.Y.x`, `releases/X.Y.x` para la CLI) para que las líneas de los tres componentes nunca colisionen en la misma versión menor.

### Programación semanal

Cada lunes a las 06:00 UTC, los trabajos de promoción de los tres componentes se ejecutan de forma sincronizada: **CLI Promote to Stable**, **Server Promote to Stable**, y **Kura Promote to Stable**. Cada uno promueve la línea de RC más reciente que aún no es estable, que normalmente es la línea cortada el lunes anterior. Si no existe dicha línea, ese trabajo no publica nada.

Cuando una promoción termina, sea cual sea el resultado, su **Release Candidate** workflow (`cli-rc.yml`, `server-rc.yml`, `kura-rc.yml`) se dispara a través de `workflow_run` y genera la siguiente línea desde `main`.

Si cualquiera de las ejecuciones programadas falla o se cancela, se publica un mensaje en Slack. Una promoción falla cuando la rama de lanzamiento tiene commits después de su último RC. Para entregar esa línea, corta un nuevo RC en ella y promuévela manualmente. De lo contrario, el lunes siguiente promoverá la línea más nueva.

### Cortar un release candidate

Para cortar una nueva línea fuera de la programación semanal (sustituye el nombre del flujo de trabajo del componente a continuación):

1. Ejecuta el **&lt;Componente&gt; Release Candidate** workflow (por ejemplo `server-rc.yml`) con un `branch` input vacío.
2. Publica `X.Y.0-rc.1` y, tras completarse con éxito, crea la `releases/<component>-X.Y.x` rama protegida en el commit compilado.

Para integrar una corrección crítica o una regresión en una línea en pruebas, haz un cherry-pick en la rama de lanzamiento a través de una PR (el mismo flujo que para los backports; la CI nunca hace cherry-pick), y luego itera el RC:

1. Crea una rama desde `releases/<component>-X.Y.x`, haz el cherry-pick de la corrección, abre una PR de vuelta a la rama de lanzamiento, resuelve cualquier conflicto allí y haz merge.
2. Ejecuta el **Release Candidate** workflow de nuevo con `branch=releases/<component>-X.Y.x`. Publica `X.Y.0-rc.(N+1)` desde el HEAD de la rama.

Una línea en fase de estabilización tiene las funcionalidades congeladas: solo se incluyen correcciones críticas y regresiones.

### Promoción a estable

Para promover una línea fuera del cronograma semanal, una vez que su RC se haya estabilizado sin problemas:

1. Ejecuta el **&lt;Componente&gt; Promote to Stable** workflow (por ejemplo `server-promote.yml`) con `branch=releases/<component>-X.Y.x`.
2. Publica la imagen etiquetada con semver con `make_latest=true`, moviendo el tag de GHCR `:latest` y el puntero de "Latest" de GitHub. La CLI también actualiza la fórmula de Homebrew.

 y el puntero de "Latest" de GitHub. La CLI también actualiza la fórmula de Homebrew.

### Backport de correcciones a una línea estable

Una vez que una línea es estable, publica parches con el **Lanzamiento de backport** workflow (`cli-backport.yml`): haz cherry-pick del fix en `releases/X.Y.x` mediante un PR, luego ejecuta el workflow con esa rama para generar `X.Y.(Z+1)` a través de una PR, luego ejecuta el flujo de trabajo con esa rama para crear 

Para el servidor y Kura, usa **Lanzamiento de backport del servidor** (`server-backport.yml`) o **Lanzamiento de backport de Kura** (`kura-backport.yml`). La promoción publica el `X.Y.0` RC únicamente; no puede parchear una línea ya estable.

1. Comienza desde la última etiqueta de componente estable publicada en la `X.Y` línea y abre un PR de corrección quirúrgica en su `releases/server-X.Y.x` o `releases/kura-X.Y.x` rama. Una versión menor o mayor más reciente no impide aplicar parches a una línea mantenida. Mantén fuera los cambios no relacionados de main.
2. Revisa y fusiona el PR de origen. Obtén la rama de lanzamiento remota y califica su **punta final fusionada**, incluyendo las plataformas compatibles del componente y los controles positivos y negativos de TLS. Un head previo al merge que pasa las pruebas no califica un commit de squash o merge diferente.
3. Con la aprobación de publicación por separado, despacha el workflow de backport correspondiente **desde main**, configuración `source_sha` a esa punta exacta calificada y fusionada y `base_tag` a la etiqueta estable actual, como `server@X.Y.Z` o `kura@X.Y.Z`. El workflow deriva `X.Y.(Z+1)`; los operadores no eligen un incremento menor ni promueven contenidos canary.

La planificación actualiza la rama remota exacta y la etiqueta base, requiere que el origen seleccionado sea igual a la punta de la rama, rechaza un origen sin cambios o cambios fuera del componente, sus entradas de política de confianza y validación, y fija el commit base resuelto. Los controles originados en main repiten esas comprobaciones inmediatamente antes de la publicación de la imagen versionada y en GitHub. Si la rama de origen, la base estable o la versión disponible cambian, detente y recalifica en lugar de sustituir por un nuevo origen.

Los backports utilizan los publicadores multiplataforma existentes sin mover el puntero "Latest" de GitHub ni GHCR `:latest`. La publicación es independiente del despliegue alojado: estos flujos de trabajo no promueven un servidor alojado ni una flota de Kura, no omiten la aceptación canary ni califican un runtime instalado. Los ayudantes de compilación y los Dockerfiles siguen proviniendo del origen estable seleccionado. Los controles son puertas de publicación, no trabajos de compilación sin credenciales; las compilaciones pueden subir digests de imágenes sin etiquetar antes de la puerta final. La publicación de la imagen y en GitHub no es atómica: si la última puerta falla después de publicar una etiqueta de imagen, inspecciona el release parcial y conserva su origen y artefactos originales. Nunca reemplaces un release existente ni uses bytes diferentes bajo su etiqueta.

## Escribir buenos mensajes de commit

Como los mensajes de commit influyen directamente en las notas de la release, es importante escribir mensajes claros y descriptivos:

### Haz esto:
- Usa el presente: "add feature" en lugar de "added feature"
- Sé conciso pero descriptivo
- Incluye el scope cuando los cambios sean específicos de un componente
- Referencia las issues cuando sea aplicable: `fix(cli): resolve build cache issue (#1234)`

### Evita:
- Usar mensajes vagos como "fix bug" o "update code"
- Mezclar múltiples cambios no relacionados en un solo commit
- Olvidar incluir información sobre breaking changes

### Breaking changes

Para cambios incompatibles, incluye `BREAKING CHANGE:` en el cuerpo del commit:

```
feat(cli): change cache directory structure

BREAKING CHANGE: Cache files are now stored in a new directory structure.
Users need to clear their cache after updating.
```

## Flujos de trabajo de release

La CLI, el servidor y Kura tienen cada uno su propio conjunto de flujos de trabajo de canal, siguiendo la misma estructura:

- `<component>-release.yml` - publica un canary en cada push que toque un componente en `main` (El de Kura es un workflow reutilizable que `server-production-deployment.yml` llama cuando `kura/` cambia)
- `<component>-rc.yml` - genera un release candidate cada lunes (a través de `workflow_run` después del promote), o genera o itera uno manualmente
- `<component>-promote.yml` - promueve el RC pendiente a estable cada lunes a las 06:00 UTC, o promueve manualmente un RC validado
- `<component>-build-publish.yml` - el pipeline compartido de build y publicación que llaman los tres anteriores

La CLI, el servidor y Kura tienen además `<component>-backport.yml` para generar parches en una línea estable. Todos los workflows de un componente se serializan a través de un `<component>-publish` grupo de concurrencia para que la resolución de versiones y el etiquetado nunca compitan. Kura es la excepción: su canary usa `kura-canary-publish` y su RC, promote y backport usan `kura-stable-publish`Lanzamiento de backport

El Helm chart y las imágenes de infraestructura (CAPI operator, runners controller, xcresult processor image, linux runner image, etc.) siguen publicándose a través de `.github/workflows/server-production-deployment.yml`. Se ejecuta en los pushes a `main` y hace cascada canary → acceptance tests → production para el deploy alojado, y publica esos componentes de infraestructura a medida que cambian. La app, la caché, el plugin de Gradle, skills, Noora y los controladores de infraestructura independientes tienen cada uno un `*-release.yml` workflow. Todos comparten la detección de cambios: `mise/tasks/release/components.json` declara el prefijo de etiqueta y las rutas incluidas de cada componente, y git cliff convierte los commits coincidentes en notas de lanzamiento.

La compilación de la CLI (`cli-build-publish.yml`) también produce y publica un `tuist.spec.json` artifact (generado a partir de `tuist --experimental-dump-help`) para que las herramientas posteriores puedan consumir la interfaz de comandos.

## Seguimiento de las versiones

Puedes hacer seguimiento de las versiones a través de:
- [la página de GitHub Releases](https://github.com/tuist/tuist/releases)
- la pestaña de GitHub Actions para las ejecuciones de workflows
- los archivos de changelog en el directorio de cada componente

## Ventajas

Este enfoque de publicación continua ofrece:

- **Entrega rápida**: Los cambios llegan a los usuarios inmediatamente después del merge
- **Cuellos de botella reducidos**: Sin esperas para releases manuales
- **Comunicación clara**: Changelogs automatizados a partir de los mensajes de commit
- **Proceso consistente**: Mismo flujo de release para todos los componentes
- **Garantía de calidad**: Solo se publican los cambios probados

## Resolución de problemas

Si una publicación falla:

1. Revisa los logs de GitHub Actions del workflow que ha fallado
2. Asegúrate de que tus mensajes de commit siguen el formato convencional
3. Verifica que todos los tests pasen
4. Comprueba que el componente se compila correctamente

Para correcciones urgentes que necesitan una publicación inmediata:
1. Asegúrate de que tu commit tenga un scope claro
2. Después del merge, haz seguimiento del workflow de publicación
3. Para el servidor o la app, la corrección se publica en el siguiente push; si es necesario, activa una publicación manual
4. Para la CLI, el fix llega a canary automáticamente. Para que llegue a los usuarios estables, haz un backport a la(s) línea(s) estable(s) mantenida(s) (consulta [Backport de correcciones a una línea estable](#backporting-fixes-to-a-stable-line))

## Publicación en la App Store

Mientras que la CLI y el Server siguen el proceso de lanzamiento continuo descrito anteriormente, el **App de iOS** es una excepción debido al proceso de revisión de la App Store de Apple:

- **Lanzamientos manuales**: Los releases de la app de iOS requieren un envío manual a la App Store
- **Retrasos en la revisión**: Cada release debe pasar por el proceso de revisión de Apple, que puede tardar de 1 a 7 días
- **Cambios agrupados**: Normalmente, varios cambios se agrupan en cada release de iOS
- **TestFlight**: Las versiones beta pueden distribuirse a través de TestFlight antes del release en la App Store
- **Notas de la versión**: Deben redactarse específicamente para las directrices de la App Store

La app de iOS sigue las mismas convenciones de commits y utiliza git cliff para la generación del changelog, pero el lanzamiento real a los usuarios se realiza en un calendario menos frecuente y manual.
