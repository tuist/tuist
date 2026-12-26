---
{
  "title": "Tests inestables en Rust",
  "titleTemplate": ":title · Tests inestables · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Detecta e investiga tests inestables de Cargo usando el historial de CI."
}
---
# Tests inestables en Rust {#rust-flaky-tests}

Tuist puede detectar resultados inconsistentes en los tests de Cargo y ayudarte a investigarlos en **Tests → Tests inestables**.

> [!IMPORTANTE]
> **Requisitos**
>
> - Configura <.localized_link href="/guides/features/test-insights/rust">Análisis de tests de Rust</.localized_link>.

## Cómo funciona la detección de tests inestables {#how-it-works}

Tuist compara las ejecuciones de CI en el mismo commit. Un test que pasa en una ejecución y falla en otra puede marcarse como inestable. En un sistema de CI que Tuist no reconoce, configura `CI=true` para que sus ejecuciones cuenten como ejecuciones de CI: consulta <.localized_link href="/guides/features/test-insights/rust#continuous-integration">integración continua</.localized_link>.

Reporta cada ejecución mediante el comando habitual:

```sh
tuist cargo test --workspace
```

Cargo no reintenta automáticamente los tests fallidos. Volver a ejecutar un trabajo de CI en el mismo commit proporciona otro resultado para la detección entre ejecuciones.

<!-- @snippet: ./_managing -->

## Poner en cuarentena tests inestables {#quarantining}

Silencia u omite un test desde su página de detalles, o configura la cuarentena en **Automatizaciones**. El siguiente `tuist cargo test` obtiene el estado actual de cuarentena del proyecto:

- **Silenciados** los tests siguen ejecutándose y reportando sus resultados reales, pero sus fallos no hacen que el comando falle. Otros fallos de tests, errores de compilación, bloqueos y resultados incompletos siguen fallando con normalidad.
- **Omitidos** los tests se excluyen de la ejecución y se reportan como omisiones en cuarentena. La coincidencia incluye el paquete, el target, la ruta del módulo de Rust y el nombre del test, por lo que los tests con nombres similares permanecen independientes.

Silenciar conserva los paquetes y features del workspace seleccionados, y ejecuta todos los targets seleccionados incluso después de que falle un target silenciado. La cuarentena de omisión requiere un paquete seleccionado: usa `tuist cargo test -p store` en lugar de un comando de workspace multipaquete. Tuist rechaza la omisión multipaquete porque reducir el comando puede cambiar las features unificadas de dependencias de Cargo.

La cuarentena también se aplica a las <.localized_link href="/guides/features/test-sharding/rust">ejecuciones de Cargo distribuidas</.localized_link>. Si Tuist no puede obtener el estado, advierte y se ejecuta sin cuarentena; los fallos no se suprimen. Para ejecutarse deliberadamente sin cuarentena:

```sh
TUIST_TEST_SKIP_QUARANTINE=1 tuist cargo test --workspace
```

### Limitaciones {#limitations}

- La aplicación requiere harnesses estándar de libtest y la salida por defecto capturada. Los comandos con salida silenciosa, detallada, en formato alternativo o no capturada fallan cuando es necesario aplicar la cuarentena.
- Selecciona un paquete exacto del workspace con `-p <package>` si la atribución del target es ambigua. No se admiten harnesses personalizados, globs de nombres de paquete/target ni selecciones de paquete sin resolver.
- Los doctests también pueden silenciarse u omitirse, pero el filtrado de tests de Rustdoc no puede distinguir cada posible par de nombres de ejemplo. Si omitir un ejemplo también omitiera un ejemplo habilitado, o si una exclusión parcial de doctest usa `--exact`, Tuist falla con un diagnóstico en lugar de ejecutar el ejemplo omitido u omitir silenciosamente los tests habilitados. Usa la anulación anterior mientras investigas.

## Pruebas de estrés de tests nuevos {#stress-testing-new-tests}

Tuist no somete a pruebas de estrés los tests nuevos de Cargo. Usa un filtro de tests de Cargo para repetir un test fallido mientras lo investigas:

```sh
tuist cargo test -p store rejects_invalid_token
```

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
