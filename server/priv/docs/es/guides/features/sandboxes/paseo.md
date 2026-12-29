---
{
  "title": "Paseo",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Abre workspaces de Linux y macOS en Paseo, ejecuta Codex e interactúa con un simulador de iOS en un sandbox de Tuist."
}
---
# Paseo {#paseo}

El plugin de Tuist añade workspaces remotos a [Paseo](https://paseo.sh). Elige Linux para disponer de una shell, Git y Codex, o macOS para compilar y probar apps de Apple con Xcode. Cada <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> aparece como un host conectado en Paseo.

## Conecta tu cuenta de Tuist {#connect}

Usa Paseo 0.23 o posterior, Node.js 24 y npm en la máquina que ejecuta tu demonio de Paseo. Inicia sesión con la CLI de Tuist y configura `TUIST_ACCOUNT_HANDLE` con la cuenta que pagará el cómputo. Por ejemplo, para iniciar un demonio independiente:

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

Si tu demonio ya se ejecuta como un servicio, configura `TUIST_ACCOUNT_HANDLE` en su entorno y reinícialo. En lugar de la sesión de la CLI, puedes darle al demonio un `TUIST_TOKEN` con `account:sandboxes:write`. Usa solo un demonio de confianza. Las personas que puedan administrarlo también podrán operar tus sandboxes.

## Instala el plugin {#install}

Activa los plugins en **Ajustes → Plugins**. En un segundo terminal en la máquina del demonio, ejecuta:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Permite el plugin en Paseo. Abre **Tuist Sandboxes** en la barra lateral y selecciona **Crear** junto a Linux o macOS. El plugin instala Paseo y Codex desde npm en el sandbox y lo conecta a través del relé cifrado de Paseo. Ambas máquinas necesitan acceso de salida al relé.

## Inicia una sesión {#session}

Cuando el sandbox muestre **En línea**, elige **Abrir workspace**. El workspace empieza vacío. En su terminal, clona tu repositorio e inicia sesión en Codex:

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

Inicia un chat en Paseo y pide a Codex que ejecute tus tests. Los archivos, el historial del agente y las credenciales del proveedor residen en el sandbox. El plugin no copia tu checkout local ni reenvía las credenciales de tu modelo local.

## Usa el simulador de iOS {#simulator}

Elige **Simulador** en la fila de macOS. El plugin reutiliza un iPhone en ejecución o inicia uno, y luego arranca `serve-sim` desde npm. Ejecuta tu app en ese dispositivo desde el workspace. Puedes tocar y escribir en la vista previa en el panel del navegador de escritorio de Paseo o en tu navegador externo. Mantén la URL de la vista previa en privado porque contiene credenciales de acceso.

## Detén los cargos de cómputo {#pause}

Puedes mantener un sandbox de Linux y uno de macOS por cuenta en cada demonio de Paseo. Las sesiones se ejecutan durante un máximo de seis horas, incluso si cierras Paseo. Cierra cualquier vista previa del simulador y elige **Pausar** para detener los cargos de cómputo. **Reanudar** conserva tus archivos, aunque es posible que tengas que reiniciar los procesos después del archivado.

Elige **Eliminar** para eliminar permanentemente el sandbox, sus archivos y el historial del agente. Desinstalar el plugin deja tus sandboxes en Tuist.
