---
{
  "title": "Configuración dinámica",
  "titleTemplate": ":title · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Aprende a usar variables de entorno para configurar tu proyecto de forma dinámica."
}
---
# Configuración dinámica {#dynamic-configuration}

Hay ciertos escenarios en los que podrías necesitar configurar tu proyecto de forma dinámica en el momento de la generación. Por ejemplo, podrías querer cambiar el nombre de la app, el identificador de bundle o el destino de despliegue según el entorno en el que se esté generando el proyecto. Tuist permite hacer esto mediante variables de entorno, a las que se puede acceder desde los archivos de manifiesto.

## Configuración mediante variables de entorno {#configuration-through-environment-variables}

Tuist permite pasar configuración mediante variables de entorno a las que se puede acceder desde los archivos de manifiesto. Por ejemplo:

```bash
TUIST_APP_NAME=MyApp tuist generate
```

Si quieres pasar varias variables de entorno, simplemente sepáralas con un espacio. Por ejemplo:

```bash
TUIST_APP_NAME=MyApp TUIST_APP_LOCALE=pl tuist generate
```

## Lectura de variables de entorno desde los manifiestos {#reading-the-environment-variables-from-manifests}

Se puede acceder a las variables mediante el tipo [`Environment`](https://projectdescription.tuist.dev/documentation/projectdescription/environment) type. Cualquier variable que siga la convención `TUIST_XXX` definida en el entorno o pasada a Tuist al ejecutar comandos será accesible mediante el tipo `Environment`. Los accesores usan el nombre de la variable en camelCase sin el prefijo `TUIST_`, por lo que `TUIST_APP_NAME` se lee como `Environment.appName` y `TUIST_ENABLE_ANALYTICS` como `Environment.enableAnalytics`. Para comprobar si el manifiesto se evalúa en CI, usa el booleano `Environment.isCI`. El siguiente ejemplo lee `TUIST_APP_NAME`:

```swift
func appName() -> String {
    if case let .string(environmentAppName) = Environment.appName {
        return environmentAppName
    } else {
        return "MyApp"
    }
}
```

Acceder a las variables devuelve una instancia del tipo `Environment.Value?` que puede tomar cualquiera de los siguientes valores:

| Caso | Descripción |
| --- | --- |
| `.string(String)` | Se usa cuando la variable representa una cadena de texto. |

También puedes recuperar la variable de entorno `Environment` de tipo string o boolean mediante cualquiera de los métodos auxiliares definidos a continuación; estos métodos requieren que se pase un valor por defecto para garantizar que el usuario obtenga resultados consistentes cada vez. Esto evita la necesidad de definir la función appName() descrita anteriormente.

::: code-group

```swift [String]
Environment.appName.getString(default: "MyApp")
```

```swift [Boolean]
Environment.enableAnalytics.getBoolean(default: false)
```
<!-- -->
:::

## Reenvío de variables de entorno adicionales a los manifiestos {#forwarding-additional-environment-variables-to-manifests}

Por defecto, solo las variables con el prefijo `TUIST_`, además de `CI` y `DEVELOPER_DIR`, se reenvían al subproceso que evalúa `Project.swift`, `Workspace.swift`, `Package.swift` y los auxiliares de descripción del proyecto. Esto mantiene la generación determinista y evita que variables no relacionadas del shell o de CI invaliden la caché del manifiesto.

Cuando un manifiesto necesita leer variables que no están bajo tu control (por ejemplo, un `Package.swift` de terceros que ya lee `OPENSWIFTUI_LIBRARY_TYPE`), decláralas en `Tuist.swift` mediante `manifestEnvironment` en las opciones de generación. Cada entrada es un nombre literal o un nombre que termina en `*` para la coincidencia de prefijos:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            manifestEnvironment: [
                "OPENSWIFTUI_*",
                "MY_VAR",
            ]
        )
    )
)
```

Las variables listadas participan en el hash de la caché del manifiesto, por lo que los cambios en sus valores invalidan la caché como se espera. Las variables que no aparecen en la lista permanecen ocultas para la evaluación del manifiesto.
