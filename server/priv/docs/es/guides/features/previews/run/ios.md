---
{
  "title": "Ejecuta Previews con la app de iPhone",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Busca, filtra y accede a Previews de Apple con la app de Tuist para iOS."
}
---
# Ejecuta Previews con la app de iPhone

Instala la [app de Tuist para iOS desde el App Store](https://apps.apple.com/us/app/tuist/id6748460335) para buscar y acceder a tus Previews de Apple. Los requisitos de firma y elegibilidad de dispositivos del flujo de trabajo de publicación siguen aplicándose.

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/images/guides/features/ios-icon.png" style="height: 100px;" />
    <img src="/images/guides/features/tuist-app.png" style="width: 220px; padding-top: 8px;" />
    <a href="https://apps.apple.com/us/app/tuist/id6748460335" target="_blank" style="padding-top: 10px;">
        <img src="https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg" alt="Download on the App Store" style="height: 40px;">
    </a>
</div>

Busca por nombre de app o notas de la versión y, a continuación, selecciona un canal para filtrar los Previews. Elige **Todos** para explorar todos los canales, incluidos los Previews sin canal. Abre un Preview para leer sus notas de la versión completas.

## Compatibilidad entre cliente y servidor {#client-and-server-compatibility}

Mantén la app de Tuist actualizada. Si alojas Tuist por tu cuenta, actualiza tu servidor para usar el filtrado por canales y las notas de la versión. Aún puedes explorar los Previews sin filtrado en servidores antiguos.

## Notificaciones de actualizaciones en la app {#in-app-update-notifications}

El [SDK de Tuist](https://github.com/tuist/sdk) permite que tu app de Apple detecte un Preview más reciente y notifique a los testers. Comprueba si hay actualizaciones dentro del mismo **canal de Previews**. Para los Previews publicados con `tuist share --track`, utiliza ese canal explícito. Sin un canal explícito, se usa la rama de Git, por lo que un Preview compilado desde `main` solo notifica sobre Previews más recientes de `main`.

### Instalación {#sdk-installation}

Añade el SDK de Tuist como dependencia de Swift Package:

```swift
.package(url: "https://github.com/tuist/sdk", .upToNextMajor(from: "0.1.0"))
```

### Supervisar actualizaciones {#sdk-monitor-updates}

Usa `monitorPreviewUpdates` para comprobar periódicamente si hay nuevas versiones de Previews:

```swift
import TuistSDK

struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    TuistSDK(
                        fullHandle: "myorg/myapp",
                        apiKey: "your-api-key"
                    )
                    .monitorPreviewUpdates()
                }
        }
    }
}
```

### Comprobación única de actualizaciones {#sdk-single-check}

Para comprobar las actualizaciones manualmente:

```swift
let sdk = TuistSDK(
    fullHandle: "myorg/myapp",
    apiKey: "your-api-key"
)

if let preview = try await sdk.checkForUpdate() {
    print("New version available: \(preview.version ?? "unknown")")
}
```

### Detener la supervisión de actualizaciones {#sdk-stop-monitoring}

`monitorPreviewUpdates` devuelve una `Task` que se puede cancelar:

```swift
let task = sdk.monitorPreviewUpdates { preview in
    // Handle update
}

// Later, to stop monitoring:
task.cancel()
```

> [!NOTE]
> La comprobación de actualizaciones se desactiva automáticamente en simuladores y compilaciones del App Store.
