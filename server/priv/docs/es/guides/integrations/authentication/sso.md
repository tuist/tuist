---
{
  "title": "Inicio de sesión único",
  "titleTemplate": ":title | Autenticación | Integraciones | Guías | Tuist",
  "description": "Aprende a configurar el inicio de sesión único, verificar un dominio de correo de inicio de sesión y elegir cómo se unen los usuarios a tu organización."
}
---
# Inicio de sesión único {#single-sign-on}

Tuist ofrece el inicio de sesión único como opción de acceso para proporcionar mayor seguridad a las cuentas de tu organización.

El inicio de sesión único se configura desde la pestaña **Autenticación** de la configuración de tu organización. Se admiten Google Workspace, Okta, Microsoft Entra ID y proveedores [OAuth 2.0](https://oauth.net/2/) personalizados.

Microsoft Entra ID es un proveedor de OpenID Connect que Tuist configura por ti a partir del identificador de tu directorio. Todo lo que esta guía describe para proveedores personalizados, incluida la verificación del dominio de correo de inicio de sesión y la inscripción, también se aplica a él.

> [!NOTE]
> El inicio de sesión único controla cómo se autentican los miembros y si los usuarios autenticados pueden unirse automáticamente. El <.localized_link href="/guides/integrations/authentication/scim">aprovisionamiento del Sistema para la Gestión de Identidades entre Dominios</.localized_link> controla si un proveedor de identidad puede crear, actualizar y desaprovisionar miembros de la organización. Para Okta, la mayoría de las organizaciones configuran ambos.

## Cómo funciona el acceso {#how-access-works}

La identidad del proveedor, el descubrimiento de inicio de sesión y la inscripción en la organización son aspectos independientes:

- **Emisor del proveedor:** La organización del proveedor o el servidor de autorización que autenticó al usuario. Tuist combina el proveedor, el emisor y el identificador de usuario estable del proveedor al buscar una identidad vinculada. Para Okta, el emisor está representado por el dominio de Okta. Para Microsoft Entra ID, se deriva del identificador del directorio (tenant). Para un proveedor personalizado, está representado por la URL del proveedor.
- **Dominio de correo de inicio de sesión:** El dominio de correo que Tuist utiliza para descubrir un proveedor de Okta o personalizado desde la página de inicio de sesión general. Una vez verificado, también establece qué direcciones de correo pueden ser de confianza para vincular nuevas cuentas y para la inscripción automática.
- **Política de inscripción:** Determina si un usuario del dominio de confianza necesita una invitación o puede unirse automáticamente.
- **Aprovisionamiento:** Crea y gestiona la pertenencia a la organización independientemente del flujo de inicio de sesión.

Cuando una organización guarda un emisor distinto al que tiene configurado actualmente, incluso al volver a habilitar uno que usó anteriormente, Tuist elimina las identidades vinculadas a ese emisor, a menos que su correo pertenezca al dominio de correo de inicio de sesión de confianza de la organización. La próxima vez que un miembro cuya identidad fue eliminada inicie sesión a través del proveedor, Tuist le pedirá que inicie sesión en su cuenta y confirme la vinculación, a menos que la cuenta sea gestionada por el SCIM de la organización. Los miembros que solo han iniciado sesión mediante el inicio de sesión único deben restablecer su contraseña primero.

El emisor del proveedor y el dominio de correo de inicio de sesión suelen ser diferentes. Por ejemplo, una empresa puede usar `example.com` para el correo de sus empleados mientras que el emisor de su proveedor es `https://login.vendor.example.net`. Las nuevas configuraciones de Okta y de proveedores personalizados almacenan estos valores por separado.

### Verificar un dominio de correo de inicio de sesión {#verify-a-login-email-domain}

Las configuraciones de Okta y de proveedores personalizados requieren un dominio de correo de inicio de sesión verificado antes de poder crear una nueva cuenta de Tuist o vincular una cuenta existente por su dirección de correo. Los miembros aún pueden <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">vincular su cuenta existente</.localized_link> mientras el dominio no esté verificado.

1. Introduce el dominio de correo de los empleados, como `example.com`, en **Dominio de correo electrónico de inicio de sesión**.
2. Guarda la configuración de inicio de sesión único.
3. Añade el registro de texto que muestra Tuist a la configuración del [Sistema de Nombres de Dominio](https://www.cloudflare.com/learning/dns/dns-records/dns-txt-record/) de tu dominio.
4. Vuelve a la configuración de Autenticación y haz clic en **Verificar dominio**.

Un dominio de correo de inicio de sesión verificado solo puede pertenecer a una organización de Tuist. Cambiar el dominio borra su verificación y requiere publicar el nuevo registro de texto. La inscripción automática permanece en pausa hasta que se verifique el dominio.

Tuist vuelve a comprobar el registro de texto a diario. Un registro que deja de resolverse no borra la verificación de inmediato: el dominio lo mantiene durante 14 días y la configuración de Autenticación muestra **Verificación por caducar** junto con el registro para volver a publicarlo. Publicar el registro y verificarlo elimina la advertencia. Un dominio cuyo registro siga faltando después de 14 días vuelve al estado no verificado, y el descubrimiento del proveedor, la vinculación de identidad, la inscripción automática y los cambios de correo electrónico de SCIM se suspenden hasta que se vuelva a verificar. Una búsqueda que falle por cualquier otro motivo no reinicia el temporizador ni elimina la verificación por sí sola. Los dominios verificados antes de que se introdujeran las comprobaciones diarias no se vuelven a comprobar.

El inicio de sesión y la inscripción en Google Workspace no requieren este paso de verificación independiente de Tuist porque Google proporciona el dominio de Workspace verificado como parte de la identidad autenticada. Verifica el dominio si también usas el <.localized_link href="/guides/integrations/authentication/scim">aprovisionamiento de SCIM</.localized_link>: tu proveedor de identidad solo puede cambiar los correos electrónicos de los miembros dentro de tu dominio verificado.

### Elegir una política de inscripción {#choose-an-enrollment-policy}

Tuist admite dos políticas de inscripción:

- **Solo por invitación:** Un usuario necesita una invitación a la organización. Para Okta y proveedores personalizados, el dominio del correo electrónico de inicio de sesión aún debe verificarse antes de que el proveedor pueda crear una cuenta de Tuist nueva. Un usuario invitado con una cuenta de Tuist existente acepta primero la invitación y luego vincula la identidad del proveedor como se describe en <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">Vincular una cuenta de Tuist existente</.localized_link>.
- **Automático:** Un usuario cuyo correo electrónico autenticado coincide con el dominio de confianza puede crear o vincular una cuenta y unirse a la organización sin una invitación. Las configuraciones de Google utilizan el dominio de Workspace. Okta y los proveedores personalizados requieren un dominio de correo electrónico de inicio de sesión verificado.

Las configuraciones de Google tienen la inscripción automática como valor predeterminado. Las nuevas configuraciones de Okta y proveedores personalizados tienen la inscripción solo por invitación como valor predeterminado.

Eliminar un miembro desvincula la identidad del proveedor de la organización de su cuenta de Tuist y conserva la cuenta. Con la inscripción automática, si vuelve a iniciar sesión a través del proveedor, se inscribirá de nuevo, por lo que también debes eliminarlo de tu proveedor de identidad para revocar su acceso.

La **Aplicar inicio de sesión único** es independiente de la inscripción. El acceso a las páginas protegidas del navegador de la organización requiere una sesión autenticada a través de su proveedor y emisor actuales (o un Google Workspace verificado). Una identidad vinculada histórica o la autenticación a través del proveedor de otra organización no es suficiente. El inicio de sesión normal en Tuist y el acceso a otras cuentas siguen disponibles; la aplicación de esta norma no otorga membresía en la organización. Los paneles públicos anónimos y las concesiones de soporte de operadores por tiempo limitado conservan sus reglas de acceso separadas. Las páginas de vista previa de la aplicación aplican esta norma solo a los miembros de la organización, por lo que los enlaces de vista previa compartidos fuera de la organización siguen funcionando para las vistas previas que los visitantes ya podían abrir.

La aplicación de esta norma se aplica a cualquier lugar donde la sesión de un miembro llegue a la organización:

- **Panel**: las páginas de la organización y las herramientas que ofrecen a los agentes del navegador a través de <.localized_link href="/guides/features/agentic-coding/mcp#webmcp">WebMCP</.localized_link> requieren una sesión iniciada con el proveedor de la organización.
- **Tuist CLI, la aplicación de Tuist, los clientes MCP y la referencia de la API**: iniciar sesión en ellas crea una credencial que actúa en nombre del miembro en todas las organizaciones, por lo que requiere una sesión iniciada a través de la organización que fuerza el inicio de sesión único. Tuist envía primero al proveedor a un miembro que haya iniciado sesión de otra manera, y rechaza el inicio de sesión con correo electrónico y contraseña o con Apple. Cada vez que uno de estos clientes renueva su credencial, Tuist lo comprueba de nuevo. Una credencial obtenida a través del inicio de sesión único de la organización sigue renovándose, al igual que una obtenida de otra manera por un miembro que ha iniciado sesión a través del proveedor de la organización anteriormente. Cualquier otra credencial, como la que un miembro obtuvo con una contraseña antes de que la organización forzara el inicio de sesión único, sigue renovándose durante cuatro semanas a partir de su primera renovación bajo esta norma; después de ese tiempo, el cliente pide al miembro que inicie sesión de nuevo. Iniciar sesión a través del proveedor en ese momento, en el panel o con `tuist auth login`, mantiene su renovación.

Un miembro de varias organizaciones que aplican el inicio de sesión único no puede iniciar sesión en la CLI, la aplicación ni en los clientes MCP, porque una sesión solo puede iniciarse a través de una organización.

### Elegir el rol que obtienen los miembros inscritos {#choose-the-enrollment-role}

Los miembros que se unen automáticamente obtienen el <.localized_link href="/guides/server/accounts-and-projects#roles">rol</.localized_link> configurado en **Rol para miembros inscritos**, que es `user` a menos que un administrador lo cambie. Configurar este valor como `viewer` permite el inicio de sesión a todos los usuarios del directorio sin otorgarles permisos de modificación.

Esta configuración no puede establecerse como `admin`, se aplica tanto a los miembros aprovisionados a través de <.localized_link href="/guides/integrations/authentication/scim">SCIM</.localized_link> sin un rol como a los que inician sesión, y nunca sobrescribe un rol establecido manualmente por un administrador.

### Vincular una cuenta de Tuist existente {#link-an-existing-account}

Una identidad de proveedor vinculada inicia sesión en toda la cuenta de Tuist, incluidas todas las demás organizaciones a las que pertenece la cuenta. Para Okta y proveedores personalizados, Tuist vincula una cuenta existente automáticamente solo cuando su dirección de correo electrónico está en el dominio de correo electrónico de inicio de sesión verificado, o cuando el aprovisionamiento SCIM de la organización creó la cuenta.

Los miembros cuya cuenta no califica vinculan la identidad ellos mismos:

1. Inicia sesión en Tuist con el método de inicio de sesión habitual de la cuenta.
2. Abre Tuist desde el proveedor de identidad, como su icono de aplicación, o abre uno de los proyectos de la organización si fuerza el inicio de sesión único.
3. Confirma la organización y la cuenta del proveedor de identidad que muestra Tuist, luego haz clic en **Vincular cuenta**.

A un miembro que inicia con el inicio de sesión único mientras está desconectado se le pide que inicie sesión primero, y Tuist vuelve a la confirmación después. La vinculación no depende de la verificación del dominio, por lo que los miembros pueden usar el inicio de sesión único antes de que se verifique el dominio.

### Organizaciones existentes {#existing-organizations}

Todas las organizaciones de Okta y proveedores personalizados usan el modelo de dominio verificado. El modo de compatibilidad temporal se ha eliminado.

Si tu dominio de correo electrónico de inicio de sesión no está verificado:

- Los miembros vinculados existentes pueden seguir iniciando sesión, y la aplicación existente del SSO sigue aplicándose a los miembros de la organización.
- La página de inicio de sesión descubre tu proveedor solo a través de la membresía existente en la organización.
- La inscripción automática está en pausa, y el proveedor no puede crear nuevas cuentas de Tuist, incluso con una invitación.
- Los miembros no vinculados inician sesión en su cuenta de Tuist existente y confirman la vinculación como se describe arriba. Las cuentas creadas por el aprovisionamiento SCIM de la organización aún pueden vincularse en el primer inicio de sesión SSO.
- No se requiere que los nuevos registros usen tu proveedor solo porque su dirección de correo electrónico usa tu dominio.

Las configuraciones habilitadas de inscripción y aplicación permanecen guardadas y se pueden desactivar. Los administradores pueden editar la configuración mientras el dominio no está verificado; habilitar cualquiera de las dos configuraciones requiere verificación. La verificación reanuda la inscripción automática para las direcciones de correo electrónico coincidentes cuando esa configuración está habilitada. El comportamiento de Google Workspace no cambia.

Tu **Dominio de correo electrónico de inicio de sesión** puede que ya esté completado con los miembros de tu organización. Confirma el valor, publica el registro de texto y haz clic en **Verificar dominio**. Mantén el registro publicado para las comprobaciones diarias.

## Google Workspace {#google}

El inicio de sesión único de Google Workspace autentica a los usuarios frente a un dominio de Workspace. Los administradores pueden permitir que los usuarios coincidentes se unan automáticamente o requerir una invitación.

> [!NOTE]
> **Requisitos previos**
>
> Necesitas una organización de Google Workspace con un dominio verificado. También debes estar autenticado con Google mediante un correo electrónico vinculado al dominio que estás configurando.

### Configuración {#google-setup}

1. Ve a la **Autenticación** pestaña de configuración.
2. Habilita el inicio de sesión único.
3. Selecciona **Google** como proveedor.
4. Introduce tu dominio de Google Workspace, como `example.com`.
5. Opcionalmente, introduce tu **Dominio de correo electrónico de inicio de sesión** y <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">verifícalo</.localized_link>, ya que el aprovisionamiento SCIM lo necesita para cambiar los correos electrónicos de los miembros.
6. Elige **Inscripción automática** o inscripción solo por invitación. La inscripción automática está activada por defecto para Google.
7. Opcionalmente, habilita **Aplicar inicio de sesión único** después de probar el flujo de inicio de sesión.
8. Haz clic en **Guardar cambios**.

## Okta {#okta}

Okta usa [OpenID Connect](https://openid.net/developers/how-connect-works/) para autenticar a los miembros. El dominio de Okta identifica al emisor del proveedor; el dominio de correo electrónico de inicio de sesión, verificado por separado, controla el descubrimiento, la vinculación de cuentas nuevas y la inscripción.

Si también quieres que Okta cree, actualice o desaprovisione miembros automáticamente, configura <.localized_link href="/guides/integrations/authentication/scim#okta">el aprovisionamiento de Okta System for Cross-domain Identity Management</.localized_link> después de que el inicio de sesión único esté funcionando.

### Paso 1: Crear una aplicación de Okta {#okta-step-1}

1. En el panel de administración de Okta, ve a **Applications > Applications > Create App Integration**.
2. Selecciona **OpenID Connect** y **Aplicación web**.
3. Establece el nombre de la aplicación, como `Tuist`. Opcionalmente, sube el [logo de Tuist](https://tuist.dev/images/tuist_dashboard.png).
4. Configura la **URI de redireccionamiento de inicio de sesión** con el valor que se muestra en la página de configuración de Autenticación, como `https://tuist.dev/users/auth/okta/callback`.
5. En **Asignaciones**, elige el control de acceso deseado y guarda.
6. Copia el **ID de cliente** y **Secreto de cliente** de la configuración general de la aplicación. Anota tu **dominio de Okta**, como `your-company.okta.com`.
7. Opcionalmente, para permitir el inicio de sesión desde el panel de Okta, haz clic en **Editar** en Configuración general, cambia **Inicio de sesión iniciado por** a **Okta o la aplicación**, selecciona **Mostrar icono de la aplicación a los usuarios**, y establece el **URI de inicio de sesión** al valor que se muestra en la página de configuración de autenticación.

### Paso 2: Configurar Tuist {#okta-step-2}

1. Ve a la **Autenticación** pestaña de configuración.
2. Habilita el inicio de sesión único.
3. Selecciona **Okta** como proveedor.
4. Introduce el **dominio de Okta**, **ID de cliente**, y **Secreto de cliente**.
5. Introduce el dominio de correo electrónico de los empleados en **Dominio de correo electrónico de inicio de sesión**. Por ejemplo, un dominio de Okta como `your-company.okta.com` puede tener un dominio de correo electrónico de inicio de sesión como `example.com`.
6. Haz clic en **Guardar cambios**.
7. Añade el registro de texto que muestra Tuist al dominio de correo electrónico de inicio de sesión y, a continuación, haz clic en **Verificar dominio**.
8. Elige si los usuarios necesitan una invitación o pueden inscribirse automáticamente y, a continuación, guarda la configuración de nuevo.
9. Opcionalmente, habilita **Aplicar inicio de sesión único** después de probar el flujo de inicio de sesión.

### Paso 3: Asignar usuarios a la aplicación de Okta {#okta-step-3}

Asigna los usuarios o grupos que deben poder autenticarse a través de la aplicación de Okta.

La asignación otorga acceso al flujo de inicio de sesión, pero la membresía en la organización sigue dependiendo de la política de inscripción. Si los mismos usuarios se aprovisionan a través de System for Cross-domain Identity Management, Tuist vincula la identidad de Okta con la cuenta que creó SCIM la primera vez que el usuario inicia sesión. Un miembro cuya cuenta existía antes de que SCIM la añadiera se vincula cuando su dirección de correo electrónico pertenece al dominio de correo de inicio de sesión verificado, o después de confirmar el vínculo desde su cuenta con la sesión iniciada.

## Microsoft Entra ID {#microsoft-entra-id}

Microsoft Entra ID autentica a los miembros a través de [OpenID Connect](https://openid.net/developers/how-connect-works/). Tuist deriva los endpoints de autorización, de token y de información de usuario a partir del identificador de tu directorio (inquilino), por lo que solo tienes que introducir ese valor junto con las credenciales de la aplicación.

Si también quieres que Entra ID cree, actualice o desaprovisione miembros automáticamente, configura el aprovisionamiento de <.localized_link href="/guides/integrations/authentication/scim#microsoft-entra-id">Microsoft Entra ID System for Cross-domain Identity Management</.localized_link> una vez que el inicio de sesión único esté funcionando.

### Paso 1: Registrar una aplicación de Entra {#entra-step-1}

1. En el [Centro de administración de Microsoft Entra](https://entra.microsoft.com), ve a **Identidad > Aplicaciones > Registros de aplicaciones > Nuevo registro**.
2. Establece el nombre de la aplicación, como `Tuist`.
3. En **URI de redireccionamiento**, , selecciona la **Web** plataforma e introduce el valor que se muestra en la página de configuración de autenticación, como `https://tuist.dev/users/auth/oauth2/callback`.
4. Registra la aplicación y, a continuación, copia el **ID de directorio (inquilino)** y el **Id. de aplicación (cliente)** de su página de información general.
5. Ve a **Certificados y secretos > Nuevo secreto de cliente**, , crea un secreto y copia su **Valor**. Microsoft muestra el valor solo una vez y cada secreto de cliente tiene una fecha de caducidad, así que registra cuándo debe rotarse.
6. Ve a **Permisos de API** y confirma que los permisos delegados de Microsoft Graph `openid`, `profile` y `email` están concedidos.
7. Opcionalmente, para permitir que los miembros inicien el flujo de inicio de sesión desde el portal Mis aplicaciones, establece la **URL de la página principal** en **Marca y propiedades** al valor que se muestra en la página de configuración de autenticación.

### Paso 2: Configurar Tuist {#entra-step-2}

1. Ve a la **Autenticación** pestaña de configuración.
2. Habilita el inicio de sesión único.
3. Selecciona **Microsoft Entra ID** como proveedor.
4. Introduce el **ID de directorio (inquilino)**, **ID de cliente**, y **Secreto de cliente**.
5. Introduce el dominio de correo electrónico de los empleados en **Dominio de correo electrónico de inicio de sesión**. Por ejemplo, un directorio cuyos usuarios inician sesión como `first.last@example.com` tiene un dominio de correo electrónico de inicio de sesión de `example.com`.
6. Haz clic en **Guardar cambios**.
7. Añade el registro de texto que muestra Tuist al dominio de correo electrónico de inicio de sesión y, a continuación, haz clic en **Verificar dominio**.
8. Elige si los usuarios necesitan una invitación o pueden inscribirse automáticamente y, a continuación, guarda la configuración de nuevo.
9. Opcionalmente, habilita **Aplicar inicio de sesión único** después de probar el flujo de inicio de sesión.

### Paso 3: Asignar usuarios a la aplicación de Entra {#entra-step-3}

Asigna los usuarios o grupos que deben tener permiso para autenticarse. Si la aplicación está configurada para requerir asignación, solo los usuarios asignados pueden iniciar sesión.

La asignación otorga acceso al flujo de inicio de sesión, pero la pertenencia a la organización sigue la política de inscripción. Si los mismos usuarios se aprovisionan a través de System for Cross-domain Identity Management, Tuist vincula la identidad de Entra con la cuenta que SCIM creó la primera vez que el usuario inicia sesión. Un miembro cuya cuenta existía antes de que SCIM la añadiera se vincula cuando su dirección de correo electrónico está en el dominio de correo electrónico de inicio de sesión verificado, o después de confirmar el vínculo desde su cuenta con la sesión iniciada.

### Requisitos para la reclamación de correo electrónico {#entra-email-claim}

Tuist lee el perfil del usuario autenticado desde el punto final de información de usuario de Microsoft Graph, que devuelve una dirección de correo electrónico solo cuando el usuario tiene una disponible. Un usuario del directorio cuyo atributo `mail` está vacío no puede iniciar sesión, porque Tuist no tiene ninguna dirección que comparar con el dominio de correo electrónico de inicio de sesión.

Confirma que los miembros que asignas tienen una dirección de correo electrónico rellenada en el directorio antes de implementar el inicio de sesión único. Los usuarios sincronizados desde Active Directory local sin un buzón de correo son el caso más común en el que falta este atributo.

### Acceso condicional y autenticación multifactor {#entra-conditional-access}

Las políticas de acceso condicional, la autenticación multifactor y las políticas de riesgo de inicio de sesión se aplican a la aplicación de Tuist de la misma manera que a cualquier otra aplicación de Entra, ya que se evalúan durante la solicitud de autorización. No se requiere configuración adicional en Tuist.

## Proveedor OAuth 2.0 personalizado {#custom-oauth-2-provider}

Un proveedor OAuth 2.0 personalizado permite a una organización utilizar un servicio de identidad que no sea Google Workspace u Okta. El punto final de información de usuario del proveedor debe devolver un identificador de usuario estable y una dirección de correo electrónico.

1. En el proveedor, crea una aplicación web OAuth 2.0.
2. Configura la **URI de redireccionamiento de inicio de sesión** y opcional **URI de inicio de sesión** a los valores que se muestran en la configuración de autenticación de Tuist.
3. En Tuist, habilita el inicio de sesión único y selecciona **OAuth2**.
4. Introduce la URL del proveedor, el endpoint de autorización, el endpoint de tokens, el endpoint de información de usuario, el identificador de cliente y el secreto de cliente.
5. Introduce y guarda el **Dominio de correo electrónico de inicio de sesión**. Este es el dominio de correo electrónico de los empleados, no la URL del proveedor.
6. Añade el registro de texto que muestra Tuist al dominio de correo electrónico de inicio de sesión y, a continuación, haz clic en **Verificar dominio**.
7. Elige solo invitación o inscripción automática y guarda la configuración.
8. Prueba el inicio de sesión antes de habilitar opcionalmente **Aplicar inicio de sesión único**.

La URL del proveedor delimita las identidades al proveedor emisor. El dominio de correo electrónico de inicio de sesión verificado determina en qué direcciones de correo electrónico puede confiar Tuist al vincular o inscribir usuarios.

## Configuración de la línea de comandos {#command-line-configuration}

La interfaz de línea de comandos puede configurar Google Workspace u Okta y seleccionar una política de inscripción. Por ejemplo:

```bash
tuist organization update sso example \
  --provider okta \
  --organization-id your-company.okta.com \
  --enrollment-policy invitation-only
```

Microsoft Entra ID y los proveedores personalizados se configuran desde la configuración de autenticación de la organización en lugar de la línea de comandos.

El valor de `--organization-id` identifica la organización del proveedor. No es el dominio de correo electrónico de inicio de sesión. Añade y verifica el dominio de correo electrónico de inicio de sesión desde la configuración de autenticación de la organización antes de inscribir nuevos usuarios de Okta.

## Solución de problemas {#troubleshooting}

### Los miembros existentes pueden iniciar sesión, pero los nuevos usuarios no {#existing-members-can-sign-in-but-new-users-cannot}

Para las configuraciones de Okta y proveedores personalizados, confirma que el dominio de correo electrónico de inicio de sesión esté verificado. Luego, invita al usuario o habilita la inscripción automática.

### El inicio de sesión único te pide que inicies sesión primero {#single-sign-on-asks-you-to-log-in-first}

La dirección de correo electrónico de tu cuenta de Tuist no está en el dominio de correo electrónico de inicio de sesión verificado de la organización, o el dominio aún no está verificado, por lo que Tuist no vincula la identidad del proveedor automáticamente. Inicia sesión con tu método de inicio de sesión habitual y confirma el vínculo, como se describe en <.localized_link href="/guides/integrations/authentication/sso#link-an-existing-account">Vincular una cuenta de Tuist existente</.localized_link>.
### Tuist no puede encontrar una organización para una dirección de correo electrónico {#tuist-cannot-find-an-organization-for-an-email-address}

Confirma que el usuario introdujo la dirección de correo electrónico de empleado esperada y que su dominio coincide exactamente con el dominio de correo electrónico de inicio de sesión verificado. Los miembros existentes también pueden identificarse por su pertenencia actual a la organización.

### La verificación del dominio sigue pendiente {#domain-verification-remains-pending}

Confirma que el nombre y el valor del registro de texto coinciden exactamente con los valores que se muestran en Tuist. Los cambios en el Sistema de Nombres de Dominio pueden tardar en propagarse, por lo que debes reintentar la verificación después de que el registro esté disponible públicamente.

### El inicio de sesión dejó de funcionar tras cambiar el proveedor {#sign-in-stopped-after-changing-the-provider}

Confirma la nueva configuración del proveedor, verifica el dominio de correo electrónico de inicio de sesión y prueba el flujo de inicio de sesión antes de forzar su uso.

Guardar un proveedor de Okta o personalizado que no estaba activo, incluido uno que desactivaste anteriormente, lo desvincula de los miembros cuyo correo no pertenece a tu dominio de correo de inicio de sesión verificado. Verifica el dominio antes de que inicien sesión de nuevo para que Tuist los vincule automáticamente.
