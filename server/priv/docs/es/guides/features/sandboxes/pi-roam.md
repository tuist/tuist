---
{
  "title": "Pi Roam",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Añade sandboxes de Tuist para Mac y Linux a Pi Roam para que sus sesiones puedan compilar y probar apps con Xcode."
}
---
# Pi Roam {#pi-roam}

Añade un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist a Pi Roam como una máquina y trabaja en él desde cualquier sesión: en un Mac con Xcode o en Linux. Pi edita archivos y ejecuta comandos allí, y puedes abrir los archivos y terminales de la misma máquina junto a la conversación.

## Requisitos {#requirements}

- Pi Roam 1.11 o posterior, en un Pi de tu propiedad. Solo los propietarios pueden instalar plugins y añadir sandboxes.
- Una cuenta de Tuist.

## Instalar el plugin {#install}

1. En Pi Roam, abre **Ajustes → Plugins** y haz clic en **Añadir plugin**.
2. Introduce `npm:@tuist/pi-sandbox` y haz clic en **Buscar**.
3. Haz clic en **Instalar**.

## Añadir un sandbox {#add}

1. En **Ajustes**, haz clic en **Nuevo aquí**, entonces **Máquinas**, y elige **Tuist sandbox**.
2. Haz clic en **Iniciar sesión con Tuist**. Tuist se abre en una nueva pestaña. Comprueba que muestre el mismo código que Pi Roam y apruébalo.
3. De vuelta en Pi Roam, elige macOS o Linux y la cuenta de Tuist que quieres usar. En macOS, también puedes introducir una versión de Xcode.
4. Haz clic en **Crear**. Un sandbox de Linux tarda unos segundos, y uno de Mac hasta un minuto.

Solo tienes que iniciar sesión una vez. El próximo sandbox que añadas comenzará en el paso 3.

## Trabajar en el sandbox {#work}

Abre una sesión y envía un primer mensaje. Luego haz clic en el icono de la computadora que aparece debajo del cuadro de mensaje y selecciona **Tuist sandbox** y una carpeta. Pídele a Pi que ejecute `xcodebuild -version` o `uname -a` en Linux.

El sandbox se inicia sin tu código, así que pídele a Pi que clone tu repositorio primero. Para ejecutar comandos tú mismo, haz clic en **+** en la parte superior de la sesión y elige **Terminales**.

## Pausar y eliminar {#pausing}

Un sandbox se pausa unas dos horas después de la última vez que lo usas. Sus archivos se conservan, pero los comandos en ejecución se detienen. Es gratuito mientras está en pausa y se reanuda la próxima vez que lo uses tú o Pi. Dejar abierta una pestaña o un terminal no lo mantiene en ejecución, pero abrir una de sus sesiones puede reactivarlo.

Para eliminar un sandbox y sus archivos, ábrelo en **Ajustes** y haz clic en **Eliminar**.
