---
{
  "title": "Proyecto de Xcode",
  "titleTemplate": ":title · Primeros pasos · Guías · Tuist",
  "description": "Conecta un proyecto de Xcode existente a Tuist para usar la caché de compilación de Xcode, el análisis de compilaciones y tests, el seguimiento del tamaño de los paquetes y los enlaces de previsualización, sin adoptar la generación de proyectos."
}
---
# Proyecto de Xcode {#existing-xcode-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/existing-xcode-project
```

:::

Sigue esta ruta si quieres mantener tu `.xcodeproj` o `.xcworkspace` exactamente como está e incorporar las funcionalidades de Tuist sin adoptar la generación de proyectos. Cada sección a continuación empieza por lo que falta hoy en día y luego te guía a través de la funcionalidad que cubre esa carencia.

## Requisitos previos

- macOS con **Xcode 26 o posterior** (la caché de compilación y los análisis modernos dependen de él).
- La <.localized_link href="/guides/install-tuist">interfaz de línea de comandos de Tuist</.localized_link>.

## Conectar el proyecto

Para una configuración mediante agentes, sigue la <.localized_link href="/guides/get-started#account-and-project">creación de cuenta y proyecto de MCP</.localized_link> con `build_system: "xcode"`. Establece el `account/project` devuelto como `fullHandle` en el `Tuist.swift` del repositorio, conservando sus opciones existentes y usando `project: .xcode()` para un proyecto de Xcode existente. Establece allí `url` si usas un servidor de Tuist diferente. Proporciona un `TUIST_TOKEN` autorizado o una identidad de carga de trabajo compatible para la autenticación nativa de compilación; la autenticación de MCP no inicia sesión en la CLI. Esta ruta requiere macOS y la CLI de Tuist, pero no requiere inicio de sesión en el navegador si las credenciales de compilación están disponibles.

Para una configuración interactiva:

Ejecuta `tuist init` en la raíz del repositorio. Elige **Integrar `<YourApp>`** cuando Tuist detecte tu workspace, luego autenticate en el navegador y elige la cuenta que debe ser propietaria del proyecto. Tuist escribe un `Tuist.swift` en la raíz que fija el identificador del proyecto para que tus compañeros y la CI compartan la misma conexión. Haz commit de él.

Si eliges el aprovisionamiento mediante la CLI en lugar de MCP, autentica la CLI primero y luego usa la forma no interactiva:

```bash
tuist init --build-system xcode --name <project-handle> --account <account>
```

Todo lo que sigue es opcional e independiente.

## Caché de compilación de Xcode

Xcode 26 incluye una caché de compilación por archivo, pero su almacén reside en el `DerivedData` de la máquina. Una compilación limpia la llena localmente; los compañeros y los runners de CI compilan desde cero porque no ven ese almacén.

`tuist setup cache` apunta la caché de compilación de Xcode a la red de caché compartida de Tuist. Un acierto en cualquier máquina de desarrollo o ejecución de CI beneficia entonces a cualquier otra máquina que compile la misma revisión.

```bash
tuist setup cache
```

El comando imprime los ajustes de compilación que Xcode necesita para usar la caché compartida. No edita tu proyecto, así que añádelos a los ajustes de compilación de tu proyecto o a un archivo `.xcconfig`, como se describe en <.localized_link href="/guides/features/cache/xcode-cache#configure-xcode-build-settings">Configurar los ajustes de compilación de Xcode</.localized_link>.

Compila en Xcode y luego compila la misma revisión en una segunda máquina o en un runner de CI. La segunda compilación termina en una fracción del tiempo y el informe de compilación de Xcode muestra los aciertos de la caché de compilación.

## Análisis de compilaciones

Xcode registra la duración de las compilaciones por target en el log y en el informe de compilación. Ninguno se agrega entre ejecuciones ni entre máquinas. Una regresión en el tiempo de compilación que llega en un PR normalmente solo se manifiesta como una CI más lenta en general, sin una señal evidente de qué target la causó o cuándo.

El análisis de compilaciones registra la duración de cada compilación y los tiempos de las fases para que la tendencia sea visible en el dashboard. Es una post-action de una sola línea en tu scheme:

1. En Xcode: **Product → Scheme → Edit Scheme…**
2. Despliega **Build → Post-actions**, haz clic en **+**, elige **New Run Script Action**.
3. En **Provide build settings from**, elige el target de tu app.
4. Pega la línea que coincida con cómo instalaste Tuist:
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
   ```
   ```bash [Homebrew]
   tuist inspect build
   ```
   <!-- -->
   :::

   Los scripts de scheme de Xcode no heredan el `PATH` de tu shell, por lo que el shim de mise no se encuentra por sí solo. La línea de Mise anterior llama a mise por su ruta absoluta y le pide que cargue la configuración desde `$SRCROOT` para que tome la versión fijada en tu proyecto.
5. Compila una vez. La compilación aparece en **Compilaciones** pestaña en cuestión de segundos.

## Análisis de tests

El log de tests de Xcode muestra los resultados por test en cada ejecución. No agrega la señal entre ejecuciones que realmente necesitas: con qué frecuencia falla un test, cuánto más lento se volvió la semana pasada o si solo falla en ciertos simuladores. Un test que pasa de ser fiable a inestable en diez ejecuciones de CI se ve igual que una ejecución con mala suerte.

Análisis de tests registra el resultado y la duración de cada test y correlaciona los resultados entre ejecuciones. Los tests lentos, los fallos y los tests inestables aparecen en el panel en la **Tests** pestaña.

1. **Product → Scheme → Edit Scheme…**
2. **Test → Post-actions → +** → **New Run Script Action**.
3. **Provide build settings from** tu target de la app.
4. Pega:
   ::: code-group
   ```bash [Mise]
   $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
   ```
   ```bash [Homebrew]
   tuist inspect test
   ```
   <!-- -->
   :::
5. Ejecuta la acción de test una vez. Los resultados aparecen en el panel en la **Tests** pestaña.

## Análisis de paquetes

El tamaño de instalación y descarga de un IPA cambia con cada recurso añadido y cada símbolo vinculado. Xcode muestra los tamaños bajo demanda en **Product → Show Archive**, , no como una serie. Un PR que añade un recurso grande es indistinguible de cualquier otro PR en la cola de merge.

Análisis de paquetes registra los tamaños de instalación y descarga de cada build analizado y puede hacer fallar una comprobación de PR cuando se supera un umbral por rama. Añade esto a tu CI justo después de tu paso de compilación:

```bash
tuist inspect bundle App.ipa
```

Abre **Análisis de paquetes** en el panel para ver la tendencia y configurar los umbrales.

## Previews

TestFlight añade un viaje de ida y vuelta de compilación y revisión en cada compartición. Enviar un `.ipa` firmado directamente requiere el UDID del destinatario en el perfil de aprovisionamiento. Ninguna de las dos opciones es cómoda para un diseñador o QA que solo quiere probar la rama actual.

Previews convierte un build en un enlace compartible que se ejecuta en un simulador o dispositivo con un solo comando:

```bash
tuist xcodebuild build -scheme App -workspace App.xcworkspace -configuration Debug -sdk iphonesimulator
tuist share App
```

Envía el enlace. Los destinatarios lo ejecutan con `tuist run <url>` o la app de Tuist para macOS.

## Involucra a todo el equipo

La caché y los análisis se potencian con el número de personas conectadas al proyecto. Invita a tus compañeros a la organización desde la configuración de la cuenta en el panel, y configura <.localized_link href="/guides/integrations/authentication/sso">Inicio de sesión único</.localized_link> (Google, Okta, Microsoft) para que el onboarding sea un clic en lugar de un `tuist auth login` por persona.

## Qué hacer a continuación

Si este flujo se te queda corto, el paso más importante son los proyectos generados por Tuist. Es un cambio real (targets descritos en manifiestos de Swift en lugar de un `.xcodeproj`), pero es lo que desbloquea la caché de módulos y los tests selectivos. Cubierto de principio a fin en la guía de <.localized_link href="/guides/get-started/generated-xcode-project">Proyecto de Xcode generado</.localized_link>.
