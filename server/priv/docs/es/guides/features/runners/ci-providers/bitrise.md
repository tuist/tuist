---
{
  "title": "Bitrise",
  "titleTemplate": ":title · Proveedores de CI · Runners · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta tus builds de Bitrise en Tuist Runners: conecta tu workspace, vincula un pool de runners autoalojados con un perfil de Tuist y selecciona el pool en tu workflow."
}
---
# Bitrise {#bitrise}

> [!WARNING]
> **Solo repositorios privados**
>
> Tuist confía en cada build de Bitrise: los builds comparten la caché de tu cuenta y pueden escribir en ella. No vincules un pool cuyos workflows compilen pull requests de forks de un repositorio público.

Tuist sirve los pools de runners autoalojados de tu workspace de Bitrise. Un build que selecciona uno de esos pools se ejecuta en una máquina de Tuist con el <.localized_link href="/guides/features/runners/profiles">perfil</.localized_link> que vincules al pool. Tus workflows, triggers y logs permanecen en Bitrise; solo cambian las máquinas.

1. **Conecta tu workspace** En Bitrise, abre **Workspace settings → Security → Workspace API tokens** y crea un token con el rol **Viewer** de workspace y **Tester/QA** de acceso a Bitrise CI para todos los proyectos. En tu dashboard de Tuist, ve a **Settings → Integrations**, elige **Connect** en la tarjeta de Bitrise y pega el token. Tuist lee el workspace desde el token, almacena el token cifrado y nunca lo vuelve a mostrar.
2. **Crea un pool de runners** En Bitrise, abre **Workspace settings → Infrastructure**, elige **Add Runner pool**, y asígnale el nombre de la máquina que representa, por ejemplo `tuist-macos`. Copia el token del pool: Bitrise lo muestra solo una vez.
3. **Vincula el pool con un perfil de Tuist** En la tarjeta de Bitrise en Tuist, bajo **Runner pools**, elige el pool, el perfil de Tuist en el que deben ejecutarse sus builds, pega el token del pool y elige **Add pool**. Cada cuenta habilitada comienza con dos perfiles, `tuist-linux` y `tuist-macos`. Añade un pool por cada perfil que quieras usar.
4. **Selecciona el pool en tu workflow** En el Workflow Editor de Bitrise, abre **Stacks & Machines** y elige **Self-Hosted Runner: tuist-macos**. En `bitrise.yml`, configura el stack del pool, que Tuist muestra bajo el nombre del pool:

   ```yaml
   meta:
     bitrise.io:
       stack: agent-pool-a0c641c0-142f-427d-a326-07f0f6c2a1be
   ```

5. **Ejecuta un build** En unos segundos, una máquina de Tuist se conecta al pool, toma el build y se desconecta cuando termina. El build aparece en la sección **Runners** de tu dashboard de Tuist con sus métricas de máquina y un enlace de vuelta a Bitrise, donde permanecen sus logs.

## Pools dedicados {#dedicated-pools}

Usa los pools que emparejes con Tuist solo para Tuist. Si una de tus propias máquinas también se conecta a un pool emparejado, competirá con Tuist por los builds de ese pool.

## Límite de runners {#runner-limit}

Cada máquina de Tuist cuenta como un runner de Bitrise mientras ejecuta un build, y deja de contar cuando se desconecta. Por lo tanto, el límite de runners de tu plan de Bitrise restringe cuántos de tus builds se ejecutan en Tuist al mismo tiempo, junto con tu límite de concurrencia de Tuist.

## Desconexión {#disconnecting}

Eliminar un pool de la tarjeta de Bitrise evita que Tuist tome los builds de ese pool. Los builds que ya se estén ejecutando no se verán afectados.

Selección **Desconectar** en la tarjeta de Bitrise elimina el workspace y todos sus pools.
