---
{
  "title": "Ejecuta Previews con la app para macOS",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Usa la app de la barra de menús de Tuist para macOS para ejecutar Apple Previews compatibles en dispositivos y simuladores."
}
---
# Ejecuta Previews con la app para macOS

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

Para los Apple Previews, la app de la barra de menús de Tuist para macOS es una alternativa a la CLI, ya sea que la compilación provenga de Xcode, Bazel o Struo. Los requisitos de firma y elegibilidad del flujo de trabajo de publicación siguen aplicándose.

## Instalar {#install}

[Descarga la app](https://tuist.dev/download) o instálala con `brew install --cask tuist/tuist/tuist`.

## Ejecuta una compilación {#run-a-build}

Selecciona un dispositivo o simulador compatible en la app de la barra de menús y, a continuación, haz clic en **Ejecutar** en la página de un preview.

La app para macOS primero solicita el preview compatible más reciente por app. En servidores antiguos que seleccionan apps distintas antes de aplicar filtros de plataforma, recurre al historial paginado sin imponer un límite que podría ocultar una compilación disponible.

Para el acceso y la organización, consulta <.localized_link href="/guides/features/previews#visibility">visibilidad y tracks</.localized_link>.
