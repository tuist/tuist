---
{
  "title": "Análisis de compilaciones de Xcode",
  "titleTemplate": ":title · Análisis de compilaciones · Funcionalidades · Guías · Tuist",
  "description": "Sigue las analíticas de compilación de Xcode en el panel de Tuist para supervisar el rendimiento de las compilaciones locales y de CI."
}
---
# Análisis de compilaciones de Xcode {#xcode-build-insights}

Trabajar en proyectos grandes no debería implicar compilar el mismo código una y otra vez. El análisis de compilaciones de Tuist te permite seguir las analíticas de compilación para identificar tendencias antes de que los tiempos de compilación locales y de CI se conviertan en un cuello de botella.

El análisis de compilaciones se basa en el `tuist inspect build` comando, que suele añadirse a la acción posterior de tu esquema.

Para empezar a seguir los tiempos de compilación locales, puedes aprovechar el `tuist inspect build` comando añadiéndolo a la acción posterior de tu esquema:

![Acción posterior para inspeccionar compilaciones](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> Configura el campo "Provide build settings from" en el ejecutable o en tu target de compilación principal para capturar la configuración de compilación.

> [!NOTE]
> La acción posterior al esquema no se ejecuta cuando la compilación falla.
>
> Puedes ejecutarla en ese caso configurando `runPostActionsOnFailure` a `YES` en el `<BuildAction>` elemento del `.xcscheme` archivo del esquema:
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

Para [Mise](https://mise.jdx.dev/), activa `tuist` en el entorno de la acción posterior:

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Resolución de rutas de Mise**
>
> La `PATH` no la hereda la acción posterior del esquema, así que usa la ruta absoluta de Mise. Esto depende de cómo hayas instalado Mise. Los ajustes de compilación deben heredarse de un target para que `mise` pueda ejecutarse desde `$SRCROOT`.

Para [Homebrew](https://brew.sh/), añade las rutas de Homebrew al entorno de la acción posterior:

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

Una vez iniciada la sesión, las compilaciones locales se monitorizan y están disponibles en el panel de Tuist:

> [!TIP]
> Para acceder rápidamente al panel, ejecuta `tuist project show --web` desde la CLI.

![Panel con análisis de compilaciones](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
