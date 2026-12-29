---
title: Configuración avanzada de la caché de Elixir
titleTemplate: ":title · Caché · Guías · Tuist"
description: Configura entradas de compilación adicionales, selección de dependencias y reutilización portátil.
---

# Configuración avanzada de la caché de Elixir

Comienza con <.localized_link href="/guides/features/cache/elixir">la guía de configuración de la caché de Elixir</.localized_link>.
Las siguientes opciones solo son necesarias cuando tu proyecto tiene entradas de compilación
, excepciones de dependencias o diferentes rutas de checkout.

## Seleccionar dependencias

`cache: true` almacena en caché las dependencias compatibles automáticamente. Una lista de palabras clave tiene la
misma selección automática, con anulaciones opcionales:

```elixir
cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
```

Para limitar la caché a dependencias específicas:

```elixir
cache: [dependencies: [:nimble_options, :nimble_parsec]]
```

`dependencies: :all` selecciona explícitamente todas las dependencias compatibles;
`dependencies: []` no selecciona ninguna. `exclude:` tiene prioridad sobre cualquier selección.
Omitir `cache`, o establecerlo en `false` o `nil`, desactiva la caché.

Las dependencias compatibles se obtienen mediante Hex o Git y utilizan el pipeline estándar de Mix
de compilación con fuentes de Elixir/Erlang, o la compilación pure-BEAM normal de rebar3
. Las dependencias de Mix también pueden reutilizar artefactos cuando sus dependencias upstream
utilizan rebar3. La configuración de Rebar, los archivos de fuente/cabecera y el rebar3
ejecutable participan en las claves. Los metadatos empaquetados `ebin/*.app` y
los Makefiles pasivos también son compatibles. Los scripts de configuración de Rebar ya han sido
evaluados por Mix antes de la búsqueda; su fuente y configuración efectiva
entran en las claves. Los scripts de fuente de la aplicación (`*.app.src.script`) son evaluados más tarde
por rebar3 y requieren un contrato de constructor auditado, al igual que los plugins de compilación y
los hooks de compilación. Si falta un lanzador de rebar3, se instala antes de generar la huella digital,
utilizando el instalador normal de Mix; los workers fríos todavía necesitan acceso a dicho instalador.

Los trazadores personalizados, los symlinks de origen, las raíces umbrella y las cadenas que contienen dependencias
locales se compilan con normalidad. Las propias dependencias de bootstrap de Tuist también se compilan
con normalidad en los workers fríos. La elegibilidad estructural no demuestra que el código de compilación arbitrario
sea hermético.

## Declarar entradas adicionales

Los árboles de origen, las identidades de dependencias bloqueadas, las fuentes upstream, los BEAM y los recursos,
las flags de ejecución/opcional/aplicación de las dependencias, los metadatos de aplicación resueltos,
la configuración explícita y efectiva de la aplicación, las opciones del compilador (incluidas las del lexer
y del parser), el entorno de Mix
y el target, y la identidad del toolchain se incluyen automáticamente. Específicas de la dependencia
`env:` y `system_env:` introduce la clave y la configuración se evalúa bajo ese
entorno. Los valores por defecto de la aplicación entran a través de las entradas de origen, no del estado de carga de la VM.

Para las dependencias que leen archivos fuera de su árbol de origen o variables
de entorno adicionales en tiempo de compilación, declara esas entradas:

```elixir
cache: [
  inputs: ["schemas", "config/compiler-input.json"],
  env: ["YOUR_COMPILER_OPTION"]
]
```

Las macros de Elixir y los cuerpos de los módulos pueden leer archivos arbitrarios, variables de entorno, rutas
de código, respuestas de red y el tiempo. Tuist no descubre automáticamente
estas lecturas. Cambiar las entradas no declaradas puede producir resultados obsoletos. Excluye
dependencias con compilación dependiente de tiempo/red o efectos secundarios que deban
ejecutarse en cada build; usa `dependencies:` para una lista blanca de dependencias auditadas
cuando necesites un control más estricto.

Las variables estándar del compilador/tiempo de ejecución (`ERL_COMPILER_OPTIONS`, `ELIXIR_ERL_OPTIONS`,
`ERL_AFLAGS`, `ERL_FLAGS`, `ERL_ZFLAGS`, `SOURCE_DATE_EPOCH`, `ERL_LIBS`, `MIX_PATH`
y `MIX_ARCHIVES`) se capturan automáticamente. La identidad de la toolchain incluye la
compilación de Elixir, la versión completa de OTP cuando esté disponible, ERTS, el bytecode del compilador, el SO/versión,
la arquitectura, el tamaño de palabra y el orden de los bytes. El contexto efectivo se captura antes
de cada búsqueda. Los modelos de entrada por dependencia pueden compartirse para la planificación de búsquedas dentro
de una misma preparación; la compilación borra el plan y la restauración invalida los
registros de la aplicación instalada. La instalación por etapas y la publicación siempre comprueban
entradas nuevas sin reutilizar el plan de búsqueda. Un fallo de búsqueda también captura una
clave nueva antes de la compilación. Las entradas modificadas rechazan un acierto por etapas en lugar de instalar
código compilado para las entradas anteriores.

Las claves usan una codificación de términos determinista y un recorrido ordenado del sistema de archivos. Las declaraciones
de los builders y los conjuntos de entradas declaradas se ordenan y deduplican; las opciones
del compilador ordenadas conservan su orden. El contenido de los archivos, los nombres, los bits de ejecución y
las rutas faltantes importan, no las marcas de tiempo del sistema de archivos. Las declaraciones de archivos no modelan
la propiedad, las marcas de tiempo ni otros metadatos del sistema de archivos; excluye los builders que derivan
resultados a partir de esos valores. Los manifiestos del compilador upstream se
excluyen como contabilidad incremental; el código que lee deliberadamente su contenido
debe declararlos como entradas adicionales. La configuración de expresiones regulares usa su origen y
sus opciones, nunca referencias compiladas locales de la VM. Otros valores opacos de tiempo de ejecución omiten
la caché. Los modelos de claves actualizados invalidan las entradas antiguas sin necesidad de migración.

La codificación determinista de claves es independiente de la salida determinista del compilador. Si
los metadatos upstream de BEAM cambian entre builds idénticos por lo demás en versiones recientes
de Elixir, considera configurar `ERL_COMPILER_OPTIONS='[deterministic]'` antes
del bootstrap del SDK, la siembra y el consumo de caché. Combínalo con cualquier opción
del compilador existente y recompila los resultados de las dependencias una vez al cambiar la configuración. El SDK
no lo configura automáticamente; su valor exacto sigue formando parte de la clave. Completa
los bytes de upstream siguen siendo hasheados, no normalizados ni eliminados. Esto no es una
garantía de reproducibilidad entre checkouts cruzados o para builders arbitrarios. La opción del compilador
también omite el código fuente y las opciones de `module_info(:compile)`, así que valida la cobertura,
las herramientas de depuración y descubrimiento de código fuente antes de adoptarla. Las flags del compilador no
Se corrigen los generadores desordenados en tiempo de compilación. El SDK requiere Mint 1.12.0 o posterior,
para sus correcciones de seguridad. Mint 1.10 y versiones posteriores ordenan los mapas usados para generar sus funciones de tramas HTTP/2; actualiza las versiones anteriores
entradas de bloqueo de Mint antiguas al actualizar el SDK. Otras dependencias y pasadas del compilador
todavía pueden producir BEAMs de bootstrap variables, incluso con `deterministic` habilitado.

Las salidas del lexer y del parser se tratan como archivos derivados solo cuando están ausentes
del árbol de Git bloqueado o del manifiesto de archivos del paquete Hex. Los archivos `.erl` incluidos y los
contenidos de directorios o submódulos opacos siguen siendo entradas normales; los archivos incluidos regenerados
deben pasar la misma reconciliación de entradas posterior al staging. Las plantillas del generador
del `parsetools` también entran en la identidad de la toolchain. Mantén el código fuente de las dependencias
checkouts aislados entre compilaciones concurrentes: los generadores y los builders nativos pueden
escribir en `deps/`. Los diseños de generadores rebar anidados o personalizados aún pueden necesitar una
auditada `generated` declaración.

## Builders nativos y personalizados

Para un builder Mix, rebar3 o Make auditado, declara un contrato por dependencia:

```elixir
cache: [
  builders: [
    bcrypt_elixir: [
      platform: "build-image@sha256:YOUR_IMMUTABLE_IMAGE_DIGEST",
      outputs: ["priv/bcrypt_nif.so"],
      tools: ["cc", "make"],
      env: ["YOUR_BUILDER_OPTION"]
    ]
  ]
]
```

`platform` identifica el entorno de compilación nativo compatible. Usa una
identidad de imagen o toolchain que cubra compiladores, SDK, encabezados del sistema y bibliotecas
compartidas, no una etiqueta reutilizable como `linux`. Elixir/OTP y las
comprobaciones de plataforma habituales siguen aplicándose. Esta es una auditoría explícita del builder, no
un descubrimiento automático de entradas nativas o efectos secundarios requeridos. Los contratos explícitos
del builder generan un error de configuración accionable en lugar de dejar
que la caché quede deshabilitada silenciosamente.

`outputs` enumera las rutas requeridas relativas a la compilación de la aplicación
de la dependencia. Enumera las bibliotecas o ejecutables reales necesarios en tiempo de ejecución. Las salidas
faltantes desencadenan la restauración o compilación incluso si Mix considera que los BEAM
están actualizados; las instantáneas incompletas se rechazan. Declara variables de entorno
adicionales con las `env` del builder y archivos o directorios externos con su
`inputs`, relativas al proyecto consumidor. Las claves nativas incluyen automáticamente
variables de entorno de compilación estándar como `PATH`, `CC`, `CXX`, `CFLAGS`,
`LDFLAGS`, `SDKROOT` y `RUSTFLAGS`, utilizando las anulaciones efectivas de la dependencia `system_env`
anulaciones. La configuración resuelta del proyecto Mix también entra en las claves del constructor.
Funciones definidas en la propia `mix.exs`, como un alias de compilación capturado
, entra por nombre porque los bytes de ese archivo ya son una entrada; otras
la configuración con valores de función no se puede almacenar en caché.

Opcional `tools` los nombres se resuelven en esa `PATH`; las rutas relativas de las herramientas
son relativas al directorio fuente de la dependencia. Los bytes del ejecutable y las
rutas resueltas entran en la clave, y las herramientas declaradas no disponibles omiten la caché. Un lanzador o
la huella de un contenedor del compilador no cubre sus SDK, subprocesos o bibliotecas
del sistema: las inmutables `platform` y las adicionales `inputs` deben cubrirlos.
`MAKEFLAGS` se conserva literalmente porque los constructores personalizados pueden leerla. Los
identificadores del servidor de trabajos de GNU make pueden causar por tanto fallos de caché seguros entre
ejecuciones; usa indicadores de compilación estables en un trabajo de caché aislado en lugar de asumir que esos
valores se eliminan de la clave.

Algunos constructores generan archivos en `deps/` en lugar de solo en `_build/`. Enumera esas
rutas relativas al directorio fuente de esa dependencia en `generated`, por ejemplo
`generated: ["priv/native"]`. Solo esas rutas generadas se excluyen de las
entradas. No excluyas recursos originales ni archivos fuente: deben seguir siendo
entradas. Las rutas son literales, sin patrones glob ni traversales. El contrato, la plataforma,
las entradas adicionales, los valores de entorno y cualquier comando de compilación de dependencia personalizado
participan en las claves. `compile: false` sigue siendo una exclusión de la compilación;
dichas dependencias no se almacenan en caché ni se reportan.

Las instantáneas auditadas materializan los recursos `ebin`, `priv`, `include` y `src`
respaldados por el código fuente en la aplicación restaurada. Las bibliotecas nativas, los ejecutables de port,
las cabeceras y los recursos generados sobreviven por tanto a un checkout en frío, sin
modificar sus fuentes de dependencia. Los modos de ejecutable y los enlaces simbólicos relativos contenidos
de recursos se conservan; los enlaces que escapan, los absolutos y los cíclicos se rechazan.
Todos los recursos de la aplicación aguas arriba entran en las claves aguas abajo, incluyendo los
`priv` recursos ordinarios y los directorios de salida personalizados, no solo las bibliotecas nativas o los BEAM.
El código que lee directamente las rutas de origen del productor no se reubica; los builders con
efectos secundarios obligatorios fuera del build de la aplicación aún necesitan esos pasos.

### Builders no nativos

Algunos pasos de compilación personalizados no ejecutan ninguna toolchain nativa: un alias que copia un archivo
que el paquete ya incluye, se ejecuta `mix format` sobre fuentes formateadas o crea un
directorio vacío, un script de origen de la aplicación, un plugin de rebar3 que solo añade un
proveedor de documentación, o una descarga de NIF precompilado verificada contra un
archivo de checksum en el paquete. Audita esos con `native: false` en lugar de un
`platform`:

```elixir
cache: [
  builders: [
    phoenix: [native: false, outputs: []],
    lumis: [
      native: false,
      outputs: ["priv/native"],
      generated: ["priv/native"],
      env: ["LUMIS_BUILD", "LUMIS_USE_LEGACY_ARTIFACTS", "TARGET_ARCH", "TARGET_OS"]
    ]
  ]
]
```

Estas claves omiten `PATH` y las demás variables nativas de build, para que las máquinas
con diferentes imágenes y ubicaciones de toolchains compartan builds. `tools` y
`platform` no se aceptan. Todo lo demás sigue aplicando: las fuentes, la
configuración resuelta de la dependencia y los alias de compilación, Elixir/OTP y la
familia de sistema operativo permanecen en la clave, y `outputs`, `generated`, `env` y
`inputs` significan lo mismo que arriba. Declara cada variable que lee el paso, por
ejemplo, las que seleccionan una variante de NIF precompilado o fuerzan un build desde el código fuente.
Un paso que escribe en `deps/` debe listar esas rutas en `generated`. Las
fuentes modificadas aún se detectan después de la compilación. Usa `native: false` solo para un paso
cuyo resultado no depende de una toolchain nativa; cuando se ejecuta un compilador, usa un
`platform` contrato.

Mantén los builders personalizados excluidos hasta que se auditen sus entradas y salidas. Un
contrato no elimina la compilación en frío del bootstrap del SDK, el límite de 64 MiB del build
ni la necesidad de un entorno de compilación compatible.

## Reutilización entre rutas de checkout

Las rutas de checkout participan en las claves por defecto. Si tus dependencias no se basan
en rutas de productor, opta por la reutilización entre diferentes ubicaciones de checkout:

```elixir
cache: [portable: true]
```

Los valores configurados que incrustan la ruta de checkout, como las rutas construidas a partir de
`__DIR__` en `config/config.exs`, no cambian las claves portables. Tampoco cambia dónde
está instalada tu toolchain de Elixir: los archives y rebar3 cuentan por su contenido.
Las claves de builder omiten `PATH`, nombre declarado `tools` por nombre y bytes en lugar
que por dónde se encontraron, y reemplazan la ruta de checkout dentro del otro
variables de compilación nativas. Una dependencia nativa compilada con las mismas herramientas en el
mismo `platform` por lo tanto conserva su clave en otra máquina. Sus dependencias
derivadas también comparten claves cuando las salidas nativas son idénticas a nivel de bytes, lo cual
impide la información de depuración del compilador que registra rutas absolutas.

Los BEAM en caché conservan las rutas de depuración/código fuente del productor y los valores de tiempo de compilación `__DIR__`,
`__ENV__.file` y `File.cwd!()` valores. La reutilización portable no los reescribe.
Los enlaces de recursos apuntan al checkout de código fuente actual. Los bytes BEAM upstream también
entran en las claves y pueden incrustar rutas, por lo que la reutilización puede requerir restaurar el closure
upstream desde la misma caché en lugar de recompilarlo de forma independiente.

## Almacenamiento y acceso

| Opción | Valor por defecto | Propósito |
| --- | --- | --- |
| `remote` | `true` | Usa la caché remota compartida tras un fallo de caché local. |
| `upload` | `true` | Publica nuevos bundles de forma remota. `false` sigue permitiendo lecturas y snapshots locales. |
| `path` | El directorio de caché de Tuist, bajo `mix/dependencies/v1` | Elige un almacén local diferente. |
| `endpoint` | Descubierto automáticamente | Sobrescribe el endpoint HTTPS REAPI de la cuenta. |

`upload: false` controla el comportamiento del cliente, no la autorización. La caché del proyecto
se aplica mediante permisos por el servidor. Las credenciales que solo pueden leer la
caché del proyecto omiten las subidas automáticamente. Las `endpoint:` opciones y los
endpoints requieren HTTPS, excepto para loopback (`localhost`, `127.0.0.1`, `::1`)
endpoints de desarrollo.

Un valor no vacío `TUIST_CACHE_ENDPOINT` sobrescribe tanto `endpoint:` como el descubrimiento.
Los
runners lo usan para acceder a su caché privada en el clúster. Esta sobrescritura de entorno controlada por el operador
también permite HTTP en hosts que no son loopback. HTTP envía el
token de caché con ámbito de proyecto y los artefactos sin cifrar, así que úsalo solo en una

red de confianza. Una sobrescritura inválida recurre a los snapshots locales sin intentar el descubrimiento.
Los snapshots locales y los bundles remotos están limitados a 64 MiB; los
artefactos más grandes se compilan sin ser almacenados en caché. El almacén local no tiene evicción automática;
elimina su contenido cuando sea necesario. Los artefactos remotos usan la retención existente de Kura,

> [!IMPORTANT]
> Los manifiestos del compilador y los BEAM pueden incrustar rutas del productor y valores en tiempo de compilación,
> incluyendo secretos. Los lectores de la caché del proyecto pueden acceder a esos artefactos. Los
> escritores de caché son productores de código de confianza: las comprobaciones de digest detectan la corrupción, no
> los BEAM ejecutables maliciosos. No expongas las credenciales de escritura de caché a trabajos de PR no confiables
> ni compiles dependencias no confiables con esas credenciales disponibles.

## Solucionar fallos de caché

- Ejecuta `mix tuist.setup` después de instalar el paquete y haz commit de la
  configuración de Mix. El setup conserva otros alias y opciones de Tuist; rechaza
  acciones de compilación personalizadas en lugar de eliminarlas silenciosamente.
- Mantén el alias de compilación generado. La `mix tuist.compile` tarea
  de descubrimiento directo puede compilar dependencias antes de que la caché pueda inspeccionarlas.
- Las salidas válidas y ya actualizadas para las dependencias seleccionadas y compatibles cuentan como
  aciertos locales con motivo `up_to_date`. No se publican de forma retrospectiva y
  no conllevan clave de artefacto, bytes transferidos, latencia de restauración ni tiempo estimado ahorrado. Para probar una
  restauración de snapshot, limpia solo la compilación de una dependencia compatible con
  `mix deps.clean NAME --build` después de que haya poblado la caché, luego compila de nuevo.
- Como las salidas actuales no se publican, un trabajo de CI que mantiene su `_build`
  caché entre ejecuciones sube solo las dependencias que recompila. Para dar a otras
  máquinas aciertos para todo, compila desde una `_build` caché vacía con
  acceso en cada `MIX_ENV` entorno que utilicen.
- Configura `TUIST_DEBUG=1` para imprimir el resultado de cada dependencia (`local_hit`,
  `remote_hit`, `miss` o `bypass` con su motivo) y la clave de artefacto. Esto funciona
  incluso cuando el informe de compilación no se puede enviar, por ejemplo con un token de
  caché de solo lectura. Compara las claves entre máquinas para encontrar una entrada diferente.
- Haz coincidir `MIX_ENV`, `MIX_TARGET`, la configuración del compilador y las entradas declaradas. Los cambios de ruta
  también cambian las claves a menos que se habilite la reutilización portátil.
- Las dependencias no compatibles aparecen como **No en caché**, y no como fallos de caché. Se excluyen
  de la tasa de aciertos. Una compilación sin búsquedas ni aciertos locales actualizados tiene una
  tasa no disponible, no un 0%.
- Las credenciales faltantes, los endpoints no disponibles y las instantáneas corruptas recurren a la
  compilación. Los fallos del compilador siguen provocando el fallo de la compilación.
- Los registros de CAS pueden llegar después del informe de compilación. Actualiza para ver las
  transferencias recién ingeridas. Los aciertos de caché locales y las compilaciones heredadas no tienen salidas remotas de CAS.

Los servidores necesitan soporte para el contrato de informe de compilación `0.2` para registrar `up_to_date`
los aciertos de caché locales. Si un servidor antiguo rechaza explícitamente los datos de caché o un valor de enumeración de esquema
, el paquete reintenta el informe una vez sin estas nuevas observaciones de reutilización
. Se conservan los detalles de la compilación y otros resultados de caché; la
nueva reutilización local sigue sin estar disponible hasta que se actualice el servidor. Desplegar el
servidor primero evita esta solicitud adicional. La versión del contrato no negocia
el soporte, y los fallos de autenticación, los fallos de transporte y otros mensajes de validación
no se reintentan. Los errores de enumeración no identifican su campo en servidores
antiguos; un campo inválido retenido sigue fallando en el único reintento.

## Integración manual de compilación

Si el proceso de configuración no puede editar la configuración de tu proyecto de forma segura, añade este alias y
estas funciones al módulo de tu proyecto Mix manualmente, conservando cualquier acción de
compilación personalizada:

```elixir
# In aliases/0:
compile: &compile/1

# In the same Mix project module:
defp compile(args) do
  if "--no-compile" not in args do
    compile_tuist_ex()
  end

  Mix.Task.run("deps.loadpaths", ["--no-compile", "--no-deps-check"])
  Mix.Task.run("tuist.compile", args)
end

defp compile_tuist_ex do
  deps =
    ["tuist_ex"]
    |> Mix.Dep.filter_by_name(Mix.Dep.load_and_cache(), include_children: true)
    |> Enum.reject(&(Mix.Dep.ok?(&1) and &1.scm.fetchable?()))
    |> Enum.map(&Atom.to_string(&1.app))

  if deps != [], do: Mix.Task.run("deps.compile", deps)
end
```

Estas funciones compilan y cargan Tuist antes que otras dependencias, incluso en
compilaciones paralelas en frío, y omiten ese trabajo cuando Tuist y sus dependencias ya
están compiladas o el comando se ejecuta con `--no-compile`. Las mismas funciones
funcionan con instalaciones de Hex, Git y rutas locales; no se necesita ninguna ruta de script.

Si tu alias empieza con `deps.compile tuist_ex --include-children`, cada
`mix compile` recompila las dependencias de Tuist y puede recompilar todo tu
proyecto. Ejecuta `mix tuist.setup` de nuevo para reemplazarlo.

## Cómo funciona

La caché de Elixir utiliza el pipeline compartido de REAPI ActionCache/CAS, la autenticación y
las analíticas firmadas por Kura que utiliza Bazel, no un servicio de almacenamiento de Mix independiente. Una clave de
entrada modelada hace referencia a un ActionResult que contiene el resumen SHA-256 de bytes sin procesar de un
paquete de compilación completo. Tuist verifica sus archivos, los metadatos de la aplicación,
los BEAM declarados y el manifiesto de SCM antes de la instalación por etapas. Las entradas corruptas se
reparan después de una compilación exitosa.

En OTP 28 y posteriores, las sesiones remotas negocian la compresión zstd para las transferencias de ByteStream
de al menos 1 KiB. Las subidas incompresibles, los entornos de ejecución de OTP antiguos y los servidores
sin compresión utilizan el transporte de identidad. Los resúmenes, los límites de artefactos y los bytes
reportados se refieren al contenido sin comprimir. Los bytes decodificados están limitados y se verifican antes de
la instalación. Cada dependencia sigue siendo un único paquete de CAS, evitando el empaquetado por archivo o
fragmenta las peticiones para artefactos pequeños.

Las credenciales y conexiones remotas se resuelven de forma diferida; las compilaciones inactivas y los aciertos locales
(incluidas las salidas ya actualizadas) no contactan con endpoints remotos. Se cierra una sesión en cada salida, incluida
un fallo del compilador. Las RPC del cliente tienen un plazo de 30 segundos. Mix sigue siendo responsable
de las comprobaciones de bloqueo, la compilación local de dependencias y el trabajo no soportado.

La latencia y los bytes del panel preservan la procedencia local frente a la remota y distinguen
los valores no disponibles del cero medido. El tiempo remoto mide las transferencias CAS del cliente,
mientras que el tiempo local incluye la verificación y la instalación; ninguno incluye
la compilación. CAS Outputs utiliza transferencias firmadas por Kura con éxito, no copias locales
ni claves de entrada de acción. El rendimiento son los bytes divididos por el tiempo medido; los tamaños
comprimidos no están disponibles. El tiempo de compilación estimado evitado es la
duración original de compilación del productor, no el ahorro de compilación de extremo a extremo medido.

Las dependencias independientes y preparadas se obtienen en ventanas de hasta cuatro peticiones
concurrentes sobre la misma conexión HTTP/2. Esto limita el almacenamiento en búfer de paquetes decodificados a
cuatro artefactos, cada uno sujeto al límite de 64 MiB. La planificación de claves, el estado de Mix y
la instalación permanecen serializados. Las claves posteriores esperan a los artefactos previos;
los bytes preobtenidos se consumen solo bajo su clave de entrada exacta, con las entradas
revisadas antes de la instalación remota. Las salidas ya actualizadas y las instantáneas locales
no provocan peticiones remotas especulativas. La compilación y las subidas permanecen en serie
para los fallos de caché seleccionados; la concurrencia no es una promesa de que cada compilación sea más rápida.

## ¿Pueden todas las dependencias omitir la compilación?

Un acierto compatible puede omitir la compilación de una dependencia soportada, pero `cache: true`
es fail-open, no una garantía de cero compilaciones. Las entradas faltantes o expulsadas,
los builders no soportados y el bootstrap en frío del SDK aún pueden compilar. Una alta tasa de aciertos
por sí sola no garantiza una reducción del tiempo de ejecución total.

Para flujos de CI de compilar una vez y probar muchas, usa
<.localized_link href="/guides/features/test-sharding/elixir">la fragmentación de tests de Elixir</.localized_link>
para distribuir la compilación preparada exacta en lugar de esperar que cada worker la
reconstruya a partir de aciertos de caché por dependencia. Reutilizar una compilación completa, especialmente
una que contenga bibliotecas nativas, sigue requiriendo una plataforma, toolchain
y configuración compatibles. Las compilaciones personalizadas arbitrarias no pueden omitir sus pasos de compilación de forma segura
sin modelar sus entradas externas, salidas y efectos secundarios requeridos.
