## Análisis de compilaciones en CI {#continuous-integration}

Para hacer un seguimiento del análisis de compilaciones en CI, asegúrate de que CI esté <.localized_link href="/guides/server/authentication#continuous-integration">autenticado</.localized_link>.

Para un CI basado en Xcodebuild, necesitas:
- Usa <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> al invocar `xcodebuild` acciones.
- Añade `-resultBundlePath` a tu `xcodebuild` comando.

Sin `-resultBundlePath`, no se generan los registros de actividad y los bundles de resultados necesarios, y `tuist inspect build` no se puede analizar la compilación.
