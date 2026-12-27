---
{
  "title": "Análisis de tests de Xcode",
  "titleTemplate": ":title · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Haz seguimiento de las analíticas de tests de Xcode para identificar tests lentos e inestables con el Análisis de tests de Tuist."
}
---
# Análisis de tests de Xcode {#xcode-test-insights}

El Análisis de tests de Tuist te ofrece analíticas de tests de Xcode para supervisar la salud de tu suite de tests, identificando tests lentos o entendiendo rápidamente las ejecuciones de CI fallidas. A medida que tu suite de tests crece, resulta cada vez más difícil detectar tendencias como tests que se ralentizan gradualmente o fallos intermitentes. El Análisis de tests de Tuist te proporciona la visibilidad que necesitas para mantener una suite de tests rápida y fiable.

Con el Análisis de tests, puedes responder preguntas como:
- ¿Se han vuelto más lentos mis tests? ¿Cuáles?
- ¿Qué tests son inestables y necesitan atención?
- ¿Por qué falló mi ejecución de CI?

## Configuración {#setup}

Para empezar a hacer seguimiento de tus tests, puedes usar el comando `tuist inspect test` añadiéndolo a la post-action de tests de tu scheme:

![Post-action para inspeccionar tests](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

En caso de que estés usando [Mise](https://mise.jdx.dev/), tu script tendrá que activar `tuist` en el entorno de la post-action:
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Mise y rutas de los proyectos**
>
> La variable de entorno `PATH` de tu entorno no es heredada por la post-action del scheme, por lo que tienes que usar la ruta absoluta de Mise,
> que dependerá de cómo hayas instalado Mise. Además, no olvides heredar los build settings de un target en tu proyecto para que
> puedas ejecutar Mise desde el directorio al que apunta $SRCROOT.

Tus ejecuciones de tests ahora se registran siempre que hayas iniciado sesión en tu cuenta de Tuist. Puedes acceder a tu análisis de tests en el panel de Tuist y ver cómo evolucionan con el tiempo:

![Panel con el análisis de tests](/images/guides/features/build-insights/tests-dashboard.png)

Además de las tendencias generales, también puedes profundizar en cada test individual, por ejemplo, al depurar fallos o tests lentos en el CI:

![Detalle del test](/images/guides/features/build-insights/test-detail.png)

## Proyectos generados {#generated-projects}

> [!NOTE]
> Los schemes autogenerados incluyen automáticamente la post-action `tuist inspect test`.
>
> Si no te interesa hacer seguimiento del análisis de tests en tus schemes autogenerados, desactívalo usando la [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) opción de generación.

Si estás usando proyectos generados con schemes personalizados, puedes configurar post-actions para el análisis de tests:

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

Si no estás usando Mise, tus scripts se pueden simplificar a:

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## Integración continua {#continuous-integration}

Para hacer seguimiento del análisis de tests en el CI, tendrás que asegurarte de que tu CI está <.localized_link href="/guides/server/authentication#continuous-integration">autenticado</.localized_link>.

Además, tendrás que:
- Usar el comando <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> al invocar acciones de `xcodebuild`.
- Añadir `-resultBundlePath` a tu invocación de `xcodebuild`.

Cuando `xcodebuild` prueba tu proyecto sin `-resultBundlePath`, no se generan los archivos result bundle necesarios. La post-action `tuist inspect test` requiere estos archivos para analizar tus tests.

### Historial de Git {#git-history}

En el CI, Tuist también sube el historial de commits del checkout: los SHA de los commits, sus padres, las fechas de los commits y la rama en la que estaban la ejecución y la rama base de su pull request. No se sube el contenido de los archivos, los mensajes de los commits ni los autores. Esto es lo que le dice a Tuist qué commits han llegado a tu rama por defecto, por ejemplo, los que probó una cola de fusión. Tuist lee el historial que ya tiene el checkout y, cuando el checkout no tiene la rama base, le pide al remoto su último commit (`git ls-remote`). Fuera de la cobertura de código, no obtiene historial. Con la cobertura de código, se profundiza un checkout superficial, sin contenido de archivos, para encontrar dónde se bifurcó un pull request y para alcanzar los commits que Tuist ya tiene, de modo que nunca se sube un commit sin el padre en el que se basa.

| Variable | Efecto |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | No lee ni sube ningún historial de Git. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | Solo lee el checkout, sin contactar con el remoto. |
| `TUIST_GIT_BRANCH=<branch>` | Indica el nombre de la rama de la ejecución, con prioridad sobre el proveedor de CI y el checkout. Úsalo en sistemas de CI que Tuist no reconoce y que hacen checkout de un commit en lugar de una rama, ya que de otro modo sus ejecuciones no tendrían rama asignada. |
