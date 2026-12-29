---
{
  "title": "Rex",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Abre sandboxes de Mac y Linux de Tuist, y un simulador de iOS en vivo, en un panel de Rex junto a tu agente de programación."
}
---
# Rex {#rex}

Abre un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist en un panel del [Rex](https://www.superlogical.com/rex) terminal, junto a tu agente de programación: una shell en un Mac con Xcode, una shell en Linux o un simulador de iOS en vivo en el que puedes tocar y escribir.

## Instalación {#install}

Necesitas Rex, Node.js 22.19 o posterior, y la <.localized_link href="/guides/install-tuist">CLI de Tuist</.localized_link> con la sesión iniciada mediante `tuist auth login`. Luego ejecuta:

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

El instalador añade el paquete `@tuist/rex`, una línea a tu `init.lua` de Rex y una habilidad que enseña a tu agente a usarlo.

## Abrir un panel {#open}

Pulsa <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>, luego <.shortcut_key size="small">O</.shortcut_key>, y elige un Mac, una máquina Linux o el simulador. <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key> y luego <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> o <.shortcut_key size="small">S</.shortcut_key> abre uno directamente.

En el panel del simulador, haz clic para tocar, arrastra para deslizar, pulsa <.shortcut_key size="small">I</.shortcut_key> para escribir (<.shortcut_key size="small">Esc</.shortcut_key> para detener), <.shortcut_key size="small">H</.shortcut_key> para Inicio y <.shortcut_key size="small">Q</.shortcut_key> para cerrar. Se redibuja aproximadamente cuatro veces por segundo.

Tu agente puede abrir los mismos paneles con `tuist-rex open mac` y `tuist-rex open sim`.

## Pausa {#pausing}

Cuando cierras el último panel que usa un sandbox, el plugin lo pausa y conserva sus archivos. El siguiente panel lo reanuda. Ejecuta `tuist-rex pause` para pausarlos todos ahora, o `tuist-rex delete <id>` para eliminar uno.
