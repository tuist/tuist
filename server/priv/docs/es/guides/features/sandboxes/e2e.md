---
{
  "title": "e2e",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta tests e2e y comprobaciones de iOS impulsadas por agentes desde Linux o macOS en simuladores de iOS remotos en las sandboxes Mac de Tuist."
}
---
# e2e {#e2e}

Ejecuta [e2e](https://e2e.com/docs) desde una estación de trabajo Linux o macOS o un runner de CI mientras tu app de iOS se ejecuta en un simulador en una <.localized_link href="/guides/features/sandboxes">sandbox Mac</.localized_link> de Tuist. Usa el mismo target para tests automatizados y para un agente que necesite inspeccionar, tocar o capturar la app a través del servidor MCP de e2e.

## Instala y autentícate {#install}

Necesitas Node.js 22.22.3 o posterior en la línea 22.x, o Node.js 24.8 o posterior, y un CLI de Tuist con `tuist sandbox port-forward` disponible en tu `PATH`.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

En CI, configura `TUIST_TOKEN` a partir de un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> almacenado con el scope `account:sandboxes:write` en lugar de iniciar sesión de forma interactiva.

## Ejecuta un test en iOS {#test}

Crea `e2e.config.ts` con un target de iOS que abra la app Ajustes del simulador:

```ts
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: "ios",
    engine: mobile({ platform: "ios", device: tuistSimulators() }),
    app: { bundleId: "com.apple.Preferences" },
  }],
}
```

Guarda este smoke test como `tests/settings.e2e.ts`:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("opens iOS Settings", async ({ app, device }) => {
  await app.open()
  expect((await device.foregroundApp()).bundleId).toBe("com.apple.Preferences")
  await app.screenshot()
})
```

```bash
npx e2e run --target ios
```

Para probar tu propia app, reemplaza `app` con `{ appPath: "./artifacts/MyApp.app" }`. Primero, compila la app para un simulador de iOS con Apple silicon. El adaptador instala el bundle `.app`; no compila la app ni instala un `.ipa` compilado para un dispositivo físico.

## Da acceso al simulador a un agente {#mcp}

Registra `npx e2e mcp --target ios` como un servidor MCP stdio en tu agente, con su directorio de trabajo configurado en la carpeta que contiene `e2e.config.ts`. Pídele al agente que abra una sesión `ios`, observe la app, toque un control visible y tome una captura de pantalla. Cierra la sesión cuando termines.

## Ciclo de vida del simulador y la sandbox {#lifecycle}

El adaptador usa por defecto Xcode 26.6, iOS 26.5 e iPhone 17 Pro. Para cambiarlos, pasa `xcode`, `runtime` y `device` a `tuistSimulators()` con una versión compatible de Xcode y los identificadores de tipo de runtime de CoreSimulator y de dispositivo.

Cada worker o sesión MCP asigna una sandbox Mac facturable y se conecta a través de un túnel autenticado. El adaptador elimina la sandbox al finalizar. Si el cliente se cierra antes de la limpieza, la sandbox tiene un límite de tiempo de ejecución de 30 minutos. El adaptador solo es compatible con simuladores de iOS.
