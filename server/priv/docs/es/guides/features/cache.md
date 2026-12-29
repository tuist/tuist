---
{
  "title": "Caché",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Optimiza los tiempos de compilación con Tuist Cache para Xcode, Gradle, Bazel, Elixir, Rust y Struo."
}
---
# Caché {#cache}

Los artefactos de compilación no se comparten entre entornos, lo que te obliga a recompilar el mismo código una y otra vez. La funcionalidad de caché de Tuist comparte los artefactos de forma remota para que tu equipo y tu CI obtengan compilaciones más rápidas sin tener que recompilar lo que ya se ha compilado. Para saber cómo funcionan las cachés de compilación locales y remotas en los distintos sistemas de compilación y cuáles son las cachés propias de Xcode, consulta <.localized_link href="/references/concepts/build-cache">¿Qué es una caché de compilación?</.localized_link>. Para averiguar por qué las compilaciones son lentas antes de elegir una caché, consulta [Compilaciones lentas](https://tuist.dev/solutions/slow-builds).

Para recibir una notificación cuando la tasa de aciertos de caché disminuya, configura una <.localized_link href="/guides/features/automations#project-regressions">automatización de la tasa de aciertos de caché</.localized_link>.

Aprende el flujo de trabajo de la caché que se adapta a tu proyecto o modelo de despliegue:

<.home_cards>
  <.home_card
    title="Module cache"
    details="Cache individual modules as binaries for projects using Tuist's generated projects. Requires Tuist project generation."
    link="/guides/features/cache/module-cache"
/>
  <.home_card
    title="Xcode cache"
    details="Share Xcode compilation artifacts across environments. Works with any Xcode project, no project generation required."
    link="/guides/features/cache/xcode-cache"
/>
  <.home_card
    title="Gradle cache"
    details="Share Gradle build cache artifacts remotely. Includes build insights for performance visibility."
    link="/guides/features/cache/gradle-cache"
/>
  <.home_card
    title="Bazel cache"
    details="Point Bazel at Tuist's Remote Execution API cache to share action outputs across your team and CI."
    link="/guides/features/cache/bazel-cache"
/>
  <.home_card
    title="Elixir cache"
    details="Enable caching for supported Elixir dependencies and keep using Mix. Inspect cache hits and transfers in the dashboard."
    link="/guides/features/cache/elixir"
/>
  <.home_card
    title="Rust cache (experimental)"
    details="Reuse supported Rust compilation outputs and build-script runs locally and through Kura. Learn how to enable caching and inspect cache activity."
    supported_for="rust"
    link="/guides/features/cache/rust"
/>
  <.home_card
    title="Struo cache"
    details="Share cached script and graph action results across developer machines and CI with Struo's native Tuist provider."
    link="/guides/features/cache/struo"
/>
  <.home_card
    title="Self-hosting"
    details="Run cache nodes close to CI, offices, or regional compute and connect them to hosted or self-hosted Tuist."
    link="/guides/features/cache/self-hosting"
/>
</.home_cards>

> [!TIP]
> **Más rápido en Tuist Runners**
>
> En <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, la caché está ubicada en la red privada del runner y se comparte con la misma caché que usan las máquinas de los desarrolladores, por lo que los trabajos de CI obtienen aciertos de caché de forma inmediata, sin necesidad de preparar una caché de CI separada.


## Restringir subidas a CI {#restrict-uploads-to-ci}

Los administradores de la cuenta pueden configurar a los desarrolladores como solo lectura mientras permiten que la CI suba artefactos de caché. Abre la configuración de **Caché** de la cuenta en Tuist y establece **Acceso de subida a caché** a **Solo tokens de CI y de cuenta**. Después de eso, los miembros autenticados con sesiones de inicio de sesión aún pueden descargar de la caché, pero las subidas requieren autenticación OIDC de CI o un token de cuenta con ámbitos de escritura de caché como `project:cache:write` o `ci`.

Usa esta opción cuando la CI es el productor de caché de confianza y las máquinas locales solo deben consumir la caché. Esta configuración afecta únicamente a la autorización de subida a la caché.
