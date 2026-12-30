---
{
  "title": "Paseo",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Abre espacios de trabajo de Linux y macOS en Paseo, ejecuta agentes de programación y prueba tu app en un simulador en vivo."
}
---
# Paseo {#paseo}

El plugin de Tuist añade workspaces remotos a [Paseo](https://paseo.sh). Elige Linux para disponer de una shell, Git y Codex, o macOS para compilar y probar apps de Apple con Xcode. Cada <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> aparece como un host conectado en Paseo.

## Conecta tu cuenta de Tuist {#connect}

Usa Paseo 0.23 o posterior, Node.js 24 y npm. En la máquina que ejecuta tu demonio de Paseo, inicia sesión con `tuist auth login`. Usa solo un demonio de confianza. Las personas que puedan administrarlo también podrán operar tus sandboxes.

## Instala el plugin {#install}

Activa los plugins en **Ajustes → Plugins**. En la máquina del demonio, ejecuta:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Habilita el plugin en Paseo y abre **Tuist Sandboxes** en la barra lateral. Debajo de **Organización de facturación**, elige tu cuenta personal o una organización. Si solo tienes una opción, Paseo la selecciona automáticamente. Paseo recuerda tu elección en este dispositivo.

Selecciona **Crear** junto a Linux o macOS. El plugin instala Paseo y Codex desde npm en el sandbox y lo conecta a través del relé cifrado de Paseo. Ambas máquinas necesitan acceso de salida al relé.

![Paseo mostrando Linux y macOS en línea, con un espacio de trabajo para cada host en la barra lateral](/marketing/images/changelog/2026.12.29-paseo.webp)

## Inicia una sesión {#session}

Cuando el sandbox muestre **En línea**, selecciona el icono de carpeta (**Abrir workspace**). El terminal y los agentes se ejecutan en el sandbox. Cada nuevo espacio de trabajo empieza vacío, sin tu checkout local ni tus credenciales. Tus archivos y el historial del agente permanecen allí entre sesiones.

## Simulador {#simulator}

Selecciona el icono de teléfono (**Simulador**) junto a macOS. Paseo abre una vista previa en vivo del simulador en ejecución o inicia uno por ti. Pídele a tu agente que compile y ejecute tu app en ese dispositivo.

![La vista previa en vivo del iPhone con el dispositivo de streaming seleccionado en la lista de dispositivos](/marketing/images/changelog/2026.12.29-paseo-simulator.webp)

Puedes tocar y escribir en la vista previa en el panel del navegador de escritorio de Paseo o en tu navegador externo. Mantén la URL de la vista previa en privado porque contiene credenciales de acceso.

## Detén los cargos de cómputo {#pause}

Puedes mantener un sandbox de Linux y uno de macOS por cuenta en cada demonio de Paseo. Las sesiones se ejecutan durante un máximo de seis horas, incluso si cierras Paseo. Cierra cualquier vista previa del simulador y elige **Pausar** para detener los cargos de cómputo. **Reanudar** conserva tus archivos, aunque es posible que tengas que reiniciar los procesos después del archivado.

Elige **Eliminar** para eliminar permanentemente el sandbox, sus archivos y el historial del agente. Desinstalar el plugin deja tus sandboxes en Tuist.
