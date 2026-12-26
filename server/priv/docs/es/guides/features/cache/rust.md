---
{
  "title": "Caché de compilación de Cargo para Rust",
  "titleTemplate": ":title · Caché · Funcionalidades · Guías · Tuist",
  "description": "Caché de compilación de Cargo experimental con reutilización en la misma máquina, calificada en Macs con Apple silicon. No se admite la reutilización entre máquinas."
}
---
# Caché de compilación de Cargo para Rust {#rust-cache}

La caché de compilación de Cargo experimental de Tuist reutiliza los resultados admitidos en la misma máquina después de `cargo clean`, un cambio de rama o un checkout en otra ruta. Está calificada en Macs con Apple silicon; no se admite la reutilización entre máquinas. La caché está integrada en la CLI de Tuist, sin necesidad de instalar un ejecutable de caché separado ni un plugin de Cargo. La reutilización puede evitar la compilación, pero las comprobaciones de entrada y las operaciones de caché añaden sobrecarga, así que mide el tiempo total de compilación para tu carga de trabajo.

<!-- @snippet: ./_rust-experimental -->

## Habilitar la caché {#enable-caching}

Sigue la <.localized_link href="/guides/get-started/rust-project">configuración del proyecto de Rust</.localized_link> para conectar tu proyecto y autenticarte. Luego, ejecuta tu compilación a través de Tuist:

```sh
tuist cargo build --release
```

La caché es automática para las compilaciones elegibles. No hay configuración de caché adicional ni flags de habilitación. Tuist descubre el endpoint de caché de tu cuenta y obtiene las credenciales de caché utilizando la configuración existente de tu proyecto y servidor.

Si usas mise, <.localized_link href="/guides/get-started/rust-project#keep-typing-cargo">configura un wrapper de Cargo</.localized_link> para seguir escribiendo `cargo` comandos habituales.

## Cómo funciona {#how-it-works}

Antes de que Cargo comience, Tuist restaura los resultados de tus dependencias de registro y git que una compilación anterior produjo con el mismo toolchain, perfil y configuración, para que Cargo los encuentre actualizados. Cargo sigue encargándose de decidir qué recompilar. Luego, para cada compilación elegible que Cargo aún ejecuta, Tuist:

1. Comprueba su caché local en busca de resultados coincidentes.
2. En caso de fallo local, consulta Kura a través de la Remote Execution API (REAPI), descarga cualquier contenido faltante y verifica los resultados antes de restaurarlos.
3. En caso de fallo de caché, ejecuta el compilador. Tras una compilación exitosa, almacena los resultados localmente y los sube a Kura a través de REAPI cuando está autorizado. La entrada de caché remota se publica solo cuando todo su contenido referenciado está disponible.

En CI, la primera compilación de un crate en un directorio de destino se ejecuta sin compilación incremental, tal y como ya hacen por defecto Cargo 1.99 y posteriores: no hay una sesión anterior que reutilizar, CI no edita lo que compiló, y construir una sesión hace que esa compilación sea más lenta y su entrada de caché más grande. Tuist recuerda el crate en el directorio de destino, por lo que un job que mantiene su directorio de destino lo compila de forma incremental la próxima vez. Las compilaciones locales se compilan de forma incremental según lo solicita Cargo, por lo que la primera edición después de una compilación limpia sigue siendo rápida. Las entradas de caché se comparten en ambos casos.

Las compilaciones en la misma máquina comparten la caché local, incluidas las compilaciones en otros worktrees o directorios de destino. Cuando otra compilación ya está compilando el mismo crate o ejecutando el mismo build script, Tuist espera a que termine y restaura sus resultados en lugar de hacer el mismo trabajo dos veces. Si esa compilación tarda más de 10 minutos, Tuist deja de esperar y compila el crate por sí mismo.

Las compilaciones locales y de CI usan el mismo protocolo de caché remota. El acceso de lectura y escritura proviene de las credenciales de caché emitidas por el servidor de Tuist y de la <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">política de subida de caché</.localized_link>. Una cuenta puede permitir a los desarrolladores descargar mientras restringe las subidas a CI y a los tokens de cuenta. Los escritores de caché son productores de código de confianza: los resultados del compilador en caché son código ejecutable, así que otorga acceso de escritura solo a máquinas y tokens en los que confíes.

Si la configuración remota falla, la caché local sigue disponible. Las entradas de caché no disponibles, faltantes o corruptas recurren a la compilación. Un fallo de subida no hace fallar la compilación ni descarta su entrada de caché local.

## Qué se puede almacenar en caché {#what-can-be-cached}

La caché admite:

- Crates de librería, incluidos los crates de workspace y de ruta, crates con dependencias y crates con fuentes generadas. Tuist los indexa por las fuentes que leyó el compilador.
- `cargo check` y `cargo clippy`, que compilan librerías solo a metadatos. Sus entradas están separadas de las de las compilaciones, por lo que un check nunca proporciona una librería a `cargo build`. Las dependencias que `cargo clippy` compila con el compilador normal, como los crates de ruta fuera del workspace, reutilizan las entradas de `cargo check`.
- En Macs con Apple silicon y en Linux x86_64 y arm64 con glibc, compilaciones que la inspección de fuentes no puede indexar de antemano, como crates que usan macros procedurales, ensamblador inline o librerías nativas, los propios macros procedurales y ejecutables enlazados. Tuist registra los archivos, variables de entorno y comandos de solo lectura que lee cada uno, como `git describe`, y los indexa por ellos. En Linux, el enlazador del sistema, la librería C y los archivos de inicio que lee un enlace forman parte de su clave.
- En las mismas plataformas, las ejecuciones de build scripts, incluidas las compilaciones de C que realizan (con el compilador predeterminado de Apple en macOS, con cualquier compilador enlazado dinámicamente en Linux). Una ejecución se restaura solo cuando los archivos, el entorno y los comandos que leyó no han cambiado.
- Advertencias y otros diagnósticos, que un crate en caché vuelve a mostrar, incluidos los lints de Clippy.

Lo siguiente se sigue compilando con normalidad:

- Build scripts y compilaciones registradas en distribuciones de Linux sin glibc, como Alpine.
- Build scripts que se conectan a la red, inician programas que Tuist no puede observar (en Linux, programas enlazados estáticamente) o escriben fuera de su directorio de salida.
- Targets personalizados y argumentos de compilador o entradas de fuente no admitidos.
- Compilaciones de Clippy de macros procedurales y build scripts, y ejecuciones de Clippy que habilitan el `cargo` grupo de lint, que lee cada manifiesto del espacio de trabajo y su archivo de bloqueo a través de `cargo metadata`.
- Compilaciones que emiten una salida inesperada del compilador.
- Compilaciones que se ejecutan con configuraciones de cargador dinámico, como `LD_PRELOAD`, o con `LD_LIBRARY_PATH` directorios fuera del toolchain de Rust y del directorio de destino, por ejemplo, los heredados de tu shell o un `build.build-dir` fuera del directorio de destino.

Un wrapper de compilador global preexistente desactiva la caché de compilación y el observador del compilador de Tuist. Los wrappers personalizados del espacio de trabajo que no sean los de Clippy también omiten la caché. Consulta <.localized_link href="/guides/features/build-insights/rust#other-compiler-tools">compatibilidad de herramientas del compilador</.localized_link>.

Las claves de caché incluyen el contenido del paquete, el compilador y el toolchain, los argumentos y el entorno de compilación. Las entradas de Clippy también dependen de la versión de Clippy, los argumentos de lint en `CLIPPY_ARGS`, `CLIPPY_CONF_DIR`, `CLIPPY_DISABLE_DOCS_LINKS`, del paquete `Cargo.toml`, y el `clippy.toml` o `.clippy.toml` que carga Clippy. Las ubicaciones del checkout, el directorio de destino, el home de Cargo y el toolchain se reemplazan con marcadores de posición, por lo que un checkout en otra ruta reutiliza las mismas entradas. Un crate cuya salida incrusta su propia ruta, por ejemplo a través de `env!("CARGO_MANIFEST_DIR")`, solo se reutiliza en esa ruta. Las credenciales, la configuración de informes de Tuist y los metadatos de ejecución de CI reconocidos no invalidan las entradas. Los crates que leen esas variables excluidas durante la compilación no se almacenan en caché.

## Verificar reutilización {#verify-reuse}

Cargo ya evita recompilar las salidas actualizadas. Para probar la caché de Tuist en lugar de las salidas existentes de Cargo, compila una vez, elimina las salidas de Cargo y luego repite la misma compilación:

```sh
tuist cargo build --release
cargo clean
tuist cargo build --release
```

Las bibliotecas elegibles pueden restaurarse en la segunda compilación; los crates no compatibles seguirán compilándose. Eliminar las salidas de Cargo no elimina la caché local independiente de Tuist. Esto comprueba la reutilización, no necesariamente las descargas remotas: un acierto de caché local no necesita una transferencia desde Kura. La validación de entradas y las operaciones de caché añaden sobrecarga, por lo que evitar la compilación no garantiza compilaciones más rápidas para crates pequeños.

Para comprobar que los aciertos de caché son correctos, por ejemplo como canario en CI, establece cualquiera de las variables a `sampled` (un crate de cada 64, los mismos crates en cada compilación) o `always`:

- `TUIST_CARGO_VERIFY` comprueba que las entradas con las que se indexó un acierto de caché siguen siendo las que lee el compilador o el script de compilación.
- `TUIST_CARGO_VERIFY_RECOMPILE` compila los aciertos de caché de nuevo y compara sus salidas con las almacenadas en caché.

Un crate comprobado se compila en lugar de restaurarse, como si no estuviera en caché, por lo que sus salidas siempre están actualizadas y la verificación no cambia los resultados de la compilación. La verificación nunca almacena ni reemplaza la entrada de caché del crate comprobado. Si sus salidas actualizadas difieren de las almacenadas en caché, los crates que dependen de él tendrán un fallo de caché y se almacenarán en caché como en una compilación sin caché. Las compilaciones incrementales no son reproducibles, así que para esas `TUIST_CARGO_VERIFY_RECOMPILE` solo compara los metadatos y la información de dependencias. Con `TUIST_DEBUG=1`, cada comprobación imprime una `Tuist Cargo cache: verified` línea, y las comprobaciones que encuentren una diferencia se cuentan como divergencias en las mediciones de caché de la compilación.

## Inspeccionar actividad de la caché {#inspect-cache-activity}

Abre **Cargo Cache** en el panel de tu proyecto para inspeccionar las tasas de aciertos, las transferencias registradas, la latencia, el rendimiento y las compilaciones recientes. Abre la **Cache** de la compilación para ver las decisiones de tareas individuales y las salidas de CAS.

Las mediciones faltantes no se cuentan como cero, y un acierto de caché no significa necesariamente una descarga remota. Consulta <.localized_link href="/guides/features/build-insights/rust#cache-measurements">Mediciones de la caché de Rust</.localized_link> para obtener más detalles.

## Solución de problemas {#troubleshooting}

Activa la salida de depuración para inspeccionar los fallos de transferencia de caché y de informes:

```sh
TUIST_DEBUG=1 tuist cargo build --release
```

La salida de depuración también explica por qué no se almacenó una compilación o una ejecución de un script de compilación. Si no ves ningún acierto de caché, comprueba que no haya otro wrapper de compilador teniendo prioridad, y que el compilador, las flags y el entorno coincidan con la compilación que pobló la caché. Para las subidas remotas, comprueba también la autenticación y la política de subida a la caché de la cuenta.
