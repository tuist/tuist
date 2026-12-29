---
{
  "title": "Cuentas y proyectos",
  "titleTemplate": ":title | Servidor | Guías | Tuist",
  "description": "Aprende a crear y gestionar cuentas y proyectos en Tuist."
}
---
# Cuentas y proyectos {#accounts-and-projects}

Algunas funcionalidades de Tuist requieren un servidor que aporta persistencia de datos y puede interactuar con otros servicios. Para interactuar con el servidor, necesitas una cuenta y un proyecto que conectarás a tu proyecto local.

## Cuentas {#accounts}

Para usar el servidor, necesitarás una cuenta. Al registrarte, se crea una junto con tu primera organización, para que tengas un lugar para tus proyectos de inmediato. Su identificador proviene del proveedor de identidad (por ejemplo, GitHub) o de la primera parte de tu dirección de correo electrónico, y también es tu nombre de usuario.

Las organizaciones son propietarias de los proyectos y te permiten invitar a otros miembros a colaborar en ellos. Se identifican mediante un *handle* identificador que se utiliza al construir URLs. Puedes crear más, por ejemplo, una para tu empresa, y eliminar la primera en sus **Ajustes** cuando ya no la necesites. Al eliminarla, se eliminan sus proyectos y se conservan tu inicio de sesión y nombre de usuario, por lo que no podrás usar ese identificador para otra organización.

Puedes gestionar la organización a través de los subcomandos de <.localized_link href="/cli/organization">`tuist organization`</.localized_link>. Para crear una nueva organización, ejecuta:
```bash
tuist organization create {account-handle}
```

### Membresía de la organización {#organization-membership}

Los usuarios pueden convertirse en miembros de la organización mediante una invitación, la inscripción automática en el inicio de sesión único o el aprovisionamiento de <.localized_link href="/guides/integrations/authentication/scim">System for Cross-domain Identity Management</.localized_link>.

Autenticarse con el proveedor de identidad de una organización no otorga la membresía por sí solo. La <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">política de inscripción de inicio de sesión único</.localized_link> de la organización determina si un usuario de su dominio de confianza necesita una invitación o puede unirse automáticamente.

Los administradores pueden invitar a un miembro desde el panel o con <.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link>. Pasa `--role admin` o `--role viewer` para asignar al invitado un rol distinto a `user` cuando acepte. Una invitación solo es válida mientras quien la envió pueda seguir invitando a personas con ese rol. Si su rol cambia, otro administrador puede reenviarla desde **Miembros**. Eliminar a un miembro borra las invitaciones que envió.

### Roles {#roles}

Cada miembro de la organización tiene uno de estos tres roles:

| Rol | Qué otorga |
| --- | --- |
| **Administrador** | Todo lo que puede hacer un usuario, más la gestión de la organización: miembros e invitaciones, proyectos, facturación, tokens, webhooks y ajustes. |
| **Usuario** | Lee y actúa sobre el trabajo de la organización: ejecuta compilaciones y tests, escribe en la caché, crea y elimina previsualizaciones, y cambia el estado de un caso de test. |
| **Visualizador** | Lee el trabajo de la organización y no modifica nada. Los paneles, compilaciones, ejecuciones de tests, tests inestables y en cuarentena, Previews, paquetes y la actividad del runner se pueden leer. Conectar una shell interactiva o una sesión VNC a un runner no está permitido, ya que ejecuta comandos en la máquina. Tampoco se puede descargar el archivo de la sesión de una ejecución, porque sus logs pueden contener credenciales. |

Elige un rol cuando invites a alguien, y cámbialo más tarde desde **Miembros** en el panel de control. Un rol establecido de esta forma nunca se sobrescribe por un inicio de sesión posterior.

### Registro de auditoría {#audit-log}

**Configuración > Registro de auditoría** muestra quién modificó las bóvedas, webhooks, políticas de confianza de cargas de trabajo, imágenes y conexiones de espacios de trabajo de Amp de la cuenta, del más reciente al más antiguo. Filtra por evento o por recurso. Los cambios en bóvedas y secretos nunca incluyen el valor de un secreto. Los trabajos que recibieron un secreto están en el <.localized_link href="/guides/features/remote-builds#secrets">registro de actividad</.localized_link> propio de las bóvedas.

Los administradores pueden leer el registro de auditoría. Para permitir que los usuarios también lo lean, activa **Ver registro de auditoría** en **Miembros > Permisos de usuario**.

También puedes leerlo desde la terminal:

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

Para recopilarlo desde un script, por ejemplo para copiarlo en tu propio sistema de registros, realiza una petición `GET /api/accounts/{account_handle}/audit-log` con un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> que tenga el ámbito `account:audit_log:read` y acceso a todos los proyectos. Pasa el `next_cursor` de la respuesta como `after` para leer la página siguiente.

## Proyectos {#projects}

Tus proyectos necesitan integrarse con tu cuenta a través de un proyecto remoto. Continuando con la comparación con GitHub, es como tener un repositorio local y uno remoto donde subes tus cambios. Puedes usar <.localized_link href="/cli/project">`tuist project`</.localized_link> para crear y gestionar proyectos.

Los proyectos se identifican mediante un handle completo, que es el resultado de concatenar el handle de la organización y el handle del proyecto. Por ejemplo, si tienes una organización con el handle `tuist` y un proyecto con el handle `tuist`, el handle completo sería `tuist/tuist`.

La vinculación entre el proyecto local y el remoto se realiza a través del archivo de configuración. Si no tienes ninguno, créalo en `Tuist.swift` y añade el siguiente contenido:

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [> [!WARNING]]
> **Funcionalidades exclusivas para proyectos de Tuist**
>
> Ten en cuenta que algunas funcionalidades como la <.localized_link href="/guides/features/cache/module-cache">caché de módulos</.localized_link> requieren un proyecto gestionado por Tuist. Si no usas Tuist para gestionar tu proyecto, no podrás usar estas funcionalidades.


La URL de tu proyecto se construye utilizando el handle completo. Por ejemplo, el panel de control de Tuist, que es público, es accesible en [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist), donde `tuist/tuist` es el identificador completo del proyecto.
