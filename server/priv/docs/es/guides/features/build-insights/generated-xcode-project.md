---
{
  "title": "Proyecto de Xcode generado",
  "titleTemplate": ":title · Análisis de compilaciones · Funcionalidades · Guías · Tuist",
  "description": "Haz seguimiento de las analíticas de compilación de un proyecto de Xcode generado por Tuist en el panel de Tuist."
}
---
# Proyecto de Xcode generado {#generated-xcode-project-build-insights}

> [!NOTE]
> Los esquemas autogenerados incluyen automáticamente la `tuist inspect build` acción posterior.
>
> Si no quieres hacer seguimiento del análisis de compilaciones en los esquemas generados, desactívalo usando [buildInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist).

Si usas proyectos generados con esquemas personalizados, tienes que añadir la acción posterior tú mismo. Para [Mise](https://mise.jdx.dev/):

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
            buildAction: .buildAction(
                targets: ["MyApp"],
                postActions: [
                    .executionAction(
                        title: "Inspect Build",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
                        """,
                        target: "MyApp"
                    )
                ],
                runPostActionsOnFailure: true
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

Si no usas Mise, tienes que asegurarte de que `tuist` está disponible en el entorno del esquema, ya que las acciones posteriores de Xcode no heredan la configuración de tu shell `PATH`. Para [Homebrew](https://brew.sh/) instalaciones:

```swift
buildAction: .buildAction(
    targets: ["MyApp"],
    postActions: [
        .executionAction(
            title: "Inspect Build",
            scriptText: """
            export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
            tuist inspect build
            """,
            target: "MyApp"
        )
    ],
    runPostActionsOnFailure: true
)
```

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
