---
{
  "title": "Paquete de Swift",
  "titleTemplate": ":title · Swift · Registros de paquetes · Funcionalidades · Guías · Tuist",
  "description": "Aprende a usar el Registry de Tuist en un paquete de Swift."
}
---
# Paquete de Swift {#swift-package}

Si trabajas en un paquete de Swift, puedes usar el flag `--replace-scm-with-registry` para resolver dependencias desde el registry si están disponibles:

```bash
swift package --replace-scm-with-registry resolve
```

Si quieres asegurarte de que el registry se utilice cada vez que resuelves dependencias, deberás actualizar `dependencies` en tu archivo `Package.swift` para usar el identificador del registry en lugar de una URL.

<!-- @snippet: ./_registry-identifier -->
