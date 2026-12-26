---
{
  "title": "Hashing",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Cómo el cálculo de hashes de Tuist impulsa la caché binaria y los tests selectivos."
}
---
# Hashing {#hashing}

Funcionalidades como <.localized_link href="/guides/features/cache">la caché</.localized_link> o la ejecución selectiva de tests requieren una forma de determinar si un target ha cambiado. Tuist calcula un hash para cada target en el grafo de dependencias para determinar si ha cambiado. El hash se calcula en base a los siguientes atributos:

- Los atributos del target (por ejemplo, nombre, plataforma, producto, etc.)
- Los archivos del target
- El hash de las dependencias del target

## Atributos de la caché {#cache-attributes}

Además, al calcular el hash para <.localized_link href="/guides/features/cache">la caché</.localized_link>, también calculamos el hash de los siguientes atributos.

### versión de Swift {#swift-version}

Calculamos el hash de la versión de Swift obtenida al ejecutar el comando `/usr/bin/xcrun swift --version` para evitar errores de compilación por discrepancias en la versión de Swift entre los targets y los binarios.

> [!NOTE]
> **Estabilidad del módulo**
>
> Las versiones anteriores de la caché binaria dependían de la configuración de compilación `BUILD_LIBRARY_FOR_DISTRIBUTION` para habilitar [la estabilidad del módulo](https://www.swift.org/blog/library-evolution#enabling-library-evolution-support) y permitir el uso de binarios con cualquier versión del compilador. Sin embargo, esto causaba problemas de compilación en proyectos con targets que no admiten la estabilidad del módulo. Los binarios generados están vinculados a la versión de Swift utilizada para compilarlos, y la versión de Swift debe coincidir con la utilizada para compilar el proyecto.


### Configuración {#configuration}

Al calcular los hashes de la caché, Tuist limita la configuración de cada proyecto y target a la configuración de compilación resuelta. Esta es la nombrada con `--configuration`; de lo contrario, la `defaultConfiguration` del proyecto; o, en su defecto, la primera configuración de depuración. Tuist calcula el hash del nombre de esa configuración, su variante, las opciones de compilación y el contenido del archivo de configuración, junto con las opciones base compartidas que se le aplican. Añadir, eliminar o cambiar otra configuración no afecta los hashes de la caché de la configuración resuelta. Dado que solo importa la configuración resuelta, una caché generada con un `--configuration` explícito puede ser leída por un comando que resuelva a la misma configuración sin necesidad de pasar el flag.

## Depuración {#debugging}

Si notas comportamientos no deterministas al usar la caché en distintos entornos o invocaciones, podría deberse a diferencias entre los entornos o a un error en la lógica de hashing. Te recomendamos seguir estos pasos para depurar el problema:

1. Ejecuta `tuist hash cache` o `tuist hash selective-testing` (hashes para <.localized_link href="/guides/features/cache">caché binaria</.localized_link> o <.localized_link href="/guides/features/selective-testing">tests selectivos</.localized_link>), copia los hashes, cambia el nombre del directorio del proyecto y vuelve a ejecutar el comando. Los hashes deberían coincidir.
2. Si los hashes no coinciden, es probable que el proyecto generado dependa del entorno. Ejecuta `tuist graph --format json` en ambos casos y compara los grafos. Alternativamente, genera los proyectos y compara sus archivos `project.pbxproj` con una herramienta de diff como [Diffchecker](https://www.diffchecker.com).
3. Si los hashes son iguales pero difieren entre entornos (por ejemplo, CI y local), asegúrate de que la misma [configuración](#configuration) y [versión de Swift](#swift-version) se utilizan en todas partes. La versión de Swift está vinculada a la versión de Xcode, así que confirma que las versiones de Xcode coincidan.

Si los hashes siguen siendo no deterministas, avísanos y te ayudaremos con la depuración.


> [!NOTE]
> **Mejor experiencia de depuración planificada**
>
> Mejorar nuestra experiencia de depuración está en nuestra hoja de ruta. El comando print-hashes, que carece del contexto para entender las diferencias, será reemplazado por un comando más fácil de usar que utiliza una estructura de árbol para mostrar las diferencias entre los hashes.
