---
{
  "title": "Ejecuta Previews con la CLI",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Ejecuta apps móviles, aplicaciones de macOS y Previews de línea de comandos con la CLI de Tuist."
}
---
# Ejecuta Previews con la CLI

Instala la <.localized_link href="/guides/install-tuist">CLI de Tuist</.localized_link>, luego ejecuta un enlace de preview compartido. No necesitas el sistema de compilación que generó el preview:

```bash
tuist run {url}
```

Tuist selecciona un build compatible con tu sistema operativo, arquitectura de CPU y destino. Los previews privados requieren autenticación y acceso al proyecto.

## Aplicaciones móviles {#mobile-applications}

Selecciona un dispositivo o simulador conectado:

```bash
tuist run --device "My device" {url}
```

Los dispositivos y emuladores Android deben conectarse a través de ADB. También puedes descargar el APK desde la página del preview e instalarlo en un dispositivo Android que permita la instalación desde ese origen. Los builds de Apple deben coincidir con la plataforma de destino y cumplir sus requisitos de firma. Para un IPA, abre el enlace del preview en el dispositivo de destino para instalarlo.

## Previews de línea de comandos {#command-line-previews}

Pasa los argumentos después de `--`:

```bash
tuist run {url} -- --help
tuist run {url} -- build --configuration Release
```

Todo lo que va después de `--` se reenvía literalmente, incluyendo `--verbose`, `--quiet` y `--path`. Los argumentos hijos se excluyen de las analíticas de comandos de Tuist.

El preview se ejecuta con tu directorio de trabajo, entorno y entrada/salida de terminal, y devuelve el estado de salida del ejecutable. No reemplaza una CLI instalada ni la añade al `PATH`. Las distribuciones de la CLI permanecen en la caché local de `previews` de Tuist tras la ejecución para que los proyectos generados puedan seguir referenciándolas; eliminar esa caché también elimina los destinos de esas referencias.

Los previews de escritorio y de CLI se ejecutan como el usuario actual, no en un sandbox. Ejecuta solo builds de autores y pull requests en los que confíes.

## Selecciona una versión {#select-a-version}

`tuist run` también acepta un nombre de app con `latest`, un nombre de rama o un hash de commit:

```bash
tuist run App@latest # Latest App preview associated with the project's default branch
tuist run App@my-feature-branch # Latest App preview associated with a branch
tuist run App@00dde7f56b1b8795a26b8085a781fb3715e834be # Preview associated with a commit
```

Estos selectores requieren que los metadatos de Git correspondientes se hayan publicado. Para flujos de trabajo que omiten metadatos de Git, usa la URL específica del preview en su lugar.

Para acceso y organización, consulta <.localized_link href="/guides/features/previews#visibility">visibilidad y tracks</.localized_link>.
