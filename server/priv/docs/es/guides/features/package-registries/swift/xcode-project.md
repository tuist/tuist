---
{
  "title": "Proyecto de Xcode",
  "titleTemplate": ":title · Swift · Package Registries · Funcionalidades · Guías · Tuist",
  "description": "Aprende a usar el Registry de Tuist en un proyecto de Xcode."
}
---
# Proyecto de Xcode {#xcode-project}

Para añadir paquetes usando el Registry en tu proyecto de Xcode, usa la interfaz predeterminada de Xcode. Puedes buscar paquetes en el Registry haciendo clic en el botón `+` en la pestaña `Package Dependencies` de Xcode. Si el paquete está disponible en el Registry, verás el Registry `tuist.dev` en la parte superior derecha:

![Añadir dependencias de paquetes](/images/guides/features/build/registry/registry-add-package.png)

## Resolver paquetes de control de versiones {#resolving-source-control-packages}

Los paquetes declarados con una URL de control de versiones, como las dependencias transitivas de los paquetes que añades, se resuelven desde el control de versiones por defecto. `tuist registry setup` configura Xcode para resolverlos desde el Registry en su lugar, escribiendo el siguiente valor de usuario:

```bash
defaults write com.apple.dt.Xcode IDEPackageDependencySCMToRegistryTransformation useRegistryIdentityAndSources
```

Xcode resuelve entonces un paquete de control de versiones desde el Registry siempre que exista un equivalente en el Registry, y recurre al control de versiones cuando no lo hay.

> [!NOTE]
> Esta es una preferencia de Xcode por máquina y no una configuración del proyecto, por lo que hacer commit del archivo de configuración del Registry no lo comparte con el resto de tu equipo. Cada desarrollador necesita ejecutar `tuist registry setup` una vez en su máquina. La preferencia se aplica entonces a todos los proyectos de Xcode en esa máquina.
